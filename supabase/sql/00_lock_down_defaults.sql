-- 00_lock_down_defaults.sql
-- Run once per project, before creating any tables.
--
-- The project was created with "Grant API access to new tables automatically"
-- turned on. That gives the anon and authenticated roles full access to every
-- new table in the public schema. This script turns that off, so a table is
-- reachable from the app only after we grant access to it explicitly.
--
-- Note: "Enable RLS on new tables automatically" is off in this project, so
-- every script must run `enable row level security` itself. Check the
-- dashboard's Security Advisor after each script as a safety net.

alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated;
