-- Phase 3 security foundation.
--
-- Client roles may read only rows owned by the authenticated user. Protected
-- writes remain unavailable as direct table operations and are exposed only
-- through the narrowly scoped SECURITY DEFINER functions below.

create or replace function public.phase3_auth_user_bootstrap()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
    insert into public.profiles (auth_user_id, display_name)
    values (
        new.id,
        nullif(new.raw_user_meta_data ->> 'display_name', '')
    )
    on conflict (auth_user_id) do nothing;

    insert into public.user_identities (auth_user_id, pseudonym_key)
    values (
        new.id,
        encode(digest(new.id::text || ':' || gen_random_uuid()::text, 'sha256'), 'hex')
    )
    on conflict (auth_user_id) do nothing;

    return new;
end;
$$;

alter function public.phase3_auth_user_bootstrap() owner to postgres;
drop trigger if exists phase3_auth_user_bootstrap on auth.users;
create trigger phase3_auth_user_bootstrap
    after insert on auth.users
    for each row execute function public.phase3_auth_user_bootstrap();

-- Owner-scoped read policies. There are deliberately no client write policies;
-- authenticated writes must use the protected functions below.
drop policy if exists phase3_profiles_select on public.profiles;
create policy phase3_profiles_select
    on public.profiles for select to authenticated
    using (auth_user_id = (select auth.uid()));

drop policy if exists phase3_user_identities_select on public.user_identities;
create policy phase3_user_identities_select
    on public.user_identities for select to authenticated
    using (auth_user_id = (select auth.uid()));

drop policy if exists phase3_venues_select on public.venues;
create policy phase3_venues_select
    on public.venues for select to authenticated
    using (owner_auth_user_id = (select auth.uid()));

drop policy if exists phase3_layout_versions_select on public.layout_versions;
create policy phase3_layout_versions_select
    on public.layout_versions for select to authenticated
    using (
        exists (
            select 1
            from public.venues v
            where v.id = layout_versions.venue_id
              and v.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_layout_elements_select on public.layout_elements;
create policy phase3_layout_elements_select
    on public.layout_elements for select to authenticated
    using (
        exists (
            select 1
            from public.layout_versions lv
            join public.venues v on v.id = lv.venue_id
            where lv.id = layout_elements.layout_version_id
              and lv.venue_id = layout_elements.venue_id
              and v.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_layout_seats_select on public.layout_seats;
create policy phase3_layout_seats_select
    on public.layout_seats for select to authenticated
    using (
        exists (
            select 1
            from public.layout_versions lv
            join public.venues v on v.id = lv.venue_id
            where lv.id = layout_seats.layout_version_id
              and lv.venue_id = layout_seats.venue_id
              and v.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_events_select on public.events;
create policy phase3_events_select
    on public.events for select to authenticated
    using (owner_auth_user_id = (select auth.uid()));

drop policy if exists phase3_event_snapshots_select on public.event_snapshots;
create policy phase3_event_snapshots_select
    on public.event_snapshots for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = event_snapshots.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_snapshot_elements_select on public.snapshot_elements;
create policy phase3_snapshot_elements_select
    on public.snapshot_elements for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = snapshot_elements.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_snapshot_seats_select on public.snapshot_seats;
create policy phase3_snapshot_seats_select
    on public.snapshot_seats for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = snapshot_seats.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_seat_states_select on public.seat_states;
create policy phase3_seat_states_select
    on public.seat_states for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = seat_states.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_element_occupancy_select on public.element_occupancy;
create policy phase3_element_occupancy_select
    on public.element_occupancy for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = element_occupancy.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_processed_operations_select on public.processed_operations;
create policy phase3_processed_operations_select
    on public.processed_operations for select to authenticated
    using (
        exists (
            select 1
            from public.events e
            where e.id = processed_operations.event_id
              and e.owner_auth_user_id = (select auth.uid())
        )
    );

drop policy if exists phase3_operation_receipts_select on public.operation_receipts;
create policy phase3_operation_receipts_select
    on public.operation_receipts for select to authenticated
    using (actor_auth_user_id = (select auth.uid()));

drop policy if exists phase3_creation_receipts_select on public.creation_receipts;
create policy phase3_creation_receipts_select
    on public.creation_receipts for select to authenticated
    using (actor_auth_user_id = (select auth.uid()));

grant select on table public.profiles,
    public.user_identities,
    public.venues,
    public.layout_versions,
    public.layout_elements,
    public.layout_seats,
    public.events,
    public.event_snapshots,
    public.snapshot_elements,
    public.snapshot_seats,
    public.seat_states,
    public.element_occupancy,
    public.processed_operations,
    public.operation_receipts,
    public.creation_receipts
to authenticated;

create or replace function public.create_venue(
    p_name text,
    p_description text default null
)
returns public.venues
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_identity_id uuid;
    v_venue public.venues;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select ui.id
    into v_identity_id
    from public.user_identities ui
    where ui.auth_user_id = v_auth_user_id;

    if v_identity_id is null then
        raise exception 'authenticated identity is not initialized' using errcode = '42501';
    end if;

    insert into public.venues (
        owner_auth_user_id,
        owner_identity_id,
        name,
        description
    )
    values (v_auth_user_id, v_identity_id, p_name, p_description)
    returning * into v_venue;

    return v_venue;
end;
$$;

create or replace function public.create_layout_version(
    p_venue_id uuid,
    p_name text default null
)
returns public.layout_versions
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_layout public.layout_versions;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    if not exists (
        select 1
        from public.venues v
        where v.id = p_venue_id
          and v.owner_auth_user_id = v_auth_user_id
    ) then
        raise exception 'venue is not owned by the authenticated user' using errcode = '42503';
    end if;

    insert into public.layout_versions (venue_id, status, revision, name)
    values (p_venue_id, 'draft', 1, p_name)
    returning * into v_layout;

    return v_layout;
end;
$$;

create or replace function public.publish_layout_version(
    p_layout_version_id uuid
)
returns public.layout_versions
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_venue_id uuid;
    v_layout public.layout_versions;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select lv.venue_id
    into v_venue_id
    from public.layout_versions lv
    join public.venues v on v.id = lv.venue_id
    where lv.id = p_layout_version_id
      and v.owner_auth_user_id = v_auth_user_id;

    if v_venue_id is null then
        raise exception 'layout version is not owned by the authenticated user' using errcode = '42503';
    end if;

    perform 1 from public.venues v where v.id = v_venue_id for update;
    perform 1 from public.layout_versions lv where lv.id = p_layout_version_id for update;

    update public.layout_versions
    set status = 'published',
        published_at = coalesce(published_at, now())
    where id = p_layout_version_id
    returning * into v_layout;

    update public.venues
    set active_layout_version_id = p_layout_version_id,
        updated_at = now()
    where id = v_venue_id;

    return v_layout;
end;
$$;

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
        end_at
    )
    values (
        v_auth_user_id,
        v_identity_id,
        v_venue_id,
        p_source_layout_version_id,
        'draft',
        p_start_at,
        p_end_at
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

    update public.events
    set snapshot_created_at = now(),
        updated_at = now()
    where id = v_event.id
    returning * into v_event;

    return v_event;
end;
$$;

create or replace function public.apply_seat_state_operation(
    p_event_id uuid,
    p_operation_id uuid,
    p_seat_id uuid,
    p_state text,
    p_expected_version integer,
    p_queued_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_identity_id uuid;
    v_current_version integer;
    v_new_version integer;
    v_state text;
    v_outcome jsonb;
    v_message text;
    v_sqlstate text;
    v_request jsonb;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select ui.id into v_identity_id
    from public.user_identities ui
    where ui.auth_user_id = v_auth_user_id;

    if v_identity_id is null then
        raise exception 'authenticated identity is not initialized' using errcode = '42501';
    end if;

    if not exists (
        select 1
        from public.events e
        join public.snapshot_seats ss on ss.event_id = e.id
        where e.id = p_event_id
          and e.owner_auth_user_id = v_auth_user_id
          and ss.id = p_seat_id
    ) then
        raise exception 'event or seat is not owned by the authenticated user' using errcode = '42503';
    end if;

    v_request := jsonb_build_object(
        'seat_id', p_seat_id,
        'state', p_state,
        'expected_version', p_expected_version
    );

    insert into public.processed_operations (
        event_id,
        operation_id,
        actor_identity_id,
        operation_type,
        target_kind,
        target_id,
        request_payload,
        queued_at,
        state
    )
    values (
        p_event_id,
        p_operation_id,
        v_identity_id,
        'seat_state_update',
        'seat',
        p_seat_id,
        v_request,
        p_queued_at,
        'processing'
    )
    on conflict (event_id, operation_id) do nothing;

    select po.state, po.outcome
    into v_state, v_outcome
    from public.processed_operations po
    where po.event_id = p_event_id
      and po.operation_id = p_operation_id;

    if v_state <> 'processing' then
        return jsonb_build_object('status', 'replayed', 'outcome', v_outcome);
    end if;

    begin
        select ss.version
        into v_current_version
        from public.seat_states ss
        where ss.event_id = p_event_id
          and ss.seat_id = p_seat_id
        for update;

        if v_current_version is null then
            v_outcome := jsonb_build_object(
                'status', 'conflict',
                'reason', 'seat_state_not_initialized'
            );
            update public.processed_operations
            set state = 'conflict', outcome = v_outcome, processed_at = now()
            where event_id = p_event_id and operation_id = p_operation_id;
            return v_outcome;
        end if;

        if v_current_version <> p_expected_version then
            v_outcome := jsonb_build_object(
                'status', 'conflict',
                'reason', 'version_conflict',
                'current_version', v_current_version
            );
            update public.processed_operations
            set state = 'conflict', outcome = v_outcome, processed_at = now()
            where event_id = p_event_id and operation_id = p_operation_id;
            return v_outcome;
        end if;

        update public.seat_states
        set state = p_state,
            version = version + 1,
            updated_at = now()
        where event_id = p_event_id
          and seat_id = p_seat_id
        returning version into v_new_version;

        v_outcome := jsonb_build_object(
            'status', 'applied',
            'version', v_new_version
        );
        update public.processed_operations
        set state = 'succeeded', outcome = v_outcome, processed_at = now()
        where event_id = p_event_id and operation_id = p_operation_id;
        return v_outcome;
    exception when others then
        get stacked diagnostics
            v_sqlstate = returned_sqlstate,
            v_message = message_text;
        v_outcome := jsonb_build_object(
            'status', 'rejected',
            'sqlstate', v_sqlstate,
            'message', v_message
        );
        update public.processed_operations
        set state = 'rejected', outcome = v_outcome, processed_at = now()
        where event_id = p_event_id and operation_id = p_operation_id;
        return v_outcome;
    end;
end;
$$;

create or replace function public.apply_element_occupancy_operation(
    p_event_id uuid,
    p_operation_id uuid,
    p_element_id uuid,
    p_occupied_count integer,
    p_expected_version integer,
    p_queued_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_identity_id uuid;
    v_current_version integer;
    v_new_version integer;
    v_state text;
    v_outcome jsonb;
    v_message text;
    v_sqlstate text;
    v_request jsonb;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select ui.id into v_identity_id
    from public.user_identities ui
    where ui.auth_user_id = v_auth_user_id;

    if v_identity_id is null then
        raise exception 'authenticated identity is not initialized' using errcode = '42501';
    end if;

    if not exists (
        select 1
        from public.events e
        join public.snapshot_elements se on se.event_id = e.id
        where e.id = p_event_id
          and e.owner_auth_user_id = v_auth_user_id
          and se.id = p_element_id
          and se.tracking_mode = 'numerical'
    ) then
        raise exception 'event or numerical element is not owned by the authenticated user'
            using errcode = '42503';
    end if;

    v_request := jsonb_build_object(
        'element_id', p_element_id,
        'occupied_count', p_occupied_count,
        'expected_version', p_expected_version
    );

    insert into public.processed_operations (
        event_id,
        operation_id,
        actor_identity_id,
        operation_type,
        target_kind,
        target_id,
        request_payload,
        queued_at,
        state
    )
    values (
        p_event_id,
        p_operation_id,
        v_identity_id,
        'element_occupancy_update',
        'element',
        p_element_id,
        v_request,
        p_queued_at,
        'processing'
    )
    on conflict (event_id, operation_id) do nothing;

    select po.state, po.outcome
    into v_state, v_outcome
    from public.processed_operations po
    where po.event_id = p_event_id
      and po.operation_id = p_operation_id;

    if v_state <> 'processing' then
        return jsonb_build_object('status', 'replayed', 'outcome', v_outcome);
    end if;

    begin
        select eo.version
        into v_current_version
        from public.element_occupancy eo
        where eo.event_id = p_event_id
          and eo.element_id = p_element_id
        for update;

        if v_current_version is null then
            v_outcome := jsonb_build_object(
                'status', 'conflict',
                'reason', 'occupancy_not_initialized'
            );
            update public.processed_operations
            set state = 'conflict', outcome = v_outcome, processed_at = now()
            where event_id = p_event_id and operation_id = p_operation_id;
            return v_outcome;
        end if;

        if v_current_version <> p_expected_version then
            v_outcome := jsonb_build_object(
                'status', 'conflict',
                'reason', 'version_conflict',
                'current_version', v_current_version
            );
            update public.processed_operations
            set state = 'conflict', outcome = v_outcome, processed_at = now()
            where event_id = p_event_id and operation_id = p_operation_id;
            return v_outcome;
        end if;

        update public.element_occupancy
        set occupied_count = p_occupied_count,
            version = version + 1,
            updated_at = now()
        where event_id = p_event_id
          and element_id = p_element_id
        returning version into v_new_version;

        v_outcome := jsonb_build_object(
            'status', 'applied',
            'version', v_new_version
        );
        update public.processed_operations
        set state = 'succeeded', outcome = v_outcome, processed_at = now()
        where event_id = p_event_id and operation_id = p_operation_id;
        return v_outcome;
    exception when others then
        get stacked diagnostics
            v_sqlstate = returned_sqlstate,
            v_message = message_text;
        v_outcome := jsonb_build_object(
            'status', 'rejected',
            'sqlstate', v_sqlstate,
            'message', v_message
        );
        update public.processed_operations
        set state = 'rejected', outcome = v_outcome, processed_at = now()
        where event_id = p_event_id and operation_id = p_operation_id;
        return v_outcome;
    end;
end;
$$;

-- SECURITY DEFINER functions must be owned and callable only through the
-- authenticated RPC surface. They use auth.uid() and ownership checks above.
alter function public.create_venue(text, text) owner to postgres;
alter function public.create_layout_version(uuid, text) owner to postgres;
alter function public.publish_layout_version(uuid) owner to postgres;
alter function public.create_event_from_layout(uuid, timestamptz, timestamptz) owner to postgres;
alter function public.apply_seat_state_operation(uuid, uuid, uuid, text, integer, timestamptz) owner to postgres;
alter function public.apply_element_occupancy_operation(uuid, uuid, uuid, integer, integer, timestamptz) owner to postgres;

revoke all on function public.create_venue(text, text)
    from public, anon, authenticated, service_role;
revoke all on function public.create_layout_version(uuid, text)
    from public, anon, authenticated, service_role;
revoke all on function public.publish_layout_version(uuid)
    from public, anon, authenticated, service_role;
revoke all on function public.create_event_from_layout(uuid, timestamptz, timestamptz)
    from public, anon, authenticated, service_role;
revoke all on function public.apply_seat_state_operation(uuid, uuid, uuid, text, integer, timestamptz)
    from public, anon, authenticated, service_role;
revoke all on function public.apply_element_occupancy_operation(uuid, uuid, uuid, integer, integer, timestamptz)
    from public, anon, authenticated, service_role;

grant execute on function public.create_venue(text, text) to authenticated;
grant execute on function public.create_layout_version(uuid, text) to authenticated;
grant execute on function public.publish_layout_version(uuid) to authenticated;
grant execute on function public.create_event_from_layout(uuid, timestamptz, timestamptz) to authenticated;
grant execute on function public.apply_seat_state_operation(uuid, uuid, uuid, text, integer, timestamptz) to authenticated;
grant execute on function public.apply_element_occupancy_operation(uuid, uuid, uuid, integer, integer, timestamptz) to authenticated;
