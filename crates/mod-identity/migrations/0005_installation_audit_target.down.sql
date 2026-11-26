DROP POLICY installation_audit_target ON identity.installations;
REVOKE SELECT (id) ON identity.installations FROM cortex_m_audit;
REVOKE USAGE ON SCHEMA identity FROM cortex_m_audit;
