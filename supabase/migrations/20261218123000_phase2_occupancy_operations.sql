create table public.seat_states (
    event_id uuid not null,
    seat_id uuid not null,
    state text not null default 'available',
    version integer not null default 1,
    updated_at timestamptz not null default now(),
    constraint seat_states_primary_key primary key (event_id, seat_id),
    constraint seat_states_state_check
        check (length(trim(state)) between 1 and 50),
    constraint seat_states_version_check
        check (version >= 1),
    constraint seat_states_seat_fkey
        foreign key (event_id, seat_id)
        references public.snapshot_seats (event_id, id)
        on delete cascade
);

create table public.element_occupancy (
    event_id uuid not null,
    element_id uuid not null,
    occupied_count integer not null default 0,
    version integer not null default 1,
    updated_at timestamptz not null default now(),
    constraint element_occupancy_primary_key primary key (event_id, element_id),
    constraint element_occupancy_count_check
        check (occupied_count >= 0),
    constraint element_occupancy_version_check
        check (version >= 1),
    constraint element_occupancy_element_fkey
        foreign key (event_id, element_id)
        references public.snapshot_elements (event_id, id)
        on delete cascade
);

create table public.processed_operations (
    event_id uuid not null,
    operation_id uuid not null,
    actor_identity_id uuid,
    operation_type text not null,
    target_kind text not null,
    target_id uuid,
    request_payload jsonb not null,
    outcome jsonb,
    state text not null default 'processing',
    queued_at timestamptz,
    processed_at timestamptz,
    created_at timestamptz not null default now(),
    constraint processed_operations_primary_key
        primary key (event_id, operation_id),
    constraint processed_operations_state_check
        check (state in ('processing', 'succeeded', 'rejected', 'conflict', 'confirmation_required')),
    constraint processed_operations_type_check
        check (length(trim(operation_type)) between 1 and 100),
    constraint processed_operations_target_check
        check (length(trim(target_kind)) between 1 and 100),
    constraint processed_operations_outcome_check
        check (
            (state = 'processing' and outcome is null)
            or
            (state <> 'processing' and outcome is not null)
        ),
    constraint processed_operations_event_fkey
        foreign key (event_id)
        references public.events (id)
        on delete cascade,
    constraint processed_operations_actor_fkey
        foreign key (actor_identity_id)
        references public.user_identities (id)
        on delete set null
);

create table public.operation_receipts (
    actor_auth_user_id uuid not null,
    actor_identity_id uuid,
    operation_id uuid not null,
    operation_type text not null,
    resource_kind text not null,
    resource_id uuid not null,
    request_payload_hash text not null,
    outcome jsonb not null,
    created_at timestamptz not null default now(),
    constraint operation_receipts_primary_key
        primary key (actor_auth_user_id, resource_kind, operation_id),
    constraint operation_receipts_operation_type_check
        check (length(trim(operation_type)) between 1 and 100),
    constraint operation_receipts_resource_kind_check
        check (length(trim(resource_kind)) between 1 and 100),
    constraint operation_receipts_payload_hash_check
        check (length(request_payload_hash) = 64),
    constraint operation_receipts_actor_identity_fkey
        foreign key (actor_identity_id)
        references public.user_identities (id)
        on delete set null
);

create table public.creation_receipts (
    actor_auth_user_id uuid not null,
    operation_id uuid not null,
    resource_kind text not null,
    resource_id uuid not null,
    request_payload_hash text not null,
    state text not null,
    outcome jsonb,
    created_at timestamptz not null default now(),
    processed_at timestamptz,
    deleted_at timestamptz,
    constraint creation_receipts_primary_key
        primary key (actor_auth_user_id, resource_kind, operation_id),
    constraint creation_receipts_resource_kind_check
        check (length(trim(resource_kind)) between 1 and 100),
    constraint creation_receipts_payload_hash_check
        check (length(request_payload_hash) = 64),
    constraint creation_receipts_state_check
        check (state in ('creating', 'created', 'rejected', 'deleted')),
    constraint creation_receipts_state_outcome_check
        check (
            (state = 'creating' and outcome is null)
            or
            (state <> 'creating')
        )
);
