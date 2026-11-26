//! H1 additive installation-credential schema (Cox 14ebe632, Kai 6f105d9d).
//! Cells are committed before the migration implementation. Their first execution is deliberately
//! deferred until Cox's Linux-release END row; this file is not an executed RED receipt.
use cortex_db::OwnerConn;
use cortex_db::migrate::{MigrationSet, apply, platform_migrations};
use cortex_module::Piece;
use cortex_testkit::{TestDb, empty_db};
use sqlx::Row;

const INSTALLATION: &str = "0193e6a0-0000-7000-8000-000000000001";
const PROJECT: &str = "0193e6a0-0000-7000-8000-000000000002";
const PRINCIPAL: &str = "0193e6a0-0000-7000-8000-000000000004";
const TOKEN: &str = "0193e6a0-0000-7000-8000-000000000005";

fn sets() -> [MigrationSet; 3] {
    [
        mod_audit::AuditPiece::new().migrations(),
        mod_identity::ModIdentity::new().migrations(),
        mod_tokens::ModTokens::new().migrations(),
    ]
}

async fn old_database(tag: &str) -> TestDb {
    let db = empty_db(tag).await;
    let mut owner = OwnerConn::connect(&db.owner_config()).await.expect("owner");
    apply(&mut owner, &platform_migrations())
        .await
        .expect("platform");
    for mut set in sets() {
        set.steps.retain(|step| step.version == 1);
        apply(&mut owner, &set).await.expect("0.2.2 schema");
    }
    let mut admin = db.admin().await;
    // The deferred permanent-lead foreign key is satisfied in this same transaction.
    sqlx::raw_sql(
        "BEGIN; \
         INSERT INTO identity.installations (id, label) \
           VALUES ('0193e6a0-0000-7000-8000-000000000001', 'legacy'); \
         INSERT INTO identity.projects (id, installation_id, lead_worker_id) \
           VALUES ('0193e6a0-0000-7000-8000-000000000002', \
                   '0193e6a0-0000-7000-8000-000000000001', \
                   '0193e6a0-0000-7000-8000-000000000003'); \
         INSERT INTO identity.workers (id, project_id, kind) \
           VALUES ('0193e6a0-0000-7000-8000-000000000003', \
                   '0193e6a0-0000-7000-8000-000000000002', 'worker'); \
         COMMIT;",
    )
    .execute(&mut admin)
    .await
    .expect("legacy rows");
    db
}

async fn upgrade(db: &TestDb) {
    let mut owner = OwnerConn::connect(&db.owner_config()).await.expect("owner");
    for set in sets() {
        apply(&mut owner, &set).await.expect("additive H1 upgrade");
    }
}

async fn principal(admin: &mut sqlx::PgConnection) {
    sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ($1::uuid, $2::uuid, 'kos')",
    )
    .bind(PRINCIPAL)
    .bind(INSTALLATION)
    .execute(admin)
    .await
    .expect("principal");
}

async fn credential(admin: &mut sqlx::PgConnection) {
    sqlx::query(
        "INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen) \
         VALUES ($1::uuid, $2::uuid, $3, 0)",
    )
    .bind(TOKEN)
    .bind(PRINCIPAL)
    .bind(vec![7_u8; 32])
    .execute(admin)
    .await
    .expect("credential digest");
}

fn state(error: &sqlx::Error) -> Option<String> {
    error
        .as_database_error()
        .and_then(|e| e.code().map(|c| c.into_owned()))
}

#[tokio::test]
async fn h1_01_upgrade_preserves_existing_project_facts_and_does_not_claim_them() {
    let db = old_database("h1_01").await;
    let mut admin = db.admin().await;
    let before: String = sqlx::query_scalar(
        "SELECT row(id, installation_id, lead_worker_id, token_lifetime_days, state, created_at)::text \
         FROM identity.projects WHERE id = $1::uuid",
    ).bind(PROJECT).fetch_one(&mut admin).await.expect("before");
    upgrade(&db).await;
    let (after, ownership): (String, Option<String>) = sqlx::query_as(
        "SELECT row(id, installation_id, lead_worker_id, token_lifetime_days, state, created_at)::text, \
                created_by_label FROM identity.projects WHERE id = $1::uuid",
    ).bind(PROJECT).fetch_one(&mut admin).await.expect("new nullable ownership");
    assert_eq!(before, after, "existing project facts changed");
    assert_eq!(
        ownership, None,
        "an existing project was claimed by a label"
    );
    upgrade(&db).await;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM identity.projects")
        .fetch_one(&mut admin)
        .await
        .expect("idempotent upgrade");
    assert_eq!(count, 1);
}

#[tokio::test]
async fn h1_02_label_is_unique_while_active_and_old_principals_stay_in_history() {
    let db = old_database("h1_02").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    let duplicate = sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ('0193e6a0-0000-7000-8000-000000000006', $1::uuid, 'kos')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect_err("second active label refused");
    assert_eq!(state(&duplicate).as_deref(), Some("23505"));
    let invalid = sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ('0193e6a0-0000-7000-8000-000000000007', $1::uuid, 'other')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect_err("label closed to kos and nuvo");
    assert_eq!(state(&invalid).as_deref(), Some("23514"));
    sqlx::query("UPDATE identity.installation_principals SET revoked_at = platform.now() WHERE id = $1::uuid")
        .bind(PRINCIPAL).execute(&mut admin).await.expect("retire principal");
    sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ('0193e6a0-0000-7000-8000-000000000006', $1::uuid, 'kos')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect("new active principal");
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM identity.installation_principals")
        .fetch_one(&mut admin)
        .await
        .expect("history retained");
    assert_eq!(count, 2);
}

#[tokio::test]
async fn h1_03_token_lookup_exposes_restore_generation_and_never_a_plaintext_column() {
    let db = old_database("h1_03").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    credential(&mut admin).await;
    let bad = sqlx::query(
        "INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen) \
         VALUES ('0193e6a0-0000-7000-8000-000000000006', $1::uuid, $2, 0)",
    )
    .bind(PRINCIPAL)
    .bind(vec![1_u8; 31])
    .execute(&mut admin)
    .await
    .expect_err("digest length");
    assert_eq!(state(&bad).as_deref(), Some("23514"));
    let columns: Vec<String> = sqlx::query_scalar(
        "SELECT column_name::text FROM information_schema.columns \
         WHERE table_schema = 'tokens' AND table_name = 'installation_credentials'",
    )
    .fetch_all(&mut admin)
    .await
    .expect("columns");
    assert!(
        !columns
            .iter()
            .any(|s| matches!(s.as_str(), "token" | "bearer" | "secret" | "plaintext"))
    );
    let before: (i64, i64) = sqlx::query_as(
        "SELECT install_gen, current_install_gen FROM tokens.installation_verify_lookup($1::uuid)",
    )
    .bind(TOKEN)
    .fetch_one(&mut admin)
    .await
    .expect("generation before restore");
    assert_eq!(before, (0, 0));
    sqlx::query(
        "INSERT INTO tokens.generations (scope, scope_id, gen) VALUES ('install', $1::uuid, 1)",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect("restore install-generation raise");
    let after: (i64, i64) = sqlx::query_as(
        "SELECT install_gen, current_install_gen FROM tokens.installation_verify_lookup($1::uuid)",
    )
    .bind(TOKEN)
    .fetch_one(&mut admin)
    .await
    .expect("generation after restore");
    assert_eq!(
        after,
        (0, 1),
        "H2 verification must reject this generation mismatch"
    );
}

#[tokio::test]
async fn h1_04_credentials_are_forced_rls_and_the_private_lookup_is_not_public() {
    let db = old_database("h1_04").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    credential(&mut admin).await;
    let forced: bool = sqlx::query_scalar(
        "SELECT relrowsecurity AND relforcerowsecurity FROM pg_class \
         WHERE oid = 'tokens.installation_credentials'::regclass",
    )
    .fetch_one(&mut admin)
    .await
    .expect("forced RLS");
    assert!(forced);
    let public: bool = sqlx::query_scalar(
        "SELECT has_function_privilege('cortex_base', 'tokens.installation_verify_lookup(uuid)', 'EXECUTE')",
    ).fetch_one(&mut admin).await.expect("public lookup privilege");
    assert!(!public);
    sqlx::raw_sql("SET ROLE cortex_m_tokens")
        .execute(&mut admin)
        .await
        .expect("tokens role");
    let hidden: i64 = sqlx::query_scalar("SELECT count(*) FROM tokens.installation_credentials")
        .fetch_one(&mut admin)
        .await
        .expect("no installation context");
    assert_eq!(hidden, 0);
    let found: i64 =
        sqlx::query_scalar("SELECT count(*) FROM tokens.installation_verify_lookup($1::uuid)")
            .bind(TOKEN)
            .fetch_one(&mut admin)
            .await
            .expect("private verification lookup");
    assert_eq!(found, 1);
    sqlx::query("SELECT set_config('cortex.installation_principal_id', $1, false)")
        .bind(PRINCIPAL)
        .execute(&mut admin)
        .await
        .expect("typed installation transaction setting");
    let own: i64 = sqlx::query_scalar("SELECT count(*) FROM tokens.installation_credentials")
        .fetch_one(&mut admin)
        .await
        .expect("own installation credential");
    assert_eq!(own, 1);
}

#[tokio::test]
async fn h1_05_install_audit_holds_attribution_outcome_and_overlap_without_mutable_history() {
    let db = old_database("h1_05").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    sqlx::raw_sql("SET ROLE cortex_m_audit")
        .execute(&mut admin)
        .await
        .expect("audit role");
    sqlx::query(
        "INSERT INTO audit.records \
         (id, installation_id, actor_kind, actor_id, action, outcome, request_id, \
          installation_label, on_behalf_of, installation_reason_key, installation_reason_text, \
          installation_route, installation_outcome, overlap_old) \
         VALUES ('0193e6a0-0000-7000-8000-000000000008', $1::uuid, 'installation', \
                 'installation:kos', 'install.call', 'denied', \
                 '0193e6a0-0000-7000-8000-000000000009', 'kos', 'person:fixture', \
                 'install.read_project', 'fixture reason', 'GET /v2/install/projects/{project_id}', \
                 'not_found', true)",
    ).bind(INSTALLATION).execute(&mut admin).await.expect("install-level denial audit");
    sqlx::raw_sql("RESET ROLE")
        .execute(&mut admin)
        .await
        .expect("admin");
    let row = sqlx::query(
        "SELECT installation_label, on_behalf_of, installation_reason_key, installation_reason_text, \
                installation_outcome, overlap_old FROM audit.records WHERE actor_kind = 'installation'",
    ).fetch_one(&mut admin).await.expect("one audited call");
    assert_eq!(row.get::<String, _>("installation_label"), "kos");
    assert_eq!(row.get::<String, _>("on_behalf_of"), "person:fixture");
    assert_eq!(
        row.get::<String, _>("installation_reason_key"),
        "install.read_project"
    );
    assert_eq!(
        row.get::<String, _>("installation_reason_text"),
        "fixture reason"
    );
    assert_eq!(row.get::<String, _>("installation_outcome"), "not_found");
    assert!(row.get::<bool, _>("overlap_old"));
    for statement in [
        "UPDATE audit.records SET overlap_old = false",
        "DELETE FROM audit.records",
    ] {
        // These are fixed, test-owned SQL statements, not request input.
        let err = sqlx::raw_sql(sqlx::AssertSqlSafe(statement))
            .execute(&mut admin)
            .await
            .expect_err("history remains append-only, including for admin");
        assert_eq!(state(&err).as_deref(), Some("42501"));
    }
}

#[tokio::test]
async fn h1_08_installer_issue_and_root_custody_have_distinct_auditable_reason_keys() {
    // W1-317 / Cox d0c00b49: this cell precedes the new key in the unreleased H1 CHECK.
    let db = old_database("h1_08").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    sqlx::raw_sql("SET ROLE cortex_m_audit")
        .execute(&mut admin)
        .await
        .expect("audit role");
    for (n, reason, route) in [
        (
            20,
            "install.issue_credential",
            "local:install-credential.issue",
        ),
        (
            21,
            "install.custody_issue",
            "local:install-credential.reissue",
        ),
    ] {
        sqlx::query(
            "INSERT INTO audit.records \
             (id, installation_id, actor_kind, actor_id, action, outcome, request_id, \
              installation_label, on_behalf_of, installation_reason_key, \
              installation_route, installation_outcome) \
             VALUES ($1::uuid, $2::uuid, 'installation', 'installation:kos', \
                     'install.call', 'allowed', $3::uuid, 'kos', 'person:fixture', \
                     $4, $5, 'issued')",
        )
        .bind(format!("0193e6a0-0000-7000-8000-{n:012}"))
        .bind(INSTALLATION)
        .bind(format!("0193e6a0-0000-7000-8000-{:012}", n + 10))
        .bind(reason)
        .bind(route)
        .execute(&mut admin)
        .await
        .expect("both installation issue acts are auditable without conflating their reasons");
    }
    let bad = sqlx::query(
        "INSERT INTO audit.records \
         (id, installation_id, actor_kind, actor_id, action, outcome, request_id, \
          installation_label, on_behalf_of, installation_reason_key, \
          installation_route, installation_outcome) \
         VALUES ('0193e6a0-0000-7000-8000-000000000022', $1::uuid, 'installation', \
                 'installation:kos', 'install.call', 'allowed', \
                 '0193e6a0-0000-7000-8000-000000000032', 'kos', 'person:fixture', \
                 'install.issue_credentials', 'local:install-credential.issue', 'issued')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect_err("adding one key must not open the reason allowlist");
    assert_eq!(state(&bad).as_deref(), Some("23514"));
    sqlx::raw_sql("RESET ROLE")
        .execute(&mut admin)
        .await
        .expect("admin");
    let reasons: Vec<String> = sqlx::query_scalar(
        "SELECT installation_reason_key FROM audit.records \
         WHERE actor_kind = 'installation' ORDER BY id",
    )
    .fetch_all(&mut admin)
    .await
    .expect("retained distinct reason keys");
    assert_eq!(
        reasons,
        ["install.issue_credential", "install.custody_issue"]
    );
}

#[tokio::test]
async fn h1_06_creator_default_privileges_do_not_expose_new_credentials_or_lookup() {
    let db = old_database("h1_06").await;
    let mut admin = db.admin().await;
    sqlx::raw_sql(
        "ALTER DEFAULT PRIVILEGES FOR ROLE cortex_owner GRANT SELECT, DELETE ON TABLES TO cortex_base; \
         ALTER DEFAULT PRIVILEGES FOR ROLE cortex_owner GRANT EXECUTE ON FUNCTIONS TO cortex_base;",
    ).execute(&mut admin).await.expect("hostile creator defaults in this isolated database");
    upgrade(&db).await;
    for relation in [
        "identity.installation_principals",
        "tokens.installation_credentials",
        "tokens.installation_replays",
        "identity.install_project_metadata",
        "identity.install_worker_metadata",
    ] {
        let leaked: bool = sqlx::query_scalar(
            "SELECT has_table_privilege('cortex_base', $1::text, 'SELECT') \
                 OR has_table_privilege('cortex_base', $1::text, 'DELETE')",
        )
        .bind(relation)
        .fetch_one(&mut admin)
        .await
        .expect("new table ACL");
        assert!(!leaked, "creator default grants survived for {relation}");
    }
    for function in [
        "tokens.installation_verify_lookup(uuid)",
        "tokens.lock_installation_credential_scope(uuid)",
        "tokens.installation_overlap_deadline(uuid)",
        "tokens.sweep_installation_replays()",
        "identity.installation_owns_project(uuid)",
        "identity.guard_retired_project_worker()",
    ] {
        let leaked: bool =
            sqlx::query_scalar("SELECT has_function_privilege('cortex_base', $1::text, 'EXECUTE')")
                .bind(function)
                .fetch_one(&mut admin)
                .await
                .expect("private function ACL");
        assert!(
            !leaked,
            "creator default EXECUTE grant survived for {function}"
        );
    }
}

#[tokio::test]
async fn h1_07_r9_local_project_inventory_is_an_audited_read() {
    let db = old_database("h1_07").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    sqlx::raw_sql("SET ROLE cortex_m_audit")
        .execute(&mut admin)
        .await
        .expect("audit role");
    sqlx::query(
        "INSERT INTO audit.records \
         (id, installation_id, actor_kind, actor_id, action, outcome, request_id, \
          installation_label, on_behalf_of, installation_reason_key, \
          installation_route, installation_outcome) \
         VALUES ('0193e6a0-0000-7000-8000-000000000008', $1::uuid, 'installation', \
                 'installation:kos', 'install.call', 'allowed', \
                 '0193e6a0-0000-7000-8000-000000000009', 'kos', 'person:fixture', \
                 'install.read_project', 'local:install-credential.list-projects', 'allowed')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect("r9 local read audit route");
}

async fn installation_pool(db: &TestDb, modules: &[&str]) -> cortex_db::DbPool {
    use cortex_types::SystemClock;
    use std::sync::Arc;
    // empty_db creates piece roles but only grants fixture-module memberships. Mirror the real
    // installer's fixed core-role memberships before testing production module transactions.
    let mut admin = db.admin().await;
    sqlx::raw_sql("GRANT cortex_m_audit, cortex_m_identity, cortex_m_tokens TO cortex_app")
        .execute(&mut admin)
        .await
        .expect("installer-equivalent core module memberships");
    cortex_db::DbPool::connect(&db.db_config(modules, Arc::new(SystemClock)))
        .await
        .expect("module pool")
}

#[tokio::test]
async fn h2_01_real_installation_lookup_maps_digest_principal_and_restore_generation() {
    use cortex_types::{InstallationLabel, InstallationPrincipalId, SystemClock, TokenId};
    use mod_tokens::installation::{SqlStore, Store};
    use std::sync::Arc;
    let db = old_database("h2_01").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    credential(&mut admin).await;
    let clock = Arc::new(SystemClock);
    let pool = Arc::new(installation_pool(&db, &["tokens"]).await);
    let store = SqlStore::new(pool, clock);
    let id = TokenId::parse(TOKEN).unwrap();
    let row = store
        .lookup(&id)
        .await
        .expect("private lookup")
        .expect("found");
    assert_eq!(row.id, id);
    assert_eq!(
        row.principal,
        InstallationPrincipalId::parse(PRINCIPAL).unwrap()
    );
    assert_eq!(row.label, InstallationLabel::Kos);
    assert_eq!(row.digest, [7_u8; 32]);
    assert_eq!((row.generation, row.current_generation), (0, 0));
    assert!(!row.revoked && !row.principal_revoked);
    sqlx::query(
        "INSERT INTO tokens.generations (scope, scope_id, gen) VALUES ('install', $1::uuid, 9)",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .expect("restore high generation");
    let row = store.lookup(&id).await.unwrap().unwrap();
    assert_eq!((row.generation, row.current_generation), (0, 9));
    let unknown = TokenId::new(&SystemClock);
    assert!(store.lookup(&unknown).await.unwrap().is_none());
}

fn install_request() -> cortex_module::installation::Ctx {
    use cortex_module::installation::{Ctx, Principal};
    use cortex_types::{
        InstallationId, InstallationLabel, InstallationPrincipalId, RequestId, TokenId,
    };
    Ctx::new(
        Principal {
            principal: InstallationPrincipalId::parse(PRINCIPAL).unwrap(),
            installation: InstallationId::parse(INSTALLATION).unwrap(),
            label: InstallationLabel::Kos,
            token: TokenId::parse(TOKEN).unwrap(),
            generation: 0,
            overlap_old: false,
        },
        RequestId::parse("0193e6a0-0000-7000-8000-000000000099").unwrap(),
    )
}

#[tokio::test]
async fn h2_02_installation_context_drives_real_h1_principal_rls_without_a_worker_or_project() {
    use cortex_types::ModuleId;
    let db = old_database("h2_02").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ('0193e6a0-0000-7000-8000-000000000006', $1::uuid, 'nuvo')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .unwrap();
    let pool = installation_pool(&db, &["identity"]).await;
    let request = install_request();
    let mut tx = request
        .begin(&pool, &ModuleId::parse("identity").unwrap())
        .await
        .unwrap();
    assert!(tx.context().project.is_none());
    assert_eq!(
        tx.context().actor,
        cortex_db::Actor::Installation(request.principal().principal)
    );
    let role: String = sqlx::query_scalar("SELECT current_user::text")
        .fetch_one(tx.executor().unwrap())
        .await
        .unwrap();
    assert_eq!(role, "cortex_m_identity");
    let labels: Vec<String> =
        sqlx::query_scalar("SELECT label FROM identity.installation_principals ORDER BY label")
            .fetch_all(tx.executor().unwrap())
            .await
            .unwrap();
    assert_eq!(
        labels,
        ["kos"],
        "H1 FORCE RLS hides the other installation principal"
    );
    tx.rollback().await.unwrap();
}

#[tokio::test]
async fn h2_03_generic_audit_refuses_installation_calls_and_cannot_commit_an_incomplete_row() {
    use cortex_db::DbError;
    use cortex_module::{AuditDetails, AuditTarget, PortError};
    use cortex_types::{InstallationPrincipalId, ModuleId, ProblemCodeMinter, RequestId};
    let db = old_database("h2_03").await;
    upgrade(&db).await;
    let pool = installation_pool(&db, &["identity", "tokens", "audit"]).await;
    // This binary previously needed no minter; only this cell assembles the real core registry.
    let minter = ProblemCodeMinter::take().unwrap();
    let pieces = cortex_server::assembly::compiled();
    let enabled: Vec<ModuleId> = pieces
        .iter()
        .map(|piece| ModuleId::parse(piece.manifest().id).unwrap())
        .collect();
    let registry = cortex_server::assembly::assemble_with(pieces, &enabled, &minter).unwrap();
    let sink = registry.ports().audit().unwrap();
    // Exercise the audit boundary independently of the higher-level Ctx constructor.
    let mut tx = cortex_db::ModuleTx::begin(
        &pool,
        cortex_db::TxContext {
            actor: cortex_db::Actor::Installation(
                InstallationPrincipalId::parse(PRINCIPAL).unwrap(),
            ),
            module: ModuleId::parse("identity").unwrap(),
            project: None,
            request_id: RequestId::parse("0193e6a0-0000-7000-8000-000000000099").unwrap(),
        },
        cortex_db::TxOptions::default(),
    )
    .await
    .unwrap();
    let error = sink
        .record(
            &mut tx,
            "worker.created",
            AuditTarget::None,
            AuditDetails::new(),
        )
        .await
        .unwrap_err();
    assert!(matches!(error, PortError::Db(DbError::Other(ref text))
        if text == "installation call audit requires dedicated port"));
    assert!(
        tx.commit().await.is_err(),
        "failed legacy append must poison commit"
    );
    let mut admin = db.admin().await;
    let count: i64 = sqlx::query_scalar("SELECT count(*) FROM audit.records")
        .fetch_one(&mut admin)
        .await
        .unwrap();
    assert_eq!(
        count, 0,
        "no call may be recorded without its installation attribution"
    );
}

#[tokio::test]
async fn h2_04_dedicated_install_audit_commits_once_and_rolls_back_on_duplicate() {
    use cortex_db::DbError;
    use cortex_module::PortError;
    use cortex_module::installation::{Attribution, HttpOperation};
    use cortex_types::ModuleId;
    use mod_audit::installation::{Outcome, Target, record};

    let db = old_database("h2_04").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    let pool = installation_pool(&db, &["identity", "audit"]).await;
    let request = install_request();
    let attribution = Attribution::parse(
        "person:fixture",
        "install.interface_probe: fixture reason",
        |_| false,
    )
    .unwrap();
    let identity = ModuleId::parse("identity").unwrap();
    let mut tx = request.begin(&pool, &identity).await.unwrap();
    record(
        &mut tx,
        &request,
        HttpOperation::Interface,
        &attribution,
        Target::None,
        Outcome::Allowed,
    )
    .await
    .unwrap();
    tx.commit().await.unwrap();

    let rows = sqlx::query(
        "SELECT installation_id::text, project_id::text, actor_id, installation_label, on_behalf_of, \
                installation_reason_key, installation_reason_text, installation_route, \
                installation_outcome, request_id::text, overlap_old, details::text \
         FROM audit.records WHERE actor_kind = 'installation'",
    )
    .fetch_all(&mut admin)
    .await
    .unwrap();
    assert_eq!(rows.len(), 1);
    let row = &rows[0];
    for (column, expected) in [
        ("installation_id", INSTALLATION),
        ("actor_id", "installation:kos"),
        ("installation_label", "kos"),
        ("on_behalf_of", "person:fixture"),
        ("installation_reason_key", "install.interface_probe"),
        ("installation_reason_text", "fixture reason"),
        ("installation_route", "GET /v2/install/interface"),
        ("installation_outcome", "allowed"),
        ("request_id", "0193e6a0-0000-7000-8000-000000000099"),
        ("details", "{}"),
    ] {
        assert_eq!(row.get::<String, _>(column), expected, "{column}");
    }
    assert_eq!(row.get::<Option<String>, _>("project_id"), None);
    assert!(!row.get::<bool, _>("overlap_old"));

    async fn write_owned_pair(tx: &mut cortex_db::ModuleTx, project: &str, lead: &str) {
        let projects = sqlx::query(
            "INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) \
             VALUES ($1::uuid, $2::uuid, $3::uuid, 'kos')",
        )
        .bind(project)
        .bind(INSTALLATION)
        .bind(lead)
        .execute(tx.executor().unwrap())
        .await
        .unwrap()
        .rows_affected();
        assert_eq!(
            projects, 1,
            "owned project create is an approved scoped write"
        );
        let workers = sqlx::query(
            "INSERT INTO identity.workers (id, project_id, kind) VALUES ($1::uuid, $2::uuid, 'worker')",
        )
        .bind(lead)
        .bind(project)
        .execute(tx.executor().unwrap())
        .await
        .unwrap()
        .rows_affected();
        assert_eq!(workers, 1, "the lead completes the deferred project key");
    }

    const CONTROL_PROJECT: &str = "0193e6a0-0000-7000-8000-0000000000a2";
    const CONTROL_LEAD: &str = "0193e6a0-0000-7000-8000-0000000000a3";
    const ROLLBACK_PROJECT: &str = "0193e6a0-0000-7000-8000-0000000000a4";
    const ROLLBACK_LEAD: &str = "0193e6a0-0000-7000-8000-0000000000a5";
    let mut control = request.begin(&pool, &identity).await.unwrap();
    write_owned_pair(&mut control, CONTROL_PROJECT, CONTROL_LEAD).await;
    control
        .commit()
        .await
        .expect("the scoped write commits without an audit error");
    let committed: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM identity.projects WHERE id = $1::uuid), \
                (SELECT count(*) FROM identity.workers WHERE id = $2::uuid)",
    )
    .bind(CONTROL_PROJECT)
    .bind(CONTROL_LEAD)
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        committed,
        (1, 1),
        "the control has a valid project and lead"
    );

    let mut tx = request.begin(&pool, &identity).await.unwrap();
    write_owned_pair(&mut tx, ROLLBACK_PROJECT, ROLLBACK_LEAD).await;
    let duplicate = record(
        &mut tx,
        &request,
        HttpOperation::Interface,
        &attribution,
        Target::None,
        Outcome::Allowed,
    )
    .await;
    assert_eq!(
        duplicate,
        Err(PortError::Db(DbError::Constraint {
            name: "installation_call_request".into(),
        })),
        "the duplicate audit request, not the valid project, poisons the transaction"
    );
    assert!(tx.commit().await.is_err());
    let absent: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM identity.projects WHERE id = $1::uuid), \
                (SELECT count(*) FROM identity.workers WHERE id = $2::uuid)",
    )
    .bind(ROLLBACK_PROJECT)
    .bind(ROLLBACK_LEAD)
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        absent,
        (0, 0),
        "the earlier scoped write must roll back with a failed audit append"
    );
}

#[tokio::test]
async fn h2_lifecycle_rotation_window_replacement_and_first_use_are_transactional() {
    use cortex_module::installation::Ctx;
    use cortex_types::{ModuleId, RequestId, SystemClock};
    use mod_tokens::installation::lifecycle;
    use mod_tokens::installation::lifecycle::LockError;
    use mod_tokens::overlap::{BootId, OVERLAP_NS, Snapshot};

    let db = old_database("h2_lifecycle").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    credential(&mut admin).await;
    let pool = installation_pool(&db, &["identity", "tokens"]).await;
    let old = install_request();
    let tokens = ModuleId::parse("tokens").unwrap();
    let boot = BootId::parse("11111111-1111-1111-1111-111111111111").unwrap();
    let snapshot = |monotonic_ns| Snapshot {
        boot_id: Some(boot.clone()),
        monotonic_ns,
    };

    let mut tx = old.begin(&pool, &tokens).await.unwrap();
    let locked = lifecycle::lock(&mut tx, old.principal(), || snapshot(10))
        .await
        .expect("initial credential is active");
    assert!(!locked.overlap_old());
    let first = locked
        .rotate(&mut tx, &SystemClock, &snapshot(10))
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let mut tx = old.begin(&pool, &tokens).await.unwrap();
    let locked = lifecycle::lock(&mut tx, old.principal(), || snapshot(100))
        .await
        .expect("old credential has a remaining window");
    assert!(locked.overlap_old());
    let second = locked
        .rotate(&mut tx, &SystemClock, &snapshot(100))
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let req_for = |id| {
        let mut principal = old.principal().clone();
        principal.token = id;
        Ctx::new(principal, RequestId::new(&SystemClock))
    };
    let superseded = req_for(first.id());
    let mut tx = superseded.begin(&pool, &tokens).await.unwrap();
    assert!(matches!(
        lifecycle::lock(&mut tx, superseded.principal(), || snapshot(101)).await,
        Err(LockError::Revoked)
    ));
    tx.rollback().await.unwrap();

    let mut tx = old.begin(&pool, &tokens).await.unwrap();
    assert!(
        matches!(
            lifecycle::lock(&mut tx, old.principal(), || snapshot(10 + OVERLAP_NS)).await,
            Err(LockError::Revoked)
        ),
        "a lost reply retry cannot extend the original deadline"
    );
    tx.rollback().await.unwrap();
    for boot_id in [None, BootId::parse("22222222-2222-2222-2222-222222222222")] {
        let reboot = Snapshot {
            boot_id,
            monotonic_ns: 1,
        };
        let mut tx = old.begin(&pool, &tokens).await.unwrap();
        assert!(matches!(
            lifecycle::lock(&mut tx, old.principal(), || reboot.clone()).await,
            Err(LockError::EndedByReboot)
        ));
        tx.rollback().await.unwrap();
        let pending = req_for(second.id());
        let mut tx = pending.begin(&pool, &tokens).await.unwrap();
        assert!(
            lifecycle::lock(&mut tx, pending.principal(), || reboot.clone())
                .await
                .is_ok()
        );
        tx.rollback().await.unwrap();
    }

    let pending = req_for(second.id());
    let mut tx = pending.begin(&pool, &tokens).await.unwrap();
    let locked = lifecycle::lock(&mut tx, pending.principal(), || snapshot(110))
        .await
        .unwrap();
    locked.mark_used(&mut tx).await.unwrap();
    // The caller's audit can fail. Dropping the operation must leave the old authority intact.
    tx.rollback().await.unwrap();
    let mut tx = old.begin(&pool, &tokens).await.unwrap();
    assert!(
        lifecycle::lock(&mut tx, old.principal(), || snapshot(111))
            .await
            .is_ok()
    );
    tx.rollback().await.unwrap();

    let mut tx = pending.begin(&pool, &tokens).await.unwrap();
    let locked = lifecycle::lock(&mut tx, pending.principal(), || snapshot(112))
        .await
        .unwrap();
    locked.mark_used(&mut tx).await.unwrap();
    tx.commit().await.unwrap();
    let mut tx = old.begin(&pool, &tokens).await.unwrap();
    assert!(matches!(
        lifecycle::lock(&mut tx, old.principal(), || snapshot(113)).await,
        Err(LockError::Revoked)
    ));
    tx.rollback().await.unwrap();
    let audit_fields: (Option<String>, bool) = sqlx::query_as(
        "SELECT (SELECT revoke_reason FROM tokens.installation_credentials WHERE id = $1::uuid), \
                (SELECT first_used_at IS NOT NULL FROM tokens.installation_credentials WHERE id = $2::uuid)",
    )
    .bind(TOKEN)
    .bind(second.id().to_string())
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        audit_fields,
        (Some("overlap_ended_by_first_use".into()), true)
    );

    let mut tx = pending.begin(&pool, &tokens).await.unwrap();
    let locked = lifecycle::lock(&mut tx, pending.principal(), || snapshot(120))
        .await
        .unwrap();
    let replacement = locked
        .rotate(&mut tx, &SystemClock, &snapshot(120))
        .await
        .unwrap();
    tx.commit().await.unwrap();
    let mut tx = pending.begin(&pool, &tokens).await.unwrap();
    assert!(
        lifecycle::end_by_reboot(&mut tx, pending.principal())
            .await
            .unwrap()
    );
    tx.commit().await.unwrap();
    let mut tx = pending.begin(&pool, &tokens).await.unwrap();
    assert!(
        matches!(
            lifecycle::lock(&mut tx, pending.principal(), || snapshot(121)).await,
            Err(LockError::Revoked)
        ),
        "new clock read cannot resurrect the old credential"
    );
    tx.rollback().await.unwrap();
    let current = req_for(replacement.id());
    let mut tx = current.begin(&pool, &tokens).await.unwrap();
    assert!(
        lifecycle::lock(&mut tx, current.principal(), || snapshot(121))
            .await
            .is_ok()
    );
    tx.rollback().await.unwrap();
}

#[tokio::test]
async fn h2_installation_replay_is_atomic_and_bound_to_stable_principal_route_and_body() {
    use cortex_types::ModuleId;
    use mod_tokens::installation::replay::{Binding, Replay, lookup, save};

    let db = old_database("h2_replay").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    credential(&mut admin).await;
    let pool = installation_pool(&db, &["identity", "tokens"]).await;
    let request = install_request();
    let tokens = ModuleId::parse("tokens").unwrap();
    let binding = Binding {
        principal: request.principal().principal,
        key: &[11; 32],
        route: "POST /v2/install/self/rotate",
        project: None,
        body: &[22; 32],
    };
    let token = request.principal().token;
    let mut tx = request.begin(&pool, &tokens).await.unwrap();
    assert_eq!(lookup(&mut tx, &binding).await.unwrap(), Replay::Fresh);
    save(&mut tx, &binding, Some(token)).await.unwrap();
    tx.rollback().await.unwrap();
    let mut tx = request.begin(&pool, &tokens).await.unwrap();
    assert_eq!(lookup(&mut tx, &binding).await.unwrap(), Replay::Fresh);
    save(&mut tx, &binding, Some(token)).await.unwrap();
    tx.commit().await.unwrap();

    let mut tx = request.begin(&pool, &tokens).await.unwrap();
    assert_eq!(
        lookup(&mut tx, &binding).await.unwrap(),
        Replay::Saved(Some(token))
    );
    let changed_body = Binding {
        body: &[33; 32],
        ..binding
    };
    assert_eq!(
        lookup(&mut tx, &changed_body).await.unwrap(),
        Replay::Conflict
    );
    let changed_route = Binding {
        route: "POST /v2/install/self/revoke",
        ..binding
    };
    assert_eq!(
        lookup(&mut tx, &changed_route).await.unwrap(),
        Replay::Conflict
    );
    tx.rollback().await.unwrap();

    sqlx::query("UPDATE tokens.installation_replays SET expires_at = now() - interval '1 second'")
        .execute(&mut admin)
        .await
        .unwrap();
    assert_eq!(
        mod_tokens::installation::replay::sweep_expired(&pool)
            .await
            .unwrap(),
        1
    );
    let mut tx = request.begin(&pool, &tokens).await.unwrap();
    assert_eq!(lookup(&mut tx, &binding).await.unwrap(), Replay::Fresh);
    save(&mut tx, &binding, None).await.unwrap();
    assert_eq!(
        lookup(&mut tx, &binding).await.unwrap(),
        Replay::Saved(None)
    );
    tx.commit().await.unwrap();
    assert_eq!(
        mod_tokens::installation::replay::sweep_expired(&pool)
            .await
            .unwrap(),
        0
    );
}

#[tokio::test]
async fn h5_ic12_foreign_null_and_missing_targets_are_unowned() {
    use cortex_types::{ModuleId, ProjectId, WorkerId};
    use mod_identity::install_registry::{owned_project, owned_worker};

    let db = old_database("h5_ic12_targets").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    sqlx::raw_sql(
        "BEGIN; \
         INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) \
         VALUES ('0193e6a0-0000-7000-8000-0000000000b1', \
                 '0193e6a0-0000-7000-8000-000000000001', \
                 '0193e6a0-0000-7000-8000-0000000000b2', 'nuvo'); \
         INSERT INTO identity.workers (id, project_id, kind) \
         VALUES ('0193e6a0-0000-7000-8000-0000000000b2', \
                 '0193e6a0-0000-7000-8000-0000000000b1', 'worker'); \
         COMMIT;",
    )
    .execute(&mut admin)
    .await
    .unwrap();

    let pool = installation_pool(&db, &["identity", "tokens"]).await;
    let mut tx = install_request()
        .begin(&pool, &ModuleId::parse("tokens").unwrap())
        .await
        .unwrap();
    for hidden in [
        PROJECT,
        "0193e6a0-0000-7000-8000-0000000000b1",
        "0193e6a0-0000-7000-8000-0000000000f1",
    ] {
        let project = ProjectId::parse(hidden).unwrap();
        assert!(
            owned_project(&mut tx, project).await.unwrap().is_none(),
            "NULL, foreign and missing projects are the same absent target"
        );
    }
    for hidden in [
        "0193e6a0-0000-7000-8000-000000000003",
        "0193e6a0-0000-7000-8000-0000000000b2",
        "0193e6a0-0000-7000-8000-0000000000f2",
    ] {
        let worker = WorkerId::parse(hidden).unwrap();
        assert!(
            owned_worker(&mut tx, worker).await.unwrap().is_none(),
            "NULL, foreign and missing workers are the same absent target"
        );
    }
    tx.rollback().await.unwrap();
}

#[tokio::test]
async fn h2_installation_registry_lists_only_owned_projects_and_workers() {
    use cortex_types::{ModuleId, ProjectId, WorkerId};
    use mod_identity::install_registry::{projects, workers};

    let db = old_database("h2_registry").await;
    upgrade(&db).await;
    let mut admin = db.admin().await;
    principal(&mut admin).await;
    sqlx::raw_sql(
        "BEGIN;
         INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label)
         VALUES
            ('0193e6a0-0000-7000-8000-0000000000a1', '0193e6a0-0000-7000-8000-000000000001',
             '0193e6a0-0000-7000-8000-0000000000a2', 'kos'),
            ('0193e6a0-0000-7000-8000-0000000000b1', '0193e6a0-0000-7000-8000-000000000001',
             '0193e6a0-0000-7000-8000-0000000000b2', 'nuvo');
         INSERT INTO identity.workers (id, project_id, kind)
         VALUES
            ('0193e6a0-0000-7000-8000-0000000000a2', '0193e6a0-0000-7000-8000-0000000000a1', 'worker'),
            ('0193e6a0-0000-7000-8000-0000000000b2', '0193e6a0-0000-7000-8000-0000000000b1', 'worker');
         INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current)
         VALUES
            ('project', '0193e6a0-0000-7000-8000-0000000000a1', '0193e6a0-0000-7000-8000-000000000001',
             '0193e6a0-0000-7000-8000-0000000000a1', 'owned', 'owned', true),
            ('project', '0193e6a0-0000-7000-8000-0000000000b1', '0193e6a0-0000-7000-8000-000000000001',
             '0193e6a0-0000-7000-8000-0000000000b1', 'foreign', 'foreign', true),
            ('worker', '0193e6a0-0000-7000-8000-0000000000a2', '0193e6a0-0000-7000-8000-0000000000a1',
             '0193e6a0-0000-7000-8000-0000000000a1', 'owned-lead', 'owned-lead', true);
         COMMIT;",
    )
    .execute(&mut admin)
    .await
    .unwrap();

    let pool = installation_pool(&db, &["identity", "tokens"]).await;
    let request = install_request();
    let mut tx = request
        .begin(&pool, &ModuleId::parse("tokens").unwrap())
        .await
        .unwrap();
    let owned = ProjectId::parse("0193e6a0-0000-7000-8000-0000000000a1").unwrap();
    let foreign = ProjectId::parse("0193e6a0-0000-7000-8000-0000000000b1").unwrap();
    let original = ProjectId::parse(PROJECT).unwrap();
    let nonexistent = ProjectId::parse("0193e6a0-0000-7000-8000-0000000000f1").unwrap();

    let visible = projects(&mut tx, None).await.unwrap();
    assert_eq!(visible.len(), 1);
    assert_eq!(visible[0]["id"], owned.to_string());
    assert_eq!(visible[0]["name"], "owned");
    assert_eq!(projects(&mut tx, Some(owned)).await.unwrap(), visible);

    let roster = workers(&mut tx, owned).await.unwrap().unwrap();
    assert_eq!(roster.len(), 1);
    assert_eq!(roster[0]["role"], "project_lead");
    assert_eq!(roster[0]["name"], "owned-lead");
    for hidden in [foreign, original, nonexistent] {
        assert!(projects(&mut tx, Some(hidden)).await.unwrap().is_empty());
        assert!(workers(&mut tx, hidden).await.unwrap().is_none());
    }
    let lead = WorkerId::parse("0193e6a0-0000-7000-8000-0000000000a2").unwrap();
    writes::rename(&mut tx, owned, Some(lead), "renamed-lead".into())
        .await
        .unwrap();
    let renamed = workers(&mut tx, owned).await.unwrap().unwrap();
    assert_eq!(renamed[0]["name"], "renamed-lead");
    assert_eq!(renamed[0]["display_name"], "owned-lead");
    tx.commit().await.unwrap();

    use cortex_module::installation::HttpOperation;
    use cortex_types::SystemClock;
    use mod_identity::install_registry::{input, writes};
    let manager = "0193e6a0-0000-7000-8000-0000000000a3";
    sqlx::query(
        "INSERT INTO identity.workers (id, project_id, kind)
         VALUES ($1::text::uuid, $2::text::uuid, 'worker')",
    )
    .bind(manager)
    .bind(owned.to_string())
    .execute(&mut admin)
    .await
    .unwrap();
    // The same row lock and state update used by legacy worker retirement.
    sqlx::query("BEGIN").execute(&mut admin).await.unwrap();
    sqlx::query("SELECT id FROM identity.workers WHERE id = $1::text::uuid FOR UPDATE")
        .bind(manager)
        .execute(&mut admin)
        .await
        .unwrap();
    sqlx::query("UPDATE identity.workers SET state = 'retired', retired_at = now() WHERE id = $1::text::uuid")
        .bind(manager).execute(&mut admin).await.unwrap();

    let body =
        serde_json::to_vec(&serde_json::json!({"name":"new-assistant","reports_to":manager}))
            .unwrap();
    let input::Input::CreateWorker(input) =
        input::parse(HttpOperation::CreateWorker, &body).unwrap()
    else {
        panic!("valid worker fixture");
    };
    let relationship = async {
        let mut tx = request
            .begin(&pool, &ModuleId::parse("tokens").unwrap())
            .await
            .unwrap();
        let result = writes::create_worker(&mut tx, owned, input, &SystemClock)
            .await
            .unwrap();
        tx.rollback().await.unwrap();
        result
    };
    tokio::pin!(relationship);
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(100), &mut relationship)
            .await
            .is_err(),
        "relationship validation must wait for the legacy retirement lock"
    );
    sqlx::query("COMMIT").execute(&mut admin).await.unwrap();
    assert!(matches!(
        tokio::time::timeout(std::time::Duration::from_secs(3), relationship)
            .await
            .unwrap(),
        writes::Change::Invalid
    ));
}

#[tokio::test]
async fn h2_auth_failure_summary_retry_does_not_update_or_duplicate_the_row() {
    use cortex_module::installation::HttpOperation;
    use cortex_types::{RequestId, SystemClock};
    use mod_audit::installation::{Peer, Refusal, refusal};

    let db = old_database("h2_auth_audit").await;
    upgrade(&db).await;
    let pool = installation_pool(&db, &["identity", "audit"]).await;
    let peer = Peer::Socket("127.0.0.1".parse().unwrap());
    let detail = RequestId::new(&SystemClock);
    refusal(
        &pool,
        detail,
        Refusal::Call {
            peer,
            operation: HttpOperation::Readiness,
            label: None,
            code: "token_invalid",
            overlap_old: false,
        },
    )
    .await
    .unwrap();
    let summary = RequestId::new(&SystemClock);
    for (id, suppressed) in [(summary, 17), (RequestId::new(&SystemClock), 98)] {
        refusal(
            &pool,
            id,
            Refusal::Summary {
                peer,
                minute: 8,
                first_unix_seconds: 500,
                last_unix_seconds: 530,
                suppressed,
                distinct: 30,
                complete: false,
                evicted: 2,
                degraded: 1,
            },
        )
        .await
        .unwrap();
    }

    let mut admin = db.admin().await;
    let result = sqlx::query_as::<_, (i64, i64, String)>(
        "SELECT (SELECT count(*) FROM audit.records WHERE request_id = $1::text::uuid),
                (SELECT count(*) FROM audit.records WHERE action = 'install.failed_auth_summary' AND details->>'minute' = '8'),
                (SELECT details->>'suppressed' FROM audit.records WHERE request_id = $2::text::uuid)"
    ).bind(detail.to_string()).bind(summary.to_string()).fetch_one(&mut admin).await.unwrap();
    assert_eq!(result, (1, 1, "17".to_owned()));
}
