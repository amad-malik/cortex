ALTER TABLE tokens.installation_replays DROP COLUMN reply_data;
DROP FUNCTION tokens.sweep_installation_replays();
DROP POLICY expire_installation_replays ON tokens.installation_replays;
DROP INDEX tokens.installation_replays_global_expiry;
