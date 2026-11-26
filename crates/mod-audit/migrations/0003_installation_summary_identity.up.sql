-- The append-only summary has one identity per deployment, canonical peer bucket
-- and UTC minute. Retrying with a different transport request ID is still a no-op.
CREATE UNIQUE INDEX installation_failed_auth_bucket_minute
    ON audit.records (installation_id, (details->>'peer'), (details->>'minute'))
    WHERE action = 'install.failed_auth_summary' AND details ? 'minute';
