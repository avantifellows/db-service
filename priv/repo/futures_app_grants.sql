-- What the futures_app login (Futures, futures.avantifellows.org) may do on
-- af-db: read and write the five futures_student_* tables made by
-- migrations/20261211123843_create_futures_student_tables.exs, nothing else.
--
-- Run it as the login that runs migrations, on each database:
--   * once, after the migration, right after creating the role (below);
--   * again after a rollback and re-migrate of that migration, and after a
--     production-to-staging refresh (utils/fetch-data.sh dumps with --no-acl).
--     Both drop these grants, and Futures' saves then fail with
--     "permission denied".
-- Safe to run any number of times.
--
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f priv/repo/futures_app_grants.sql
--
-- The role itself is created by hand, once per database, with a password made
-- of letters and digits only (Next.js expands "$" in .env files). The password
-- goes only into Futures' Amplify settings (FUTURES_DB_PASSWORD):
--
--   CREATE ROLE futures_app LOGIN PASSWORD '<generated>';

-- Each Futures server instance keeps one connection (Amplify runs one request
-- per instance); the limit caps them all together.
ALTER ROLE futures_app CONNECTION LIMIT 50;
ALTER ROLE futures_app SET statement_timeout = '10s';
ALTER ROLE futures_app SET idle_in_transaction_session_timeout = '10s';
-- the tables' timestamps have no time zone and are filled by now(): pin it
ALTER ROLE futures_app SET timezone = 'UTC';

GRANT SELECT, INSERT, UPDATE, DELETE ON
  futures_student_profiles,
  futures_student_activity,
  futures_student_bookmarks,
  futures_student_plans,
  futures_student_career_quiz_results
TO futures_app;

GRANT USAGE, SELECT ON SEQUENCE
  futures_student_profiles_id_seq,
  futures_student_activity_id_seq,
  futures_student_bookmarks_id_seq,
  futures_student_plans_id_seq,
  futures_student_career_quiz_results_id_seq
TO futures_app;
