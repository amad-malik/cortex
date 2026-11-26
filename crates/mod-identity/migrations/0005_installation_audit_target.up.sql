-- Unauthenticated calls have no verified principal. The audit writer can read the
-- installed deployment ID, without grants on project rows or on installation changes.
GRANT USAGE ON SCHEMA identity TO cortex_m_audit;
GRANT SELECT (id) ON identity.installations TO cortex_m_audit;
CREATE POLICY installation_audit_target ON identity.installations FOR SELECT TO cortex_m_audit
    USING (true);
