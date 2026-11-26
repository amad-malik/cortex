-- The tokens module may test current installation ownership without access to identity rows.
CREATE FUNCTION identity.installation_owns_project(p_project uuid)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    SELECT EXISTS (
        SELECT 1 FROM identity.projects project
        JOIN identity.installation_principals principal
          ON principal.installation_id = project.installation_id
         AND principal.label = project.created_by_label
        WHERE project.id = p_project AND principal.revoked_at IS NULL
          AND principal.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
    )
$$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'identity.installation_owns_project(uuid)'::regprocedure AND a.grantee <> o.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION identity.installation_owns_project(uuid) FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION identity.installation_owns_project(uuid) FROM PUBLIC;
GRANT USAGE ON SCHEMA identity TO cortex_m_tokens;
GRANT EXECUTE ON FUNCTION identity.installation_owns_project(uuid) TO cortex_m_tokens;
