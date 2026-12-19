import pg from 'pg';

const { Client } = pg;

const DEFAULT_TEST_DATABASE_URL =
  'postgresql://postgres:postgres@127.0.0.1:54322/postgres';
const LOCAL_HOSTS = new Set(['127.0.0.1', '::1', 'localhost']);

function configuredDatabaseUrl() {
  const value = process.env.TEST_DATABASE_URL?.trim();
  return value || DEFAULT_TEST_DATABASE_URL;
}

export function assertLocalTestDatabaseUrl(candidateUrl) {
  const rawUrl = candidateUrl?.trim() || configuredDatabaseUrl();
  let parsed;

  try {
    parsed = new URL(rawUrl);
  } catch {
    throw new Error('TEST_DATABASE_URL must be a valid PostgreSQL URL');
  }

  if (!['postgres:', 'postgresql:'].includes(parsed.protocol)) {
    throw new Error('Database tests require a PostgreSQL connection URL');
  }

  const hostname = parsed.hostname.replace(/^\[|\]$/g, '');
  if (!LOCAL_HOSTS.has(hostname)) {
    throw new Error('Database tests only allow a local database host');
  }

  if (parsed.port !== '54322') {
    throw new Error('Database tests only allow the local Supabase database port 54322');
  }

  const databaseName = decodeURIComponent(parsed.pathname.replace(/^\/+/, ''));
  if (databaseName !== 'postgres') {
    throw new Error('Database tests only allow the local postgres database');
  }

  return rawUrl;
}

export function client() {
  return new Client({ connectionString: assertLocalTestDatabaseUrl() });
}

export async function cleanupOwner(db, owner) {
  if (!owner) return;

  await db.query(
    'delete from public.events where venue_id = $1',
    [owner.venueId],
  );
  await db.query(
    'delete from public.venues where id = $1',
    [owner.venueId],
  );
  await db.query(
    'delete from public.operation_receipts where actor_auth_user_id = $1',
    [owner.authUserId],
  );
  await db.query(
    'delete from public.creation_receipts where actor_auth_user_id = $1',
    [owner.authUserId],
  );
  await db.query(
    'delete from public.user_identities where id = $1',
    [owner.identityId],
  );
  await db.query(
    'delete from auth.users where id = $1',
    [owner.authUserId],
  );
}
