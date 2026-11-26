CREATE POLICY by_installation_project ON tokens.tokens TO cortex_m_tokens
    USING (nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND identity.installation_owns_project(project_id));
CREATE POLICY by_installation_project ON tokens.generations FOR SELECT TO cortex_m_tokens
    USING (scope = 'project'
        AND nullif(current_setting('cortex.installation_principal_id', true), '') IS NOT NULL
        AND identity.installation_owns_project(scope_id));
