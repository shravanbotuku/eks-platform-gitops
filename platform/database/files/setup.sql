-- Creates the users and schemas of one application's database. Run by the Job in this chart with
-- the administrator login (platform_admin). Safe to run again: it only adds what is missing.
--   psql --set services=api,audit --file setup.sql
--
-- The trap this avoids: when platform_admin creates a user, PostgreSQL makes platform_admin a
-- member of it, for good. The user is in rds_iam, so platform_admin would be too, and RDS refuses
-- passwords from any member of rds_iam. The administrator login would stop working.
-- So a helper role creates the users and is dropped at the end; its memberships go with it.
\set ON_ERROR_STOP on
BEGIN;
SELECT pg_advisory_xact_lock(hashtext('platform database setup')) AS locked \gset

SELECT to_regrole('dba') IS NULL AS dba_missing \gset
SELECT coalesce(string_agg(s, ','), '') AS new_services, count(*) > 0 OR :'dba_missing' AS work_to_do
FROM unnest(string_to_array(:'services', ',')) AS s
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = s) \gset

\if :work_to_do
  CREATE ROLE user_creator NOLOGIN CREATEROLE;
  GRANT user_creator TO CURRENT_USER WITH SET TRUE, INHERIT FALSE;
  SET LOCAL ROLE user_creator;

  -- On the first run the service users are created by dba, so dba can manage them later.
  \set creator user_creator
  \if :dba_missing
    CREATE ROLE dba LOGIN CREATEROLE;
    GRANT dba TO user_creator WITH SET TRUE, INHERIT FALSE;
    \set creator dba
  \endif
  SET LOCAL ROLE :"creator";

  -- No password: they sign in with IAM only.
  SELECT format('CREATE ROLE %I LOGIN', s) FROM unnest(string_to_array(:'new_services', ',')) AS s \gexec

  -- Giving a schema to a user needs the right to act as that user. Taken back right after.
  SELECT format('GRANT %I TO CURRENT_USER WITH SET TRUE, INHERIT FALSE', s)
  FROM unnest(string_to_array(:'new_services', ',')) AS s \gexec
  RESET ROLE;
  SELECT format('CREATE SCHEMA %I AUTHORIZATION %I', s, s)
  FROM unnest(string_to_array(:'new_services', ',')) AS s \gexec
  SET LOCAL ROLE :"creator";
  SELECT format('REVOKE %I FROM CURRENT_USER GRANTED BY CURRENT_USER', s)
  FROM unnest(string_to_array(:'new_services', ',')) AS s \gexec

  RESET ROLE;
  DROP ROLE user_creator;
\endif

-- Stop, and undo everything, rather than lock the administrator out (for example after someone
-- created one of these users by hand).
SELECT coalesce(bool_or(pg_has_role(current_user, u, 'MEMBER')), false) AS would_lock_out
FROM unnest(string_to_array(:'services', ',') || 'dba'::text) AS u \gset
\if :would_lock_out
  DO $$ BEGIN RAISE EXCEPTION 'the administrator is a member of a user that signs in with IAM; nothing was changed'; END $$;
\endif

-- IAM sign-in for every user. Never for the administrator.
SELECT format('GRANT rds_iam TO %I', u)
FROM unnest(string_to_array(:'services', ',') || 'dba'::text) AS u
WHERE NOT pg_has_role(u, 'rds_iam', 'MEMBER') \gexec
COMMIT;

-- What a database administrator needs on top: see activity, stop a stuck query, run maintenance and
-- read data. Kept apart from the users above, so a right RDS does not let us give costs only itself.
DO $$
DECLARE
  extra text;
BEGIN
  FOREACH extra IN ARRAY ARRAY['pg_monitor', 'pg_signal_backend', 'pg_maintain', 'pg_read_all_data'] LOOP
    BEGIN
      IF NOT pg_has_role('dba', extra, 'MEMBER') THEN
        EXECUTE format('GRANT %I TO dba', extra);
      END IF;
    EXCEPTION WHEN insufficient_privilege THEN
      RAISE WARNING 'dba does not get %: %', extra, SQLERRM;
    END;
  END LOOP;
END $$;
