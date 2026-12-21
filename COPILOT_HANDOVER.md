# Seating Arrangement App — Complete Copilot Handover

**Document purpose:** Transfer the project from Kiro to GitHub Copilot in VS Code.

**Current status:** Phase 2 database integrity and Phase 3 database security
are implemented, tested, committed, and pushed. Phase 4 application
integration and Phase 5 layout management are implemented. Phase 6 seat
placement and event workflow foundations are now in progress.

---

# 1. IMPORTANT PROJECT STATUS

The project is currently at the technical planning stage.

The workspace is:

`C:\Users\Samsung\Documents\My Code\Seating arrangements`

The workspace is currently empty apart from the project specification documents.

There are currently:

- No implemented application files.
- No database migration files.
- No completed database schema.
- No implemented TypeScript services.
- No verified database functions.
- No executed database security tests.
- No completed application features.

All SQL, table definitions, constraint names, function signatures, and test code discussed so far are proposed designs.

**Never claim that code exists, migrations have been applied, or tests have passed unless this has actually been verified.**

The immediate objective is to finish consolidating and reviewing the technical specification.

**Do not start implementation until I explicitly approve it.**

---

# 2. PROJECT OBJECTIVE

Build a mobile seating-arrangement application.

The application will allow users to create venues and their seating layouts, create events using those layouts, and manage seating arrangements for individual events.

The system must support complex venue structures, seating elements, and occupancy tracking.

The application should be designed for long-term development, with database integrity, security, offline functionality, and maintainability considered from the beginning.

---

# 3. ACCEPTED TECHNOLOGY STACK

The following architecture has been selected:

## Mobile application

- Expo React Native.
- TypeScript.
- Expo Router.
- Zustand for application state.
- React Native Skia for the seating canvas.
- React Native Gesture Handler.
- Reanimated for animations and gestures.

## Backend

- Supabase Authentication.
- Supabase PostgreSQL database.
- Supabase Realtime.
- Supabase Storage.
- Supabase Edge Functions where appropriate.

## Local storage

- Expo SecureStore for authentication credentials and secure values.
- MMKV for ordinary offline data and caching.
- SHA-256 hashing through `expo-crypto` for safe storage-key generation where required.

## Development and deployment

- VS Code.
- Git and GitHub.
- Expo Application Services (EAS).
- Android-first development.
- Maintain iOS compatibility.

**Cost restriction:** Do not introduce paid services, subscriptions, upgrades, or infrastructure without my explicit approval.

---

# 4. ARCHITECTURAL DECISIONS ALREADY ACCEPTED

These decisions should not be changed without explaining the reason and obtaining my approval.

## 4.1 Event-specific venue snapshots

When an event is created, it receives its own independent copy of the venue layout.

Subsequent changes to the original venue layout must not affect existing events.

This ensures that historical events retain their original layout.

## 4.2 Hierarchical venue structures

Venue elements must support nested structures.

The hierarchy must support at least eight levels, with a maximum depth of 20.

Examples include:

- Venue.
- Building.
- Floor.
- Section.
- Area.
- Table.
- Seat.

The actual hierarchy should remain flexible rather than being limited to these examples.

Hierarchy changes must prevent circular parent relationships and invalid cross-event references.

## 4.3 Tracking modes

Two occupancy tracking modes are required:

**Individual tracking**

Each seat has its own occupancy state.

**Numerical tracking**

Occupancy is recorded as a numerical quantity against an element.

These modes must be mutually exclusive.

Individual tracking must use `seat_states`.

Numerical tracking must use `element_occupancy`.

Do not allow both systems to represent occupancy for the same element simultaneously.

## 4.4 Guest management

The database architecture should reserve the necessary structure for future guest-management functionality.

The actual guest-management feature will be implemented later.

Do not prematurely implement the full feature.

## 4.5 Offline-first architecture

Offline functionality must be considered from Phase 1.

The application should eventually allow users to work without an internet connection and synchronise changes when connectivity returns.

Offline operations must support:

- Reliable operation IDs.
- Idempotent processing.
- Conflict detection.
- Safe retry behaviour.
- Recovery from interrupted writes.
- Appropriate handling of stale operations.

The actual offline occupancy queue may be implemented in a later phase, but the foundation must be designed correctly now.

---

# 5. DATABASE AND SECURITY REQUIREMENTS

The database is one of the most important parts of this project.

Correctness, security, and data integrity take priority over implementation speed.

## 5.1 Ownership and access control

Users must only be able to access and modify data they are authorised to access.

Use Supabase Row Level Security (RLS).

Sensitive database operations must use appropriately protected PostgreSQL functions.

SECURITY DEFINER functions must:

- Have explicitly controlled ownership.
- Use a safe `search_path`.
- Revoke EXECUTE from PUBLIC.
- Grant EXECUTE only to the appropriate roles.
- Validate the authenticated user's identity using `auth.uid()`.
- Verify ownership before performing protected operations.

Do not rely on client-side checks for security.

## 5.2 Protected tables

The following tables have been identified as requiring particular protection:

- `seat_states`
- `element_occupancy`
- `snapshot_elements`
- `snapshot_seats`
- `processed_operations`

The intended direct-access privilege matrix is:

| Role | SELECT | INSERT | UPDATE | DELETE |
|---|---|---|---|---|
| PUBLIC | No | No | No | No |
| anon | No | No | No | No |
| authenticated | Yes, subject to RLS | No | No | No |

Protected writes must occur through approved database functions.

Review table-level privileges, column-level privileges, default privileges, role membership, and effective privileges.

Do not assume that revoking table-level permissions also revokes separately granted column-level permissions.

## 5.3 Event snapshots

Snapshot records must be protected against unauthorised structural modification.

Important fields include:

- Event ownership.
- Venue association.
- Snapshot creation state.
- Source layout version.
- Snapshot hierarchy.
- Snapshot seat relationships.

Once the event snapshot has been created, subsequent edits to the original venue must not alter the snapshot.

## 5.4 Composite foreign keys

Event-specific relationships must include the event ID wherever appropriate.

For example:

`(event_id, parent_id) → snapshot_elements(event_id, id)`

This prevents a child belonging to one event from referencing a parent belonging to another event.

The hierarchy migration must:

- Verify the unique constraint on `(event_id, id)`.
- Verify the foreign key's positional column mapping.
- Verify the referenced relation.
- Verify `ON DELETE CASCADE`.
- Never drop unrelated foreign keys.
- Avoid silently accepting an incorrectly configured relationship.

A migration must not destroy unrelated database constraints.

## 5.5 Numerical occupancy capacity

Numerical occupancy must never exceed the configured capacity.

Capacity enforcement must happen at database level, not merely in the application.

Concurrency must be handled correctly so two simultaneous requests cannot collectively exceed capacity.

## 5.6 Event creation

Creating an event and copying its venue layout must be atomic.

If any part of the operation fails, the transaction must not leave a partially created event or incomplete snapshot.

The process must also protect against concurrent venue-layout changes.

---

# 6. ACCEPTED DATABASE CORRECTIONS

The following issues were identified and corrected during the Kiro review process.

Preserve these decisions.

## 6.1 SecureStore key hashing

Use SHA-256 through `expo-crypto`, rather than the previous FNV-1a hashing approach.

Use a suitably short, deterministic hash for storage-key generation.

## 6.2 SecureStore adapter

Use an injected `StorageProvider`.

The adapter should support:

- Per-key write queues.
- Chunked storage.
- Manifest-based writes.
- Safe recovery from interrupted writes.
- A chunk size of approximately 1800 bytes, subject to implementation verification.

## 6.3 Manifest validation

Validate manifests strictly.

Reject invalid values, including:

- NaN.
- Infinity.
- Negative values.
- Fractional values where integers are required.
- Zero where a positive value is required.
- Excessive chunk counts.
- Invalid generation numbers.

Invalid manifests must not cause excessive storage reads or invalid storage-key generation.

## 6.4 Failed-write recovery

A failed write must not destroy the previously stored value.

The new chunks must be written before the manifest is updated.

The manifest should only point to a complete generation.

The failed-write test must be checked against the eventual implementation rather than assuming its write sequence.

## 6.5 Idempotency

Previously processed operations must be identified before validating retry timestamps or payloads.

If an operation has already been processed, return its previously stored outcome.

A retry must not accidentally execute the operation again.

Use an appropriate unique key, including:

`(event_id, operation_id)`

Avoid unsafe locking patterns involving an uncommitted row.

Use `INSERT ... ON CONFLICT DO NOTHING` followed by retrieval of the committed outcome where appropriate.

Do not introduce unnecessary polling loops.

## 6.6 Client-supplied timestamps

`p_queued_at` is supplied by the client.

It must not be treated as a security boundary.

Any age check should only protect against accidental stale-operation replay.

## 6.7 JSONB handling

PostgreSQL JSONB values returned by the Supabase JavaScript client are normally deserialised into JavaScript objects.

Do not call `JSON.parse()` on an already-deserialised object.

Validate the actual returned object structure and use appropriate TypeScript types.

## 6.8 Concurrency testing

A `Promise.all()` test sends concurrent requests but does not guarantee that both requests reach PostgreSQL simultaneously.

Tests must be described accurately.

For a seat-version conflict test, verify:

- Exactly one operation succeeds.
- Exactly one operation conflicts.
- The seat version increases exactly once.
- Each operation ID has exactly one processed record.
- Stored outcomes match the RPC responses.

## 6.9 Authentication test users

Tests must use real Supabase Auth users where foreign keys require actual authentication records.

Do not use arbitrary UUIDs as substitutes for authenticated users.

## 6.10 Test credentials

Never put test passwords in `EXPO_PUBLIC_` environment variables.

Those variables are exposed in the application bundle.

Two-user security tests must run outside the mobile application, using a local Node.js test script and a non-public `.env.test` file excluded from Git.

Never use the service-role key in ordinary client security tests.

---

# 7. REMAINING TECHNICAL CORRECTIONS

These issues were identified in the latest Kiro review and still need to be addressed.

## 7.1 Composite foreign-key migration

The proposed migration currently examines every two-column foreign key on `snapshot_elements`.

This could accidentally drop unrelated foreign keys.

Correct it so that only the specific hierarchy relationship is inspected or replaced:

`(event_id, parent_id) → snapshot_elements(event_id, id)`

Make the migration and verification test consistent about the constraint name.

The test must verify that the intended composite FK is responsible for rejecting cross-event references.

## 7.2 Default privileges

The proposed migration configures schema-specific default privileges for `postgres`.

However, global default privileges may also exist.

Inspect both global and schema-specific default privileges.

Ensure inappropriate privileges are not inherited through defaults.

Do not assume the standard Supabase role configuration without verification.

## 7.3 Role membership

The proposed role-membership verification must account for indirect and inherited memberships.

Do not conclude that a role has no additional privileges based only on direct membership rows.

## 7.4 Two-user security test

The CU-4 test must specifically verify that direct deletion fails because of insufficient privileges.

Prefer checking PostgreSQL SQLSTATE:

`42501`

Do not treat an unrelated error as proof that the security configuration is correct.

Also verify the actual Supabase client behaviour for DELETE requests using:

`count: 'exact'`

---

# 8. PROPOSED DATABASE MIGRATION ORDER

The latest proposed migration order is:

1. Create base tables.
2. Add required columns.
3. Add CHECK constraints.
4. Add UNIQUE constraints.
5. Add composite FOREIGN KEY constraints.
6. Create trigger functions.
7. Attach triggers.
8. Create SECURITY DEFINER functions.
9. Configure function ownership, search_path, and EXECUTE privileges.
10. Configure table privileges, column privileges, default privileges, and RLS policies.

Each migration must appear exactly once.

Foreign keys must only be created after their referenced tables and unique constraints exist.

Use unique, chronological migration filenames appropriate for a new Supabase project.

Do not assume previously suggested migration filenames already exist.

---

# 9. TESTING REQUIREMENTS

Tests must be designed before or alongside implementation.

They must cover:

## Database integrity

- Correct foreign keys.
- Cross-event reference rejection.
- Correct unique constraints.
- Correct cascade behaviour.
- Valid hierarchy depth.
- Circular hierarchy prevention.
- Snapshot immutability.

## Security

- User A cannot read User B's private event.
- User A cannot delete User B's event.
- User B can still access their own event.
- Direct protected-table writes are denied.
- Approved database functions enforce ownership.
- RLS and PostgreSQL privileges work together correctly.

## Occupancy

- Individual tracking works correctly.
- Numerical tracking works correctly.
- Tracking modes cannot overlap.
- Capacity cannot be exceeded.
- Concurrent updates produce correct outcomes.

## Offline storage

- Chunked writes work.
- Invalid manifests are rejected.
- Failed writes preserve old values.
- Queue recovery works.
- Duplicate operations do not execute twice.
- Conflicts are handled correctly.

## Test reporting

Never claim a test passed without actually running it.

Clearly distinguish:

- Proposed test.
- Test implemented.
- Test executed.
- Test passed.
- Test failed.
- Test not yet run.

---

# 10. DEVELOPMENT PHASE RULES

Work in small, reviewable phases.

Do not generate the entire application in one go.

Each phase must have:

1. A clear objective.
2. A list of files to be created or modified.
3. An explanation of the changes.
4. Required dependencies.
5. Implementation.
6. Tests.
7. Results.
8. A review before proceeding.

Do not move to the next phase until I approve the current phase.

Before significant changes, recommend an appropriate Git commit or backup.

---

# 11. MY DEVELOPMENT PREFERENCES

I am a beginner programmer.

This means you must explain technical concepts in plain language.

For every important code change, explain:

- Which file is being changed.
- What the change does.
- Why it is necessary.
- How it interacts with other parts of the application.
- Whether anything needs to be installed.
- How I can test it.

Use detailed comments in the code so that someone without programming experience can understand what the code does.

Prefer complete copy-and-paste file replacements when practical.

Give exact terminal commands, including whether they should be run in PowerShell or another terminal.

Do not assume I know how to resolve Git conflicts, configure Supabase, or troubleshoot build errors.

Do not silently change architectural decisions.

If you identify a problem, explain it before changing the design.

---

# 12. CURRENT TASK — DO NOT IMPLEMENT YET

Copilot, your first task is to review this handover document together with all available project specification documents.

Do not create or modify any project files.

Do not generate application code.

Do not generate database migrations.

Do not connect to or modify a Supabase project.

Do not run database migrations.

Instead:

1. Review all available project specifications.
2. Identify missing requirements and contradictions.
3. Review the proposed architecture.
4. Review database tables, relationships, constraints, triggers, functions, permissions, and RLS policies.
5. Review the offline architecture and local storage strategy.
6. Review the testing strategy.
7. Identify any remaining security or data-integrity concerns.
8. Produce one consolidated technical specification.
9. Propose a phased implementation plan with dependencies.
10. Clearly identify anything that still needs a decision from me.

If information is missing, ask me rather than inventing requirements.

Do not assume that previous proposed SQL or TypeScript has been tested.

**Wait for my explicit approval before beginning Phase 1.**

The goal is to finish the technical design properly before writing code.
