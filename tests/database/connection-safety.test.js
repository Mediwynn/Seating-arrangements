import test from 'node:test';
import assert from 'node:assert/strict';
import { assertLocalTestDatabaseUrl } from './helpers.js';

test('database test connections reject non-local targets', () => {
  assert.throws(
    () => assertLocalTestDatabaseUrl(
      'postgresql://test:test@database.example.test:5432/postgres',
    ),
    /local database host/,
  );
  assert.doesNotThrow(() => assertLocalTestDatabaseUrl(
    'postgresql://test:test@127.0.0.1:54322/postgres',
  ));
});

test('database test connections reject non-test local ports and databases', () => {
  assert.throws(
    () => assertLocalTestDatabaseUrl(
      'postgresql://test:test@127.0.0.1:5432/postgres',
    ),
    /local Supabase database port 54322/,
  );
  assert.throws(
    () => assertLocalTestDatabaseUrl(
      'postgresql://test:test@127.0.0.1:54322/production',
    ),
    /local postgres database/,
  );
});
