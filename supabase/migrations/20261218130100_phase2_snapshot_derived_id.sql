-- Snapshot structural rows may omit snapshot_id in single-snapshot atomic inserts.
-- The database derives the sole snapshot ID from event_id and rejects wrong IDs.

create or replace function public.snapshot_element_derive_id()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_id uuid;
begin
    select s.snapshot_id
    into v_snapshot_id
    from public.event_snapshots s
    where s.event_id = new.event_id;

    if v_snapshot_id is null then
        raise exception 'snapshot element requires a valid event snapshot';
    end if;
    if new.snapshot_id is not null
       and new.snapshot_id is distinct from v_snapshot_id then
        raise exception 'snapshot element must belong to the event snapshot';
    end if;
    new.snapshot_id := v_snapshot_id;
    return new;
end;
$$;

drop trigger if exists snapshot_elements_derive_snapshot_id on public.snapshot_elements;
create trigger snapshot_elements_derive_snapshot_id
    before insert or update of snapshot_id
    on public.snapshot_elements
    for each row execute function public.snapshot_element_derive_id();

create or replace function public.snapshot_seat_derive_id()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_snapshot_id uuid;
begin
    select s.snapshot_id
    into v_snapshot_id
    from public.event_snapshots s
    where s.event_id = new.event_id;

    if v_snapshot_id is null then
        raise exception 'snapshot seat requires a valid event snapshot';
    end if;
    if new.snapshot_id is not null
       and new.snapshot_id is distinct from v_snapshot_id then
        raise exception 'snapshot seat must belong to the event snapshot';
    end if;
    new.snapshot_id := v_snapshot_id;
    return new;
end;
$$;

drop trigger if exists snapshot_seats_derive_snapshot_id on public.snapshot_seats;
create trigger snapshot_seats_derive_snapshot_id
    before insert or update of snapshot_id
    on public.snapshot_seats
    for each row execute function public.snapshot_seat_derive_id();
