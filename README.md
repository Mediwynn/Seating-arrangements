# Seating Arrangements

Expo React Native application foundation using TypeScript and Expo Router.
This phase sets up the development environment only; application features and
database schema are intentionally not included.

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

The Supabase CLI configuration lives in `supabase/`. Start the local services
with:

```powershell
npm run supabase:start
```

Docker Desktop must be installed and running. This repository intentionally has
no database migrations, seed files, or database objects yet. New tables will
not be automatically exposed through the local Data API; later migrations must
add the approved grants explicitly.

## Database test harness

The isolated Node.js test package is in `tests/database/`. It is separate from
the mobile application so later two-user security tests can use local test
credentials without exposing them in the app bundle. Test files and database
objects will be added in later approved phases.

Copy `.env.test.example` to `.env.test` only when preparing local test accounts.
That file is ignored by Git. Do not use a service-role key for client security
tests.

Run the harness with `npm run test:database` after local test accounts and
approved database tests are available.

## Phase 1 boundary

This repository currently contains the Expo starter foundation, environment
templates, and local development configuration only. Authentication, venue and
event features, occupancy logic, database migrations, and database tests have
not been implemented.

The scaffold includes Expo's MIT license file for its starter material. Confirm
the intended project-wide license before distributing this application.
