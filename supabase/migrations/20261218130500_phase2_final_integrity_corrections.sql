-- Final Phase 2 integrity corrections.
-- This migration is additive and does not rewrite or delete the ten prior migrations.

do $$
begin
    if exists (
        select 1
        from public.events e
        left join public.event_snapshots s on s.event_id = e.id
        where s.event_id is null
           or e.snapshot_id is null
           or s.snapshot_id is distinct from e.snapshot_id
           or s.venue_id is distinct from e.venue_id
           or s.source_layout_version_id is distinct from e.source_layout_version_id
           or s.source_layout_revision is distinct from (
               select lv.revision
               from public.layout_versions lv
               where lv.id = e.source_layout_version_id
                 and lv.venue_id = e.venue_id
           )
    ) then
        raise exception 'Phase 2 migration stopped: conflicting event/snapshot records exist';
    end if;
end;
$$;

alter table public.events
    alter column snapshot_id set default gen_random_uuid();

do $$
begin
    alter table public.events
        alter column snapshot_id set not null;
exception
    when others then
        raise exception 'Phase 2 migration stopped: events.snapshot_id cannot be made NOT NULL';
end;
$$;

alter table public.event_snapshots
    alter column snapshot_id set default gen_random_uuid();

create or replace function public.event_snapshot_derive_id()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_id uuid;
begin
    select e.snapshot_id
    into v_snapshot_id
    from public.events e
    where e.id = new.event_id;

    if v_snapshot_id is null then
        raise exception 'event snapshot reference is required';
    end if;
    if new.snapshot_id is not null
       and new.snapshot_id is distinct from v_snapshot_id then
        raise exception 'snapshot_id must identify the event snapshot';
    end if;
    new.snapshot_id := v_snapshot_id;
    return new;
end;
$$;

drop trigger if exists event_snapshots_derive_snapshot_id on public.event_snapshots;
create trigger event_snapshots_derive_snapshot_id
    before insert or update of snapshot_id
    on public.event_snapshots
    for each row execute function public.event_snapshot_derive_id();

create or replace function public.corrective_event_snapshot_match()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_count integer;
begin
    if new.snapshot_id is null then
        raise exception 'event snapshot_id must be non-NULL';
    end if;

    select count(*)
    into v_snapshot_count
    from public.event_snapshots s
    where s.event_id = new.id
      and s.snapshot_id = new.snapshot_id
      and s.venue_id = new.venue_id
      and s.source_layout_version_id = new.source_layout_version_id;

    if v_snapshot_count <> 1 then
        raise exception 'event must identify exactly one matching snapshot';
    end if;

    if not exists (
        select 1
        from public.layout_versions lv
        join public.event_snapshots s
          on s.event_id = new.id
         and s.snapshot_id = new.snapshot_id
         and s.venue_id = new.venue_id
         and s.source_layout_version_id = new.source_layout_version_id
        where lv.id = new.source_layout_version_id
          and lv.venue_id = new.venue_id
          and lv.status = 'published'
          and lv.revision = s.source_layout_revision
    ) then
        raise exception 'snapshot source layout and revision do not match the event';
    end if;
    return new;
end;
$$;

create or replace function public.corrective_layout_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_source_status text;
    v_destination_status text;
begin
    if tg_op = 'DELETE' then
        perform 1
        from public.layout_versions lv
        where lv.id = old.layout_version_id
        for update;

        select lv.status
        into v_source_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id;

        if v_source_status = 'published'
           and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
            raise exception 'published layout elements are immutable';
        end if;
        return old;
    end if;

    if tg_op = 'INSERT' then
        perform 1
        from public.layout_versions lv
        where lv.id = new.layout_version_id
        for update;
        select lv.status
        into v_destination_status
        from public.layout_versions lv
        where lv.id = new.layout_version_id;
        if v_destination_status is distinct from 'draft' then
            raise exception 'layout elements can only be inserted into draft layouts';
        end if;
    else
        perform 1
        from public.layout_versions lv
        where lv.id = old.layout_version_id
        for update;
        perform 1
        from public.layout_versions lv
        where lv.id = new.layout_version_id
        for update;

        select lv.status
        into v_source_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id;
        select lv.status
        into v_destination_status
        from public.layout_versions lv
        where lv.id = new.layout_version_id;

        if v_source_status = 'published'
           and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
            raise exception 'published layout elements are immutable';
        end if;
        if v_destination_status is distinct from 'draft' then
            raise exception 'layout elements cannot be moved into a published layout';
        end if;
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

    if new.parent_id is not null
       and not exists (
           select 1
           from public.layout_elements p
           where p.id = new.parent_id
             and p.venue_id = new.venue_id
             and p.layout_version_id = new.layout_version_id
       ) then
        raise exception 'layout parent must belong to the destination layout';
    end if;

    if exists (
        with recursive ancestors(id, parent_id, path, cycle) as (
            select p.id, p.parent_id, array[p.id], p.id = new.id
            from public.layout_elements p
            where p.id = new.parent_id
              and p.venue_id = new.venue_id
              and p.layout_version_id = new.layout_version_id
            union all
            select p.id, p.parent_id, a.path || p.id, p.id = any(a.path)
            from public.layout_elements p
            join ancestors a on p.id = a.parent_id
            where not a.cycle
        )
        select 1
        from ancestors
        where cycle
    ) then
        raise exception 'layout hierarchy contains a cycle';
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

    return new;
end;
$$;

drop trigger if exists layout_elements_change_control on public.layout_elements;
create trigger layout_elements_change_control
    before insert or update or delete on public.layout_elements
    for each row execute function public.corrective_layout_element_check();

create or replace function public.corrective_layout_seat_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_source_status text;
    v_destination_status text;
    v_tracking_mode text;
begin
    if tg_op = 'DELETE' then
        perform 1
        from public.layout_versions lv
        where lv.id = old.layout_version_id
        for update;
        select lv.status
        into v_source_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id;
        if v_source_status = 'published'
           and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
            raise exception 'published layout seats are immutable';
        end if;
        return old;
    end if;

    if tg_op = 'INSERT' then
        perform 1
        from public.layout_versions lv
        where lv.id = new.layout_version_id
        for update;
        select lv.status
        into v_destination_status
        from public.layout_versions lv
        where lv.id = new.layout_version_id;
        if v_destination_status is distinct from 'draft' then
            raise exception 'layout seats can only be inserted into draft layouts';
        end if;
    else
        perform 1
        from public.layout_versions lv
        where lv.id = old.layout_version_id
        for update;
        perform 1
        from public.layout_versions lv
        where lv.id = new.layout_version_id
        for update;
        select lv.status
        into v_source_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id;
        select lv.status
        into v_destination_status
        from public.layout_versions lv
        where lv.id = new.layout_version_id;
        if v_source_status = 'published'
           and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
            raise exception 'published layout seats are immutable';
        end if;
        if v_destination_status is distinct from 'draft' then
            raise exception 'layout seats cannot be moved into a published layout';
        end if;
    end if;

    select le.tracking_mode
    into v_tracking_mode
    from public.layout_elements le
    where le.id = new.element_id
      and le.venue_id = new.venue_id
      and le.layout_version_id = new.layout_version_id;
    if v_tracking_mode is distinct from 'individual' then
        raise exception 'layout seats must belong to individual-tracking elements';
    end if;
    return new;
end;
$$;

drop trigger if exists layout_seats_change_control on public.layout_seats;
create trigger layout_seats_change_control
    before insert or update or delete on public.layout_seats
    for each row execute function public.corrective_layout_seat_check();

create or replace function public.recalculate_layout_depths()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_venue_id uuid;
    v_layout_version_id uuid;
begin
    v_venue_id := coalesce(old.venue_id, new.venue_id);
    v_layout_version_id := coalesce(old.layout_version_id, new.layout_version_id);

    perform 1
    from public.layout_versions lv
    where lv.id = v_layout_version_id
    for update;

    if exists (
        with recursive roots(id, parent_id, depth) as (
            select le.id, le.parent_id, 1
            from public.layout_elements le
            where le.venue_id = v_venue_id
              and le.layout_version_id = v_layout_version_id
              and le.parent_id is null
            union all
            select le.id, le.parent_id, r.depth + 1
            from public.layout_elements le
            join roots r on le.parent_id = r.id
            where r.depth < 20
        )
        select 1
        from roots
        where depth > 20
    ) then
        raise exception 'layout hierarchy cannot exceed depth 20';
    end if;

    if exists (
        with recursive reachable(id) as (
            select le.id
            from public.layout_elements le
            where le.venue_id = v_venue_id
              and le.layout_version_id = v_layout_version_id
              and le.parent_id is null
            union
            select le.id
            from public.layout_elements le
            join reachable r on le.parent_id = r.id
        )
        select 1
        from public.layout_elements le
        where le.venue_id = v_venue_id
          and le.layout_version_id = v_layout_version_id
          and not exists (
              select 1
              from reachable r
              where r.id = le.id
          )
    ) then
        raise exception 'layout hierarchy contains a cycle or disconnected element';
    end if;

    update public.layout_elements le
    set depth = d.depth
    from (
        with recursive roots(id, parent_id, depth) as (
            select le2.id, le2.parent_id, 1
            from public.layout_elements le2
            where le2.venue_id = v_venue_id
              and le2.layout_version_id = v_layout_version_id
              and le2.parent_id is null
            union all
            select le2.id, le2.parent_id, r.depth + 1
            from public.layout_elements le2
            join roots r on le2.parent_id = r.id
        )
        select id, depth
        from roots
    ) d
    where le.id = d.id
      and le.depth is distinct from d.depth;

    return coalesce(new, old);
end;
$$;

drop trigger if exists recalculate_layout_depths on public.layout_elements;
create constraint trigger recalculate_layout_depths
    after insert or update or delete on public.layout_elements
    deferrable initially deferred
    for each row execute function public.recalculate_layout_depths();

create or replace function public.corrective_snapshot_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_event_delete uuid;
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
    if new.parent_id = new.id then
        raise exception 'snapshot element cannot be its own parent';
    end if;

    if tg_op = 'UPDATE'
       and new.tracking_mode is distinct from old.tracking_mode
       and (
           exists (
               select 1
               from public.snapshot_seats ss
               where ss.event_id = new.event_id
                 and ss.snapshot_id = new.snapshot_id
                 and ss.element_id = new.id
           )
           or exists (
               select 1
               from public.element_occupancy eo
               where eo.event_id = new.event_id
                 and eo.element_id = new.id
                 and eo.version > 0
           )
       ) then
        raise exception 'cannot change snapshot tracking mode with occupancy history';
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

    if new.parent_id is not null
       and not exists (
           select 1
           from public.snapshot_elements p
           where p.id = new.parent_id
             and p.event_id = new.event_id
             and p.snapshot_id = new.snapshot_id
       ) then
        raise exception 'snapshot parent must belong to the destination snapshot';
    end if;

    if exists (
        with recursive ancestors(id, parent_id, path, cycle) as (
            select p.id, p.parent_id, array[p.id], p.id = new.id
            from public.snapshot_elements p
            where p.id = new.parent_id
              and p.event_id = new.event_id
              and p.snapshot_id = new.snapshot_id
            union all
            select p.id, p.parent_id, a.path || p.id, p.id = any(a.path)
            from public.snapshot_elements p
            join ancestors a on p.id = a.parent_id
            where not a.cycle
        )
        select 1
        from ancestors
        where cycle
    ) then
        raise exception 'snapshot hierarchy contains a cycle';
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

    return new;
end;
$$;

drop trigger if exists snapshot_elements_change_control on public.snapshot_elements;
create trigger snapshot_elements_change_control
    before insert or update or delete on public.snapshot_elements
    for each row execute function public.corrective_snapshot_element_check();

create or replace function public.recalculate_snapshot_depths()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_event_id uuid;
    v_snapshot_id uuid;
begin
    v_event_id := coalesce(old.event_id, new.event_id);
    v_snapshot_id := coalesce(old.snapshot_id, new.snapshot_id);
    perform 1
    from public.events e
    where e.id = v_event_id
    for update;

    if exists (
        with recursive roots(id, parent_id, depth) as (
            select se.id, se.parent_id, 1
            from public.snapshot_elements se
            where se.event_id = v_event_id
              and se.snapshot_id = v_snapshot_id
              and se.parent_id is null
            union all
            select se.id, se.parent_id, r.depth + 1
            from public.snapshot_elements se
            join roots r on se.parent_id = r.id
            where r.depth < 20
        )
        select 1
        from roots
        where depth > 20
    ) then
        raise exception 'snapshot hierarchy cannot exceed depth 20';
    end if;

    update public.snapshot_elements se
    set depth = d.depth
    from (
        with recursive roots(id, parent_id, depth) as (
            select se2.id, se2.parent_id, 1
            from public.snapshot_elements se2
            where se2.event_id = v_event_id
              and se2.snapshot_id = v_snapshot_id
              and se2.parent_id is null
            union all
            select se2.id, se2.parent_id, r.depth + 1
            from public.snapshot_elements se2
            join roots r on se2.parent_id = r.id
        )
        select id, depth
        from roots
    ) d
    where se.id = d.id
      and se.depth is distinct from d.depth;

    return coalesce(new, old);
end;
$$;

drop trigger if exists recalculate_snapshot_depths on public.snapshot_elements;
create constraint trigger recalculate_snapshot_depths
    after insert or update or delete on public.snapshot_elements
    deferrable initially deferred
    for each row execute function public.recalculate_snapshot_depths();
