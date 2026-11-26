ALTER TABLE tokens.installation_credentials
    ADD COLUMN overlap_boot_id uuid,
    ADD COLUMN overlap_deadline_ns bigint CHECK (overlap_deadline_ns >= 0),
    ADD CONSTRAINT complete_overlap_deadline
        CHECK ((overlap_boot_id IS NULL) = (overlap_deadline_ns IS NULL));
GRANT UPDATE (overlap_boot_id, overlap_deadline_ns)
    ON tokens.installation_credentials TO cortex_m_tokens;

CREATE FUNCTION tokens.lock_installation_credential_scope(p_installation uuid)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, pg_temp AS $$
BEGIN
    PERFORM id FROM identity.installations WHERE id = p_installation FOR UPDATE;
    RETURN FOUND;
END
$$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'tokens.lock_installation_credential_scope(uuid)'::regprocedure AND a.grantee <> o.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION tokens.lock_installation_credential_scope(uuid) FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION tokens.lock_installation_credential_scope(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tokens.lock_installation_credential_scope(uuid) TO cortex_m_tokens;
