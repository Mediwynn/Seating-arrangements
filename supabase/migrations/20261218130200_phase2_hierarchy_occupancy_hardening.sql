-- Direct recursive hierarchy and occupancy hardening follow-up.

create or replace function public.corrective_layout_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_venue_delete uuid;
    v_new_depth integer;
begin
    perform 1
    from public.venues v
    where v.id = coalesce(old.venue_id, new.venue_id)
    for update;

    perform 1
    from public.layout_versions lv
    where lv.id = coalesce(old.layout_version_id, new.layout_version_id)
    for update;

    select lv.status
    into v_status
    from public.layout_versions lv
    where lv.id = coalesce(old.layout_version_id, new.layout_version_id);
    v_venue_delete := nullif(current_setting('app.venue_delete', true), '')::uuid;

    if tg_op = 'DELETE' then
        if v_status = 'published'
           and v_venue_delete is distinct from old.venue_id then
            raise exception 'published layout elements are immutable';
        end if;
        return old;
    end if;

    if v_status is distinct from 'draft' then
        raise exception 'layout elements can only change in draft layout versions';
    end if;
    if new.parent_id = new.id then
        raise exception 'layout element cannot be its own parent';
    end if;
    if new.tracking_mode = 'numerical'
       and (new.capacity is null or new.capacity <= 0) then
        raise exception 'numerical layout elements require positive capacity';
    end if;
    if tg_op = 'UPDATE'
       and new.tracking_mode is distinct from old.tracking_mode
       and old.tracking_mode = 'individual'
       and exists (
           select 1
           from public.layout_seats ls
           where ls.venue_id = new.venue_id
             and ls.layout_version_id = new.layout_version_id
             and ls.element_id = new.id
       ) then
        raise exception 'cannot change individual tracking while layout seats exist';
    end if;

    if new.parent_id is null then
        v_new_depth := 1;
    else
        if not exists (
            select 1
            from public.layout_elements p
            where p.id = new.parent_id
              and p.venue_id = new.venue_id
              and p.layout_version_id = new.layout_version_id
        ) then
            raise exception 'layout parent must belong to the same layout version';
        end if;

        with recursive ancestry(id, parent_id, depth, path, cycle) as (
            select p.id, p.parent_id, 2, array[p.id], p.id = new.id
            from public.layout_elements p
            where p.id = new.parent_id
              and p.venue_id = new.venue_id
              and p.layout_version_id = new.layout_version_id
            union all
            select p.id, p.parent_id, a.depth + 1,
                   a.path || p.id, p.id = any(a.path)
            from public.layout_elements p
            join ancestry a on p.id = a.parent_id
            where not a.cycle
        )
        select coalesce(max(depth), 2)
        into v_new_depth
        from ancestry
        where not cycle;

        if exists (
            with recursive ancestry(id, parent_id, path, cycle) as (
                select p.id, p.parent_id, array[p.id], p.id = new.id
                from public.layout_elements p
                where p.id = new.parent_id
                  and p.venue_id = new.venue_id
                  and p.layout_version_id = new.layout_version_id
                union all
                select p.id, p.parent_id, a.path || p.id, p.id = any(a.path)
                from public.layout_elements p
                join ancestry a on p.id = a.parent_id
                where not a.cycle
            )
            select 1 from ancestry where cycle
        ) then
            raise exception 'layout hierarchy contains a cycle';
        end if;
    end if;

    if v_new_depth > 20 then
        raise exception 'layout hierarchy cannot exceed depth 20';
    end if;

    if exists (
        with recursive descendants(id, tracking_mode, depth) as (
            select new.id,
                   new.tracking_mode,
                   v_new_depth
            union all
            select le.id, le.tracking_mode, d.depth + 1
            from public.layout_elements le
            join descendants d on le.parent_id = d.id
            where le.venue_id = new.venue_id
              and le.layout_version_id = new.layout_version_id
        )
        select 1
        from descendants d
        where d.depth > 20
           or (
               d.tracking_mode in ('individual', 'numerical')
               and d.id <> new.id
               and new.tracking_mode in ('individual', 'numerical')
           )
    ) then
        raise exception 'tracked layout elements cannot contain tracked descendants';
    end if;

    if new.tracking_mode in ('individual', 'numerical')
       and exists (
           with recursive ancestors(id, parent_id, tracking_mode) as (
               select p.id, p.parent_id, p.tracking_mode
               from public.layout_elements p
               where p.id = new.parent_id
                 and p.venue_id = new.venue_id
                 and p.layout_version_id = new.layout_version_id
               union all
               select p.id, p.parent_id, p.tracking_mode
               from public.layout_elements p
               join ancestors a on p.id = a.parent_id
           )
           select 1
           from ancestors
           where tracking_mode in ('individual', 'numerical')
       ) then
        raise exception 'tracked layout element cannot be beneath a tracked element';
    end if;

    if exists (
        with recursive descendants(id, depth) as (
            select new.id, v_new_depth
            union all
            select le.id, d.depth + 1
            from public.layout_elements le
            join descendants d on le.parent_id = d.id
            where le.venue_id = new.venue_id
              and le.layout_version_id = new.layout_version_id
        )
        select 1
        from descendants
        where depth > 20
    ) then
        raise exception 'layout hierarchy cannot exceed depth 20';
    end if;

    new.depth := v_new_depth;
    return new;
end;
$$;

drop trigger if exists layout_elements_change_control on public.layout_elements;
create trigger layout_elements_change_control
    before insert or update or delete on public.layout_elements
    for each row execute function public.corrective_layout_element_check();

create or replace function public.corrective_snapshot_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_event_delete uuid;
    v_new_depth integer;
begin
    perform 1
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id)
    for update;

    select e.status
    into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);
    v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;

    if tg_op = 'DELETE' then
        if v_event_delete = old.event_id then
            return old;
        end if;
        if v_status is distinct from 'draft' then
            raise exception 'snapshot structure can only change while event is draft';
        end if;
        if exists (
            with recursive descendants(id) as (
                select old.id
                union all
                select se.id
                from public.snapshot_elements se
                join descendants d on se.parent_id = d.id
                where se.event_id = old.event_id
                  and se.snapshot_id = old.snapshot_id
            )
            select 1
            from descendants d
            where exists (
                select 1
                from public.element_occupancy eo
                where eo.event_id = old.event_id
                  and eo.element_id = d.id
            )
               or exists (
                select 1
                from public.snapshot_seats ss
                join public.seat_states st
                  on st.event_id = ss.event_id
                 and st.seat_id = ss.id
                where ss.event_id = old.event_id
                  and ss.snapshot_id = old.snapshot_id
                  and ss.element_id = d.id
            )
        ) then
            raise exception 'cannot remove snapshot elements or descendants with occupancy history';
        end if;
        return old;
    end if;

    if v_status is distinct from 'draft' then
        raise exception 'snapshot structure can only change while event is draft';
    end if;

    if new.snapshot_id is null then
        select s.snapshot_id
        into new.snapshot_id
        from public.event_snapshots s
        where s.event_id = new.event_id;
    end if;
    if new.snapshot_id is null then
        raise exception 'snapshot element requires a valid event snapshot';
    end if;

    if tg_op = 'UPDATE'
       and new.tracking_mode is distinct from old.tracking_mode
       and old.tracking_mode = 'individual'
       and exists (
           select 1
           from public.snapshot_seats ss
           where ss.event_id = new.event_id
             and ss.snapshot_id = new.snapshot_id
             and ss.element_id = new.id
       ) then
        raise exception 'cannot change individual tracking while snapshot seats exist';
    end if;

    if tg_op = 'UPDATE'
       and new.tracking_mode is distinct from old.tracking_mode
       and old.tracking_mode = 'numerical'
       and exists (
           select 1
           from public.element_occupancy eo
           where eo.event_id = new.event_id
             and eo.element_id = new.id
       ) then
        raise exception 'cannot change numerical tracking with occupancy history';
    end if;

    if new.tracking_mode = 'numerical'
       and (new.capacity is null or new.capacity <= 0) then
        raise exception 'numerical snapshot elements require positive capacity';
    end if;
    if new.tracking_mode = 'numerical'
       and exists (
           select 1
           from public.element_occupancy eo
           where eo.event_id = new.event_id
             and eo.element_id = new.id
             and eo.occupied_count > new.capacity
       ) then
        raise exception 'cannot reduce snapshot capacity below occupied quantity';
    end if;

    if new.parent_id = new.id then
        raise exception 'snapshot element cannot be its own parent';
    end if;

    if new.parent_id is null then
        v_new_depth := 1;
    else
        if not exists (
            select 1
            from public.snapshot_elements p
            where p.id = new.parent_id
              and p.event_id = new.event_id
              and p.snapshot_id = new.snapshot_id
        ) then
            raise exception 'snapshot parent must belong to the same snapshot';
        end if;

        with recursive ancestry(id, parent_id, depth, path, cycle) as (
            select p.id, p.parent_id, 2, array[p.id], p.id = new.id
            from public.snapshot_elements p
            where p.id = new.parent_id
              and p.event_id = new.event_id
              and p.snapshot_id = new.snapshot_id
            union all
            select p.id, p.parent_id, a.depth + 1,
                   a.path || p.id, p.id = any(a.path)
            from public.snapshot_elements p
            join ancestry a on p.id = a.parent_id
            where not a.cycle
        )
        select coalesce(max(depth), 2)
        into v_new_depth
        from ancestry
        where not cycle;

        if exists (
            with recursive ancestry(id, parent_id, path, cycle) as (
                select p.id, p.parent_id, array[p.id], p.id = new.id
                from public.snapshot_elements p
                where p.id = new.parent_id
                  and p.event_id = new.event_id
                  and p.snapshot_id = new.snapshot_id
                union all
                select p.id, p.parent_id, a.path || p.id, p.id = any(a.path)
                from public.snapshot_elements p
                join ancestry a on p.id = a.parent_id
                where not a.cycle
            )
            select 1 from ancestry where cycle
        ) then
            raise exception 'snapshot hierarchy contains a cycle';
        end if;
    end if;

    if exists (
        with recursive descendants(id, tracking_mode, depth) as (
            select new.id, new.tracking_mode, v_new_depth
            union all
            select se.id, se.tracking_mode, d.depth + 1
            from public.snapshot_elements se
            join descendants d on se.parent_id = d.id
            where se.event_id = new.event_id
              and se.snapshot_id = new.snapshot_id
        )
        select 1
        from descendants d
        where d.depth > 20
           or (
               d.tracking_mode in ('individual', 'numerical')
               and d.id <> new.id
               and new.tracking_mode in ('individual', 'numerical')
           )
    ) then
        raise exception 'tracked snapshot elements cannot contain tracked descendants';
    end if;

    if new.tracking_mode in ('individual', 'numerical')
       and exists (
           with recursive ancestors(id, parent_id, tracking_mode) as (
               select p.id, p.parent_id, p.tracking_mode
               from public.snapshot_elements p
               where p.id = new.parent_id
                 and p.event_id = new.event_id
                 and p.snapshot_id = new.snapshot_id
               union all
               select p.id, p.parent_id, p.tracking_mode
               from public.snapshot_elements p
               join ancestors a on p.id = a.parent_id
           )
           select 1
           from ancestors
           where tracking_mode in ('individual', 'numerical')
       ) then
        raise exception 'tracked snapshot element cannot be beneath a tracked element';
    end if;

    if exists (
        with recursive descendants(id, depth) as (
            select new.id, v_new_depth
            union all
            select se.id, d.depth + 1
            from public.snapshot_elements se
            join descendants d on se.parent_id = d.id
            where se.event_id = new.event_id
              and se.snapshot_id = new.snapshot_id
        )
        select 1 from descendants where depth > 20
    ) then
        raise exception 'snapshot hierarchy cannot exceed depth 20';
    end if;

    new.depth := v_new_depth;
    return new;
end;
$$;

drop trigger if exists snapshot_elements_change_control on public.snapshot_elements;
create trigger snapshot_elements_change_control
    before insert or update or delete on public.snapshot_elements
    for each row execute function public.corrective_snapshot_element_check();

create or replace function public.corrective_snapshot_seat_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_tracking_mode text;
    v_event_delete uuid;
begin
    if new is not null and new.snapshot_id is null then
        select s.snapshot_id
        into new.snapshot_id
        from public.event_snapshots s
        where s.event_id = new.event_id;
    end if;

    perform 1
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id)
    for update;
    select e.status
    into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);
    v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;

    if tg_op = 'DELETE' then
        if v_event_delete = old.event_id then
            return old;
        end if;
        if v_status is distinct from 'draft' then
            raise exception 'snapshot seats can only change while event is draft';
        end if;
        if exists (
            select 1
            from public.seat_states st
            where st.event_id = old.event_id
              and st.seat_id = old.id
        ) then
            raise exception 'cannot remove snapshot seat with occupancy history';
        end if;
        return old;
    end if;
    if v_status is distinct from 'draft' then
        raise exception 'snapshot seats can only change while event is draft';
    end if;

    select se.tracking_mode
    into v_tracking_mode
    from public.snapshot_elements se
    where se.id = new.element_id
      and se.event_id = new.event_id
      and se.snapshot_id = new.snapshot_id;
    if v_tracking_mode is distinct from 'individual' then
        raise exception 'snapshot seats must belong to individual-tracking elements';
    end if;
    return new;
end;
$$;

drop trigger if exists snapshot_seats_change_control on public.snapshot_seats;
create trigger snapshot_seats_change_control
    before insert or update or delete on public.snapshot_seats
    for each row execute function public.corrective_snapshot_seat_check();
