DROP FUNCTION tokens.lock_installation_credential_scope(uuid);
ALTER TABLE tokens.installation_credentials
    DROP CONSTRAINT complete_overlap_deadline,
    DROP COLUMN overlap_boot_id,
    DROP COLUMN overlap_deadline_ns;
