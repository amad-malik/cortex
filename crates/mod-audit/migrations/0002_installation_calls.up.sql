-- H1, Cortex 0.2.3: additive installation-call attribution. The generic AuditDetails API stays
-- closed (ids/codes/flags). H2 supplies a separate validated installation append API.
ALTER TABLE audit.records DROP CONSTRAINT records_actor_kind_check;
ALTER TABLE audit.records ADD CONSTRAINT records_actor_kind_check
    CHECK (actor_kind IN ('worker', 'service', 'human', 'system', 'host', 'installation'));

ALTER TABLE audit.records
    ADD COLUMN installation_label text CHECK (installation_label IN ('kos', 'nuvo')),
    ADD COLUMN on_behalf_of text CHECK (on_behalf_of IS NULL OR on_behalf_of ~
        '^(person:[A-Za-z0-9_-]{1,64}|ai_worker:[A-Za-z0-9_-]{1,64};person:[A-Za-z0-9_-]{1,64})$'),
    ADD COLUMN installation_reason_key text CHECK (installation_reason_key IN (
        'install.interface_probe', 'install.create_project', 'install.read_project',
        'install.issue_console_token', 'install.issue_credential',
        'install.custody_issue', 'install.custody_first_use',
        'install.custody_rotate', 'install.recover_create', 'install.recover_console_token',
        'install.recover_custody_rotate', 'update.interface_probe', 'update.read_project',
        'update.first_use', 'update.rotate_credential', 'uninstall.retire_project',
        'uninstall.revoke_credential')),
    ADD COLUMN installation_reason_text text CHECK (installation_reason_text IS NULL OR (
        octet_length(installation_reason_text) <= 200 AND installation_reason_text ~ '^[ -~]*$'
        AND installation_reason_text !~ 'ctx2_[0-9a-f]{32}[.][A-Za-z0-9_-]{43}')),
    ADD COLUMN installation_route text CHECK (installation_route IS NULL OR installation_route IN (
        'GET /v2/install/interface', 'GET /v2/install/projects', 'POST /v2/install/projects',
        'GET /v2/install/projects/{project_id}', 'POST /v2/install/projects/{project_id}/rename',
        'POST /v2/install/projects/{project_id}/update', 'POST /v2/install/projects/{project_id}/retire',
        'GET /v2/install/projects/{project_id}/workers', 'POST /v2/install/projects/{project_id}/workers',
        'POST /v2/install/workers/{worker_id}/rename', 'POST /v2/install/workers/{worker_id}/update',
        'POST /v2/install/workers/{worker_id}/retire', 'POST /v2/install/workers/{worker_id}/tokens/rotate',
        'POST /v2/install/workers/{worker_id}/tokens/revoke',
        'POST /v2/install/projects/{project_id}/kos-console-token',
        'POST /v2/install/projects/{project_id}/kos-console-token/rotate',
        'POST /v2/install/projects/{project_id}/kos-console-token/revoke',
        'POST /v2/install/self/rotate', 'POST /v2/install/self/revoke', 'GET /v2/health/ready',
        'local:install-credential.issue', 'local:install-credential.reissue',
        'local:install-credential.revoke', 'local:install-credential.list-projects')),
    ADD COLUMN installation_outcome text CHECK (installation_outcome IS NULL OR
        installation_outcome ~ '^[a-z][a-z0-9_]{0,63}$'),
    ADD COLUMN overlap_old boolean NOT NULL DEFAULT false,
    ADD CONSTRAINT installation_call_request_id CHECK (actor_kind <> 'installation' OR request_id IS NOT NULL),
    ADD CONSTRAINT installation_call_fields CHECK (actor_kind = 'installation' OR (
        installation_label IS NULL AND on_behalf_of IS NULL AND installation_reason_key IS NULL
        AND installation_reason_text IS NULL AND installation_route IS NULL
        AND installation_outcome IS NULL AND NOT overlap_old));

-- One canonical row per server-assigned call identity, including a replay's NEW call identity.
CREATE UNIQUE INDEX installation_call_request ON audit.records (request_id)
    WHERE actor_kind = 'installation';
-- Install-level reads and denials have no project. This grants INSERT only; it grants no
-- install-wide read access and does not relax old actor kinds' project RLS.
CREATE POLICY installation_append ON audit.records FOR INSERT TO cortex_m_audit
    WITH CHECK (actor_kind = 'installation');
-- Existing append-only trigger and restrictive INSERT/SELECT grants remain unchanged.
