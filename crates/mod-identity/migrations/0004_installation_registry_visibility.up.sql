-- The installation transaction has no worker or project setting. Its current principal
-- can read the registry only for projects whose installation and immutable label match.
CREATE POLICY by_installation_principal ON identity.projects FOR SELECT TO cortex_m_identity
    USING (EXISTS (
        SELECT 1 FROM identity.installation_principals p
        WHERE p.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
          AND p.installation_id = projects.installation_id AND p.label = projects.created_by_label
          AND p.revoked_at IS NULL
    ));

CREATE POLICY by_installation_project ON identity.workers FOR SELECT TO cortex_m_identity
    USING (
        nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = workers.project_id)
    );
CREATE POLICY by_installation_project ON identity.names FOR SELECT TO cortex_m_identity
    USING (
        nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = names.project_id)
    );
CREATE POLICY by_installation_project ON identity.team_members FOR SELECT TO cortex_m_identity
    USING (
        nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND EXISTS (SELECT 1 FROM identity.projects p WHERE p.id = team_members.project_id)
    );
