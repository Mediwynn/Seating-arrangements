-- A reservation may be inserted as processing and completed in the same
-- transaction. The deferred check must inspect the current stored row rather
-- than the row image captured by the earlier constraint-trigger event.
create or replace function public.processed_operation_finalize_check()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    v_state text;
    v_processed_at timestamptz;
begin
    select po.state, po.processed_at
    into v_state, v_processed_at
    from public.processed_operations po
    where po.event_id = coalesce(new.event_id, old.event_id)
      and po.operation_id = coalesce(new.operation_id, old.operation_id);

    if v_state = 'processing' then
        raise exception 'processed operation must have a final outcome before transaction commit';
    end if;
    if v_processed_at is null then
        raise exception 'final processed operation must have a processing timestamp';
    end if;
    return coalesce(new, old);
end;
$$;

revoke execute on function public.processed_operation_finalize_check()
    from public, anon, authenticated, service_role;
