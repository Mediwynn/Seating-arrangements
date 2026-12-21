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

export async function createAuthUser(db, suffix) {
  const id = crypto.randomUUID();
  await db.query(
    `insert into auth.users (
       instance_id, id, aud, role, email, encrypted_password,
       email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
       created_at, updated_at
     )
     values (
       '00000000-0000-0000-0000-000000000000',
       $1, 'authenticated', 'authenticated', $2, '',
       now(), '{"provider":"email","providers":["email"]}'::jsonb,
       '{}'::jsonb, now(), now()
     )`,
    [id, `phase3-${suffix}-${id}@example.test`],
  );
  return id;
}

export async function createIdentityAndVenue(db, suffix) {
  const authUserId = await createAuthUser(db, suffix);
  const identity = await db.query(
    `select id from public.user_identities where auth_user_id = $1`,
    [authUserId],
  );
  if (identity.rows.length !== 1) {
    throw new Error('Phase 3 Auth bootstrap did not create a user identity');
  }
  const identityId = identity.rows[0].id;
  await db.query(
    `update public.profiles set display_name = $2 where auth_user_id = $1`,
    [authUserId, `Test ${suffix}`],
  );

  const venue = await db.query(
    `insert into public.venues (
       owner_auth_user_id, owner_identity_id, name
     )
     values ($1, $2, $3)
     returning id`,
    [authUserId, identityId, `Venue ${suffix}`],
  );
  return { authUserId, identityId, venueId: venue.rows[0].id };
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
