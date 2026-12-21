# Supabase

This directory holds the local configuration for your Supabase project, along with the migrations, functions, and seed data you add over time. Commit it to version control, but leave out local CLI state such as `.temp/` and any file with secrets, like `functions/.env`.

Run `supabase --help` to see what the CLI can do, or read the [local development guide](https://supabase.com/docs/guides/local-development).

[Supabase](https://supabase.com) is an open source Postgres development platform.

## Phase 2 database schema and integrity

Phase 2 establishes database structure and integrity. Phase 3 adds the secure
client access boundary described below.

### Identity and ownership

- `profiles` links a profile to `auth.users`; Auth deletion cascades the profile.
- `user_identities` contains pseudonymous identity records. `auth_user_id` is
  unique and nullable, and `ON DELETE SET NULL` disconnects the identity from
  Auth without deleting historical attribution.
- Venues and events keep both an Auth owner and a pseudonymous identity. Auth
  deletion is restricted while owned venues or events exist.
- Phase 3 provides an Auth bootstrap trigger owned by `postgres` that creates a
  profile and pseudonymous identity together. The trigger uses a fixed search
  path and has no client EXECUTE privilege.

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

RLS is enabled on every application table. Authenticated clients have SELECT
privilege but only see rows owned by their authenticated user. Direct client
writes remain unavailable; writes go through the protected RPCs added in Phase
3.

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

## Phase 3 security and RPC layer

The migrations `20261218140000_phase3_auth_rls_rpc.sql` through
`20261218140300_phase3_function_privilege_hardening.sql` provide:

- Owner-scoped authenticated SELECT policies on all application tables.
- No direct client INSERT, UPDATE, or DELETE privileges.
- Auth-user bootstrap into `profiles` and `user_identities`.
- Protected RPCs for venue creation, layout creation and publication, draft
  layout-element and seat creation, event snapshot creation, seat occupancy,
  and numerical occupancy.
- SECURITY DEFINER ownership, fixed search paths, explicit execute grants, and
  actor-ownership checks.
- Stored operation outcomes for idempotent replay and version conflict results.

The database test harness verifies this boundary with two users and 47 tests.

## Phase 4 application integration

The Expo app now uses `lib/supabase.ts` and `providers/SessionProvider.tsx` for
session management. `app/sign-in.tsx` provides email sign-in and sign-up, while
the protected Venues and Account tabs provide the first client workflow. Venue
creation calls the `create_venue` RPC rather than writing directly to tables.

## Phase 5 layout management and Phase 6 event foundation

The migration `20261218150000_phase5_layout_editor_rpc.sql` adds protected
`create_layout_element` and `create_layout_seat` functions. Both require the
authenticated user to own the layout, only allow changes to draft layouts, and
preserve the existing hierarchy and tracking-mode constraints. The Expo app
provides a venue layout screen for creating draft versions, adding root
elements, and publishing a layout. The same protected seat RPC now supports
adding seats to individual-tracking elements. Published layouts can be passed
to the existing `create_event_from_layout` RPC, and the Expo Events tab lists
the resulting immutable event snapshots.
