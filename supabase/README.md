# Supabase

This directory holds the local configuration for your Supabase project, along with the migrations, functions, and seed data you add over time. Commit it to version control, but leave out local CLI state such as `.temp/` and any file with secrets, like `functions/.env`.

Run `supabase --help` to see what the CLI can do, or read the [local development guide](https://supabase.com/docs/guides/local-development).

[Supabase](https://supabase.com) is an open source Postgres development platform.

## Phase 2 database schema

Phase 2 establishes database structure and integrity only. It does not create
application authentication workflows, protected RPCs, permissive RLS policies,
or client write grants.

### Identity and ownership

- `profiles` links a profile to `auth.users`; Auth deletion cascades the profile.
- `user_identities` contains pseudonymous identity records. `auth_user_id` is
  unique and nullable, and `ON DELETE SET NULL` disconnects the identity from
  Auth without deleting historical attribution.
- Venues and events keep both an Auth owner and a pseudonymous identity. Auth
  deletion is restricted while owned venues or events exist.
- The Auth bootstrap trigger that creates profile and identity together is
  deferred to Phase 3, because it requires tightly controlled trigger/Security
  Definer ownership. The database schema enforces the identity relationship,
  uniqueness and foreign keys now.

### Venues and layouts

- `venues` owns one active published layout at most.
- `layout_versions` belongs to one venue and supports `draft` or `published`
  status. At most one draft exists per venue.
- `layout_elements` and `layout_seats` form the master venue layout hierarchy.
- Layout elements support `none`, `individual`, and `numerical` tracking.
  Numerical elements have a positive capacity; individual elements may contain
  seats. Tracked elements cannot contain tracked descendants.
- Hierarchy depth is limited to 20 and cycles, invalid parents and parent
  cross-version relationships are rejected by constraints and triggers.
- Published layout versions and their structural records are immutable. The
  active venue pointer must reference a published version belonging to the same
  venue.

### Events and snapshots

- `events` belongs to an owner and a source venue, and references a published
  source layout version. The source venue and event owner must match.
- Events support only `draft`, `open`, and `closed`, with the lifecycle
  `draft -> open -> closed`.
- Event timestamps can change only in `draft`.
- `event_snapshots`, `snapshot_elements`, and `snapshot_seats` are independent
  event copies. Snapshot structure can change only while its event is in
  `draft`; deletion of an event also deletes the snapshot through cascade.

### Occupancy

- `seat_states` stores versioned individual-seat states.
- `element_occupancy` stores versioned numerical occupancy. Occupancy cannot
  be negative or exceed the snapshot element's positive capacity.
- Both structures use composite event-target relationships so occupancy cannot
  point outside the event snapshot.

### Idempotency and receipts

- `processed_operations` uses primary key `(event_id, operation_id)`. Target
  foreign keys are intentionally absent, so records survive target removal.
  The deferred final-state trigger prevents an unfinished operation from
  committing.
- `operation_receipts` durably preserves successful deletion outcomes. It has
  no Auth foreign key and survives Auth deletion.
- `creation_receipts` uses `(actor_auth_user_id, resource_kind, operation_id)`
  as a durable creation tombstone. It has no resource or Auth foreign key and
  survives resource and account deletion.

### Deletion behaviour

- Venue deletion is restricted while events reference the venue.
- Event deletion cascades snapshots, snapshot structure, occupancy, and
  processed operations.
- Layout versions and master layout records cascade when a venue is deleted
  only after no event references that venue.
- Auth deletion cascades profiles and sets identity `auth_user_id` to NULL.
  It is restricted while owned venues or events exist.
- Receipts and creation tombstones survive resource and Auth deletion.

### Security boundary

RLS is enabled on every application table. No permissive RLS policies, table
grants, SECURITY DEFINER application functions, or RPC execution grants exist
in Phase 2. Direct client writes must remain unavailable until Phase 3.

### Phase 2 corrective hardening

The corrective migrations after `20261218130000` add:

- Composite snapshot identity and event/snapshot source consistency.
- Direct recursive master-layout and snapshot hierarchy validation.
- Consistent venue/layout and event row locking for hierarchy mutations.
- Snapshot structural and source metadata immutability.
- Occupancy-aware snapshot tracking-mode and removal protections.
- Automatic snapshot identity derivation for snapshot structural inserts.
- Explicit event exact-one-snapshot validation.
- Default table/function privilege revocation for future application objects.

No corrective migration deletes existing records. It validates existing data
and stops if a record conflicts with the protected relationship.

### Final integrity corrections

- Layout elements and seats validate both source and destination layout status.
- Reparenting recalculates every affected descendant depth and rejects depth above 20.
- Events require exactly one matching snapshot and a non-NULL snapshot reference.
- Snapshot structural and occupancy-history removals are protected.
- Database default privileges owned by `postgres` revoke future client table/function access.
- Supabase-owned `supabase_admin` default ACL entries remain platform configuration.
  They do not grant direct privileges to existing application tables and are
  audited separately from PostgreSQL object privileges.

The final safety migration `20261218130800_phase2_final_safety_corrections.sql`
adds canonical lock ordering for layout and snapshot mutations, recalculates
both sides of a cross-layout move, blocks occupancy changes after event
closure, requires occupancy versions to advance one step at a time, and keeps
completed operation identity and outcomes immutable. The local test harness
accepts only the PostgreSQL service configured in `config.jsonc` at port 54322.

## Phase 3 handoff

Phase 2 intentionally leaves owner-scoped RLS policies, authenticated RPCs,
SECURITY DEFINER ownership, and application-level actor authorization for Phase
3. The database tables and integrity triggers are in place, and direct client
table privileges remain revoked until those policies and RPCs are reviewed.
