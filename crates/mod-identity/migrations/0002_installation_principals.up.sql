-- H1, Cortex 0.2.3 (Cox 14ebe632): the identity-owned part of one additive upgrade.
-- 0001 stays byte-identical. Existing projects are deliberately owned by NO installation label.
CREATE TABLE identity.installation_principals (
    id              uuid PRIMARY KEY,
    installation_id uuid NOT NULL REFERENCES identity.installations (id) ON DELETE RESTRICT,
    label           text NOT NULL CHECK (label IN ('kos', 'nuvo')),
    created_at      timestamptz NOT NULL DEFAULT platform.now(),
    revoked_at      timestamptz
);
CREATE UNIQUE INDEX installation_principals_active_label
    ON identity.installation_principals (label) WHERE revoked_at IS NULL;

ALTER TABLE identity.projects ADD COLUMN created_by_label text
    CHECK (created_by_label IS NULL OR created_by_label IN ('kos', 'nuvo'));

-- Ownership is assigned only at INSERT, from authenticated authority, never during rename or reissue.
CREATE FUNCTION identity.keep_project_creator() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.created_by_label IS DISTINCT FROM OLD.created_by_label THEN
        RAISE EXCEPTION 'project installation ownership is immutable' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION identity.keep_project_creator() FROM PUBLIC;
CREATE TRIGGER projects_keep_creator BEFORE UPDATE OF created_by_label ON identity.projects
    FOR EACH ROW EXECUTE FUNCTION identity.keep_project_creator();

ALTER TABLE identity.installation_principals ENABLE ROW LEVEL SECURITY;
ALTER TABLE identity.installation_principals FORCE ROW LEVEL SECURITY;
CREATE POLICY by_installation_principal ON identity.installation_principals
    USING (id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid)
    WITH CHECK (id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid);
CREATE POLICY install_admin ON identity.installation_principals TO cortex_install_admin
    USING (true) WITH CHECK (true);
-- The private token lookup is owned by cortex_owner and needs SELECT through FORCE RLS.
CREATE POLICY owner_read ON identity.installation_principals FOR SELECT TO cortex_owner USING (true);

-- Creator default privileges are not the authority for new credential objects. Normalize only
-- this step's objects before granting the closed role set (the audit 0001 pattern).
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_class c
             CROSS JOIN LATERAL pg_catalog.aclexplode(c.relacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE c.oid = 'identity.installation_principals'::regclass AND a.grantee <> c.relowner LOOP
        EXECUTE format('REVOKE ALL ON TABLE identity.installation_principals FROM %s', r.who);
    END LOOP;
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc p
             CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE p.oid = 'identity.keep_project_creator()'::regprocedure AND a.grantee <> p.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION identity.keep_project_creator() FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON identity.installation_principals FROM PUBLIC;
GRANT SELECT ON identity.installation_principals TO cortex_m_identity;
GRANT SELECT, INSERT ON identity.installation_principals TO cortex_install_admin;
GRANT UPDATE (revoked_at) ON identity.installation_principals TO cortex_install_admin;
-- No DELETE, no UPDATE of label/id/installation_id, and no UPDATE grant on created_by_label.
