create or replace function public.check_venue_owner_identity()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_auth_user_id uuid;
begin
    select i.auth_user_id
    into v_auth_user_id
    from public.user_identities i
    where i.id = new.owner_identity_id;

    if v_auth_user_id is null or v_auth_user_id <> new.owner_auth_user_id then
        raise exception 'venue owner identity does not belong to owner auth user';
    end if;
    return new;
end;
$$;

create or replace function public.snapshot_element_change_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_parent record;
    v_depth integer;
    v_cycle_exists boolean;
    v_event_delete uuid;
begin
    if tg_op = 'DELETE' then
        v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;
        if v_event_delete = old.event_id then
            return old;
        end if;
        select e.status into v_status
        from public.events e
        where e.id = old.event_id;
        if v_status is distinct from 'draft' then
            raise exception 'snapshot structure can only change while event is draft';
        end if;
        return old;
    end if;

    select e.status into v_status
    from public.events e
    where e.id = new.event_id;
    if v_status is distinct from 'draft' then
        raise exception 'snapshot structure can only change while event is draft';
    end if;

    if new.parent_id is null then
        v_depth := 1;
    else
        if new.parent_id = new.id then
            raise exception 'snapshot element cannot be its own parent';
        end if;

        select se.depth, se.tracking_mode
        into v_parent
        from public.snapshot_elements se
        where se.id = new.parent_id
          and se.event_id = new.event_id;

        if not found then
            raise exception 'snapshot parent must belong to the same event';
        end if;

        v_depth := v_parent.depth + 1;
        if v_depth > 20 then
            raise exception 'snapshot hierarchy cannot exceed depth 20';
        end if;

        if new.tracking_mode in ('individual', 'numerical')
           and exists (
               with recursive chain(id, parent_id, n) as (
                   select se.id, se.parent_id, 1
                   from public.snapshot_elements se
                   where se.id = new.parent_id
                     and se.event_id = new.event_id
                   union all
                   select se.id, se.parent_id, c.n + 1
                   from public.snapshot_elements se
                   join chain c on se.id = c.parent_id
                   where c.n < 20
               )
               select 1
               from chain
               where chain.id = new.id
                  or exists (
                      select 1
                      from public.snapshot_elements ancestor
                      where ancestor.id = chain.id
                        and ancestor.tracking_mode in ('individual', 'numerical')
                  )
           ) then
            raise exception 'tracked snapshot elements cannot contain tracked descendants';
        end if;

        select exists (
            with recursive chain(id, parent_id, n) as (
                select se.id, se.parent_id, 1
                from public.snapshot_elements se
                where se.id = new.parent_id
                  and se.event_id = new.event_id
                union all
                select se.id, se.parent_id, c.n + 1
                from public.snapshot_elements se
                join chain c on se.id = c.parent_id
                where c.n < 20
            )
            select 1
            from chain
            where chain.id = new.id
        ) into v_cycle_exists;

        if v_cycle_exists then
            raise exception 'snapshot hierarchy cannot contain cycles';
        end if;
    end if;

    new.depth := v_depth;
    return new;
end;
$$;

create trigger snapshot_elements_change_control
    before insert or update or delete on public.snapshot_elements
    for each row execute function public.snapshot_element_change_check();

create or replace function public.snapshot_seat_change_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_tracking_mode text;
    v_event_delete uuid;
begin
    if tg_op = 'DELETE' then
        v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;
        if v_event_delete = old.event_id then
            return old;
        end if;
    end if;

    select e.status into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);
    if v_status is distinct from 'draft' then
        raise exception 'snapshot seats can only change while event is draft';
    end if;

    if tg_op = 'DELETE' then
        return old;
    end if;

    select se.tracking_mode into v_tracking_mode
    from public.snapshot_elements se
    where se.id = new.element_id
      and se.event_id = new.event_id;

    if v_tracking_mode is distinct from 'individual' then
        raise exception 'snapshot seats must belong to individual-tracking elements';
    end if;
    return new;
end;
$$;

create trigger snapshot_seats_change_control
    before insert or update or delete on public.snapshot_seats
    for each row execute function public.snapshot_seat_change_check();

create or replace function public.event_snapshot_metadata_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_event_delete uuid;
begin
    if tg_op = 'DELETE' then
        v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;
        if v_event_delete = old.event_id then
            return old;
        end if;
    end if;

    select e.status into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);
    if v_status is distinct from 'draft' then
        raise exception 'event snapshot metadata can only change while event is draft';
    end if;
    if tg_op = 'DELETE' then
        return old;
    end if;
    return new;
end;
$$;

create trigger event_snapshots_change_control
    before update or delete on public.event_snapshots
    for each row execute function public.event_snapshot_metadata_check();

create or replace function public.seat_state_target_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_tracking_mode text;
begin
    select se.tracking_mode
    into v_tracking_mode
    from public.snapshot_seats ss
    join public.snapshot_elements se
      on se.event_id = ss.event_id
     and se.id = ss.element_id
    where ss.event_id = new.event_id
      and ss.id = new.seat_id;

    if v_tracking_mode is distinct from 'individual' then
        raise exception 'seat state must target an individual-tracking snapshot seat';
    end if;
    return new;
end;
$$;

create trigger seat_states_target_control
    before insert or update on public.seat_states
    for each row execute function public.seat_state_target_check();

create or replace function public.element_occupancy_target_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_tracking_mode text;
    v_capacity integer;
begin
    select se.tracking_mode, se.capacity
    into v_tracking_mode, v_capacity
    from public.snapshot_elements se
    where se.event_id = new.event_id
      and se.id = new.element_id;

    if v_tracking_mode is distinct from 'numerical' then
        raise exception 'numerical occupancy must target a numerical-tracking snapshot element';
    end if;
    if v_capacity is null or new.occupied_count > v_capacity then
        raise exception 'numerical occupancy cannot exceed element capacity';
    end if;
    return new;
end;
$$;

create trigger element_occupancy_target_control
    before insert or update on public.element_occupancy
    for each row execute function public.element_occupancy_target_check();

create or replace function public.processed_operation_finalize_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.state = 'processing' then
        raise exception 'processed operation must have a final outcome before transaction commit';
    end if;
    if new.processed_at is null then
        raise exception 'final processed operation must have a processing timestamp';
    end if;
    return new;
end;
$$;

create constraint trigger processed_operations_final_state_check
    after insert or update
    on public.processed_operations
    deferrable initially deferred
    for each row execute function public.processed_operation_finalize_check();

create index venues_owner_auth_idx
    on public.venues (owner_auth_user_id);
create index venues_owner_identity_idx
    on public.venues (owner_identity_id);
create index layout_versions_venue_status_idx
    on public.layout_versions (venue_id, status);
create index layout_elements_layout_parent_idx
    on public.layout_elements (layout_version_id, parent_id);
create index layout_elements_tracking_idx
    on public.layout_elements (layout_version_id, tracking_mode);
create index layout_seats_layout_element_idx
    on public.layout_seats (layout_version_id, element_id);
create index events_owner_status_idx
    on public.events (owner_auth_user_id, status);
create index events_venue_idx
    on public.events (venue_id);
create index events_source_layout_idx
    on public.events (source_layout_version_id);
create index event_snapshots_source_layout_idx
    on public.event_snapshots (venue_id, source_layout_version_id);
create index snapshot_elements_event_parent_idx
    on public.snapshot_elements (event_id, parent_id);
create index snapshot_elements_tracking_idx
    on public.snapshot_elements (event_id, tracking_mode);
create index snapshot_seats_event_element_idx
    on public.snapshot_seats (event_id, element_id);
create index seat_states_event_version_idx
    on public.seat_states (event_id, version);
create index element_occupancy_event_version_idx
    on public.element_occupancy (event_id, version);
create index processed_operations_actor_idx
    on public.processed_operations (actor_identity_id, created_at);
create index processed_operations_state_idx
    on public.processed_operations (event_id, state);
create index operation_receipts_resource_idx
    on public.operation_receipts (resource_kind, resource_id);
create index creation_receipts_resource_idx
    on public.creation_receipts (resource_kind, resource_id);
create index creation_receipts_state_idx
    on public.creation_receipts (actor_auth_user_id, state);

alter table public.profiles enable row level security;
alter table public.user_identities enable row level security;
alter table public.venues enable row level security;
alter table public.layout_versions enable row level security;
alter table public.layout_elements enable row level security;
alter table public.layout_seats enable row level security;
alter table public.events enable row level security;
alter table public.event_snapshots enable row level security;
alter table public.snapshot_elements enable row level security;
alter table public.snapshot_seats enable row level security;
alter table public.seat_states enable row level security;
alter table public.element_occupancy enable row level security;
alter table public.processed_operations enable row level security;
alter table public.operation_receipts enable row level security;
alter table public.creation_receipts enable row level security;

revoke all on table public.profiles from public, anon, authenticated;
revoke all on table public.user_identities from public, anon, authenticated;
revoke all on table public.venues from public, anon, authenticated;
revoke all on table public.layout_versions from public, anon, authenticated;
revoke all on table public.layout_elements from public, anon, authenticated;
revoke all on table public.layout_seats from public, anon, authenticated;
revoke all on table public.events from public, anon, authenticated;
revoke all on table public.event_snapshots from public, anon, authenticated;
revoke all on table public.snapshot_elements from public, anon, authenticated;
revoke all on table public.snapshot_seats from public, anon, authenticated;
revoke all on table public.seat_states from public, anon, authenticated;
revoke all on table public.element_occupancy from public, anon, authenticated;
revoke all on table public.processed_operations from public, anon, authenticated;
revoke all on table public.operation_receipts from public, anon, authenticated;
revoke all on table public.creation_receipts from public, anon, authenticated;

create or replace function public.check_event_owner_identity()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_auth_user_id uuid;
begin
    select i.auth_user_id
    into v_auth_user_id
    from public.user_identities i
    where i.id = new.owner_identity_id;

    if v_auth_user_id is null or v_auth_user_id <> new.owner_auth_user_id then
        raise exception 'event owner identity does not belong to owner auth user';
    end if;
    return new;
end;
$$;

create constraint trigger venues_owner_identity_check
    after insert or update of owner_auth_user_id, owner_identity_id
    on public.venues
    deferrable initially deferred
    for each row execute function public.check_venue_owner_identity();

create constraint trigger events_owner_identity_check
    after insert or update of owner_auth_user_id, owner_identity_id
    on public.events
    deferrable initially deferred
    for each row execute function public.check_event_owner_identity();

create or replace function public.check_venue_active_layout()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
begin
    if new.active_layout_version_id is null then
        return new;
    end if;

    select lv.status
    into v_status
    from public.layout_versions lv
    where lv.id = new.active_layout_version_id
      and lv.venue_id = new.id;

    if v_status is null then
        raise exception 'active layout must belong to this venue';
    end if;
    if v_status <> 'published' then
        raise exception 'active layout must be published';
    end if;
    return new;
end;
$$;

create constraint trigger venues_active_layout_check
    after insert or update of active_layout_version_id
    on public.venues
    deferrable initially deferred
    for each row execute function public.check_venue_active_layout();

create or replace function public.layout_version_publish_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if old.status = 'published' then
        raise exception 'published layout versions are immutable';
    end if;

    if new.status = 'published'
       and (old.status <> 'draft' or new.published_at is null) then
        raise exception 'invalid layout publication transition';
    end if;

    if new.status = 'published'
       and (
            new.venue_id is distinct from old.venue_id
            or new.revision is distinct from old.revision
            or new.name is distinct from old.name
            or new.description is distinct from old.description
            or new.based_on_version_id is distinct from old.based_on_version_id
            or new.based_on_revision is distinct from old.based_on_revision
       ) then
        raise exception 'layout publication may only change status and publication timestamp';
    end if;
    return new;
end;
$$;

create trigger layout_versions_immutability
    before update on public.layout_versions
    for each row execute function public.layout_version_publish_check();

create or replace function public.layout_version_delete_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if old.status = 'published'
       and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
        raise exception 'published layout versions cannot be deleted';
    end if;
    return old;
end;
$$;

create trigger layout_versions_delete_protection
    before delete on public.layout_versions
    for each row execute function public.layout_version_delete_check();

create or replace function public.venue_delete_marker()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    perform set_config('app.venue_delete', old.id::text, true);
    return old;
end;
$$;

create trigger venues_delete_marker
    before delete on public.venues
    for each row execute function public.venue_delete_marker();

create or replace function public.layout_element_change_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_parent record;
    v_depth integer;
    v_cycle_exists boolean;
    v_venue_delete uuid;
begin
    if tg_op = 'DELETE' then
        select lv.status into v_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id
          and lv.venue_id = old.venue_id;

        v_venue_delete := nullif(current_setting('app.venue_delete', true), '')::uuid;
        if v_status = 'published' and v_venue_delete is distinct from old.venue_id then
            raise exception 'published layout elements are immutable';
        end if;
        return old;
    end if;

    select lv.status into v_status
    from public.layout_versions lv
    where lv.id = new.layout_version_id
      and lv.venue_id = new.venue_id;

    if v_status is null then
        raise exception 'layout element must belong to an existing layout version';
    end if;
    if v_status = 'published' then
        raise exception 'published layout elements are immutable';
    end if;

    if new.parent_id is null then
        v_depth := 1;
    else
        if new.parent_id = new.id then
            raise exception 'layout element cannot be its own parent';
        end if;

        select e.depth, e.tracking_mode
        into v_parent
        from public.layout_elements e
        where e.id = new.parent_id
          and e.venue_id = new.venue_id
          and e.layout_version_id = new.layout_version_id;

        if not found then
            raise exception 'layout parent must belong to the same layout version';
        end if;

        v_depth := v_parent.depth + 1;
        if v_depth > 20 then
            raise exception 'layout hierarchy cannot exceed depth 20';
        end if;

        if new.tracking_mode in ('individual', 'numerical')
           and exists (
               with recursive chain(id, parent_id, n) as (
                   select e.id, e.parent_id, 1
                   from public.layout_elements e
                   where e.id = new.parent_id
                     and e.venue_id = new.venue_id
                     and e.layout_version_id = new.layout_version_id
                   union all
                   select e.id, e.parent_id, c.n + 1
                   from public.layout_elements e
                   join chain c on e.id = c.parent_id
                   where c.n < 20
               )
               select 1
               from chain
               where chain.id = new.id
                  or exists (
                      select 1
                      from public.layout_elements ancestor
                      where ancestor.id = chain.id
                        and ancestor.tracking_mode in ('individual', 'numerical')
                  )
           ) then
            raise exception 'tracked elements cannot contain tracked descendants';
        end if;

        select exists (
            with recursive chain(id, parent_id, n) as (
                select e.id, e.parent_id, 1
                from public.layout_elements e
                where e.id = new.parent_id
                  and e.venue_id = new.venue_id
                  and e.layout_version_id = new.layout_version_id
                union all
                select e.id, e.parent_id, c.n + 1
                from public.layout_elements e
                join chain c on e.id = c.parent_id
                where c.n < 20
            )
            select 1
            from chain
            where chain.id = new.id
        ) into v_cycle_exists;

        if v_cycle_exists then
            raise exception 'layout hierarchy cannot contain cycles';
        end if;
    end if;

    new.depth := v_depth;
    return new;
end;
$$;

create trigger layout_elements_change_control
    before insert or update or delete on public.layout_elements
    for each row execute function public.layout_element_change_check();

create or replace function public.layout_seat_change_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_tracking_mode text;
begin
    if tg_op = 'DELETE' then
        select lv.status into v_status
        from public.layout_versions lv
        where lv.id = old.layout_version_id
          and lv.venue_id = old.venue_id;

        if v_status = 'published'
           and coalesce(current_setting('app.venue_delete', true), '') <> old.venue_id::text then
            raise exception 'published layout seats are immutable';
        end if;
        return old;
    end if;

    select lv.status into v_status
    from public.layout_versions lv
    where lv.id = new.layout_version_id
      and lv.venue_id = new.venue_id;

    if v_status is null then
        raise exception 'layout seat must belong to an existing layout version';
    end if;
    if v_status = 'published' then
        raise exception 'published layout seats are immutable';
    end if;

    select e.tracking_mode into v_tracking_mode
    from public.layout_elements e
    where e.id = new.element_id
      and e.venue_id = new.venue_id
      and e.layout_version_id = new.layout_version_id;

    if v_tracking_mode is distinct from 'individual' then
        raise exception 'layout seats must belong to individual-tracking elements';
    end if;
    return new;
end;
$$;

create trigger layout_seats_change_control
    before insert or update or delete on public.layout_seats
    for each row execute function public.layout_seat_change_check();

create or replace function public.event_delete_marker()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    perform set_config('app.event_delete', old.id::text, true);
    return old;
end;
$$;

create trigger events_delete_marker
    before delete on public.events
    for each row execute function public.event_delete_marker();

create or replace function public.event_lifecycle_check()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if new.status is distinct from old.status
       and not (
            (old.status = 'draft' and new.status = 'open')
            or
            (old.status = 'open' and new.status = 'closed')
       ) then
        raise exception 'event lifecycle transitions must be draft -> open -> closed';
    end if;

    if old.status is distinct from 'draft'
       and (
            new.start_at is distinct from old.start_at
            or new.end_at is distinct from old.end_at
       ) then
        raise exception 'event timestamps can only change while draft';
    end if;
    return new;
end;
$$;

create trigger events_lifecycle_control
    before update on public.events
    for each row execute function public.event_lifecycle_check();

create or replace function public.event_source_layout_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_revision integer;
    v_owner_auth_user_id uuid;
begin
    select lv.status, lv.revision
    into v_status, v_revision
    from public.layout_versions lv
    where lv.id = new.source_layout_version_id
      and lv.venue_id = new.venue_id;

    if v_status is distinct from 'published' then
        raise exception 'events must use a published source layout version';
    end if;

    select v.owner_auth_user_id
    into v_owner_auth_user_id
    from public.venues v
    where v.id = new.venue_id;

    if v_owner_auth_user_id is distinct from new.owner_auth_user_id then
        raise exception 'event owner must match source venue owner';
    end if;

    if new.snapshot_revision < v_revision then
        raise exception 'event snapshot revision cannot be older than source revision';
    end if;
    return new;
end;
$$;

create constraint trigger events_source_layout_check
    after insert or update of venue_id, source_layout_version_id, owner_auth_user_id, snapshot_revision
    on public.events
    deferrable initially deferred
    for each row execute function public.event_source_layout_check();

create or replace function public.event_snapshot_change_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_status text;
    v_event_delete uuid;
begin
    if tg_op = 'DELETE' then
        v_event_delete := nullif(current_setting('app.event_delete', true), '')::uuid;
        if v_event_delete = coalesce(old.event_id, old.event_id) then
            return old;
        end if;
    end if;

    select e.status into v_status
    from public.events e
    where e.id = coalesce(old.event_id, new.event_id);

    if v_status is distinct from 'draft' then
        raise exception 'snapshot structure can only change while event is draft';
    end if;
    return coalesce(new, old);
end;
$$;
