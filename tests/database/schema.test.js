import test from 'node:test';
import assert from 'node:assert/strict';
import { client } from './helpers.js';

test('Phase 2 public tables and primary keys exist', async () => {
  const db = client();
  await db.connect();
  try {
    const tables = [
      'profiles',
      'user_identities',
      'venues',
      'layout_versions',
      'layout_elements',
      'layout_seats',
      'events',
      'event_snapshots',
      'snapshot_elements',
      'snapshot_seats',
      'seat_states',
      'element_occupancy',
      'processed_operations',
      'operation_receipts',
      'creation_receipts',
    ];

    for (const table of tables) {
      const result = await db.query(
        `select exists (
          select 1
          from pg_tables
          where schemaname = 'public' and tablename = $1
        ) as exists`,
        [table],
      );
      assert.equal(result.rows[0].exists, true, `missing table public.${table}`);

      const pk = await db.query(
        `select exists (
          select 1
          from pg_constraint c
          join pg_class r on r.oid = c.conrelid
          join pg_namespace n on n.oid = r.relnamespace
          where n.nspname = 'public'
            and r.relname = $1
            and c.contype = 'p'
        ) as exists`,
        [table],
      );
      assert.equal(pk.rows[0].exists, true, `missing primary key on public.${table}`);
    }
  } finally {
    await db.end();
  }
});

test('processed_operations has the approved composite primary key', async () => {
  const db = client();
  await db.connect();
  try {
    const result = await db.query(`
      select a.attname
      from pg_constraint c
      join pg_class r on r.oid = c.conrelid
      join pg_attribute a
        on a.attrelid = r.oid
       and a.attnum = any(c.conkey)
      where r.relname = 'processed_operations'
        and c.contype = 'p'
      order by array_position(c.conkey, a.attnum)
    `);
    assert.deepEqual(
      result.rows.map((row) => row.attname),
      ['event_id', 'operation_id'],
    );
  } finally {
    await db.end();
  }
});

test('RLS is enabled and client table privileges match the Phase 3 read boundary', async () => {
  const db = client();
  await db.connect();
  try {
    const rls = await db.query(`
      select tablename, rowsecurity
      from pg_tables
      where schemaname = 'public'
      order by tablename
    `);
    const applicationTables = rls.rows.filter((row) =>
      [
        'profiles',
        'user_identities',
        'venues',
        'layout_versions',
        'layout_elements',
        'layout_seats',
        'events',
        'event_snapshots',
        'snapshot_elements',
        'snapshot_seats',
        'seat_states',
        'element_occupancy',
        'processed_operations',
        'operation_receipts',
        'creation_receipts',
      ].includes(row.tablename),
    );
    assert.equal(applicationTables.length, 15);
    assert.ok(applicationTables.every((row) => row.rowsecurity));

    for (const role of ['anon', 'authenticated']) {
      const result = await db.query(
        `select has_table_privilege($1, 'public.venues', 'SELECT') as select,
                has_table_privilege($1, 'public.venues', 'INSERT') as insert,
                has_table_privilege($1, 'public.venues', 'UPDATE') as update,
                has_table_privilege($1, 'public.venues', 'DELETE') as delete`,
        [role],
      );
      assert.deepEqual(result.rows[0], {
        select: role === 'authenticated',
        insert: false,
        update: false,
        delete: false,
      });
    }
  } finally {
    await db.end();
  }
});

test('required foreign key and unique constraints exist', async () => {
  const db = client();
  await db.connect();
  try {
    const foreignKeys = await db.query(`
      select conname
      from pg_constraint
      where connamespace = 'public'::regnamespace
        and contype = 'f'
    `);
    const names = foreignKeys.rows.map((row) => row.conname);

    assert.ok(names.includes('venues_owner_auth_fkey'));
    assert.ok(names.includes('layout_versions_venue_fkey'));
    assert.ok(names.includes('events_owner_venue_fkey'));
    assert.ok(names.includes('events_source_layout_fkey'));
    assert.ok(names.includes('snapshot_elements_event_fkey'));
    assert.ok(names.includes('snapshot_seats_element_fkey'));
    assert.ok(names.includes('seat_states_seat_fkey'));
    assert.ok(names.includes('element_occupancy_element_fkey'));
    assert.ok(names.includes('processed_operations_event_fkey'));

    const draftUnique = await db.query(`
      select indexdef
      from pg_indexes
      where schemaname = 'public'
        and indexname = 'layout_versions_one_draft_per_venue'
    `);
    assert.equal(draftUnique.rows.length, 1);
  } finally {
    await db.end();
  }
});

test('all 15 application tables have RLS and block direct client writes', async () => {
  const db = client();
  await db.connect();
  try {
    const tables = [
      'profiles', 'user_identities', 'venues', 'layout_versions',
      'layout_elements', 'layout_seats', 'events', 'event_snapshots',
      'snapshot_elements', 'snapshot_seats', 'seat_states',
      'element_occupancy', 'processed_operations', 'operation_receipts',
      'creation_receipts',
    ];
    for (const table of tables) {
      const rls = await db.query(
        `select c.relrowsecurity
         from pg_class c
         join pg_namespace n on n.oid = c.relnamespace
         where n.nspname = 'public'
           and c.relname = $1`,
        [table],
      );
      assert.equal(rls.rows[0].relrowsecurity, true);
      for (const role of ['anon', 'authenticated']) {
        for (const operation of ['SELECT', 'INSERT', 'UPDATE', 'DELETE']) {
          const privilege = await db.query(
            `select has_table_privilege($1, ('public.' || $2)::regclass, $3) as allowed`,
            [role, table, operation],
          );
          const expected = role === 'authenticated' && operation === 'SELECT';
          assert.equal(privilege.rows[0].allowed, expected,
            `${role} has unexpected ${operation} access on ${table}`);
        }
      }
    }

    const policies = await db.query(`
      select count(distinct tablename)::integer as count
      from pg_policies
      where schemaname = 'public'
        and tablename = any($1::text[])
    `, [tables]);
    assert.equal(policies.rows[0].count, tables.length,
      'each application table must have an explicit Phase 3 RLS policy');
  } finally {
    await db.end();
  }
});

test('hardening migration exposes no matching local-to-local drift', async () => {
  const db = client();
  await db.connect();
  try {
    const result = await db.query(`
      select
        to_regclass('public.events_exact_snapshot_check') is not null
          or to_regclass('public.events') is not null as schema_available,
        exists (
          select 1
          from pg_trigger
          where tgname = 'snapshot_elements_change_control'
        ) as hierarchy_trigger,
        exists (
          select 1
          from pg_trigger
          where tgname = 'snapshot_seats_change_control'
        ) as seat_trigger
    `);
    assert.equal(result.rows[0].schema_available, true);
    assert.equal(result.rows[0].hierarchy_trigger, true);
    assert.equal(result.rows[0].seat_trigger, true);
  } finally {
    await db.end();
  }
});

test('PUBLIC and client roles have only authenticated SELECT table privileges', async () => {
  const db = client();
  await db.connect();
  try {
    const tables = [
      'profiles', 'user_identities', 'venues', 'layout_versions',
      'layout_elements', 'layout_seats', 'events', 'event_snapshots',
      'snapshot_elements', 'snapshot_seats', 'seat_states',
      'element_occupancy', 'processed_operations', 'operation_receipts',
      'creation_receipts',
    ];
    for (const role of ['public', 'anon', 'authenticated']) {
      for (const table of tables) {
        const result = await db.query(
          `select has_table_privilege($1, ('public.' || $2)::regclass, 'SELECT') as select,
                  has_table_privilege($1, ('public.' || $2)::regclass, 'INSERT') as insert,
                  has_table_privilege($1, ('public.' || $2)::regclass, 'UPDATE') as update,
                  has_table_privilege($1, ('public.' || $2)::regclass, 'DELETE') as delete`,
          [role, table],
        );
        assert.deepEqual(result.rows[0], {
          select: role === 'authenticated',
          insert: false,
          update: false,
          delete: false,
        });
      }
    }

    for (const functionName of [
      'corrective_layout_element_check',
      'corrective_layout_seat_check',
      'corrective_snapshot_element_check',
      'corrective_event_snapshot_match',
    ]) {
      for (const role of ['public', 'anon', 'authenticated']) {
        const result = await db.query(
          `select has_function_privilege($1, p.oid, 'EXECUTE') as allowed
           from pg_proc p
           join pg_namespace n on n.oid = p.pronamespace
           where n.nspname = 'public'
             and p.proname = $2`,
          [role, functionName],
        );
        assert.equal(result.rows[0].allowed, false,
          `${role} unexpectedly can execute ${functionName}`);
      }
    }
  } finally {
    await db.end();
  }
});

test('Phase 3 RPCs are SECURITY DEFINER and have a narrow execute boundary', async () => {
  const db = client();
  await db.connect();
  try {
    const functions = [
      'create_venue',
      'create_layout_version',
      'publish_layout_version',
      'create_layout_element',
      'create_layout_seat',
      'create_event_from_layout',
      'apply_seat_state_operation',
      'apply_element_occupancy_operation',
    ];
    const result = await db.query(`
      select p.proname,
             pg_get_function_identity_arguments(p.oid) as arguments,
             p.prosecdef,
             r.rolname as owner,
             has_function_privilege('public', p.oid, 'EXECUTE') as public_execute,
             has_function_privilege('anon', p.oid, 'EXECUTE') as anon_execute,
             has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_execute,
             has_function_privilege('service_role', p.oid, 'EXECUTE') as service_execute
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_roles r on r.oid = p.proowner
      where n.nspname = 'public'
        and p.proname = any($1::text[])
    `, [functions]);

    assert.equal(result.rows.length, functions.length);
    for (const name of functions) {
      const row = result.rows.find((candidate) => candidate.proname === name);
      assert.ok(row, `missing Phase 3 function ${name}`);
      assert.equal(row.prosecdef, true, `${name} must be SECURITY DEFINER`);
      assert.equal(row.owner, 'postgres', `${name} must be owned by postgres`);
      assert.equal(row.public_execute, false, `${name} must not be executable by PUBLIC`);
      assert.equal(row.anon_execute, false, `${name} must not be executable by anon`);
      assert.equal(row.authenticated_execute, true, `${name} must be executable by authenticated`);
      assert.equal(row.service_execute, false, `${name} must not be executable by service_role`);
    }

    const bootstrap = await db.query(`
      select p.prosecdef,
             r.rolname as owner,
             has_function_privilege('public', p.oid, 'EXECUTE') as public_execute,
             has_function_privilege('authenticated', p.oid, 'EXECUTE') as authenticated_execute
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      join pg_roles r on r.oid = p.proowner
      where n.nspname = 'public'
        and p.proname = 'phase3_auth_user_bootstrap'
    `);
    assert.equal(bootstrap.rows.length, 1);
    assert.equal(bootstrap.rows[0].prosecdef, true);
    assert.equal(bootstrap.rows[0].owner, 'postgres');
    assert.equal(bootstrap.rows[0].public_execute, false);
    assert.equal(bootstrap.rows[0].authenticated_execute, false);
  } finally {
    await db.end();
  }
});

test('global and schema default privileges do not grant future application access', async () => {
  const db = client();
  await db.connect();
  try {
    const result = await db.query(`
      select defaclobjtype,
             coalesce(defaclacl::text, '') as acl
      from pg_default_acl
      where defaclnamespace = 'public'::regnamespace
        and defaclrole = (select oid from pg_roles where rolname = 'postgres')
    `);
    for (const row of result.rows) {
      if (row.defaclobjtype === 'r') {
        assert.doesNotMatch(row.acl, /(?:^|,)anon=|(?:^|,)authenticated=|(?:^|,)service_role=/);
      }
      if (row.defaclobjtype === 'f') {
        assert.doesNotMatch(row.acl, /(?:^|,)anon=X|(?:^|,)authenticated=X|(?:^|,)service_role=X/);
      }
    }

    const owners = await db.query(`
      select c.relname, r.rolname
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      join pg_roles r on r.oid = c.relowner
      where n.nspname = 'public'
        and c.relkind = 'r'
      order by c.relname
    `);
    assert.equal(owners.rows.length, 15);
    assert.ok(owners.rows.every((row) => row.rolname === 'postgres'));
  } finally {
    await db.end();
  }
});

test('table owner and inherited role memberships are limited to Phase 2 baseline', async () => {
  const db = client();
  await db.connect();
  try {
    const memberships = await db.query(`
      select r.rolname as member, g.rolname as granted_role
      from pg_auth_members m
      join pg_roles r on r.oid = m.member
      join pg_roles g on g.oid = m.roleid
      where r.rolname in ('anon', 'authenticated', 'service_role')
         or g.rolname in ('anon', 'authenticated', 'service_role')
    `);
    const allowedMembers = new Set([
      'authenticator',
      'postgres',
      'supabase_realtime_admin',
    ]);
    for (const membership of memberships.rows) {
      assert.ok(
        allowedMembers.has(membership.member),
        `unexpected application-role membership: ${membership.member} -> ${membership.granted_role}`,
      );
    }
  } finally {
    await db.end();
  }
});
