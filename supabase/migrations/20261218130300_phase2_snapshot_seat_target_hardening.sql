-- Snapshot-seat target validation should rely on event identity plus the
-- composite snapshot/element foreign key for exact snapshot isolation.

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
      and se.event_id = new.event_id;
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
