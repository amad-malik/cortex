-- Private verifier lookup. No bearer, digest, project data or usage mutation.
CREATE FUNCTION tokens.installation_overlap_deadline(p_token uuid)
RETURNS TABLE (boot_id uuid, deadline_ns bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    SELECT c.overlap_boot_id, c.overlap_deadline_ns
    FROM tokens.installation_credentials c
    WHERE c.id = p_token
$$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'tokens.installation_overlap_deadline(uuid)'::regprocedure AND a.grantee <> o.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION tokens.installation_overlap_deadline(uuid) FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION tokens.installation_overlap_deadline(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tokens.installation_overlap_deadline(uuid) TO cortex_m_tokens;
