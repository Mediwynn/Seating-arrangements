create extension if not exists pgcrypto;

create table public.profiles (
    id uuid primary key default gen_random_uuid(),
    auth_user_id uuid not null,
    display_name text,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    constraint profiles_auth_user_id_unique unique (auth_user_id),
    constraint profiles_auth_user_id_fkey
        foreign key (auth_user_id)
        references auth.users (id)
        on delete cascade
);

create table public.user_identities (
    id uuid primary key default gen_random_uuid(),
    auth_user_id uuid,
    pseudonym_key text not null,
    created_at timestamptz not null default now(),
    constraint user_identities_auth_user_id_unique unique (auth_user_id),
    constraint user_identities_pseudonym_key_unique unique (pseudonym_key),
    constraint user_identities_pseudonym_key_check
        check (length(trim(pseudonym_key)) between 1 and 128),
    constraint user_identities_auth_user_id_fkey
        foreign key (auth_user_id)
        references auth.users (id)
        on delete set null
);
