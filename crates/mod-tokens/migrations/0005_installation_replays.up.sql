CREATE TABLE tokens.installation_replays (
    principal_id uuid NOT NULL REFERENCES identity.installation_principals(id) ON DELETE RESTRICT,
    key_digest bytea NOT NULL CHECK (octet_length(key_digest) = 32),
    route text NOT NULL,
    project_id uuid,
    body_digest bytea NOT NULL CHECK (octet_length(body_digest) = 32),
    reply_token_id uuid,
    expires_at timestamptz NOT NULL DEFAULT (platform.now() + interval '24 hours'),
    PRIMARY KEY (principal_id, key_digest)
);
ALTER TABLE tokens.installation_replays ENABLE ROW LEVEL SECURITY;
ALTER TABLE tokens.installation_replays FORCE ROW LEVEL SECURITY;
CREATE POLICY by_installation_principal ON tokens.installation_replays TO cortex_m_tokens
    USING (principal_id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid)
    WITH CHECK (principal_id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid);
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_class o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.relacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'tokens.installation_replays'::regclass AND a.grantee <> o.relowner LOOP
        EXECUTE format('REVOKE ALL ON TABLE tokens.installation_replays FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON tokens.installation_replays FROM PUBLIC;
GRANT SELECT, INSERT, DELETE ON tokens.installation_replays TO cortex_m_tokens;
GRANT UPDATE (route, project_id, body_digest, reply_token_id, expires_at)
    ON tokens.installation_replays TO cortex_m_tokens;
CREATE INDEX installation_replays_by_expiry ON tokens.installation_replays (principal_id, expires_at);
