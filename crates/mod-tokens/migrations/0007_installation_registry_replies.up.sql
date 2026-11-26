-- Registry projections for a replay contain IDs and public metadata. Token plaintext
-- remains an outgoing-only response field and has no storage column.
ALTER TABLE tokens.installation_replays
    ADD COLUMN reply_data jsonb CHECK (reply_data IS NULL OR jsonb_typeof(reply_data) = 'object');
GRANT UPDATE (reply_data) ON tokens.installation_replays TO cortex_m_tokens;

-- Retention is enforced even for an idle installation principal. The definer is
-- restricted by FORCE RLS to expired rows and exposes only their deleted count.
CREATE POLICY expire_installation_replays ON tokens.installation_replays TO cortex_owner
    USING (expires_at <= platform.now()) WITH CHECK (false);
CREATE FUNCTION tokens.sweep_installation_replays()
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
DECLARE removed bigint;
BEGIN
    IF nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL THEN
        RAISE EXCEPTION 'installation replay sweep requires system scope' USING ERRCODE = '42501';
    END IF;
    DELETE FROM tokens.installation_replays WHERE expires_at <= platform.now();
    GET DIAGNOSTICS removed = ROW_COUNT;
    RETURN removed;
END $$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'tokens.sweep_installation_replays()'::regprocedure AND a.grantee <> o.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION tokens.sweep_installation_replays() FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION tokens.sweep_installation_replays() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tokens.sweep_installation_replays() TO cortex_m_tokens;
CREATE INDEX installation_replays_global_expiry ON tokens.installation_replays (expires_at);
