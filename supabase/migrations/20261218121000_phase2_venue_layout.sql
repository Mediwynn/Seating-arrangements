create table public.venues (
    id uuid primary key default gen_random_uuid(),
    owner_auth_user_id uuid not null,
    owner_identity_id uuid not null,
    name text not null,
    description text,
    active_layout_version_id uuid,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint venues_name_check check (length(trim(name)) between 1 and 200),
    constraint venues_owner_auth_unique unique (id, owner_auth_user_id),
    constraint venues_owner_auth_fkey
        foreign key (owner_auth_user_id)
        references auth.users (id)
        on delete restrict,
    constraint venues_owner_identity_fkey
        foreign key (owner_identity_id)
        references public.user_identities (id)
        on delete restrict
);

create table public.layout_versions (
    id uuid primary key default gen_random_uuid(),
    venue_id uuid not null,
    status text not null default 'draft',
    revision integer not null default 1,
    name text,
    description text,
    based_on_version_id uuid,
    based_on_revision integer,
    published_at timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint layout_versions_status_check
        check (status in ('draft', 'published')),
    constraint layout_versions_revision_check
        check (revision >= 1),
    constraint layout_versions_published_pair_check
        check (
            (status = 'published' and published_at is not null)
            or
            (status = 'draft' and published_at is null)
        ),
    constraint layout_versions_based_on_revision_check
        check (based_on_revision is null or based_on_revision >= 1),
    constraint layout_versions_venue_id_unique unique (id, venue_id),
    constraint layout_versions_venue_fkey
        foreign key (venue_id)
        references public.venues (id)
        on delete cascade,
    constraint layout_versions_based_on_fkey
        foreign key (based_on_version_id, venue_id)
        references public.layout_versions (id, venue_id)
        on delete restrict
        deferrable initially deferred
);

create unique index layout_versions_one_draft_per_venue
    on public.layout_versions (venue_id)
    where status = 'draft';

alter table public.venues
    add constraint venues_active_layout_fkey
        foreign key (active_layout_version_id, id)
        references public.layout_versions (id, venue_id)
        on delete set null
        deferrable initially deferred;

create table public.layout_elements (
    id uuid primary key default gen_random_uuid(),
    venue_id uuid not null,
    layout_version_id uuid not null,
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
    constraint layout_elements_id_unique unique (id, layout_version_id),
    constraint layout_elements_composite_unique
        unique (venue_id, layout_version_id, id),
    constraint layout_elements_element_type_check
        check (length(trim(element_type)) between 1 and 100),
    constraint layout_elements_tracking_mode_check
        check (tracking_mode in ('none', 'individual', 'numerical')),
    constraint layout_elements_capacity_check
        check (
            (tracking_mode = 'numerical' and capacity is not null and capacity > 0)
            or
            (tracking_mode <> 'numerical' and capacity is null)
        ),
    constraint layout_elements_self_parent_check
        check (parent_id is null or parent_id <> id),
    constraint layout_elements_depth_check
        check (depth between 1 and 20),
    constraint layout_elements_position_check
        check (
            (position_x is null or position_x >= 0)
            and (position_y is null or position_y >= 0)
            and (width is null or width >= 0)
            and (height is null or height >= 0)
        ),
    constraint layout_elements_version_fkey
        foreign key (layout_version_id, venue_id)
        references public.layout_versions (id, venue_id)
        on delete cascade,
    constraint layout_elements_parent_fkey
        foreign key (venue_id, layout_version_id, parent_id)
        references public.layout_elements (venue_id, layout_version_id, id)
        on delete cascade
        deferrable initially deferred
);

create table public.layout_seats (
    id uuid primary key default gen_random_uuid(),
    venue_id uuid not null,
    layout_version_id uuid not null,
    element_id uuid not null,
    label text,
    position_x numeric,
    position_y numeric,
    width numeric,
    height numeric,
    sort_order integer not null default 0,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint layout_seats_composite_unique unique (layout_version_id, id),
    constraint layout_seats_dimensions_check
        check (
            (position_x is null or position_x >= 0)
            and (position_y is null or position_y >= 0)
            and (width is null or width >= 0)
            and (height is null or height >= 0)
        ),
    constraint layout_seats_element_fkey
        foreign key (venue_id, layout_version_id, element_id)
        references public.layout_elements (venue_id, layout_version_id, id)
        on delete cascade
);
