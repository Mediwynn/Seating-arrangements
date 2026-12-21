-- Phase 3 correction: snapshot timestamps are immutable after event creation.

create or replace function public.create_event_from_layout(
    p_source_layout_version_id uuid,
    p_start_at timestamptz default null,
    p_end_at timestamptz default null
)
returns public.events
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_identity_id uuid;
    v_venue_id uuid;
    v_revision integer;
    v_event public.events;
    v_snapshot_id uuid;
    v_element_map jsonb := '{}'::jsonb;
    v_source_element record;
    v_source_seat record;
    v_new_element_id uuid;
    v_new_parent_id uuid;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select ui.id
    into v_identity_id
    from public.user_identities ui
    where ui.auth_user_id = v_auth_user_id;

    select lv.venue_id, lv.revision
    into v_venue_id, v_revision
    from public.layout_versions lv
    join public.venues v on v.id = lv.venue_id
    where lv.id = p_source_layout_version_id
      and lv.status = 'published'
      and v.owner_auth_user_id = v_auth_user_id;

    if v_identity_id is null or v_venue_id is null then
        raise exception 'published source layout is not owned by the authenticated user'
            using errcode = '42503';
    end if;

    perform 1 from public.venues v where v.id = v_venue_id for update;
    perform 1
    from public.layout_versions lv
    where lv.id = p_source_layout_version_id
    for update;

    insert into public.events (
        owner_auth_user_id,
        owner_identity_id,
        venue_id,
        source_layout_version_id,
        status,
        start_at,
        end_at,
        snapshot_created_at,
        snapshot_taken_at
    )
    values (
        v_auth_user_id,
        v_identity_id,
        v_venue_id,
        p_source_layout_version_id,
        'draft',
        p_start_at,
        p_end_at,
        now(),
        now()
    )
    returning * into v_event;

    insert into public.event_snapshots (
        event_id,
        venue_id,
        source_layout_version_id,
        source_layout_revision
    )
    values (v_event.id, v_venue_id, p_source_layout_version_id, v_revision)
    returning snapshot_id into v_snapshot_id;

    for v_source_element in
        select le.*
        from public.layout_elements le
        where le.venue_id = v_venue_id
          and le.layout_version_id = p_source_layout_version_id
        order by le.depth, le.id
    loop
        v_new_parent_id := null;
        if v_source_element.parent_id is not null then
            v_new_parent_id := (v_element_map ->> v_source_element.parent_id::text)::uuid;
            if v_new_parent_id is null then
                raise exception 'source layout hierarchy could not be copied';
            end if;
        end if;

        v_new_element_id := gen_random_uuid();
        insert into public.snapshot_elements (
            id,
            event_id,
            snapshot_id,
            parent_id,
            element_type,
            name,
            description,
            tracking_mode,
            capacity,
            position_x,
            position_y,
            width,
            height,
            rotation,
            sort_order,
            depth
        )
        values (
            v_new_element_id,
            v_event.id,
            v_snapshot_id,
            v_new_parent_id,
            v_source_element.element_type,
            v_source_element.name,
            v_source_element.description,
            v_source_element.tracking_mode,
            v_source_element.capacity,
            v_source_element.position_x,
            v_source_element.position_y,
            v_source_element.width,
            v_source_element.height,
            v_source_element.rotation,
            v_source_element.sort_order,
            v_source_element.depth
        );

        v_element_map := v_element_map || jsonb_build_object(
            v_source_element.id::text,
            v_new_element_id::text
        );
    end loop;

    for v_source_seat in
        select ls.*
        from public.layout_seats ls
        where ls.venue_id = v_venue_id
          and ls.layout_version_id = p_source_layout_version_id
        order by ls.id
    loop
        v_new_element_id := (v_element_map ->> v_source_seat.element_id::text)::uuid;
        if v_new_element_id is null then
            raise exception 'source layout seat target could not be copied';
        end if;

        insert into public.snapshot_seats (
            id,
            event_id,
            snapshot_id,
            element_id,
            label,
            position_x,
            position_y,
            width,
            height,
            sort_order
        )
        values (
            gen_random_uuid(),
            v_event.id,
            v_snapshot_id,
            v_new_element_id,
            v_source_seat.label,
            v_source_seat.position_x,
            v_source_seat.position_y,
            v_source_seat.width,
            v_source_seat.height,
            v_source_seat.sort_order
        );
    end loop;

    insert into public.seat_states (event_id, seat_id, state, version)
    select v_event.id, ss.id, 'available', 1
    from public.snapshot_seats ss
    where ss.event_id = v_event.id;

    insert into public.element_occupancy (event_id, element_id, occupied_count, version)
    select v_event.id, se.id, 0, 1
    from public.snapshot_elements se
    where se.event_id = v_event.id
      and se.tracking_mode = 'numerical';

    return v_event;
end;
$$;

alter function public.create_event_from_layout(uuid, timestamptz, timestamptz) owner to postgres;

revoke all on function public.create_event_from_layout(uuid, timestamptz, timestamptz)
    from public, anon, authenticated, service_role;
grant execute on function public.create_event_from_layout(uuid, timestamptz, timestamptz)
    to authenticated;
