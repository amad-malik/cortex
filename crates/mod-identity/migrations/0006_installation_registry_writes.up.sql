CREATE POLICY install_project_create ON identity.projects FOR INSERT TO cortex_m_identity
    WITH CHECK (EXISTS (
        SELECT 1 FROM identity.installation_principals p
        WHERE p.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
          AND p.installation_id = projects.installation_id AND p.label = projects.created_by_label
          AND p.revoked_at IS NULL
    ));

CREATE POLICY install_workers_write ON identity.workers TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = workers.project_id));
CREATE POLICY install_names_write ON identity.names TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = names.project_id));
CREATE POLICY install_teams_read ON identity.teams FOR SELECT TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = teams.project_id));
CREATE POLICY install_team_members_write ON identity.team_members TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = team_members.project_id));

CREATE TABLE identity.install_project_metadata (
    project_id uuid PRIMARY KEY REFERENCES identity.projects(id),
    display_name text,
    description text,
    labels jsonb NOT NULL DEFAULT '{}',
    retired_at timestamptz
);
CREATE TABLE identity.install_worker_metadata (
    worker_id uuid PRIMARY KEY,
    project_id uuid NOT NULL,
    display_name text,
    reports_to uuid,
    profile_ref jsonb,
    FOREIGN KEY (worker_id, project_id) REFERENCES identity.workers(id, project_id),
    FOREIGN KEY (reports_to, project_id) REFERENCES identity.workers(id, project_id),
    CHECK (reports_to IS DISTINCT FROM worker_id)
);
ALTER TABLE identity.install_project_metadata ENABLE ROW LEVEL SECURITY;
ALTER TABLE identity.install_project_metadata FORCE ROW LEVEL SECURITY;
ALTER TABLE identity.install_worker_metadata ENABLE ROW LEVEL SECURITY;
ALTER TABLE identity.install_worker_metadata FORCE ROW LEVEL SECURITY;
CREATE POLICY install_projects_metadata ON identity.install_project_metadata TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = install_project_metadata.project_id));
CREATE POLICY install_workers_metadata ON identity.install_worker_metadata TO cortex_m_identity
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = install_worker_metadata.project_id));
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_class o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.relacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'identity.install_project_metadata'::regclass AND a.grantee <> o.relowner LOOP
        EXECUTE format('REVOKE ALL ON TABLE identity.install_project_metadata FROM %s', r.who);
    END LOOP;
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_class o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.relacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'identity.install_worker_metadata'::regclass AND a.grantee <> o.relowner LOOP
        EXECUTE format('REVOKE ALL ON TABLE identity.install_worker_metadata FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON identity.install_project_metadata, identity.install_worker_metadata FROM PUBLIC;
GRANT SELECT, INSERT ON identity.install_project_metadata, identity.install_worker_metadata TO cortex_m_identity;
GRANT UPDATE (display_name, description, labels, retired_at)
    ON identity.install_project_metadata TO cortex_m_identity;
GRANT UPDATE (display_name, reports_to, profile_ref)
    ON identity.install_worker_metadata TO cortex_m_identity;

-- The lead ID is still permanent. Only a transaction that has retired the whole
-- owned project may retire its lead; ordinary worker retirement keeps its rule.
CREATE OR REPLACE FUNCTION identity.refuse_lead_retire() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.state = 'retired' AND OLD.state <> 'retired'
       AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.lead_worker_id = NEW.id) THEN
        IF nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL THEN
            IF EXISTS (
                SELECT 1 FROM identity.install_project_metadata m
                JOIN identity.projects p ON p.id = m.project_id
                WHERE p.lead_worker_id = NEW.id AND m.retired_at IS NOT NULL
            ) THEN
                RETURN NEW;
            END IF;
        END IF;
        RAISE EXCEPTION 'a project lead cannot be retired' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END $$;

CREATE POLICY install_project_seal ON identity.projects FOR UPDATE TO cortex_m_identity
    USING (EXISTS (
        SELECT 1 FROM identity.installation_principals p
        WHERE p.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
          AND p.installation_id = projects.installation_id AND p.label = projects.created_by_label
          AND p.revoked_at IS NULL
    ))
    WITH CHECK (state = 'sealed' AND EXISTS (
        SELECT 1 FROM identity.installation_principals p
        WHERE p.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
          AND p.installation_id = projects.installation_id AND p.label = projects.created_by_label
          AND p.revoked_at IS NULL
    ));

-- A worker insert and whole-project retirement must linearize on the project row,
-- including legacy writers that started before the lead's credential was revoked.
CREATE FUNCTION identity.guard_retired_project_worker() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE state_now text;
BEGIN
    SELECT p.state INTO state_now FROM identity.projects p
      WHERE p.id = NEW.project_id AND p.created_by_label IS NOT NULL FOR SHARE;
    IF state_now = 'sealed' THEN
        RAISE EXCEPTION 'installation project is sealed' USING ERRCODE = '23514',
            CONSTRAINT = 'installation_project_sealed';
    END IF;
    RETURN NEW;
END $$;
DO $$
DECLARE r record;
BEGIN
    FOR r IN SELECT DISTINCT CASE WHEN a.grantee = 0 THEN 'PUBLIC'
                    ELSE pg_catalog.quote_ident(g.rolname) END AS who
             FROM pg_catalog.pg_proc o
             CROSS JOIN LATERAL pg_catalog.aclexplode(o.proacl) a
             LEFT JOIN pg_catalog.pg_roles g ON g.oid = a.grantee
             WHERE o.oid = 'identity.guard_retired_project_worker()'::regprocedure AND a.grantee <> o.proowner LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION identity.guard_retired_project_worker() FROM %s', r.who);
    END LOOP;
END $$;
REVOKE ALL ON FUNCTION identity.guard_retired_project_worker() FROM PUBLIC;
CREATE TRIGGER no_workers_after_install_retire BEFORE INSERT ON identity.workers
    FOR EACH ROW EXECUTE FUNCTION identity.guard_retired_project_worker();
