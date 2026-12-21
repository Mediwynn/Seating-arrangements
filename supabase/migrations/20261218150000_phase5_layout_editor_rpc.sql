-- Phase 5 layout editor RPCs.
-- Layout structure remains protected from direct client writes. These functions
-- provide the smallest safe editing surface for draft layouts.

create or replace function public.create_layout_element(
    p_layout_version_id uuid,
    p_element_type text,
    p_tracking_mode text default 'none',
    p_capacity integer default null,
    p_parent_id uuid default null,
    p_name text default null
)
returns public.layout_elements
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_venue_id uuid;
    v_status text;
    v_element public.layout_elements;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select lv.venue_id, lv.status
    into v_venue_id, v_status
    from public.layout_versions lv
    join public.venues v on v.id = lv.venue_id
    where lv.id = p_layout_version_id
      and v.owner_auth_user_id = v_auth_user_id;

    if v_venue_id is null then
        raise exception 'layout version is not owned by the authenticated user'
            using errcode = '42503';
    end if;
    if v_status <> 'draft' then
        raise exception 'layout elements can only be added to draft layouts'
            using errcode = '55000';
    end if;

    perform 1 from public.venues v where v.id = v_venue_id for update;
    perform 1
    from public.layout_versions lv
    where lv.id = p_layout_version_id
    for update;

    if p_parent_id is not null
       and not exists (
           select 1
           from public.layout_elements le
           where le.id = p_parent_id
             and le.venue_id = v_venue_id
             and le.layout_version_id = p_layout_version_id
       ) then
        raise exception 'layout parent must belong to the same draft layout'
            using errcode = '22023';
    end if;

    insert into public.layout_elements (
        venue_id,
        layout_version_id,
        parent_id,
        element_type,
        name,
        tracking_mode,
        capacity
    )
    values (
        v_venue_id,
        p_layout_version_id,
        p_parent_id,
        pg_catalog.btrim(p_element_type),
        nullif(pg_catalog.btrim(p_name), ''),
        p_tracking_mode,
        p_capacity
    )
    returning * into v_element;

    return v_element;
end;
$$;

create or replace function public.create_layout_seat(
    p_layout_version_id uuid,
    p_element_id uuid,
    p_label text default null
)
returns public.layout_seats
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
    v_auth_user_id uuid := auth.uid();
    v_venue_id uuid;
    v_status text;
    v_tracking_mode text;
    v_seat public.layout_seats;
begin
    if v_auth_user_id is null then
        raise exception 'authentication is required' using errcode = '42501';
    end if;

    select lv.venue_id, lv.status
    into v_venue_id, v_status
    from public.layout_versions lv
    join public.venues v on v.id = lv.venue_id
    where lv.id = p_layout_version_id
      and v.owner_auth_user_id = v_auth_user_id;

    if v_venue_id is null then
        raise exception 'layout version is not owned by the authenticated user'
            using errcode = '42503';
    end if;
    if v_status <> 'draft' then
        raise exception 'layout seats can only be added to draft layouts'
            using errcode = '55000';
    end if;

    perform 1 from public.venues v where v.id = v_venue_id for update;
    perform 1
    from public.layout_versions lv
    where lv.id = p_layout_version_id
    for update;

    select le.tracking_mode
    into v_tracking_mode
    from public.layout_elements le
    where le.id = p_element_id
      and le.venue_id = v_venue_id
      and le.layout_version_id = p_layout_version_id;

    if v_tracking_mode is null then
        raise exception 'seat element must belong to the same layout'
            using errcode = '22023';
    end if;
    if v_tracking_mode <> 'individual' then
        raise exception 'layout seats require an individual-tracking element'
            using errcode = '22023';
    end if;

    insert into public.layout_seats (
        venue_id,
        layout_version_id,
        element_id,
        label
    )
    values (
        v_venue_id,
        p_layout_version_id,
        p_element_id,
        nullif(pg_catalog.btrim(p_label), '')
    )
    returning * into v_seat;

    return v_seat;
end;
$$;

alter function public.create_layout_element(uuid, text, text, integer, uuid, text)
    owner to postgres;
alter function public.create_layout_seat(uuid, uuid, text)
    owner to postgres;

revoke all on function public.create_layout_element(uuid, text, text, integer, uuid, text)
    from public, anon, authenticated, service_role;
revoke all on function public.create_layout_seat(uuid, uuid, text)
    from public, anon, authenticated, service_role;

grant execute on function public.create_layout_element(uuid, text, text, integer, uuid, text)
    to authenticated;
grant execute on function public.create_layout_seat(uuid, uuid, text)
    to authenticated;
