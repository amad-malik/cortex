-- Audit history is retained: refuse a downgrade that would discard installation attribution.
DO $$ BEGIN
    IF EXISTS (SELECT 1 FROM audit.records WHERE actor_kind = 'installation') THEN
        RAISE EXCEPTION 'installation audit history prevents downgrade' USING ERRCODE = '42501';
    END IF;
END $$;
DROP POLICY installation_append ON audit.records;
DROP INDEX audit.installation_call_request;
ALTER TABLE audit.records DROP CONSTRAINT installation_call_fields;
ALTER TABLE audit.records DROP CONSTRAINT installation_call_request_id;
ALTER TABLE audit.records
    DROP COLUMN installation_label, DROP COLUMN on_behalf_of,
    DROP COLUMN installation_reason_key, DROP COLUMN installation_reason_text,
    DROP COLUMN installation_route, DROP COLUMN installation_outcome, DROP COLUMN overlap_old;
ALTER TABLE audit.records DROP CONSTRAINT records_actor_kind_check;
ALTER TABLE audit.records ADD CONSTRAINT records_actor_kind_check
    CHECK (actor_kind IN ('worker', 'service', 'human', 'system', 'host'));
