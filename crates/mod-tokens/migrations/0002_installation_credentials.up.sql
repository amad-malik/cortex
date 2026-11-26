-- H1, Cortex 0.2.3: digest-only installation credentials, independent of worker/project tokens.
-- Identity's additive step is applied before this one by the existing core piece order.
CREATE TABLE tokens.installation_credentials (
    id              uuid PRIMARY KEY,
    principal_id    uuid NOT NULL REFERENCES identity.installation_principals (id) ON DELETE RESTRICT,
    digest          bytea NOT NULL UNIQUE CHECK (octet_length(digest) = 32),
    install_gen     bigint NOT NULL CHECK (install_gen >= 0),
    issued_at       timestamptz NOT NULL DEFAULT platform.now(),
    first_used_at   timestamptz,
    predecessor_id  uuid,
    revoked_at      timestamptz,
    revoke_reason   text CHECK (revoke_reason IS NULL OR revoke_reason ~ '^[a-z][a-z0-9_]{0,31}$'),
    UNIQUE (id, principal_id),
    FOREIGN KEY (predecessor_id, principal_id)
        REFERENCES tokens.installation_credentials (id, principal_id) ON DELETE RESTRICT,
    CHECK (predecessor_id IS DISTINCT FROM id),
    CHECK ((revoked_at IS NULL) = (revoke_reason IS NULL))
);
CREATE INDEX installation_credentials_by_principal
    ON tokens.installation_credentials (principal_id, issued_at);

ALTER TABLE tokens.installation_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE tokens.installation_credentials FORCE ROW LEVEL SECURITY;
CREATE POLICY by_installation_principal ON tokens.installation_credentials
    USING (principal_id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid)
    WITH CHECK (principal_id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid);
CREATE POLICY install_admin ON tokens.installation_credentials TO cortex_install_admin
    USING (true) WITH CHECK (true);
CREATE POLICY owner_read ON tokens.installation_credentials FOR SELECT TO cortex_owner USING (true);

-- Like verify_lookup(uuid): fixed typed lookup, not proof of possession. H2 must still compare the
-- complete bearer digest in constant time, reject revoked principal/token state, and require EQUAL
-- stored/current install generations. A restore generation raise invalidates these credentials too.
CREATE FUNCTION tokens.installation_verify_lookup(p_token_id uuid)
RETURNS TABLE (
    id uuid, principal_id uuid, installation_id uuid, label text, digest bytea,
    install_gen bigint, current_install_gen bigint, issued_at timestamptz,
    first_used_at timestamptz, predecessor_id uuid, revoked_at timestamptz,
    revoke_reason text, principal_revoked_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    SELECT c.id, c.principal_id, p.installation_id, p.label, c.digest,
           c.install_gen,
           coalesce((SELECT g.gen FROM tokens.generations g
                     WHERE g.scope = 'install' AND g.scope_id = p.installation_id), 0),
           c.issued_at, c.first_used_at, c.predecessor_id, c.revoked_at,
           c.revoke_reason, p.revoked_at
    FROM tokens.installation_credentials c
    JOIN identity.installation_principals p ON p.id = c.principal_id
    WHERE c.id = p_token_id
$$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_class c
             CROSS JOIN LATERAL pg_catalog.aclexplode(c.relacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE c.oid = 'tokens.installation_credentials'::regclass AND a.grantee <> c.relowner LOOP
        EXECUTE format('REVOKE ALL ON TABLE tokens.installation_credentials FROM %s', r.who);
    END LOOP;
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc p
             CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE p.oid = 'tokens.installation_verify_lookup(uuid)'::regprocedure AND a.grantee <> p.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION tokens.installation_verify_lookup(uuid) FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION tokens.installation_verify_lookup(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION tokens.installation_verify_lookup(uuid) TO cortex_m_tokens;

REVOKE ALL ON tokens.installation_credentials FROM PUBLIC;
GRANT SELECT, INSERT ON tokens.installation_credentials TO cortex_m_tokens, cortex_install_admin;
GRANT UPDATE (first_used_at, revoked_at, revoke_reason)
    ON tokens.installation_credentials TO cortex_m_tokens, cortex_install_admin;
-- No plaintext column, DELETE privilege or authority to change a digest/principal/generation.
