-- Remove broad future-creation defaults for application roles.
-- Existing table and function privileges are audited separately.

alter default privileges for role postgres in schema public
    revoke all on tables from public, anon, authenticated, service_role;
alter default privileges for role postgres in schema public
    revoke execute on functions from public, anon, authenticated, service_role;

alter default privileges for role postgres
    revoke all on tables from public, anon, authenticated, service_role;
alter default privileges for role postgres
    revoke execute on functions from public, anon, authenticated, service_role;
