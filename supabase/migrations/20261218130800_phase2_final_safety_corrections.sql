-- Final Phase 2 safety corrections.
-- This migration preserves the existing migration history and adds only
-- trigger-level integrity and locking corrections.

-- Lock both source and destination master-layout rows in a canonical order
-- before the existing validation triggers run. This prevents opposing moves
-- from acquiring the same layout locks in different orders.
create or replace function public.phase2_lock_layout_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        perform 1
        from public.venues v
        where v.id = new.venue_id
        for update;

        perform 1
        from public.layout_versions lv
        where lv.id = new.layout_version_id
        for update;
        return new;
    end if;

    if tg_op = 'DELETE' then
        perform 1
        from public.venues v
        where v.id = old.venue_id
        for update;

        perform 1
        from public.layout_versions lv
        where lv.id = old.layout_version_id
        for update;
        return old;
    end if;

    perform 1
    from public.venues v
    where v.id in (old.venue_id, new.venue_id)
    order by v.id
    for update;

    perform 1
    from public.layout_versions lv
    where lv.id in (old.layout_version_id, new.layout_version_id)
    order by lv.id
    for update;
    return new;
end;
$$;

drop trigger if exists aa_phase2_layout_element_lock on public.layout_elements;
create trigger aa_phase2_layout_element_lock
    before insert or update or delete on public.layout_elements
    for each row execute function public.phase2_lock_layout_mutation();

drop trigger if exists aa_phase2_layout_seat_lock on public.layout_seats;
create trigger aa_phase2_layout_seat_lock
    before insert or update or delete on public.layout_seats
    for each row execute function public.phase2_lock_layout_mutation();

-- Snapshot moves use the same canonical event lock order. The existing
-- snapshot validation triggers then run while both event rows are locked.
create or replace function public.phase2_lock_snapshot_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        perform 1
        from public.events e
        where e.id = new.event_id
        for update;
        return new;
    end if;

    if tg_op = 'DELETE' then
        perform 1
        from public.events e
        where e.id = old.event_id
        for update;
        return old;
    end if;

    perform 1
    from public.events e
    where e.id in (old.event_id, new.event_id)
    order by e.id
    for update;
    return new;
end;
$$;

drop trigger if exists aa_phase2_snapshot_element_lock on public.snapshot_elements;
create trigger aa_phase2_snapshot_element_lock
    before insert or update or delete on public.snapshot_elements
    for each row execute function public.phase2_lock_snapshot_mutation();

drop trigger if exists aa_phase2_snapshot_seat_lock on public.snapshot_seats;
create trigger aa_phase2_snapshot_seat_lock
    before insert or update or delete on public.snapshot_seats
    for each row execute function public.phase2_lock_snapshot_mutation();

-- Recalculate both affected layouts after a cross-layout move. The previous
-- implementation recalculated only the source layout on UPDATE.
create or replace function public.recalculate_layout_depths_for_layout(
    p_venue_id uuid,
    p_layout_version_id uuid
)
returns void
language plpgsql
set search_path = ''
as $$
begin
    if not exists (
        select 1
        from public.layout_versions lv
        where lv.id = p_layout_version_id
          and lv.venue_id = p_venue_id
    ) then
        return;
    end if;

    perform 1
    from public.layout_versions lv
    where lv.id = p_layout_version_id
      and lv.venue_id = p_venue_id
    for update;

    if exists (
        with recursive roots(id, parent_id, depth, path, cycle) as (
            select le.id, le.parent_id, 1, array[le.id], false
            from public.layout_elements le
            where le.venue_id = p_venue_id
              and le.layout_version_id = p_layout_version_id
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
            where le.venue_id = p_venue_id
              and le.layout_version_id = p_layout_version_id
              and le.parent_id is null
            union
            select le.id
            from public.layout_elements le
            join reachable r on le.parent_id = r.id
        )
        select 1
        from public.layout_elements le
        where le.venue_id = p_venue_id
          and le.layout_version_id = p_layout_version_id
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
            where le2.venue_id = p_venue_id
              and le2.layout_version_id = p_layout_version_id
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
end;
$$;

create or replace function public.recalculate_layout_depths()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if tg_op = 'INSERT' then
        perform public.recalculate_layout_depths_for_layout(
            new.venue_id,
            new.layout_version_id
        );
    elsif tg_op = 'DELETE' then
        perform public.recalculate_layout_depths_for_layout(
            old.venue_id,
            old.layout_version_id
        );
    else
        perform public.recalculate_layout_depths_for_layout(
            old.venue_id,
            old.layout_version_id
        );
        if old.venue_id is distinct from new.venue_id
           or old.layout_version_id is distinct from new.layout_version_id then
            perform public.recalculate_layout_depths_for_layout(
                new.venue_id,
                new.layout_version_id
            );
        end if;
    end if;
    return coalesce(new, old);
end;
$$;

-- Occupancy changes are allowed only while the event is draft or open.
-- Locking the event row also serializes an occupancy write against closure.
create or replace function public.phase2_occupancy_event_status_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
begin
    if tg_op = 'DELETE'
       and nullif(current_setting('app.event_delete', true), '')::uuid = old.event_id then
        return old;
    end if;

    if tg_op = 'INSERT' then
        select e.status
        into v_status
        from public.events e
        where e.id = new.event_id
        for update;
    elsif tg_op = 'DELETE' then
        select e.status
        into v_status
        from public.events e
        where e.id = old.event_id
        for update;
    else
        perform 1
        from public.events e
        where e.id in (old.event_id, new.event_id)
        order by e.id
        for update;

        select e.status
        into v_status
        from public.events e
        where e.id = new.event_id;
    end if;

    if v_status = 'closed' then
        raise exception 'occupancy cannot change after event is closed';
    end if;
    return coalesce(new, old);
end;
$$;

drop trigger if exists aa_phase2_seat_state_event_status on public.seat_states;
create trigger aa_phase2_seat_state_event_status
    before insert or update or delete on public.seat_states
    for each row execute function public.phase2_occupancy_event_status_check();

drop trigger if exists aa_phase2_element_occupancy_event_status on public.element_occupancy;
create trigger aa_phase2_element_occupancy_event_status
    before insert or update or delete on public.element_occupancy
    for each row execute function public.phase2_occupancy_event_status_check();

-- Every accepted occupancy update advances its version exactly once.
create or replace function public.phase2_occupancy_version_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.version <> old.version + 1 then
        raise exception 'occupancy version must advance by exactly one';
    end if;
    return new;
end;
$$;

drop trigger if exists zz_phase2_seat_state_version on public.seat_states;
create trigger zz_phase2_seat_state_version
    before update on public.seat_states
    for each row execute function public.phase2_occupancy_version_check();

drop trigger if exists zz_phase2_element_occupancy_version on public.element_occupancy;
create trigger zz_phase2_element_occupancy_version
    before update on public.element_occupancy
    for each row execute function public.phase2_occupancy_version_check();

-- Once a processed operation has reached a final state, its result and
-- identity are immutable. A retry must read that stored result.
create or replace function public.phase2_processed_operation_immutability()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.event_id is distinct from old.event_id
       or new.operation_id is distinct from old.operation_id
       or new.actor_identity_id is distinct from old.actor_identity_id
       or new.operation_type is distinct from old.operation_type
       or new.target_kind is distinct from old.target_kind
       or new.target_id is distinct from old.target_id
       or new.request_payload is distinct from old.request_payload then
        raise exception 'processed operation identity and request are immutable';
    end if;

    if old.state <> 'processing' then
        raise exception 'final processed operation outcome is immutable';
    end if;
    return new;
end;
$$;

drop trigger if exists zz_phase2_processed_operation_immutability
    on public.processed_operations;
create trigger zz_phase2_processed_operation_immutability
    before update on public.processed_operations
    for each row execute function public.phase2_processed_operation_immutability();

revoke execute on function public.phase2_lock_layout_mutation()
    from public, anon, authenticated, service_role;
revoke execute on function public.phase2_lock_snapshot_mutation()
    from public, anon, authenticated, service_role;
revoke execute on function public.recalculate_layout_depths_for_layout(uuid, uuid)
    from public, anon, authenticated, service_role;
revoke execute on function public.recalculate_layout_depths()
    from public, anon, authenticated, service_role;
revoke execute on function public.phase2_occupancy_event_status_check()
    from public, anon, authenticated, service_role;
revoke execute on function public.phase2_occupancy_version_check()
    from public, anon, authenticated, service_role;
revoke execute on function public.phase2_processed_operation_immutability()
    from public, anon, authenticated, service_role;
