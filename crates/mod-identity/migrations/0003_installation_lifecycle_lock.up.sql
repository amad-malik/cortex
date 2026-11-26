-- Allow the narrowly scoped token lifecycle function to take the same installation
-- row lock as local issue, reissue and revoke. The owner still cannot change the row
-- through this policy. The installation context is set by ModuleTx.
CREATE POLICY lifecycle_lock_owner ON identity.installations TO cortex_owner
    USING (EXISTS (
        SELECT 1 FROM identity.installation_principals p
        WHERE p.installation_id = installations.id
          AND p.id = nullif(current_setting('cortex.installation_principal_id', true), '')::uuid
    ))
    WITH CHECK (false);
