-- Event/snapshot atomic creation finalization:
-- snapshot_id may be assigned after snapshot insertion within the same transaction.
-- Commit requires exactly one matching snapshot for the event.

create or replace function public.corrective_event_snapshot_match()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_count integer;
begin
    select count(*)
    into v_snapshot_count
    from public.event_snapshots s
    where s.event_id = new.id
      and s.venue_id = new.venue_id
      and s.source_layout_version_id = new.source_layout_version_id;

    if v_snapshot_count <> 1 then
        raise exception 'event must be committed with exactly one snapshot';
    end if;

    if new.snapshot_id is not null
       and not exists (
           select 1
           from public.event_snapshots s
           where s.event_id = new.id
             and s.snapshot_id = new.snapshot_id
             and s.venue_id = new.venue_id
             and s.source_layout_version_id = new.source_layout_version_id
       ) then
        raise exception 'event snapshot reference must match event venue and source layout';
    end if;

    if not exists (
        select 1
        from public.layout_versions lv
        join public.event_snapshots s
          on s.event_id = new.id
         and s.venue_id = new.venue_id
         and s.source_layout_version_id = new.source_layout_version_id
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

create or replace function public.corrective_direct_cycle_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' then
        return old;
    end if;
    if new.parent_id is not null
       and exists (
           with recursive ancestors(id, parent_id, path) as (
               select p.id, p.parent_id, array[p.id]
               from public.layout_elements p
               where p.id = new.parent_id
                 and p.venue_id = new.venue_id
                 and p.layout_version_id = new.layout_version_id
               union all
               select p.id, p.parent_id, a.path || p.id
               from public.layout_elements p
               join ancestors a on p.id = a.parent_id
               where not p.id = any(a.path)
           )
           select 1
           from ancestors
           where id = new.id
              or new.id = any(path)
       ) then
        raise exception 'layout hierarchy contains a cycle';
    end if;
    return new;
end;
$$;

drop trigger if exists zz_corrective_direct_cycle_check on public.layout_elements;
create trigger zz_corrective_direct_cycle_check
    before insert or update of parent_id
    on public.layout_elements
    for each row execute function public.corrective_direct_cycle_check();

create or replace function public.corrective_snapshot_direct_cycle_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'DELETE' then
        return old;
    end if;
    if new.parent_id is not null
       and exists (
           with recursive ancestors(id, parent_id, path) as (
               select p.id, p.parent_id, array[p.id]
               from public.snapshot_elements p
               where p.id = new.parent_id
                 and p.event_id = new.event_id
                 and p.snapshot_id = new.snapshot_id
               union all
               select p.id, p.parent_id, a.path || p.id
               from public.snapshot_elements p
               join ancestors a on p.id = a.parent_id
               where not p.id = any(a.path)
           )
           select 1
           from ancestors
           where id = new.id
              or new.id = any(path)
       ) then
        raise exception 'snapshot hierarchy contains a cycle';
    end if;
    return new;
end;
$$;

drop trigger if exists zz_corrective_snapshot_cycle_check on public.snapshot_elements;
create trigger zz_corrective_snapshot_cycle_check
    before insert or update of parent_id
    on public.snapshot_elements
    for each row execute function public.corrective_snapshot_direct_cycle_check();
