create table public.events (
    id uuid primary key default gen_random_uuid(),
    owner_auth_user_id uuid not null,
    owner_identity_id uuid not null,
    venue_id uuid not null,
    source_layout_version_id uuid not null,
    status text not null default 'draft',
    start_at timestamptz,
    end_at timestamptz,
    snapshot_revision integer not null default 1,
    snapshot_created_at timestamptz,
    revision integer not null default 1,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint events_status_check
        check (status in ('draft', 'open', 'closed')),
    constraint events_revision_check check (revision >= 1),
    constraint events_snapshot_revision_check check (snapshot_revision >= 1),
    constraint events_time_check
        check (start_at is null or end_at is null or start_at < end_at),
    constraint events_owner_venue_unique unique (id, venue_id, owner_auth_user_id),
    constraint events_owner_auth_fkey
        foreign key (owner_auth_user_id)
        references auth.users (id)
        on delete restrict,
    constraint events_owner_identity_fkey
        foreign key (owner_identity_id)
        references public.user_identities (id)
        on delete restrict,
    constraint events_owner_venue_fkey
        foreign key (venue_id, owner_auth_user_id)
        references public.venues (id, owner_auth_user_id)
        on delete restrict,
    constraint events_source_layout_fkey
        foreign key (source_layout_version_id, venue_id)
        references public.layout_versions (id, venue_id)
        on delete restrict
);

create table public.event_snapshots (
    event_id uuid primary key,
    venue_id uuid not null,
    source_layout_version_id uuid not null,
    source_layout_revision integer not null,
    revision integer not null default 1,
    created_at timestamptz not null default now(),
    constraint event_snapshots_source_revision_check
        check (source_layout_revision >= 1),
    constraint event_snapshots_revision_check
        check (revision >= 1),
    constraint event_snapshots_event_fkey
        foreign key (event_id)
        references public.events (id)
        on delete cascade,
    constraint event_snapshots_source_layout_fkey
        foreign key (source_layout_version_id, venue_id)
        references public.layout_versions (id, venue_id)
        on delete restrict
);

create table public.snapshot_elements (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null,
    parent_id uuid,
    element_type text not null,
    name text,
    description text,
    tracking_mode text not null default 'none',
    capacity integer,
    position_x numeric,
    position_y numeric,
    width numeric,
    height numeric,
    rotation numeric not null default 0,
    sort_order integer not null default 0,
    depth smallint not null default 1,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint snapshot_elements_event_id_unique unique (event_id, id),
    constraint snapshot_elements_element_type_check
        check (length(trim(element_type)) between 1 and 100),
    constraint snapshot_elements_tracking_mode_check
        check (tracking_mode in ('none', 'individual', 'numerical')),
    constraint snapshot_elements_capacity_check
        check (
            (tracking_mode = 'numerical' and capacity is not null and capacity > 0)
            or
            (tracking_mode <> 'numerical' and capacity is null)
        ),
    constraint snapshot_elements_self_parent_check
        check (parent_id is null or parent_id <> id),
    constraint snapshot_elements_depth_check
        check (depth between 1 and 20),
    constraint snapshot_elements_dimensions_check
        check (
            (position_x is null or position_x >= 0)
            and (position_y is null or position_y >= 0)
            and (width is null or width >= 0)
            and (height is null or height >= 0)
        ),
    constraint snapshot_elements_event_fkey
        foreign key (event_id)
        references public.event_snapshots (event_id)
        on delete cascade,
    constraint snapshot_elements_parent_fkey
        foreign key (event_id, parent_id)
        references public.snapshot_elements (event_id, id)
        on delete cascade
        deferrable initially deferred
);

create table public.snapshot_seats (
    id uuid primary key default gen_random_uuid(),
    event_id uuid not null,
    element_id uuid not null,
    label text,
    position_x numeric,
    position_y numeric,
    width numeric,
    height numeric,
    sort_order integer not null default 0,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint snapshot_seats_event_id_unique unique (event_id, id),
    constraint snapshot_seats_dimensions_check
        check (
            (position_x is null or position_x >= 0)
            and (position_y is null or position_y >= 0)
            and (width is null or width >= 0)
            and (height is null or height >= 0)
        ),
    constraint snapshot_seats_element_fkey
        foreign key (event_id, element_id)
        references public.snapshot_elements (event_id, id)
        on delete cascade
);
