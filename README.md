# Seating Arrangements

Expo React Native seating-arrangement application using TypeScript and Expo
Router. Phase 2 established the database schema and integrity protections;
Phase 3 added owner-scoped security and protected database RPCs; Phase 4 added
authentication and the first venue workflow; Phase 5 added layout management;
Phase 6 now adds seat placement and the first event workflow.

## Requirements

- Node.js 24 or newer and npm.
- Docker Desktop for running the local Supabase stack.
- Android Studio for Android emulators, or the Expo Go app on a device.

## Install and run the app

In PowerShell, from the project folder:

```powershell
npm install
Copy-Item .env.example .env
npm run start
```

The local Supabase URL and public anon key in `.env` are placeholders until the
local Supabase CLI is started. Never put passwords or a service-role key in an
`EXPO_PUBLIC_` variable; those values are included in the application bundle.

## Local Supabase

The Supabase CLI configuration lives in `supabase/config.jsonc`. Start the local
services with:

```powershell
npm run supabase:start
```

Docker Desktop must be installed and running. The committed migrations are
applied by the local Supabase CLI. New tables are not automatically exposed
through the local Data API; later migrations must add approved grants
explicitly.

## Database test harness

The isolated Node.js test package is in `tests/database/`. It is separate from
the mobile application so later two-user security tests can use local test
credentials without exposing them in the app bundle. The harness is local-only:
it rejects remote hosts, non-`54322` ports, and non-`postgres` database names.

Copy `.env.test.example` to `.env.test` only when preparing local test accounts.
That file is ignored by Git. Do not use a service-role key for client security
tests.

Run the harness with `npm run test:database` only after the local Supabase
stack has been started and the migrations have been applied. The tests create
temporary data and clean it up; `.env.test` is ignored by Git.

## Phase 3 security boundary

Phase 3 adds the Auth-user bootstrap trigger, owner-scoped RLS read policies,
protected `SECURITY DEFINER` RPCs, and database tests for ownership,
idempotency, version conflicts, capacity limits, and function privileges.
Direct client table writes remain unavailable.

## Phase 4 application foundation

The first application slice now includes a Supabase client with secure native
session storage, an email sign-in/sign-up screen, protected navigation, a venue
dashboard, and venue creation through the approved `create_venue` RPC. The
layout-management slice now adds draft layout creation, protected root-element
creation, publication, and a basic layout editor screen. The current slice adds
protected seat placement, event creation from published layouts, and an Events
tab. Canvas editing and live occupancy controls remain later application
slices.

The scaffold includes Expo's MIT license file for its starter material. Confirm
the intended project-wide license before distributing this application.
