# Database test harness

This is an isolated Node.js test package for Phase 2 database integrity and
Phase 3 security tests. It uses PostgreSQL directly and never uses an application
`EXPO_PUBLIC_` variable or a service-role key.

From the repository root, copy `.env.test.example` to `.env.test`, fill in
credentials only if a later test needs them, and start the local Supabase
stack. Then run:

```powershell
npm --prefix tests/database test
```

The harness uses Node's built-in test runner. `TEST_DATABASE_URL` is optional;
when present it must point to the local Supabase PostgreSQL service at
`127.0.0.1`, `localhost`, or `::1`, port `54322`, database `postgres`. The
harness rejects remote hosts, other ports, and other database names before
opening a connection. This prevents an accidental run against a hosted or
production database.

These tests create temporary records. Most tests run inside a transaction and
roll it back; tests that must commit explicitly remove their uniquely named
test records afterward. Test credentials belong only in the ignored root
`.env.test` file and must never use `EXPO_PUBLIC_` names.
