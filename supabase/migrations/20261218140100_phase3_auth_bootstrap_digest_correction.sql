-- Phase 3 correction: pgcrypto's digest function lives in the extensions schema
-- in the local Supabase image, so qualify it under the SECURITY DEFINER search path.

create or replace function public.phase3_auth_user_bootstrap()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
    insert into public.profiles (auth_user_id, display_name)
    values (
        new.id,
        nullif(new.raw_user_meta_data ->> 'display_name', '')
    )
    on conflict (auth_user_id) do nothing;

    insert into public.user_identities (auth_user_id, pseudonym_key)
    values (
        new.id,
        encode(extensions.digest(new.id::text || ':' || gen_random_uuid()::text, 'sha256'), 'hex')
    )
    on conflict (auth_user_id) do nothing;

    return new;
end;
$$;

alter function public.phase3_auth_user_bootstrap() owner to postgres;
