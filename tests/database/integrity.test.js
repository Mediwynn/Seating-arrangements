import test from 'node:test';
import assert from 'node:assert/strict';
import { client, cleanupOwner } from './helpers.js';

async function createAuthUser(db, suffix) {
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
    [id, `phase2-${suffix}-${id}@example.test`],
  );
  return id;
}

async function createIdentityAndVenue(db, suffix) {
  const authUserId = await createAuthUser(db, suffix);
  const identityId = crypto.randomUUID();
  await db.query(
    `insert into public.user_identities (id, auth_user_id, pseudonym_key)
     values ($1, $2, $3)`,
    [identityId, authUserId, `phase2-${suffix}-${crypto.randomUUID()}`],
  );
  await db.query(
    `insert into public.profiles (auth_user_id, display_name)
     values ($1, $2)`,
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

async function createEventWithSnapshot(db, owner) {
  const layout = await db.query(
    `insert into public.layout_versions (
       venue_id, status, revision, published_at
     ) values ($1, 'published', 1, now())
     returning id`,
    [owner.venueId],
  );
  const event = await db.query(
    `insert into public.events (
       owner_auth_user_id, owner_identity_id, venue_id,
       source_layout_version_id, status
     ) values ($1, $2, $3, $4, 'draft')
     returning id`,
    [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
  );
  const snapshot = await db.query(
    `insert into public.event_snapshots (
       event_id, venue_id, source_layout_version_id,
       source_layout_revision
     ) values ($1, $2, $3, 1)
     returning snapshot_id`,
    [event.rows[0].id, owner.venueId, layout.rows[0].id],
  );
  await db.query(
    `update public.events
     set snapshot_id = $1
     where id = $2`,
    [snapshot.rows[0].snapshot_id, event.rows[0].id],
  );
  return {
    eventId: event.rows[0].id,
    layoutId: layout.rows[0].id,
    snapshotId: snapshot.rows[0].snapshot_id,
  };
}

async function withTransaction(db, fn) {
  await db.query('begin');
  try {
    await fn();
  } finally {
    await db.query('rollback').catch(() => {});
  }
}

async function assertRejectedQuery(db, query, pattern, savepoint) {
  await db.query(`savepoint ${savepoint}`);
  await assert.rejects(query(), pattern);
  await db.query(`rollback to savepoint ${savepoint}`);
}

test('draft layout publication, active pointer and published immutability', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'publish');
      const layout = await db.query(
        `insert into public.layout_versions (venue_id, status, revision, name)
         values ($1, 'draft', 1, 'Initial layout')
         returning id`,
        [owner.venueId],
      );
      const layoutId = layout.rows[0].id;

      await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type, name, tracking_mode
         )
         values ($1, $2, 'section', 'Section A', 'none')`,
        [owner.venueId, layoutId],
      );

      await db.query(
        `update public.layout_versions
         set status = 'published', published_at = now()
         where id = $1`,
        [layoutId],
      );
      await db.query(
        `update public.venues
         set active_layout_version_id = $1
         where id = $2`,
        [layoutId, owner.venueId],
      );

      await assert.rejects(
        db.query(
          `update public.layout_versions
           set name = 'Changed after publish'
           where id = $1`,
          [layoutId],
        ),
        /immutable/,
      );
    });
  } finally {
    await db.end();
  }
});

test('layout hierarchy rejects cycles and depths over 20', async () => {
  const db = client();
  let owner;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    owner = await createIdentityAndVenue(db, 'hierarchy');
    const layout = await db.query(
      `insert into public.layout_versions (venue_id, status, revision)
       values ($1, 'draft', 1)
       returning id`,
      [owner.venueId],
    );
    const layoutId = layout.rows[0].id;
    let parentId = null;
    for (let depth = 1; depth <= 21; depth += 1) {
      const result = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, parent_id, element_type, name
         )
         values ($1, $2, $3, 'level', $4)
         returning id`,
        [owner.venueId, layoutId, parentId, `Level ${depth}`],
      );
      parentId = result.rows[0].id;
    }
    const commitAttempt = db.query('commit').then(() => {
      committed = true;
    });
    await assert.rejects(commitAttempt, /depth 20|hierarchy|cycle/i);
  } finally {
    if (committed) {
      await cleanupOwner(db, owner);
    } else {
      await db.query('rollback').catch(() => {});
    }
    await db.end();
  }
});

test('layout hierarchy accepts maximum depth 20', async () => {
  const db = client();
  let owner;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    owner = await createIdentityAndVenue(db, 'hierarchy-boundary');
    const layout = await db.query(
      `insert into public.layout_versions (venue_id, status, revision)
       values ($1, 'draft', 1)
       returning id`,
      [owner.venueId],
    );
    let parentId = null;
    for (let depth = 1; depth <= 20; depth += 1) {
      const result = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, parent_id, element_type, name
         ) values ($1, $2, $3, 'level', $4)
         returning id`,
        [owner.venueId, layout.rows[0].id, parentId, `Level ${depth}`],
      );
      parentId = result.rows[0].id;
    }
    await db.query('commit');
    committed = true;
    const deepest = await db.query(
      `select depth from public.layout_elements where id = $1`,
      [parentId],
    );
    assert.equal(deepest.rows[0].depth, 20);
  } finally {
    if (committed) {
      await cleanupOwner(db, owner);
    } else {
      await db.query('rollback').catch(() => {});
    }
    await db.end();
  }
});

test('layout seats require individual-tracking elements', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'seat-target');
      const layout = await db.query(
        `insert into public.layout_versions (venue_id, status, revision)
         values ($1, 'draft', 1)
         returning id`,
        [owner.venueId],
      );
      const layoutId = layout.rows[0].id;
      const numerical = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type,
           tracking_mode, capacity
         )
         values ($1, $2, 'zone', 'numerical', 10)
         returning id`,
        [owner.venueId, layoutId],
      );

      await assert.rejects(
        db.query(
          `insert into public.layout_seats (
             venue_id, layout_version_id, element_id, label
           )
           values ($1, $2, $3, 'Seat 1')`,
          [owner.venueId, layoutId, numerical.rows[0].id],
        ),
        /individual-tracking/,
      );
    });
  } finally {
    await db.end();
  }
});

test('cross-layout reparenting recalculates source and destination depths', async () => {
  const db = client();
  let ownerA;
  let ownerB;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    ownerA = await createIdentityAndVenue(db, 'cross-layout-source');
    ownerB = await createIdentityAndVenue(db, 'cross-layout-destination');
    const sourceLayout = await db.query(
      `insert into public.layout_versions (venue_id, status, revision)
       values ($1, 'draft', 1)
       returning id`,
      [ownerA.venueId],
    );
    const destinationLayout = await db.query(
      `insert into public.layout_versions (venue_id, status, revision)
       values ($1, 'draft', 1)
       returning id`,
      [ownerB.venueId],
    );
    const sourceRoot = await db.query(
      `insert into public.layout_elements (
         venue_id, layout_version_id, element_type
       ) values ($1, $2, 'section') returning id`,
      [ownerA.venueId, sourceLayout.rows[0].id],
    );
    const sourceChild = await db.query(
      `insert into public.layout_elements (
         venue_id, layout_version_id, parent_id, element_type
       ) values ($1, $2, $3, 'section') returning id`,
      [ownerA.venueId, sourceLayout.rows[0].id, sourceRoot.rows[0].id],
    );
    const destinationRoot = await db.query(
      `insert into public.layout_elements (
         venue_id, layout_version_id, element_type
       ) values ($1, $2, 'section') returning id`,
      [ownerB.venueId, destinationLayout.rows[0].id],
    );

    await db.query(
      `update public.layout_elements
       set venue_id = $1, layout_version_id = $2, parent_id = $3
       where id = $4`,
      [
        ownerB.venueId,
        destinationLayout.rows[0].id,
        destinationRoot.rows[0].id,
        sourceChild.rows[0].id,
      ],
    );
    await db.query('commit');
    committed = true;

    const depths = await db.query(
      `select id, depth
       from public.layout_elements
       where id in ($1, $2, $3)
       order by id`,
      [
        sourceRoot.rows[0].id,
        sourceChild.rows[0].id,
        destinationRoot.rows[0].id,
      ],
    );
    assert.deepEqual(
      new Map(depths.rows.map((row) => [row.id, row.depth])),
      new Map([
        [sourceRoot.rows[0].id, 1],
        [sourceChild.rows[0].id, 2],
        [destinationRoot.rows[0].id, 1],
      ]),
    );
  } finally {
    if (!committed) {
      await db.query('rollback').catch(() => {});
    }
    if (ownerA) await cleanupOwner(db, ownerA).catch(() => {});
    if (ownerB) await cleanupOwner(db, ownerB).catch(() => {});
    await db.end();
  }
});

test('event source ownership and lifecycle transitions are protected', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'event');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         )
         values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const layoutId = layout.rows[0].id;
      await db.query(
        `update public.venues
         set active_layout_version_id = $1
         where id = $2`,
        [layoutId, owner.venueId],
      );

      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status, start_at, end_at
         )
         values ($1, $2, $3, $4, 'draft', now(), now() + interval '1 hour')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layoutId],
      );
      const eventId = event.rows[0].id;

      await db.query(
        `update public.events set status = 'open' where id = $1`,
        [eventId],
      );
      await db.query('savepoint lifecycle');
      await assert.rejects(
        db.query(
          `update public.events set status = 'draft' where id = $1`,
          [eventId],
        ),
        /draft -> open -> closed/,
      );
      await db.query('rollback to savepoint lifecycle');
      await db.query('savepoint timestamps');
      await assert.rejects(
        db.query(
          `update public.events
           set start_at = start_at + interval '1 minute'
           where id = $1`,
          [eventId],
        ),
        /timestamps/,
      );
    });
  } finally {
    await db.end();
  }
});

test('numerical occupancy rejects negative and over-capacity values', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'occupancy');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         )
         values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         )
         values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const eventId = event.rows[0].id;
      await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id, source_layout_revision
         )
         values ($1, $2, $3, 1)`,
        [eventId, owner.venueId, layout.rows[0].id],
      );
      const element = await db.query(
        `insert into public.snapshot_elements (
           event_id, element_type, tracking_mode, capacity
         )
         values ($1, 'zone', 'numerical', 3)
         returning id`,
        [eventId],
      );
      await db.query('savepoint negative_count');
      await assert.rejects(
        db.query(
          `insert into public.element_occupancy (
             event_id, element_id, occupied_count
           )
           values ($1, $2, -1)`,
          [eventId, element.rows[0].id],
        ),
      );
      await db.query('rollback to savepoint negative_count');
      await db.query('savepoint over_capacity');
      await assert.rejects(
        db.query(
          `insert into public.element_occupancy (
             event_id, element_id, occupied_count
           )
           values ($1, $2, 4)`,
          [eventId, element.rows[0].id],
        ),
        /cannot exceed element capacity/,
      );
    });
  } finally {
    await db.end();
  }
});

test('closed events reject seat and numerical occupancy changes', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'closed-occupancy');
      const event = await createEventWithSnapshot(db, owner);
      const individual = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'individual')
         returning id`,
        [event.eventId, event.snapshotId],
      );
      const seat = await db.query(
        `insert into public.snapshot_seats (
           event_id, snapshot_id, element_id, label
         ) values ($1, $2, $3, 'A1')
         returning id`,
        [event.eventId, event.snapshotId, individual.rows[0].id],
      );
      const numerical = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5)
         returning id`,
        [event.eventId, event.snapshotId],
      );
      await db.query(
        `insert into public.seat_states (event_id, seat_id, state, version)
         values ($1, $2, 'available', 1)`,
        [event.eventId, seat.rows[0].id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 0, 1)`,
        [event.eventId, numerical.rows[0].id],
      );
      await db.query(
        `update public.events set status = 'open' where id = $1`,
        [event.eventId],
      );
      await db.query(
        `update public.events set status = 'closed' where id = $1`,
        [event.eventId],
      );

      await assertRejectedQuery(
        db,
        () => db.query(
          `update public.seat_states
           set state = 'occupied', version = 2
           where event_id = $1 and seat_id = $2`,
          [event.eventId, seat.rows[0].id],
        ),
        /closed/,
        'closed_seat_update',
      );
      await assertRejectedQuery(
        db,
        () => db.query(
          `update public.element_occupancy
           set occupied_count = 1, version = 2
           where event_id = $1 and element_id = $2`,
          [event.eventId, numerical.rows[0].id],
        ),
        /closed/,
        'closed_element_update',
      );
      await assertRejectedQuery(
        db,
        () => db.query(
          `delete from public.seat_states
           where event_id = $1 and seat_id = $2`,
          [event.eventId, seat.rows[0].id],
        ),
        /closed/,
        'closed_seat_delete',
      );
      await assertRejectedQuery(
        db,
        () => db.query(
          `delete from public.element_occupancy
           where event_id = $1 and element_id = $2`,
          [event.eventId, numerical.rows[0].id],
        ),
        /closed/,
        'closed_element_delete',
      );
      await db.query(`delete from public.events where id = $1`, [event.eventId]);
    });
  } finally {
    await db.end();
  }
});

test('event closure serializes against concurrent occupancy updates', async () => {
  const setup = client();
  const closer = client();
  const occupancy = client();
  let owner;
  let committed = false;
  await Promise.all([setup.connect(), closer.connect(), occupancy.connect()]);
  try {
    await setup.query('begin');
    owner = await createIdentityAndVenue(setup, 'closure-concurrency');
    const event = await createEventWithSnapshot(setup, owner);
    const element = await setup.query(
      `insert into public.snapshot_elements (
         event_id, snapshot_id, element_type, tracking_mode
       ) values ($1, $2, 'section', 'individual') returning id`,
      [event.eventId, event.snapshotId],
    );
    const seat = await setup.query(
      `insert into public.snapshot_seats (
         event_id, snapshot_id, element_id, label
       ) values ($1, $2, $3, 'A1') returning id`,
      [event.eventId, event.snapshotId, element.rows[0].id],
    );
    await setup.query('commit');
    committed = true;

    await closer.query('begin');
    await closer.query(
      `update public.events set status = 'open' where id = $1`,
      [event.eventId],
    );
    await closer.query(
      `update public.events set status = 'closed' where id = $1`,
      [event.eventId],
    );

    await occupancy.query('begin');
    const occupancyAttempt = occupancy.query(
      `insert into public.seat_states (event_id, seat_id, state)
       values ($1, $2, 'occupied')`,
      [event.eventId, seat.rows[0].id],
    );
    await new Promise((resolve) => setTimeout(resolve, 50));
    await closer.query('commit');
    await assert.rejects(occupancyAttempt, /closed/);
    await occupancy.query('rollback').catch(() => {});
  } finally {
    await closer.end();
    await occupancy.end();
    if (committed && owner) await cleanupOwner(setup, owner).catch(() => {});
    await setup.end();
  }
});

test('occupancy updates must advance their version exactly once', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'occupancy-version');
      const event = await createEventWithSnapshot(db, owner);
      const numerical = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5)
         returning id`,
        [event.eventId, event.snapshotId],
      );
      const individual = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'individual') returning id`,
        [event.eventId, event.snapshotId],
      );
      const seat = await db.query(
        `insert into public.snapshot_seats (
           event_id, snapshot_id, element_id, label
         ) values ($1, $2, $3, 'A1') returning id`,
        [event.eventId, event.snapshotId, individual.rows[0].id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 0, 1)`,
        [event.eventId, numerical.rows[0].id],
      );
      await db.query(
        `insert into public.seat_states (event_id, seat_id, state, version)
         values ($1, $2, 'available', 1)`,
        [event.eventId, seat.rows[0].id],
      );
      await db.query(
        `update public.element_occupancy
         set occupied_count = 1, version = 2
         where event_id = $1 and element_id = $2`,
        [event.eventId, numerical.rows[0].id],
      );
      await db.query('savepoint stale_version');
      await assert.rejects(
        db.query(
          `update public.element_occupancy
           set occupied_count = 2, version = 2
           where event_id = $1 and element_id = $2`,
          [event.eventId, numerical.rows[0].id],
        ),
        /version/,
      );
      await db.query('rollback to savepoint stale_version');

      await db.query(
        `update public.seat_states
         set state = 'occupied', version = 2
         where event_id = $1 and seat_id = $2`,
        [event.eventId, seat.rows[0].id],
      );
      await db.query('savepoint stale_seat_version');
      await assert.rejects(
        db.query(
          `update public.seat_states
           set state = 'available', version = 2
           where event_id = $1 and seat_id = $2`,
          [event.eventId, seat.rows[0].id],
        ),
        /version/,
      );
      await db.query('rollback to savepoint stale_seat_version');
    });
  } finally {
    await db.end();
  }
});

test('venue deletion is restricted while events exist', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'deletion');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         )
         values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         )
         values ($1, $2, $3, $4, 'draft')`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      await assert.rejects(
        db.query(`delete from public.venues where id = $1`, [owner.venueId]),
        /violates foreign key constraint/,
      );
    });
  } finally {
    await db.end();
  }
});

test('creation and deletion receipts survive resource deletion', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'receipts');
      const resourceId = crypto.randomUUID();
      await db.query(
        `insert into public.creation_receipts (
           actor_auth_user_id, operation_id, resource_kind,
           resource_id, request_payload_hash, state
         )
         values ($1, $2, 'venue', $3, $4, 'deleted')`,
        [
          owner.authUserId,
          crypto.randomUUID(),
          resourceId,
          'a'.repeat(64),
        ],
      );
      await db.query(
        `insert into public.operation_receipts (
           actor_auth_user_id, actor_identity_id, operation_id,
           operation_type, resource_kind, resource_id,
           request_payload_hash, outcome
         )
         values ($1, $2, $3, 'delete', 'venue', $4, $5, '{}'::jsonb)`,
        [
          owner.authUserId,
          owner.identityId,
          crypto.randomUUID(),
          owner.venueId,
          'b'.repeat(64),
        ],
      );
      await db.query(`delete from public.venues where id = $1`, [owner.venueId]);
      const creationCount = await db.query(
        `select count(*)::integer as count
         from public.creation_receipts
         where actor_auth_user_id = $1`,
        [owner.authUserId],
      );
      const receiptCount = await db.query(
        `select count(*)::integer as count
         from public.operation_receipts
         where actor_auth_user_id = $1`,
        [owner.authUserId],
      );
      assert.equal(creationCount.rows[0].count, 1);
      assert.equal(receiptCount.rows[0].count, 1);
    });
  } finally {
    await db.end();
  }
});

test('snapshot structure is immutable after event opens', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'snapshot');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         )
         values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         )
         values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const eventId = event.rows[0].id;
      await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id, source_layout_revision
         )
         values ($1, $2, $3, 1)`,
        [eventId, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set status = 'open' where id = $1`,
        [eventId],
      );
      await assert.rejects(
        db.query(
          `insert into public.snapshot_elements (
             event_id, element_type, tracking_mode
           )
           values ($1, 'section', 'none')`,
          [eventId],
        ),
        /snapshot structure/,
      );
    });
  } finally {
    await db.end();
  }
});

test('event deletion cascades snapshot and occupancy records', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'event-cascade');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         )
         values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         )
         values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const eventId = event.rows[0].id;
      await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id, source_layout_revision
         )
         values ($1, $2, $3, 1)`,
        [eventId, owner.venueId, layout.rows[0].id],
      );
      const individual = await db.query(
        `insert into public.snapshot_elements (
           event_id, element_type, tracking_mode
         )
         values ($1, 'section', 'individual')
         returning id`,
        [eventId],
      );
      const numerical = await db.query(
        `insert into public.snapshot_elements (
           event_id, element_type, tracking_mode, capacity
         )
         values ($1, 'zone', 'numerical', 5)
         returning id`,
        [eventId],
      );
      const seat = await db.query(
        `insert into public.snapshot_seats (
           event_id, element_id, label
         )
         values ($1, $2, 'A1')
         returning id`,
        [eventId, individual.rows[0].id],
      );
      await db.query(
        `insert into public.seat_states (event_id, seat_id, state)
         values ($1, $2, 'occupied')`,
        [eventId, seat.rows[0].id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count
         )
         values ($1, $2, 2)`,
        [eventId, numerical.rows[0].id],
      );
      await db.query(
        `insert into public.processed_operations (
           event_id, operation_id, actor_identity_id, operation_type,
           target_kind, target_id, request_payload, outcome, state, processed_at
         )
         values ($1, $2, $3, 'seat-state-update', 'seat', $4,
                 '{}'::jsonb, '{"status":"applied"}'::jsonb, 'succeeded', now())`,
        [
          eventId,
          crypto.randomUUID(),
          owner.identityId,
          seat.rows[0].id,
        ],
      );

      await db.query(`delete from public.events where id = $1`, [eventId]);
      for (const table of [
        'event_snapshots',
        'snapshot_elements',
        'snapshot_seats',
        'seat_states',
        'element_occupancy',
        'processed_operations',
      ]) {
        const result = await db.query(
          `select count(*)::integer as count
           from public.${table}
           where event_id = $1`,
          [eventId],
        );
        assert.equal(result.rows[0].count, 0, `${table} should cascade`);
      }
    });
  } finally {
    await db.end();
  }
});

test('a processing operation cannot commit unfinished', async () => {
  const db = client();
  let owner;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    owner = await createIdentityAndVenue(db, 'processed');
    const layout = await db.query(
      `insert into public.layout_versions (
         venue_id, status, revision, published_at
       )
       values ($1, 'published', 1, now())
       returning id`,
      [owner.venueId],
    );
    const event = await db.query(
      `insert into public.events (
         owner_auth_user_id, owner_identity_id, venue_id,
         source_layout_version_id, status
       )
       values ($1, $2, $3, $4, 'draft')
       returning id`,
      [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
    );
    await db.query(
      `insert into public.event_snapshots (
         event_id, venue_id, source_layout_version_id,
         source_layout_revision
       ) values ($1, $2, $3, 1)`,
      [event.rows[0].id, owner.venueId, layout.rows[0].id],
    );
    const snapshot = await db.query(
      `select snapshot_id
       from public.event_snapshots
       where event_id = $1`,
      [event.rows[0].id],
    );
    await db.query(
      `update public.events set snapshot_id = $1 where id = $2`,
      [snapshot.rows[0].snapshot_id, event.rows[0].id],
    );
    await db.query(
      `insert into public.processed_operations (
         event_id, operation_id, actor_identity_id, operation_type,
         target_kind, target_id, request_payload, state
       )
       values ($1, $2, $3, 'test', 'seat', null,
               '{}'::jsonb, 'processing')`,
      [event.rows[0].id, crypto.randomUUID(), owner.identityId],
    );
    const commitAttempt = db.query('commit').then(() => {
      committed = true;
    });
    await assert.rejects(commitAttempt, /processing|snapshot|outcome|timestamp/i);
  } finally {
    if (committed) {
      await cleanupOwner(db, owner);
    } else {
      await db.query('rollback').catch(() => {});
    }
    await db.end();
  }
});

test('duplicate operation IDs preserve stored final outcomes', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'operation-replay');
      const event = await createEventWithSnapshot(db, owner);
      const operationId = crypto.randomUUID();
      const outcome = { state: 'accepted', version: 3 };
      await db.query(
        `insert into public.processed_operations (
           event_id, operation_id, actor_identity_id, operation_type,
           target_kind, target_id, request_payload, outcome, state, processed_at
         ) values ($1, $2, $3, 'seat-update', 'seat', null,
                   '{}'::jsonb, $4::jsonb, 'succeeded', now())`,
        [event.eventId, operationId, owner.identityId, JSON.stringify(outcome)],
      );

      await db.query('savepoint duplicate_operation');
      await assert.rejects(
        db.query(
          `insert into public.processed_operations (
             event_id, operation_id, actor_identity_id, operation_type,
             target_kind, target_id, request_payload, outcome, state, processed_at
           ) values ($1, $2, $3, 'seat-update', 'seat', null,
                     '{}'::jsonb, '{"state":"different"}'::jsonb,
                     'succeeded', now())`,
          [event.eventId, operationId, owner.identityId],
        ),
        /duplicate key|unique|primary key/i,
      );
      await db.query('rollback to savepoint duplicate_operation');

      await assert.rejects(
        db.query(
          `update public.processed_operations
           set outcome = '{"state":"changed"}'::jsonb
           where event_id = $1 and operation_id = $2`,
          [event.eventId, operationId],
        ),
        /immutable/,
      );
      await db.query('rollback to savepoint duplicate_operation').catch(() => {});

      const replay = await db.query(
        `select state, outcome
         from public.processed_operations
         where event_id = $1 and operation_id = $2`,
        [event.eventId, operationId],
      );
      assert.equal(replay.rows[0].state, 'succeeded');
      assert.deepEqual(replay.rows[0].outcome, outcome);
    });
  } finally {
    await db.end();
  }
});

test('concurrent operation reservations allow only one owner', async () => {
  const setup = client();
  const first = client();
  const second = client();
  let owner;
  let setupCommitted = false;
  await Promise.all([setup.connect(), first.connect(), second.connect()]);
  try {
    await setup.query('begin');
    owner = await createIdentityAndVenue(setup, 'operation-concurrency');
    const event = await createEventWithSnapshot(setup, owner);
    await setup.query('commit');
    setupCommitted = true;

    const operationId = crypto.randomUUID();
    await first.query('begin');
    await first.query(
      `insert into public.processed_operations (
         event_id, operation_id, actor_identity_id, operation_type,
         target_kind, target_id, request_payload, state
       ) values ($1, $2, $3, 'seat-update', 'seat', null,
                 '{}'::jsonb, 'processing')`,
      [event.eventId, operationId, owner.identityId],
    );

    await second.query('begin');
    const competingReservation = assert.rejects(
      second.query(
        `insert into public.processed_operations (
           event_id, operation_id, actor_identity_id, operation_type,
           target_kind, target_id, request_payload, state
         ) values ($1, $2, $3, 'seat-update', 'seat', null,
                   '{}'::jsonb, 'processing')`,
        [event.eventId, operationId, owner.identityId],
      ),
      /duplicate key|unique|primary key/i,
    );
    await new Promise((resolve) => setTimeout(resolve, 50));

    await first.query(
      `update public.processed_operations
       set state = 'succeeded', outcome = '{"accepted":true}'::jsonb,
           processed_at = now()
       where event_id = $1 and operation_id = $2`,
      [event.eventId, operationId],
    );
    await first.query('commit');
    await competingReservation;
    await second.query('rollback').catch(() => {});
  } finally {
    await first.query('rollback').catch(() => {});
    await second.query('rollback').catch(() => {});
    await first.end();
    await second.end();
    if (setupCommitted && owner) await cleanupOwner(setup, owner).catch(() => {});
    await setup.end();
  }
});

test('account deletion is blocked while an owned venue exists', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'account');
      await assert.rejects(
        db.query(`delete from auth.users where id = $1`, [owner.authUserId]),
        /violates foreign key constraint/,
      );
    });
  } finally {
    await db.end();
  }
});

test('an event without a snapshot is rejected at commit', async () => {
  const db = client();
  let owner;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    owner = await createIdentityAndVenue(db, 'missing-snapshot');
    const layout = await db.query(
      `insert into public.layout_versions (
         venue_id, status, revision, published_at
       ) values ($1, 'published', 1, now())
       returning id`,
      [owner.venueId],
    );
    await db.query(
      `insert into public.events (
         owner_auth_user_id, owner_identity_id, venue_id,
         source_layout_version_id, status
       ) values ($1, $2, $3, $4, 'draft')`,
      [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
    );
    const commitAttempt = db.query('commit').then(() => {
      committed = true;
    });
    await assert.rejects(commitAttempt, /exactly one snapshot|snapshot/);
  } finally {
    if (committed) {
      await cleanupOwner(db, owner);
    } else {
      await db.query('rollback').catch(() => {});
    }
    await db.end();
  }
});

test('valid event and snapshot creation succeeds atomically', async () => {
  const db = client();
  let owner;
  let committed = false;
  await db.connect();
  try {
    await db.query('begin');
    owner = await createIdentityAndVenue(db, 'snapshot-atomic');
    const layout = await db.query(
      `insert into public.layout_versions (
         venue_id, status, revision, published_at
       ) values ($1, 'published', 1, now())
       returning id`,
      [owner.venueId],
    );
    const event = await db.query(
      `insert into public.events (
         owner_auth_user_id, owner_identity_id, venue_id,
         source_layout_version_id, status
       ) values ($1, $2, $3, $4, 'draft')
       returning id`,
      [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
    );
    const snapshot = await db.query(
      `insert into public.event_snapshots (
         event_id, venue_id, source_layout_version_id,
         source_layout_revision
       ) values ($1, $2, $3, 1)
       returning snapshot_id`,
      [event.rows[0].id, owner.venueId, layout.rows[0].id],
    );
    await db.query(
      `update public.events
       set snapshot_id = $1
       where id = $2`,
      [snapshot.rows[0].snapshot_id, event.rows[0].id],
    );
    const linkedSnapshot = await db.query(
      `select snapshot_id
       from public.events
       where id = $1`,
      [event.rows[0].id],
    );
    assert.equal(
      linkedSnapshot.rows[0].snapshot_id,
      snapshot.rows[0].snapshot_id,
    );
    await db.query('commit');
    committed = true;
  } finally {
    if (committed) {
      await cleanupOwner(db, owner);
    } else {
      await db.query('rollback').catch(() => {});
    }
    await db.end();
  }
});

test('layout hierarchy rejects direct, indirect and depth violations', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'hierarchy-cases');
      const layout = await db.query(
        `insert into public.layout_versions (venue_id, status, revision)
         values ($1, 'draft', 1)
         returning id`,
        [owner.venueId],
      );
      const first = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type
         ) values ($1, $2, 'section')
         returning id`,
        [owner.venueId, layout.rows[0].id],
      );
      await db.query('savepoint self_parent');
      await assert.rejects(
        db.query(
          `update public.layout_elements
           set parent_id = $1
           where id = $1`,
          [first.rows[0].id],
        ),
        /own parent|cycle/,
      );
      await db.query('rollback to savepoint self_parent');

      const second = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, parent_id, element_type
         ) values ($1, $2, $3, 'area')
         returning id`,
        [owner.venueId, layout.rows[0].id, first.rows[0].id],
      );
      await db.query('savepoint indirect_cycle');
      await assert.rejects(
        db.query(
          `update public.layout_elements
           set parent_id = $1
           where id = $2`,
          [second.rows[0].id, first.rows[0].id],
        ),
        /cycle|hierarchy/,
      );
      await db.query('rollback to savepoint indirect_cycle');
    });
  } finally {
    await db.end();
  }
});

test('tracked layout and snapshot elements reject invalid tracked placement', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'tracked-placement');
      const layout = await db.query(
        `insert into public.layout_versions (venue_id, status, revision)
         values ($1, 'draft', 1)
         returning id`,
        [owner.venueId],
      );
      const tracked = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type, tracking_mode
         ) values ($1, $2, 'zone', 'individual')
         returning id`,
        [owner.venueId, layout.rows[0].id],
      );
      await assert.rejects(
        db.query(
          `insert into public.layout_elements (
             venue_id, layout_version_id, parent_id,
             element_type, tracking_mode, capacity
           ) values ($1, $2, $3, 'seat-zone', 'numerical', 10)`,
          [owner.venueId, layout.rows[0].id, tracked.rows[0].id],
        ),
        /tracked|descendant|beneath/,
      );
    });
  } finally {
    await db.end();
  }
});

test('capacity reduction and removal of occupied snapshot structures are rejected', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'occupancy-hardening');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set snapshot_id = $1 where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );
      const element = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5)
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 3, 2)`,
        [event.rows[0].id, element.rows[0].id],
      );
      await db.query('savepoint capacity');
      await assert.rejects(
        db.query(
          `update public.snapshot_elements
           set capacity = 2
           where id = $1`,
          [element.rows[0].id],
        ),
        /capacity|occupied/,
      );
      await db.query('rollback to savepoint capacity');
      await assert.rejects(
        db.query(
          `delete from public.snapshot_elements where id = $1`,
          [element.rows[0].id],
        ),
        /occupancy|history|remove/,
      );
    });
  } finally {
    await db.end();
  }
});

test('authenticated role cannot directly read or modify application tables', async () => {
  const db = client();
  await db.connect();
  try {
    await db.query('begin');
    const userA = await createAuthUser(db, 'security-a');
    const userB = await createAuthUser(db, 'security-b');
    await db.query('set local role authenticated');
    for (const authUserId of [userA, userB]) {
      await db.query(
        `select set_config('request.jwt.claim.sub', $1, true)`,
        [authUserId],
      );
      await db.query('savepoint read_attempt');
      await assert.rejects(
        db.query('select * from public.venues'),
        /permission denied/,
      );
      await db.query('rollback to savepoint read_attempt');
      await db.query('savepoint insert_attempt');
      await assert.rejects(
        db.query(
          `insert into public.venues (
             owner_auth_user_id, owner_identity_id, name
           ) values (gen_random_uuid(), gen_random_uuid(), 'Blocked')`,
        ),
        /permission denied/,
      );
      await db.query('rollback to savepoint insert_attempt');
    }
    await db.query('rollback');
  } finally {
    await db.end();
  }
});

test('master layout element reassignment rejects published destinations', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'element-reassign');
      const draft = await db.query(
        `insert into public.layout_versions (venue_id, status, revision)
         values ($1, 'draft', 1)
         returning id`,
        [owner.venueId],
      );
      const published = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const element = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type
         ) values ($1, $2, 'section')
         returning id`,
        [owner.venueId, draft.rows[0].id],
      );
      await db.query('savepoint element_reassign');
      await assert.rejects(
        db.query(
          `update public.layout_elements
           set layout_version_id = $1
           where id = $2`,
          [published.rows[0].id, element.rows[0].id],
        ),
        /published|draft/,
      );
      await db.query('rollback to savepoint element_reassign');
    });
  } finally {
    await db.end();
  }
});

test('master layout seat reassignment rejects published destinations', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'seat-reassign');
      const draft = await db.query(
        `insert into public.layout_versions (venue_id, status, revision)
         values ($1, 'draft', 1)
         returning id`,
        [owner.venueId],
      );
      const published = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const element = await db.query(
        `insert into public.layout_elements (
           venue_id, layout_version_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'individual')
         returning id`,
        [owner.venueId, draft.rows[0].id],
      );
      const seat = await db.query(
        `insert into public.layout_seats (
           venue_id, layout_version_id, element_id, label
         ) values ($1, $2, $3, 'A1')
         returning id`,
        [owner.venueId, draft.rows[0].id, element.rows[0].id],
      );
      await db.query('savepoint seat_reassign');
      await assert.rejects(
        db.query(
          `update public.layout_seats
           set layout_version_id = $1
           where id = $2`,
          [published.rows[0].id, seat.rows[0].id],
        ),
        /published|draft/,
      );
      await db.query('rollback to savepoint seat_reassign');
    });
  } finally {
    await db.end();
  }
});

test('event snapshot reference rejects NULL, wrong and duplicate references', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'snapshot-refs');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id, snapshot_id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events
         set snapshot_id = $1
         where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );

      await db.query('savepoint null_snapshot');
      await assert.rejects(
        db.query(
          `update public.events set snapshot_id = null where id = $1`,
          [event.rows[0].id],
        ),
        /not-null|null|snapshot/,
      );
      await db.query('rollback to savepoint null_snapshot');

      await db.query('savepoint wrong_snapshot');
      await assert.rejects(
        db.query(
          `update public.events set snapshot_id = gen_random_uuid() where id = $1`,
          [event.rows[0].id],
        ),
        /exactly one|matching|snapshot/,
      );
      await db.query('rollback to savepoint wrong_snapshot');

      await assert.rejects(
        db.query(
          `insert into public.event_snapshots (
             event_id, venue_id, source_layout_version_id,
             source_layout_revision
           ) values ($1, $2, $3, 1)`,
          [event.rows[0].id, owner.venueId, layout.rows[0].id],
        ),
        /duplicate|unique|snapshot/,
      );
    });
  } finally {
    await db.end();
  }
});

test('historical and zero-current occupancy block tracking-mode changes', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'tracking-history');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set snapshot_id = $1 where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );
      const element = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type,
           tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5)
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 0, 3)`,
        [event.rows[0].id, element.rows[0].id],
      );
      await db.query('savepoint tracking_history');
      await assert.rejects(
        db.query(
          `update public.snapshot_elements
           set tracking_mode = 'none', capacity = null
           where id = $1`,
          [element.rows[0].id],
        ),
        /occupancy|history|tracking/,
      );
      await db.query('rollback to savepoint tracking_history');
    });
  } finally {
    await db.end();
  }
});

test('seat and numerical element removal with occupancy history is rejected', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'removal-history');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set snapshot_id = $1 where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );
      const element = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'individual')
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id],
      );
      const seat = await db.query(
        `insert into public.snapshot_seats (
           event_id, snapshot_id, element_id, label
         ) values ($1, $2, $3, 'A1')
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id, element.rows[0].id],
      );
      await db.query(
        `insert into public.seat_states (
           event_id, seat_id, state, version
         ) values ($1, $2, 'available', 2)`,
        [event.rows[0].id, seat.rows[0].id],
      );
      await db.query('savepoint seat_removal');
      await assert.rejects(
        db.query(`delete from public.snapshot_seats where id = $1`, [seat.rows[0].id]),
        /occupancy|history/,
      );
      await db.query('rollback to savepoint seat_removal');
    });
  } finally {
    await db.end();
  }
});

test('removing a numerical element with occupancy history is rejected', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'numerical-removal');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set snapshot_id = $1 where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );
      const element = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type,
           tracking_mode, capacity
         ) values ($1, $2, 'zone', 'numerical', 5)
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 1, 2)`,
        [event.rows[0].id, element.rows[0].id],
      );
      await assert.rejects(
        db.query(
          `delete from public.snapshot_elements where id = $1`,
          [element.rows[0].id],
        ),
        /occupancy|history/,
      );
    });
  } finally {
    await db.end();
  }
});

test('removing a parent containing occupied descendants is rejected', async () => {
  const db = client();
  await db.connect();
  try {
    await withTransaction(db, async () => {
      const owner = await createIdentityAndVenue(db, 'parent-removal');
      const layout = await db.query(
        `insert into public.layout_versions (
           venue_id, status, revision, published_at
         ) values ($1, 'published', 1, now())
         returning id`,
        [owner.venueId],
      );
      const event = await db.query(
        `insert into public.events (
           owner_auth_user_id, owner_identity_id, venue_id,
           source_layout_version_id, status
         ) values ($1, $2, $3, $4, 'draft')
         returning id`,
        [owner.authUserId, owner.identityId, owner.venueId, layout.rows[0].id],
      );
      const snapshot = await db.query(
        `insert into public.event_snapshots (
           event_id, venue_id, source_layout_version_id,
           source_layout_revision
         ) values ($1, $2, $3, 1)
         returning snapshot_id`,
        [event.rows[0].id, owner.venueId, layout.rows[0].id],
      );
      await db.query(
        `update public.events set snapshot_id = $1 where id = $2`,
        [snapshot.rows[0].snapshot_id, event.rows[0].id],
      );
      const parent = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, element_type, tracking_mode
         ) values ($1, $2, 'section', 'none')
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id],
      );
      const numerical = await db.query(
        `insert into public.snapshot_elements (
           event_id, snapshot_id, parent_id, element_type,
           tracking_mode, capacity
         ) values ($1, $2, $3, 'zone', 'numerical', 5)
         returning id`,
        [event.rows[0].id, snapshot.rows[0].snapshot_id, parent.rows[0].id],
      );
      await db.query(
        `insert into public.element_occupancy (
           event_id, element_id, occupied_count, version
         ) values ($1, $2, 1, 2)`,
        [event.rows[0].id, numerical.rows[0].id],
      );
      await assert.rejects(
        db.query(
          `delete from public.snapshot_elements where id = $1`,
          [parent.rows[0].id],
        ),
        /occupancy|history|descendant/,
      );
    });
  } finally {
    await db.end();
  }
});

test('overlapping hierarchy transactions consistently reject an indirect cycle', async () => {
  const db1 = client();
  const db2 = client();
  let setup;
  let owner;
  await Promise.all([db1.connect(), db2.connect()]);
  try {
    setup = client();
    await setup.connect();
    owner = await createIdentityAndVenue(setup, 'overlap-hierarchy');
    const layout = await setup.query(
      `insert into public.layout_versions (venue_id, status, revision)
       values ($1, 'draft', 1)
       returning id`,
      [owner.venueId],
    );
    const a = await setup.query(
      `insert into public.layout_elements (
         venue_id, layout_version_id, element_type
       ) values ($1, $2, 'section')
       returning id`,
      [owner.venueId, layout.rows[0].id],
    );
    const b = await setup.query(
      `insert into public.layout_elements (
         venue_id, layout_version_id, element_type
       ) values ($1, $2, 'section')
       returning id`,
      [owner.venueId, layout.rows[0].id],
    );
    await db1.query('begin');
    await db2.query('begin');
    const update1 = db1.query(
      `update public.layout_elements set parent_id = $1 where id = $2`,
      [a.rows[0].id, b.rows[0].id],
    );
    await update1;
    await new Promise((resolve) => setTimeout(resolve, 50));
    const update2 = db2.query(
      `update public.layout_elements set parent_id = $1 where id = $2`,
      [b.rows[0].id, a.rows[0].id],
    );
    await db1.query('commit');
    await assert.rejects(update2, /cycle|hierarchy/);
    await db2.query('rollback').catch(() => {});
  } finally {
    await db1.end();
    await db2.end();
    if (setup) {
      if (owner) {
        await cleanupOwner(setup, owner).catch(() => {});
      }
      await setup.end();
    }
  }
});
