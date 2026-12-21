-- Phase 3 privilege hardening for the internal bootstrap trigger function.

revoke all on function public.phase3_auth_user_bootstrap()
    from public, anon, authenticated, service_role;
