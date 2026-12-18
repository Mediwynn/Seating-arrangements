# Database test harness

This is an isolated Node.js test package for future local Supabase integration
and security tests. It deliberately does not contain test cases until the
database design is implemented in an approved later phase.

From the repository root, copy `.env.test.example` to `.env.test`, fill in
credentials for local test users, then run:

```powershell
npm --prefix tests/database test
```

The harness uses Node's built-in test runner. Test credentials belong only in
the ignored root `.env.test` file; they must never use `EXPO_PUBLIC_` names.
