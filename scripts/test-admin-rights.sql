-- Tests der Schreibrechte (supabase/migrations/20261229100000_admin_only_writes.sql) an der Probe-Datenbank.
--   scripts/db-rehearsal.sh <backup-ordner>
--   psql -h /var/tmp/mm-pg -p 54329 -U postgres -v ON_ERROR_STOP=1 -f scripts/test-admin-rights.sql
-- Eine Transaktion mit Rollback. Am Ende steht "ALLE FAELLE OK".
BEGIN;
INSERT INTO auth.users VALUES ('00000000-0000-4000-8000-0000000000ee', 'fremd@example.invalid');

-- 1: jede Tabelle hat Row-Level-Security; anon darf nur lesen; TRUNCATE darf keine der beiden API-Rollen
DO $$ DECLARE t record; BEGIN
  FOR t IN SELECT c.oid, c.relname, c.relrowsecurity FROM pg_class c WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' LOOP
    ASSERT t.relrowsecurity, 'ohne RLS: ' || t.relname;
    ASSERT has_table_privilege('anon', t.oid, 'SELECT'), 'anon darf nicht lesen: ' || t.relname;
    ASSERT NOT has_table_privilege('anon', t.oid, 'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER'), 'anon hat Schreibrechte: ' || t.relname;
    ASSERT NOT has_table_privilege('authenticated', t.oid, 'TRUNCATE,REFERENCES,TRIGGER'), 'authenticated darf TRUNCATE: ' || t.relname;
  END LOOP;
  ASSERT NOT has_table_privilege('anon', 'private.app_admins', 'SELECT,INSERT,UPDATE,DELETE'), 'anon sieht die Admin-Liste';
  ASSERT NOT has_table_privilege('authenticated', 'private.app_admins', 'SELECT,INSERT,UPDATE,DELETE'), 'authenticated kommt an die Admin-Liste';
  ASSERT (SELECT count(*) FROM private.app_admins) = 1, 'genau ein Admin erwartet';
END $$;

-- 2: ein fremdes (selbst registriertes) Konto darf nichts ändern
SET LOCAL ROLE authenticated;
SET LOCAL request.jwt.claim.role = 'authenticated';
SET LOCAL request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000ee';
DO $$ DECLARE n int; t text; BEGIN
  FOREACH t IN ARRAY ARRAY['current_session', 'league_opening_balances', 'leagues', 'matches', 'player_aliases', 'player_stats', 'players', 'training_players', 'training_sessions'] LOOP
    EXECUTE format('DELETE FROM public.%I', t); GET DIAGNOSTICS n = ROW_COUNT;
    ASSERT n = 0, 'fremdes Konto loescht in ' || t;
  END LOOP;
  UPDATE public.matches SET home_score = 99; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'fremdes Konto aendert Ergebnisse';
  UPDATE public.player_stats SET points = 99999; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 0, 'fremdes Konto aendert Ligen';
  BEGIN
    INSERT INTO public.leagues (name, year) VALUES ('Fremd', 2026);
    RAISE EXCEPTION 'fremdes Konto konnte einfuegen';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN
    PERFORM public.rename_player((SELECT id FROM public.players LIMIT 1), 'Hacker');
    RAISE EXCEPTION 'fremdes Konto konnte umbenennen';
  EXCEPTION WHEN raise_exception THEN ASSERT SQLERRM LIKE '%nicht gefunden%', SQLERRM; END;
END $$;

-- 3: das Admin-Konto darf wie bisher
SET LOCAL request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000ad';
DO $$ DECLARE n int; l uuid; BEGIN
  INSERT INTO public.leagues (name, year) VALUES ('Probe', 2026) RETURNING id INTO l;
  UPDATE public.leagues SET name = 'Probe 2' WHERE id = l; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1, 'Admin kann nicht aendern';
  DELETE FROM public.leagues WHERE id = l; GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1, 'Admin kann nicht loeschen';
  UPDATE public.matches SET home_score = home_score WHERE id = (SELECT id FROM public.matches LIMIT 1); GET DIAGNOSTICS n = ROW_COUNT; ASSERT n = 1;
  PERFORM public.rename_player((SELECT id FROM public.players LIMIT 1), 'Probe Name');
END $$;

-- 4: Gäste lesen, schreiben aber nicht
RESET request.jwt.claim.sub;
SET LOCAL request.jwt.claim.role = 'anon';
SET LOCAL ROLE anon;
DO $$ BEGIN
  ASSERT (SELECT count(*) FROM public.matches) > 0, 'Gast sieht nichts';
  BEGIN UPDATE public.matches SET home_score = 1; RAISE EXCEPTION 'Gast konnte schreiben'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN TRUNCATE public.matches; RAISE EXCEPTION 'Gast konnte TRUNCATE'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT 'ALLE FAELLE OK';
ROLLBACK;
