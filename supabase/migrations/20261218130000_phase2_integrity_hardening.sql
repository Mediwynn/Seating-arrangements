-- Phase 2 corrective hardening.
-- Existing data is validated below; conflicting records cause this migration to stop.

do $$
begin
    if exists (
        select 1
        from public.events e
        left join public.event_snapshots s on s.event_id = e.id
        where s.event_id is null
    ) then
        raise exception 'Phase 2 migration stopped: one or more events has no snapshot';
    end if;

    if exists (
        select 1
        from public.event_snapshots s
        join public.events e on e.id = s.event_id
        where s.venue_id is distinct from e.venue_id
           or s.source_layout_version_id is distinct from e.source_layout_version_id
           or s.source_layout_revision is distinct from (
               select lv.revision
               from public.layout_versions lv
               where lv.id = e.source_layout_version_id
                 and lv.venue_id = e.venue_id
           )
    ) then
        raise exception 'Phase 2 migration stopped: conflicting event/snapshot source data';
    end if;
end;
$$;

alter table public.events
    add column snapshot_id uuid;

alter table public.event_snapshots
    add column snapshot_id uuid;

update public.event_snapshots
set snapshot_id = gen_random_uuid()
where snapshot_id is null;

alter table public.event_snapshots
    alter column snapshot_id set not null,
    alter column snapshot_id set default gen_random_uuid();

alter table public.event_snapshots
    add constraint event_snapshots_snapshot_id_unique
        unique (snapshot_id),
    add constraint event_snapshots_event_snapshot_unique
        unique (event_id, snapshot_id);

update public.events e
set snapshot_id = s.snapshot_id
from public.event_snapshots s
where s.event_id = e.id;

alter table public.events
    add constraint events_snapshot_id_unique unique (snapshot_id),
    add constraint events_snapshot_fkey
        foreign key (snapshot_id, id)
        references public.event_snapshots (snapshot_id, event_id)
        on delete restrict
        deferrable initially deferred;

alter table public.event_snapshots
    add constraint event_snapshots_event_venue_layout_unique
        unique (event_id, venue_id, source_layout_version_id);

alter table public.events
    add constraint events_source_layout_complete_unique
        unique (id, venue_id, source_layout_version_id);

alter table public.event_snapshots
    add constraint event_snapshots_event_source_fkey
        foreign key (event_id, venue_id, source_layout_version_id)
        references public.events (id, venue_id, source_layout_version_id)
        on delete cascade
        deferrable initially deferred;

alter table public.snapshot_elements
    add column snapshot_id uuid;

update public.snapshot_elements se
set snapshot_id = s.snapshot_id
from public.event_snapshots s
where s.event_id = se.event_id;

alter table public.snapshot_elements
    alter column snapshot_id set not null,
    add constraint snapshot_elements_snapshot_id_unique
        unique (snapshot_id, id),
    add constraint snapshot_elements_event_snapshot_id_unique
        unique (event_id, snapshot_id, id),
    add constraint snapshot_elements_snapshot_fkey
        foreign key (event_id, snapshot_id)
        references public.event_snapshots (event_id, snapshot_id)
        on delete cascade;

alter table public.snapshot_seats
    add column snapshot_id uuid;

update public.snapshot_seats ss
set snapshot_id = s.snapshot_id
from public.event_snapshots s
where s.event_id = ss.event_id;

alter table public.snapshot_seats
    alter column snapshot_id set not null,
    add constraint snapshot_seats_snapshot_id_unique
        unique (snapshot_id, id),
    add constraint snapshot_seats_snapshot_fkey
        foreign key (event_id, snapshot_id)
        references public.event_snapshots (event_id, snapshot_id)
        on delete cascade,
    drop constraint snapshot_seats_element_fkey,
    add constraint snapshot_seats_element_fkey
        foreign key (event_id, snapshot_id, element_id)
        references public.snapshot_elements (event_id, snapshot_id, id)
        on delete cascade;

-- Snapshot structural elements must always identify the same snapshot.
create or replace function public.corrective_snapshot_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_event_delete uuid;
    v_parent record;
    v_parent_tracking text;
    v_effective_parent uuid;
    v_depth integer;
    v_new_depth integer;
    v_total integer;
    v_tree_count integer;
    v_max_depth integer;
    v_cycle_count integer;
    v_tracked_parent_count integer;
begin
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
    else
        if v_status is distinct from 'draft' then
            raise exception 'snapshot structure can only change while event is draft';
        end if;
    end if;

    perform 1
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id)
    for update;

    if tg_op = 'DELETE' then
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
            raise exception 'cannot remove snapshot elements or occupied descendants with occupancy history';
        end if;
        return old;
    end if;

    if tg_op = 'UPDATE'
       and new.tracking_mode is distinct from old.tracking_mode then
        if old.tracking_mode = 'individual'
           and exists (
               select 1
               from public.snapshot_seats ss
               where ss.event_id = new.event_id
                 and ss.snapshot_id = new.snapshot_id
                 and ss.element_id = new.id
           ) then
            raise exception 'cannot change tracking mode while snapshot seats exist';
        end if;

        if old.tracking_mode = 'numerical'
           and exists (
               select 1
               from public.element_occupancy eo
               where eo.event_id = new.event_id
                 and eo.element_id = new.id
           ) then
            raise exception 'cannot change numerical tracking mode with occupancy history';
        end if;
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

    v_effective_parent := new.parent_id;
    if v_effective_parent is not null then
        select se.depth, se.tracking_mode
        into v_parent
        from public.snapshot_elements se
        where se.id = v_effective_parent
          and se.event_id = new.event_id
          and se.snapshot_id = new.snapshot_id;
        if not found then
            raise exception 'snapshot parent must belong to the same snapshot';
        end if;
    end if;

    if v_effective_parent is null then
        v_new_depth := 1;
    else
        with recursive ancestry(id, parent_id, depth, path, cycle) as (
            select p.id, p.parent_id, 2, array[p.id], p.id = new.id
            from public.snapshot_elements p
            where p.id = v_effective_parent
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
                where p.id = v_effective_parent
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

    with recursive effective as (
        select
            se.id,
            case when se.id = new.id then new.parent_id else se.parent_id end as parent_id,
            case when se.id = new.id then new.tracking_mode else se.tracking_mode end as tracking_mode,
            1 as depth,
            array[se.id] as path,
            false as cycle
        from public.snapshot_elements se
        where se.event_id = new.event_id
          and se.snapshot_id = new.snapshot_id
          and se.id <> new.id
          and case when se.id = new.id then new.parent_id else se.parent_id end is null
        union all
        select
            new.id,
            new.parent_id,
            new.tracking_mode,
            v_new_depth,
            array[new.id],
            false
        union all
        select
            se.id,
            case when se.id = new.id then new.parent_id else se.parent_id end,
            case when se.id = new.id then new.tracking_mode else se.tracking_mode end,
            e.depth + 1,
            e.path || se.id,
            se.id = any(e.path)
        from public.snapshot_elements se
        join effective e
          on case when se.id = new.id then new.parent_id else se.parent_id end = e.id
        where not e.cycle
    )
    select count(*), coalesce(max(depth), 0), coalesce(count(*) filter (where cycle), 0)
    into v_tree_count, v_max_depth, v_cycle_count
    from effective;

    select count(*) into v_total
    from public.snapshot_elements se
    where se.event_id = new.event_id
      and se.snapshot_id = new.snapshot_id;

    if tg_op = 'INSERT' then
        v_total := v_total + 1;
    end if;

    if v_cycle_count > 0 or v_tree_count <> v_total then
        raise exception 'snapshot hierarchy contains a cycle or disconnected element';
    end if;
    if v_max_depth > 20 then
        raise exception 'snapshot hierarchy cannot exceed depth 20';
    end if;

    if exists (
        with recursive effective as (
            select
                se.id,
                case when se.id = new.id then new.parent_id else se.parent_id end as parent_id,
                case when se.id = new.id then new.tracking_mode else se.tracking_mode end as tracking_mode
            from public.snapshot_elements se
            where se.event_id = new.event_id
              and se.snapshot_id = new.snapshot_id
        )
        select 1
        from effective child
        join effective parent on parent.id = child.parent_id
        where child.tracking_mode in ('individual', 'numerical')
          and parent.tracking_mode in ('individual', 'numerical')
    ) then
        raise exception 'tracked snapshot elements cannot contain tracked descendants';
    end if;

    if v_effective_parent is not null then
        select se.tracking_mode
        into v_parent_tracking
        from public.snapshot_elements se
        where se.id = v_effective_parent
          and se.event_id = new.event_id
          and se.snapshot_id = new.snapshot_id;
        if new.tracking_mode in ('individual', 'numerical')
           and v_parent_tracking in ('individual', 'numerical') then
            raise exception 'tracked snapshot element cannot be beneath a tracked element';
        end if;
    end if;

    new.depth := coalesce((
        with recursive ancestry(id, parent_id, depth) as (
            select se.id,
                   case when se.id = new.id then new.parent_id else se.parent_id end,
                   1
            from public.snapshot_elements se
            where se.id = new.id
              and se.event_id = new.event_id
              and se.snapshot_id = new.snapshot_id
            union all
            select se.id,
                   case when se.id = new.id then new.parent_id else se.parent_id end,
                   a.depth + 1
            from public.snapshot_elements se
            join ancestry a on se.id = a.parent_id
        )
        select max(depth) from ancestry
    ), 1);

    return new;
end;
$$;

drop trigger if exists snapshot_elements_change_control on public.snapshot_elements;
create trigger snapshot_elements_change_control
    before insert or update or delete on public.snapshot_elements
    for each row execute function public.corrective_snapshot_element_check();

-- Master layout hierarchy mutations use one consistent lock order:
-- venue, layout version, then affected hierarchy.
create or replace function public.corrective_layout_element_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_venue_delete uuid;
    v_effective_parent uuid;
    v_parent_tracking text;
    v_new_depth integer;
    v_total integer;
    v_tree_count integer;
    v_max_depth integer;
    v_cycle_count integer;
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

    if new.tracking_mode = 'numerical'
       and (new.capacity is null or new.capacity <= 0) then
        raise exception 'numerical layout elements require positive capacity';
    end if;

    if new.parent_id = new.id then
        raise exception 'layout element cannot be its own parent';
    end if;

    v_effective_parent := new.parent_id;
    if v_effective_parent is not null
       and not exists (
           select 1
           from public.layout_elements le
           where le.id = v_effective_parent
             and le.venue_id = new.venue_id
             and le.layout_version_id = new.layout_version_id
       ) then
        raise exception 'layout parent must belong to the same layout version';
    end if;

    if v_effective_parent is null then
         v_new_depth := 1;
    else
         with recursive ancestry(id, parent_id, depth, path, cycle) as (
             select p.id, p.parent_id, 2, array[p.id], p.id = new.id
             from public.layout_elements p
             where p.id = v_effective_parent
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
                 where p.id = v_effective_parent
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

    with recursive effective as (
        select
            le.id,
            case when le.id = new.id then new.parent_id else le.parent_id end as parent_id,
            case when le.id = new.id then new.tracking_mode else le.tracking_mode end as tracking_mode,
            1 as depth,
            array[le.id] as path,
            false as cycle
        from public.layout_elements le
        where le.venue_id = new.venue_id
          and le.layout_version_id = new.layout_version_id
          and le.id <> new.id
          and case when le.id = new.id then new.parent_id else le.parent_id end is null
        union all
        select
            new.id,
            new.parent_id,
            new.tracking_mode,
            v_new_depth,
            array[new.id],
            false
        union all
        select
            le.id,
            case when le.id = new.id then new.parent_id else le.parent_id end,
            case when le.id = new.id then new.tracking_mode else le.tracking_mode end,
            e.depth + 1,
            e.path || le.id,
            le.id = any(e.path)
        from public.layout_elements le
        join effective e
          on case when le.id = new.id then new.parent_id else le.parent_id end = e.id
        where not e.cycle
    )
    select count(*), coalesce(max(depth), 0),
           coalesce(count(*) filter (where cycle), 0)
    into v_tree_count, v_max_depth, v_cycle_count
    from effective;

    select count(*) into v_total
    from public.layout_elements le
    where le.venue_id = new.venue_id
      and le.layout_version_id = new.layout_version_id;

    if tg_op = 'INSERT' then
        v_total := v_total + 1;
    end if;

    if v_cycle_count > 0 or v_tree_count <> v_total then
        raise exception 'layout hierarchy contains a cycle or disconnected element';
    end if;
    if v_max_depth > 20 then
        raise exception 'layout hierarchy cannot exceed depth 20';
    end if;

    if exists (
        with recursive effective as (
            select
                le.id,
                case when le.id = new.id then new.parent_id else le.parent_id end as parent_id,
                case when le.id = new.id then new.tracking_mode else le.tracking_mode end as tracking_mode
            from public.layout_elements le
            where le.venue_id = new.venue_id
              and le.layout_version_id = new.layout_version_id
        )
        select 1
        from effective child
        join effective parent on parent.id = child.parent_id
        where child.tracking_mode in ('individual', 'numerical')
          and parent.tracking_mode in ('individual', 'numerical')
    ) then
        raise exception 'tracked layout elements cannot contain tracked descendants';
    end if;

    if v_effective_parent is not null then
        select le.tracking_mode
        into v_parent_tracking
        from public.layout_elements le
        where le.id = v_effective_parent
          and le.venue_id = new.venue_id
          and le.layout_version_id = new.layout_version_id;
        if new.tracking_mode in ('individual', 'numerical')
           and v_parent_tracking in ('individual', 'numerical') then
            raise exception 'tracked layout element cannot be beneath a tracked element';
        end if;
    end if;

    new.depth := coalesce((
        with recursive ancestry(id, parent_id, depth) as (
            select le.id,
                   case when le.id = new.id then new.parent_id else le.parent_id end,
                   1
            from public.layout_elements le
            where le.id = new.id
              and le.venue_id = new.venue_id
              and le.layout_version_id = new.layout_version_id
            union all
            select le.id,
                   case when le.id = new.id then new.parent_id else le.parent_id end,
                   a.depth + 1
            from public.layout_elements le
            join ancestry a on le.id = a.parent_id
        )
        select max(depth) from ancestry
    ), 1);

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
    v_status text;
    v_tracking_mode text;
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
    if v_status is distinct from 'draft'
       and coalesce(current_setting('app.venue_delete', true), '') <> coalesce(old.venue_id, new.venue_id)::text then
        raise exception 'layout seats can only change in draft layout versions';
    end if;

    if tg_op = 'DELETE' then
        return old;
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
    v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;

    perform 1
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id)
    for update;

    select e.status
    into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);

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

alter table public.events
    add column if not exists snapshot_taken_at timestamptz;

update public.events
set snapshot_taken_at = coalesce(snapshot_taken_at, snapshot_created_at, created_at)
where snapshot_taken_at is null;

create or replace function public.corrective_event_lifecycle_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.status is distinct from old.status
       and not (
           (old.status = 'draft' and new.status = 'open')
           or (old.status = 'open' and new.status = 'closed')
       ) then
        raise exception 'event lifecycle transitions must be draft -> open -> closed';
    end if;

    if old.status is distinct from 'draft'
       and (new.start_at is distinct from old.start_at
            or new.end_at is distinct from old.end_at) then
        raise exception 'event timestamps can only change while draft';
    end if;

    if new.owner_auth_user_id is distinct from old.owner_auth_user_id
       or new.owner_identity_id is distinct from old.owner_identity_id
       or new.venue_id is distinct from old.venue_id
       or new.source_layout_version_id is distinct from old.source_layout_version_id
       or new.snapshot_taken_at is distinct from old.snapshot_taken_at
       or new.snapshot_created_at is distinct from old.snapshot_created_at
       or new.snapshot_revision is distinct from old.snapshot_revision then
        raise exception 'event ownership and source snapshot fields are immutable';
    end if;
    if new.snapshot_id is distinct from old.snapshot_id
       and old.snapshot_id is not null then
        raise exception 'event snapshot reference is immutable';
    end if;
    return new;
end;
$$;

drop trigger if exists events_lifecycle_control on public.events;
create trigger events_lifecycle_control
    before update on public.events
    for each row execute function public.corrective_event_lifecycle_check();

create or replace function public.corrective_event_snapshot_match()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_count integer;
begin
    if new.snapshot_id is null then
        raise exception 'event must be committed with exactly one snapshot';
    end if;

    select count(*)
    into v_snapshot_count
    from public.event_snapshots s
    where s.event_id = new.id
      and s.snapshot_id = new.snapshot_id
      and s.venue_id = new.venue_id
      and s.source_layout_version_id = new.source_layout_version_id;

    if v_snapshot_count <> 1 then
        raise exception 'event snapshot must match event venue and source layout';
    end if;

    if not exists (
        select 1
        from public.layout_versions lv
        join public.event_snapshots s
          on s.snapshot_id = new.snapshot_id
         and s.event_id = new.id
        where lv.id = new.source_layout_version_id
          and lv.venue_id = new.venue_id
          and lv.status = 'published'
          and lv.revision = s.source_layout_revision
    ) then
        raise exception 'snapshot source layout revision does not match the event source';
    end if;
    return new;
end;
$$;

create constraint trigger events_exact_snapshot_check
    after insert or update of snapshot_id, venue_id, source_layout_version_id
    on public.events
    deferrable initially deferred
    for each row execute function public.corrective_event_snapshot_match();

create or replace function public.corrective_event_snapshot_insert_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_owner_auth_user_id uuid;
begin
    select e.owner_auth_user_id
    into v_owner_auth_user_id
    from public.events e
    where e.id = new.event_id;

    if new.venue_id is distinct from (
        select e.venue_id
        from public.events e
        where e.id = new.event_id
    ) then
        raise exception 'snapshot venue must match event venue';
    end if;

    if new.source_layout_version_id is distinct from (
        select e.source_layout_version_id
        from public.events e
        where e.id = new.event_id
    ) then
        raise exception 'snapshot source layout must match event source layout';
    end if;

    if new.source_layout_revision is distinct from (
        select lv.revision
        from public.layout_versions lv
        where lv.id = new.source_layout_version_id
          and lv.venue_id = new.venue_id
    ) then
        raise exception 'snapshot source revision must match source layout revision';
    end if;
    return new;
end;
$$;

create trigger event_snapshots_insert_source_check
    before insert or update on public.event_snapshots
    for each row execute function public.corrective_event_snapshot_insert_check();

drop trigger if exists event_snapshots_change_control on public.event_snapshots;
create or replace function public.corrective_event_snapshot_metadata_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_event_delete uuid;
begin
    v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;
    if tg_op = 'DELETE' then
        if v_event_delete = old.event_id then
            return old;
        end if;
        raise exception 'event snapshots cannot be deleted except through event deletion';
    end if;
    if new.event_id is distinct from old.event_id
       or new.snapshot_id is distinct from old.snapshot_id
       or new.venue_id is distinct from old.venue_id
       or new.source_layout_version_id is distinct from old.source_layout_version_id
       or new.source_layout_revision is distinct from old.source_layout_revision
       or new.created_at is distinct from old.created_at then
        raise exception 'event snapshot source metadata is immutable';
    end if;
    return new;
end;
$$;

create trigger event_snapshots_change_control
    before update or delete on public.event_snapshots
    for each row execute function public.corrective_event_snapshot_metadata_check();

-- Occupancy mutations lock the exact target row before validation.
create or replace function public.corrective_seat_state_target_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_tracking_mode text;
begin
    perform 1
    from public.snapshot_seats ss
    where ss.event_id = new.event_id
      and ss.id = new.seat_id
    for update;

    select se.tracking_mode
    into v_tracking_mode
    from public.snapshot_seats ss
    join public.snapshot_elements se
      on se.event_id = ss.event_id
     and se.snapshot_id = ss.snapshot_id
     and se.id = ss.element_id
    where ss.event_id = new.event_id
      and ss.id = new.seat_id;

    if v_tracking_mode is distinct from 'individual' then
        raise exception 'seat state must target an individual-tracking snapshot seat';
    end if;
    return new;
end;
$$;

drop trigger if exists seat_states_target_control on public.seat_states;
create trigger seat_states_target_control
    before insert or update on public.seat_states
    for each row execute function public.corrective_seat_state_target_check();

create or replace function public.corrective_element_occupancy_target_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_tracking_mode text;
    v_capacity integer;
begin
    perform 1
    from public.snapshot_elements se
    where se.event_id = new.event_id
      and se.id = new.element_id
    for update;

    select se.tracking_mode, se.capacity
    into v_tracking_mode, v_capacity
    from public.snapshot_elements se
    where se.event_id = new.event_id
      and se.id = new.element_id;

    if v_tracking_mode is distinct from 'numerical' then
        raise exception 'numerical occupancy must target a numerical-tracking snapshot element';
    end if;
    if v_capacity is null or v_capacity <= 0 then
        raise exception 'numerical occupancy target must have positive capacity';
    end if;
    if new.occupied_count < 0 then
        raise exception 'numerical occupancy cannot be negative';
    end if;
    if new.occupied_count > v_capacity then
        raise exception 'numerical occupancy cannot exceed element capacity';
    end if;
    return new;
end;
$$;

drop trigger if exists element_occupancy_target_control on public.element_occupancy;
create trigger element_occupancy_target_control
    before insert or update on public.element_occupancy
    for each row execute function public.corrective_element_occupancy_target_check();

-- Revoke execute from roles that are not permitted to call any protected functions.
-- These functions are trigger-only integrity mechanisms.
do $$
declare
    r record;
begin
    for r in
        select p.oid::regprocedure as function_signature
        from pg_proc p
        join pg_namespace n on n.oid = p.pronamespace
        where n.nspname = 'public'
          and p.proname like 'corrective_%'
    loop
        execute format(
            'revoke execute on function %s from public, anon, authenticated',
            r.function_signature
        );
    end loop;
end;
$$;

alter default privileges in schema public
    revoke all on tables from public, anon, authenticated;
alter default privileges in schema public
    revoke execute on functions from public, anon, authenticated;
