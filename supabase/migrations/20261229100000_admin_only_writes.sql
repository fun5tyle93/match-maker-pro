-- Security: only the club's admin accounts may write, and guests hold no write rights at all.
--
-- Before: every signed-in account could write every table (auth.role() = 'authenticated'), so an account created through
-- an open sign-up would have been an admin. And the role anon still held INSERT/UPDATE/DELETE/TRUNCATE on the older
-- tables; row level security stopped the first three, TRUNCATE is not covered by it.
--
-- A new admin account is added by hand in the SQL editor:
--   INSERT INTO private.app_admins (user_id) SELECT id FROM auth.users WHERE email = '<address>';
-- This is also needed when the database is restored into a new project (accounts are not part of the backup).

CREATE SCHEMA IF NOT EXISTS private;          -- not exposed through the API
REVOKE ALL ON SCHEMA private FROM PUBLIC;
GRANT USAGE ON SCHEMA private TO authenticated, service_role;

CREATE TABLE IF NOT EXISTS private.app_admins (
  user_id uuid PRIMARY KEY REFERENCES auth.users (id) ON DELETE CASCADE,
  added_at timestamptz NOT NULL DEFAULT now()
);
REVOKE ALL ON private.app_admins FROM PUBLIC, anon, authenticated;

-- The one account that exists today is the admin. With several accounts nobody is chosen automatically.
DO $$ BEGIN
  IF (SELECT count(*) FROM auth.users) > 1 AND NOT EXISTS (SELECT 1 FROM private.app_admins) THEN
    RAISE EXCEPTION 'more than one account: add the admins to private.app_admins first';
  END IF;
END $$;
INSERT INTO private.app_admins (user_id)
  SELECT id FROM auth.users WHERE (SELECT count(*) FROM auth.users) = 1
  ON CONFLICT DO NOTHING;

CREATE OR REPLACE FUNCTION private.is_admin()
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = '' AS
$$ SELECT EXISTS (SELECT 1 FROM private.app_admins WHERE user_id = auth.uid()) $$;
REVOKE ALL ON FUNCTION private.is_admin() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.is_admin() TO authenticated, service_role;

-- Write policies: admins only
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['current_session', 'league_opening_balances', 'leagues', 'matches', 'player_aliases',
                           'player_stats', 'players', 'training_players', 'training_sessions'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'Authenticated write ' || t, t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'Admin write ' || t, t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING ((SELECT private.is_admin())) WITH CHECK ((SELECT private.is_admin()))',
                   'Admin write ' || t, t);
  END LOOP;
  -- permissive policies are combined with OR: one other write policy would undo the restriction
  IF EXISTS (SELECT 1 FROM pg_policies WHERE schemaname = 'public' AND cmd <> 'SELECT' AND policyname NOT LIKE 'Admin write %') THEN
    RAISE EXCEPTION 'there is another write policy in public';
  END IF;
END $$;

-- Least privilege, also for tables created later
REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM anon;
REVOKE TRUNCATE, REFERENCES, TRIGGER ON ALL TABLES IN SCHEMA public FROM authenticated;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM anon;
ALTER DEFAULT PRIVILEGES IN SCHEMA public REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLES FROM authenticated;
