-- Follow-up correction for snapshot-ID derivation and recursive depth validation.

alter table public.event_snapshots
    alter column snapshot_id drop default;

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
        with recursive roots(id, parent_id, depth, path, cycle) as (
            select le.id, le.parent_id, 1, array[le.id], false
            from public.layout_elements le
            where le.venue_id = v_venue_id
              and le.layout_version_id = v_layout_version_id
              and le.parent_id is null
            union all
            select le.id, le.parent_id, r.depth + 1,
                   r.path || le.id, le.id = any(r.path)
            from public.layout_elements le
            join roots r on le.parent_id = r.id
            where not r.cycle
        )
        select 1
        from roots
        where cycle or depth > 20
    ) then
        raise exception 'layout hierarchy contains a cycle or exceeds depth 20';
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
        with recursive roots(id, parent_id, depth, path, cycle) as (
            select se.id, se.parent_id, 1, array[se.id], false
            from public.snapshot_elements se
            where se.event_id = v_event_id
              and se.snapshot_id = v_snapshot_id
              and se.parent_id is null
            union all
            select se.id, se.parent_id, r.depth + 1,
                   r.path || se.id, se.id = any(r.path)
            from public.snapshot_elements se
            join roots r on se.parent_id = r.id
            where not r.cycle
        )
        select 1
        from roots
        where cycle or depth > 20
    ) then
        raise exception 'snapshot hierarchy contains a cycle or exceeds depth 20';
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
