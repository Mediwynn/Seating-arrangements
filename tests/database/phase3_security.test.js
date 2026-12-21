import test from 'node:test';
import assert from 'node:assert/strict';
import {
  client,
  createAuthUser,
  cleanupOwner,
} from './helpers.js';

async function withTransaction(db, fn) {
  await db.query('begin');
  try {
    await fn();
  } finally {
    await db.query('rollback').catch(() => {});
  }
}

async function setAuthenticated(db, authUserId) {
  await db.query('set local role authenticated');
  await db.query(
    `select set_config('request.jwt.claim.sub', $1, true)`,
    [authUserId],
  );
}

test('Auth user bootstrap creates a profile and pseudonymous identity', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const authUserId = await createAuthUser(db, 'bootstrap');
      const profile = await db.query(
        `select auth_user_id, display_name
         from public.profiles
         where auth_user_id = $1`,
        [authUserId],
      );
      const identity = await db.query(
        `select auth_user_id, pseudonym_key
         from public.user_identities
         where auth_user_id = $1`,
        [authUserId],
      );

      assert.equal(profile.rows.length, 1);
      assert.equal(profile.rows[0].auth_user_id, authUserId);
      assert.equal(identity.rows.length, 1);
      assert.equal(identity.rows[0].auth_user_id, authUserId);
      assert.match(identity.rows[0].pseudonym_key, /^[0-9a-f]{64}$/);
    });
  } finally {
    await db.end();
  }
});

test('Phase 3 RPCs enforce ownership and idempotent occupancy outcomes', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const authUserId = await createAuthUser(db, 'rpc-owner');
      const otherAuthUserId = await createAuthUser(db, 'rpc-other');
      await setAuthenticated(db, authUserId);

      const venueResult = await db.query(
        `select * from public.create_venue($1, $2)`,
        ['RPC Venue', 'Created through the protected function'],
      );
      const venueId = venueResult.rows[0].id;

      const layoutResult = await db.query(
        `select * from public.create_layout_version($1, $2)`,
        [venueId, 'RPC Layout'],
      );
      const layoutId = layoutResult.rows[0].id;

      await db.query('reset role');
      const individual = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'individual') returning id`,
        [venueId, layoutId],
      );
      const numerical = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type, tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5) returning id`,
        [venueId, layoutId],
      );
      const seat = await db.query(
        `insert into public.layout_seats (
           venue_id, layout_version_id, element_id, label
         ) values ($1, $2, $3, 'A1') returning id`,
        [venueId, layoutId, individual.rows[0].id],
      );

      await setAuthenticated(db, authUserId);
      await db.query(
        `select * from public.publish_layout_version($1)`,
        [layoutId],
      );
      const eventResult = await db.query(
        `select * from public.create_event_from_layout($1)`,
        [layoutId],
      );
      const eventId = eventResult.rows[0].id;

      const visible = await db.query(
        `select id from public.events where id = $1`,
        [eventId],
      );
      assert.equal(visible.rows.length, 1);

      const seatState = await db.query(
        `select seat_id, version
         from public.seat_states
         where event_id = $1`,
        [eventId],
      );
      assert.equal(seatState.rows.length, 1);
      const eventSeatId = seatState.rows[0].seat_id;
      assert.equal(seatState.rows[0].version, 1);

      const numericalState = await db.query(
        `select element_id, version
         from public.element_occupancy
         where event_id = $1`,
        [eventId],
      );
      assert.equal(numericalState.rows.length, 1);
      const eventNumericalId = numericalState.rows[0].element_id;
      assert.equal(numericalState.rows[0].version, 1);

      const operationId = crypto.randomUUID();
      const applied = await db.query(
        `select public.apply_seat_state_operation(
           $1, $2, $3, 'occupied', 1
         ) as outcome`,
        [eventId, operationId, eventSeatId],
      );
      assert.equal(applied.rows[0].outcome.status, 'applied');
      assert.equal(applied.rows[0].outcome.version, 2);

      const replay = await db.query(
        `select public.apply_seat_state_operation(
           $1, $2, $3, 'available', 1
         ) as outcome`,
        [eventId, operationId, eventSeatId],
      );
      assert.equal(replay.rows[0].outcome.status, 'replayed');
      assert.equal(replay.rows[0].outcome.outcome.status, 'applied');

      const conflict = await db.query(
        `select public.apply_seat_state_operation(
           $1, $2, $3, 'available', 1
         ) as outcome`,
        [eventId, crypto.randomUUID(), eventSeatId],
      );
      assert.equal(conflict.rows[0].outcome.status, 'conflict');
      assert.equal(conflict.rows[0].outcome.current_version, 2);

      const numericalApplied = await db.query(
        `select public.apply_element_occupancy_operation(
           $1, $2, $3, 2, 1
         ) as outcome`,
        [eventId, crypto.randomUUID(), eventNumericalId],
      );
      assert.equal(numericalApplied.rows[0].outcome.status, 'applied');
      assert.equal(numericalApplied.rows[0].outcome.version, 2);

      const overCapacity = await db.query(
        `select public.apply_element_occupancy_operation(
           $1, $2, $3, 6, 2
         ) as outcome`,
        [eventId, crypto.randomUUID(), eventNumericalId],
      );
      assert.equal(overCapacity.rows[0].outcome.status, 'rejected');

      await db.query('savepoint unauthorized_rpc');
      await db.query(
        `select set_config('request.jwt.claim.sub', $1, true)`,
        [otherAuthUserId],
      );
      await assert.rejects(
        db.query(
          `select * from public.create_event_from_layout($1)`,
          [layoutId],
        ),
        (error) => error.code === '42503',
      );
      await db.query('rollback to savepoint unauthorized_rpc');

      const storedOperations = await db.query(
        `select count(*)::integer as count
         from public.processed_operations
         where event_id = $1`,
        [eventId],
      );
      assert.equal(storedOperations.rows[0].count, 4);
      assert.notEqual(seat.rows[0].id, eventSeatId);
      assert.notEqual(numerical.rows[0].id, eventNumericalId);
    });
  } finally {
    await db.end();
  }
});

test('layout editor RPCs enforce ownership and draft-only changes', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const ownerAuthUserId = await createAuthUser(db, 'layout-editor-owner');
      const otherAuthUserId = await createAuthUser(db, 'layout-editor-other');
      await setAuthenticated(db, ownerAuthUserId);

      const venue = await db.query(
        `select * from public.create_venue($1, $2)`,
        ['Layout Editor Venue', 'Created for the layout editor test'],
      );
      const layout = await db.query(
        `select * from public.create_layout_version($1, $2)`,
        [venue.rows[0].id, 'Draft layout'],
      );
      const element = await db.query(
        `select * from public.create_layout_element($1, $2, $3, $4, $5, $6)`,
        [layout.rows[0].id, 'section', 'individual', null, null, 'Main section'],
      );
      const seat = await db.query(
        `select * from public.create_layout_seat($1, $2, $3)`,
        [layout.rows[0].id, element.rows[0].id, 'A1'],
      );

      assert.equal(element.rows[0].tracking_mode, 'individual');
      assert.equal(seat.rows[0].element_id, element.rows[0].id);

      await db.query(
        `select * from public.publish_layout_version($1)`,
        [layout.rows[0].id],
      );

      await db.query('savepoint published_layout');
      await assert.rejects(
        db.query(
          `select * from public.create_layout_element($1, $2)`,
          [layout.rows[0].id, 'blocked'],
        ),
        (error) => error.code === '55000',
      );
      await db.query('rollback to savepoint published_layout');

      await db.query('savepoint unauthorized_layout');
      await db.query(
        `select set_config('request.jwt.claim.sub', $1, true)`,
        [otherAuthUserId],
      );
      await assert.rejects(
        db.query(
          `select * from public.create_layout_element($1, $2)`,
          [layout.rows[0].id, 'blocked'],
        ),
        (error) => error.code === '42503',
      );
      await db.query('rollback to savepoint unauthorized_layout');
    });
  } finally {
    await db.end();
  }
});
