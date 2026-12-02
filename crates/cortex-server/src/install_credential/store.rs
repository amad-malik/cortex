//! Local installation-credential persistence, with one transaction per command.
use cortex_db::{DbPool, HostContext, ModuleTx, TxOptions};
use cortex_types::{
    Clock, InstallationId, InstallationLabel, InstallationPrincipalId, RequestId, Secret, Timestamp,
};
use mod_audit::installation::{
    LocalOutcome, LocalRefusal, LocalRefusalCode, record_local, record_local_refusal,
};
use mod_tokens::store::DEFAULT_STATEMENT_TIMEOUT;

use super::{Failure, MAX_INVENTORY_ROWS, Operation, Request, format_inventory};

pub(super) enum Effect {
    None,
    Token(Secret),
    Inventory(String),
}

pub(super) async fn audit_refusal(
    pool: &DbPool,
    uid: u32,
    clock: &dyn Clock,
    refusal: LocalRefusal<'_>,
) -> Result<(), Failure> {
    let mut tx = begin(pool, uid, clock).await?;
    let installation = installed_id(&mut tx, false).await?;
    record_local_refusal(&mut tx, installation, refusal)
        .await
        .map_err(operational)?;
    tx.commit().await.map_err(operational)
}

async fn begin(pool: &DbPool, uid: u32, clock: &dyn Clock) -> Result<ModuleTx, Failure> {
    ModuleTx::begin_host(
        pool,
        HostContext {
            uid,
            project: None,
            request_id: RequestId::new(clock),
        },
        TxOptions {
            statement_timeout: Some(DEFAULT_STATEMENT_TIMEOUT),
        },
    )
    .await
    .map_err(operational)
}

async fn installed_id(tx: &mut ModuleTx, lock: bool) -> Result<InstallationId, Failure> {
    // The installation row exists before any label exists. The same row lock used by
    // bootstrap serializes all local credential changes, including issue on an empty label.
    let lookup = if lock {
        "SELECT id::text FROM identity.installations FOR UPDATE"
    } else {
        "SELECT id::text FROM identity.installations"
    };
    let installation: String = sqlx::query_scalar(sqlx::AssertSqlSafe(lookup))
        .fetch_one(tx.executor().map_err(operational)?)
        .await
        .map_err(operational)?;
    InstallationId::parse(&installation).map_err(operational)
}

pub(super) async fn apply(
    pool: &DbPool,
    uid: u32,
    clock: &dyn Clock,
    request: &Request,
) -> Result<Effect, Failure> {
    apply_in_transaction(begin(pool, uid, clock).await?, clock, request).await
}

async fn apply_in_transaction(
    mut tx: ModuleTx,
    clock: &dyn Clock,
    request: &Request,
) -> Result<Effect, Failure> {
    let installation = installed_id(&mut tx, request.operation != Operation::ListProjects).await?;
    let installation_key = installation.to_string();
    let label = request.label;
    let (effect, revoked) = match request.operation {
        Operation::Issue | Operation::Reissue => {
            let generation = generation(&mut tx, &installation_key).await?;
            if request.operation == Operation::Issue
                && is_active(&mut tx, &installation_key, label, generation).await?
            {
                record_local(
                    &mut tx,
                    installation,
                    label,
                    request.operation,
                    &request.attribution,
                    LocalOutcome::CredentialExists,
                    clock.now(),
                )
                .await
                .map_err(operational)?;
                tx.commit().await.map_err(operational)?;
                return Err(Failure::Exists);
            }
            let revoked = if request.operation == Operation::Reissue {
                Some(
                    revoke_tokens(
                        &mut tx,
                        &installation_key,
                        label,
                        "local_reissue",
                        clock.now(),
                    )
                    .await?,
                )
            } else {
                None
            };
            let principal = ensure_principal(&mut tx, &installation_key, label, clock).await?;
            let secret = mint(&mut tx, principal, generation, clock).await?;
            (Effect::Token(secret), revoked)
        }
        Operation::Revoke => {
            let revoked_at = clock.now();
            let count = revoke_tokens(
                &mut tx,
                &installation_key,
                label,
                "local_revoke",
                revoked_at,
            )
            .await?;
            sqlx::query(
                "UPDATE identity.installation_principals \
                 SET revoked_at = timestamptz 'epoch' + $3::bigint * interval '1 microsecond' \
                 WHERE installation_id = $1::text::uuid AND label = $2 AND revoked_at IS NULL",
            )
            .bind(&installation_key)
            .bind(label.as_str())
            .bind(revoked_at.unix_micros())
            .execute(tx.executor().map_err(operational)?)
            .await
            .map_err(operational)?;
            (Effect::None, Some(count))
        }
        Operation::ListProjects => {
            let rows: Vec<(String, Option<String>)> = sqlx::query_as(
                "SELECT p.id::text, n.name_key FROM identity.projects p \
                 LEFT JOIN identity.names n ON n.entity_kind = 'project' AND n.entity_id = p.id \
                   AND n.project_id = p.id AND n.scope_id = p.installation_id AND n.current \
                 WHERE p.installation_id = $1::text::uuid AND p.created_by_label = $2 \
                 ORDER BY p.id LIMIT $3",
            )
            .bind(&installation_key)
            .bind(label.as_str())
            .bind(MAX_INVENTORY_ROWS)
            .fetch_all(tx.executor().map_err(operational)?)
            .await
            .map_err(operational)?;
            match format_inventory(rows) {
                Ok(output) => (Effect::Inventory(output), None),
                Err(failure) => {
                    let refusal = LocalRefusal {
                        operation: Some(request.operation),
                        label: Some(request.label),
                        actor: Some(request.attribution.actor()),
                        reason_key: Some(request.attribution.reason().key()),
                        code: LocalRefusalCode::InventoryInvalid,
                    };
                    record_local_refusal(&mut tx, installation, refusal)
                        .await
                        .map_err(operational)?;
                    tx.commit().await.map_err(operational)?;
                    return Err(failure);
                }
            }
        }
    };
    record_local(
        &mut tx,
        installation,
        label,
        request.operation,
        &request.attribution,
        LocalOutcome::Allowed { revoked },
        clock.now(),
    )
    .await
    .map_err(operational)?;
    tx.commit().await.map_err(operational)?;
    Ok(effect)
}

fn operational<T>(_: T) -> Failure {
    Failure::Operational
}

async fn generation(tx: &mut ModuleTx, installation: &str) -> Result<i64, Failure> {
    let value: Option<i64> = sqlx::query_scalar(
        "SELECT gen FROM tokens.generations \
         WHERE scope = 'install' AND scope_id = $1::text::uuid FOR SHARE",
    )
    .bind(installation)
    .fetch_optional(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)?;
    let generation = value.unwrap_or(0);
    if generation < 0 {
        return Err(Failure::Operational);
    }
    Ok(generation)
}

async fn is_active(
    tx: &mut ModuleTx,
    installation: &str,
    label: InstallationLabel,
    generation: i64,
) -> Result<bool, Failure> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM tokens.installation_credentials c \
          JOIN identity.installation_principals p ON p.id = c.principal_id \
          WHERE p.installation_id = $1::text::uuid AND p.label = $2 AND c.install_gen = $3 \
            AND p.revoked_at IS NULL AND c.revoked_at IS NULL)",
    )
    .bind(installation)
    .bind(label.as_str())
    .bind(generation)
    .fetch_one(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)
}

async fn ensure_principal(
    tx: &mut ModuleTx,
    installation: &str,
    label: InstallationLabel,
    clock: &dyn Clock,
) -> Result<InstallationPrincipalId, Failure> {
    let existing: Option<String> = sqlx::query_scalar(
        "SELECT id::text FROM identity.installation_principals \
         WHERE installation_id = $1::text::uuid AND label = $2 AND revoked_at IS NULL",
    )
    .bind(installation)
    .bind(label.as_str())
    .fetch_optional(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)?;
    if let Some(id) = existing {
        return InstallationPrincipalId::parse(&id).map_err(operational);
    }
    let id = InstallationPrincipalId::new(clock);
    sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label) \
         VALUES ($1::text::uuid, $2::text::uuid, $3)",
    )
    .bind(id.to_string())
    .bind(installation)
    .bind(label.as_str())
    .execute(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)?;
    Ok(id)
}

async fn mint(
    tx: &mut ModuleTx,
    principal: InstallationPrincipalId,
    generation: i64,
    clock: &dyn Clock,
) -> Result<Secret, Failure> {
    let generated = mod_tokens::token::generate(clock).map_err(operational)?;
    sqlx::query(
        "INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen) \
         VALUES ($1::text::uuid, $2::text::uuid, $3, $4)",
    )
    .bind(generated.id().to_string())
    .bind(principal.to_string())
    .bind(generated.digest().to_vec())
    .bind(generation)
    .execute(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)?;
    Ok(generated.into_token())
}

async fn revoke_tokens(
    tx: &mut ModuleTx,
    installation: &str,
    label: InstallationLabel,
    reason: &'static str,
    revoked_at: Timestamp,
) -> Result<u64, Failure> {
    let result = sqlx::query(
        "UPDATE tokens.installation_credentials c \
         SET revoked_at = timestamptz 'epoch' + $4::bigint * interval '1 microsecond', revoke_reason = $3 \
         FROM identity.installation_principals p WHERE p.id = c.principal_id \
           AND p.installation_id = $1::text::uuid AND p.label = $2 AND c.revoked_at IS NULL",
    )
    .bind(installation)
    .bind(label.as_str())
    .bind(reason)
    .bind(revoked_at.unix_micros())
    .execute(tx.executor().map_err(operational)?)
    .await
    .map_err(operational)?;
    Ok(result.rows_affected())
}

#[cfg(test)]
mod tests {
    use super::super::parse;
    use super::*;
    use cortex_db::OwnerConn;
    use cortex_db::migrate::{apply as migrate, platform_migrations};
    use cortex_module::{AuthError, Piece, installation::InstallationVerifier};
    use cortex_testkit::{TestDb, empty_db};
    use cortex_types::SystemClock;
    use mod_tokens::installation::{
        Eligibility, LifetimePolicy, SqlStore, StoredCredential, Verifier,
    };
    use std::ffi::OsString;
    use std::sync::Arc;

    const INSTALLATION: &str = "0193e6a0-0000-7000-8000-000000000001";

    struct CurrentLifetime;

    #[async_trait::async_trait]
    impl LifetimePolicy for CurrentLifetime {
        async fn check(&self, _: &StoredCredential) -> Result<Eligibility, AuthError> {
            Ok(Eligibility::Current)
        }
    }

    fn sql_verifier(pool: Arc<DbPool>, clock: Arc<dyn Clock>) -> Verifier {
        Verifier::new(
            Arc::new(SqlStore::new(pool, clock)),
            Arc::new(CurrentLifetime),
        )
    }

    async fn fixture(tag: &str) -> (TestDb, DbPool) {
        fixture_with_clock(tag, Arc::new(SystemClock)).await
    }

    async fn fixture_with_clock(tag: &str, clock: Arc<dyn Clock>) -> (TestDb, DbPool) {
        let db = empty_db(tag).await;
        let mut owner = OwnerConn::connect(&db.owner_config()).await.unwrap();
        migrate(&mut owner, &platform_migrations()).await.unwrap();
        for set in [
            mod_audit::AuditPiece::new().migrations(),
            mod_identity::ModIdentity::new().migrations(),
            mod_tokens::ModTokens::new().migrations(),
        ] {
            migrate(&mut owner, &set).await.unwrap();
        }
        let mut admin = db.admin().await;
        sqlx::raw_sql("GRANT cortex_m_audit, cortex_m_identity, cortex_m_tokens TO cortex_app")
            .execute(&mut admin)
            .await
            .unwrap();
        sqlx::query("INSERT INTO identity.installations (id, label) VALUES ($1::uuid, 'fixture')")
            .bind(INSTALLATION)
            .execute(&mut admin)
            .await
            .unwrap();
        let config = db.db_config(&["audit", "identity", "tokens"], clock);
        let pool = DbPool::connect(&config).await.unwrap();
        (db, pool)
    }

    fn request(operation: &str, label: &str) -> Request {
        let argv = [
            operation,
            "--label",
            label,
            "--operator",
            "fixture",
            "--reason",
            "install.custody_issue",
        ]
        .map(OsString::from);
        parse(&argv, |_| false).unwrap()
    }

    async fn live(db: &TestDb, label: &str) -> i64 {
        sqlx::query_scalar(
            "SELECT count(*) FROM tokens.installation_credentials c \
             JOIN identity.installation_principals p ON p.id = c.principal_id \
             WHERE p.label = $1 AND c.revoked_at IS NULL",
        )
        .bind(label)
        .fetch_one(&mut db.admin().await)
        .await
        .unwrap()
    }

    #[tokio::test]
    async fn h3_issue_reissue_revoke_are_atomic_and_label_scoped() {
        let (db, pool) = fixture("h3_lifecycle").await;
        let mut kos = request("issue", "kos");
        kos.attribution = cortex_module::installation::Attribution::parse(
            "person:fixture",
            "install.custody_issue: maintenance window",
            |_| false,
        )
        .unwrap();
        let other = request("issue", "nuvo");
        let (first, second) = tokio::join!(
            apply(&pool, 10001, &SystemClock, &kos),
            apply(&pool, 10001, &SystemClock, &kos),
        );
        let original = match (first, second) {
            (Ok(Effect::Token(token)), Err(Failure::Exists))
            | (Err(Failure::Exists), Ok(Effect::Token(token))) => token,
            _ => panic!("one issuance and one active-label refusal expected"),
        };
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &other).await,
            Ok(Effect::Token(_))
        ));
        sqlx::query(
            "INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen) \
             SELECT '0193e6a0-0000-7000-8000-0000000000fe'::uuid, id, $1, 0 \
             FROM identity.installation_principals WHERE label = 'kos'",
        )
        .bind(vec![0x5a_u8; 32])
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        assert_eq!(live(&db, "kos").await, 2, "fixture includes an orphan");
        let replacement = match apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await
        {
            Ok(Effect::Token(token)) => token,
            _ => panic!("replacement expected"),
        };
        assert_ne!(
            mod_tokens::token::parse(original.expose()).unwrap().id(),
            mod_tokens::token::parse(replacement.expose()).unwrap().id(),
        );
        assert_eq!(live(&db, "kos").await, 1);
        assert_eq!(live(&db, "nuvo").await, 1);
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("revoke", "kos")).await,
            Ok(Effect::None)
        ));
        assert_eq!(live(&db, "kos").await, 0);
        assert_eq!(live(&db, "nuvo").await, 1);
        let same_revocation_time: bool = sqlx::query_scalar(
            "SELECT c.revoked_at = p.revoked_at FROM tokens.installation_credentials c \
             JOIN identity.installation_principals p ON p.id = c.principal_id \
             WHERE p.label = 'kos' AND c.revoke_reason = 'local_revoke'",
        )
        .fetch_one(&mut db.admin().await)
        .await
        .unwrap();
        assert!(same_revocation_time);
        let records: Vec<(String, Option<i64>)> = sqlx::query_as(
            "SELECT installation_outcome, (details->>'revoked')::bigint FROM audit.records \
             WHERE installation_label = 'kos' ORDER BY installation_route, installation_outcome",
        )
        .fetch_all(&mut db.admin().await)
        .await
        .unwrap();
        assert_eq!(
            records,
            [
                ("allowed".to_owned(), None),
                ("installation_credential_exists".to_owned(), None),
                ("allowed".to_owned(), Some(2)),
                ("allowed".to_owned(), Some(1)),
            ]
        );
        let unexpected_fields: i64 = sqlx::query_scalar(
            "SELECT count(*) FROM audit.records WHERE details - 'revoked' <> '{}'::jsonb",
        )
        .fetch_one(&mut db.admin().await)
        .await
        .unwrap();
        assert_eq!(unexpected_fields, 0);
        let issue_texts: Vec<(String, Option<String>)> = sqlx::query_as(
            "SELECT outcome, installation_reason_text FROM audit.records \
             WHERE installation_label = 'kos' AND installation_route = 'local:install-credential.issue' \
             ORDER BY outcome",
        ).fetch_all(&mut db.admin().await).await.unwrap();
        assert_eq!(
            issue_texts,
            [
                ("allowed".into(), Some("maintenance window".into())),
                ("denied".into(), None),
            ]
        );
    }

    #[tokio::test]
    async fn h3_revoke_after_mint_commit_before_publication_invalidates_the_bearer() {
        use super::super::{RuntimeDirectory, finish, process_uid, tests::Scratch};
        use cortex_types::TestClock;
        use std::{fs, os::unix::fs::PermissionsExt};

        let issued_at = Timestamp::from_unix_micros(1_790_000_000_000_000);
        let revoked_at = Timestamp::from_unix_micros(issued_at.unix_micros() + 1_000_000);
        let clock = Arc::new(TestClock::at(issued_at));
        let (db, pool) = fixture_with_clock("h3_revoke_publication", clock.clone()).await;
        let pool = Arc::new(pool);
        let verifier = sql_verifier(Arc::clone(&pool), clock.clone());
        let scratch = Scratch::new("revoke-during-publication");
        fs::set_permissions(&scratch.0, fs::Permissions::from_mode(0o700)).unwrap();
        let uid = process_uid().unwrap();
        let label = InstallationLabel::Kos;
        let directory = RuntimeDirectory::open(&scratch.0, uid).unwrap();
        let publication_lock = directory.lock_output(label, uid).unwrap();
        directory.require_absent(label).unwrap();
        let issued = apply(&pool, uid, clock.as_ref(), &request("issue", "kos")).await;
        let Ok(Effect::Token(bearer)) = issued else {
            panic!("mint must commit while the publication lock is held");
        };
        assert!(verifier.verify(&bearer).await.is_ok());
        directory.require_absent(label).unwrap();
        const AUDIT_HISTORY: &str = "SELECT installation_route, outcome, (details->>'revoked')::bigint, \
                    (extract(epoch FROM at) * 1000000)::bigint FROM audit.records \
             WHERE installation_label = 'kos' ORDER BY at, id";
        let mut admin = db.admin().await;
        let before_revoke: Vec<(String, String, Option<i64>, i64)> = sqlx::query_as(AUDIT_HISTORY)
            .fetch_all(&mut admin)
            .await
            .unwrap();
        let issue = (
            "local:install-credential.issue".to_owned(),
            "allowed".to_owned(),
            None,
            issued_at.unix_micros(),
        );
        assert_eq!(before_revoke.as_slice(), std::slice::from_ref(&issue));

        // Revoke in the post-commit gap while publication still holds the mint lock.
        clock.set(revoked_at);
        assert!(matches!(
            apply(&pool, uid, clock.as_ref(), &request("revoke", "kos")).await,
            Ok(Effect::None)
        ));
        assert!(matches!(
            verifier.verify(&bearer).await,
            Err(AuthError::Revoked)
        ));
        directory.require_absent(label).unwrap();
        let after_revoke: Vec<(String, String, Option<i64>, i64)> = sqlx::query_as(AUDIT_HISTORY)
            .fetch_all(&mut admin)
            .await
            .unwrap();
        assert_eq!(
            after_revoke,
            [
                issue,
                (
                    "local:install-credential.revoke".into(),
                    "allowed".into(),
                    Some(1),
                    revoked_at.unix_micros(),
                ),
            ]
        );
        assert!(
            finish(Effect::Token(bearer), Some(&directory), label)
                .unwrap()
                .is_empty()
        );
        drop(publication_lock);
        let published = Secret::new(fs::read_to_string(directory.token_path(label)).unwrap());
        assert!(matches!(
            verifier.verify(&published).await,
            Err(AuthError::Revoked)
        ));
    }

    #[tokio::test]
    async fn h3_local_audit_follows_installation_lock_order() {
        use cortex_types::TestClock;
        use std::time::Duration;

        let started_at = Timestamp::from_unix_micros(1_790_000_000_000_000);
        let issued_at = Timestamp::from_unix_micros(started_at.unix_micros() + 1_000_000);
        let clock = Arc::new(TestClock::at(started_at));
        let (db, pool) = fixture_with_clock("h3_audit_lock_order", clock.clone()).await;
        let mut revoke_tx = begin(&pool, 10001, clock.as_ref()).await.unwrap();
        let revoke_pid: i32 = sqlx::query_scalar("SELECT pg_backend_pid()")
            .fetch_one(revoke_tx.executor().unwrap())
            .await
            .unwrap();

        // Give the later-started mint the installation row before the revoke requests it.
        clock.set(issued_at);
        let mut issue_tx = begin(&pool, 10001, clock.as_ref()).await.unwrap();
        let issue_pid: i32 = sqlx::query_scalar("SELECT pg_backend_pid()")
            .fetch_one(issue_tx.executor().unwrap())
            .await
            .unwrap();
        installed_id(&mut issue_tx, true).await.unwrap();

        let revoke_clock = clock.clone();
        let revoke = tokio::spawn(async move {
            apply_in_transaction(revoke_tx, revoke_clock.as_ref(), &request("revoke", "kos")).await
        });
        let mut admin = db.admin().await;
        tokio::time::timeout(Duration::from_secs(2), async {
            loop {
                let blocked: bool = sqlx::query_scalar("SELECT $1 = ANY(pg_blocking_pids($2))")
                    .bind(issue_pid)
                    .bind(revoke_pid)
                    .fetch_one(&mut admin)
                    .await
                    .unwrap();
                if blocked {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("the earlier revoke must wait behind the mint transaction");

        assert!(matches!(
            apply_in_transaction(issue_tx, clock.as_ref(), &request("issue", "kos")).await,
            Ok(Effect::Token(_))
        ));
        assert!(matches!(revoke.await.unwrap(), Ok(Effect::None)));
        let history: Vec<(String, i64)> = sqlx::query_as(
            "SELECT installation_route, (extract(epoch FROM at) * 1000000)::bigint \
             FROM audit.records WHERE installation_label = 'kos' ORDER BY at, id",
        )
        .fetch_all(&mut admin)
        .await
        .unwrap();
        assert_eq!(
            history,
            [
                (
                    "local:install-credential.issue".to_owned(),
                    issued_at.unix_micros(),
                ),
                (
                    "local:install-credential.revoke".to_owned(),
                    issued_at.unix_micros() + 1,
                ),
            ]
        );
    }

    #[tokio::test]
    async fn h5_ic5_ic16_local_replace_and_revoke_change_only_the_label_authority() {
        let (_db, pool) = fixture("h5_ic5_ic16").await;
        let pool = Arc::new(pool);
        let verifier = sql_verifier(Arc::clone(&pool), Arc::new(SystemClock));
        let Ok(Effect::Token(old)) =
            apply(&pool, 10001, &SystemClock, &request("issue", "kos")).await
        else {
            panic!("issue must produce the original credential");
        };
        let Ok(Effect::Token(other)) =
            apply(&pool, 10001, &SystemClock, &request("issue", "nuvo")).await
        else {
            panic!("issue must produce the other label's credential");
        };
        assert_eq!(
            verifier.verify(&old).await.unwrap().label,
            InstallationLabel::Kos
        );
        assert_eq!(
            verifier.verify(&other).await.unwrap().label,
            InstallationLabel::Nuvo
        );

        let Ok(Effect::Token(replacement)) =
            apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await
        else {
            panic!("reissue must produce the replacement credential");
        };
        assert!(matches!(
            verifier.verify(&old).await,
            Err(AuthError::Revoked)
        ));
        assert_eq!(
            verifier.verify(&replacement).await.unwrap().label,
            InstallationLabel::Kos
        );
        assert!(verifier.verify(&other).await.is_ok());

        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("revoke", "kos")).await,
            Ok(Effect::None)
        ));
        assert!(matches!(
            verifier.verify(&replacement).await,
            Err(AuthError::Revoked)
        ));
        assert!(verifier.verify(&other).await.is_ok());
    }

    #[tokio::test]
    async fn h5_ic18_generation_advance_refuses_old_and_local_reissue_restores_authority() {
        let (db, pool) = fixture("h5_ic18_generation").await;
        let pool = Arc::new(pool);
        let verifier = sql_verifier(Arc::clone(&pool), Arc::new(SystemClock));
        let Ok(Effect::Token(old)) =
            apply(&pool, 10001, &SystemClock, &request("issue", "kos")).await
        else {
            panic!("initial local issue must mint at generation zero");
        };
        assert_eq!(verifier.verify(&old).await.unwrap().generation, 0);

        sqlx::query(
            "INSERT INTO tokens.generations (scope, scope_id, gen) \
             VALUES ('install', $1::text::uuid, 1)",
        )
        .bind(INSTALLATION)
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        assert!(matches!(
            verifier.verify(&old).await,
            Err(AuthError::Revoked)
        ));

        let Ok(Effect::Token(fresh)) =
            apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await
        else {
            panic!("local reissue must mint at the current generation");
        };
        let new_authority = verifier.verify(&fresh).await.unwrap();
        assert_eq!(new_authority.generation, 1);
        assert_eq!(new_authority.label, InstallationLabel::Kos);
        assert!(matches!(
            verifier.verify(&old).await,
            Err(AuthError::Revoked)
        ));

        sqlx::query(
            "UPDATE tokens.generations SET gen = 3 \
             WHERE scope = 'install' AND scope_id = $1::text::uuid",
        )
        .bind(INSTALLATION)
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        assert!(matches!(
            verifier.verify(&fresh).await,
            Err(AuthError::Revoked)
        ));
        let Ok(Effect::Token(restored)) =
            apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await
        else {
            panic!("another restore needs a fresh custody value");
        };
        assert_eq!(verifier.verify(&restored).await.unwrap().generation, 3);
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("revoke", "kos")).await,
            Ok(Effect::None)
        ));
        assert!(matches!(
            verifier.verify(&restored).await,
            Err(AuthError::Revoked)
        ));
    }

    #[tokio::test]
    async fn h5_ic13_self_rotate_past_overlap_refuses_old_then_local_reissue_recovers() {
        use cortex_db::{Actor, TxContext};
        use cortex_types::ModuleId;
        use mod_tokens::installation::WindowPolicy;
        use mod_tokens::installation::lifecycle;
        use mod_tokens::overlap::{BootId, OVERLAP_NS, Snapshot};
        use std::sync::atomic::{AtomicU64, Ordering};

        const BOOT: &str = "00000000-0000-4000-8000-000000000001";
        let (db, pool) = fixture("h5_ic13_server_overlap").await;
        let pool = Arc::new(pool);
        let monotonic = Arc::new(AtomicU64::new(100));
        let sample = Arc::clone(&monotonic);
        let verifier = Verifier::new(
            Arc::new(SqlStore::new(Arc::clone(&pool), Arc::new(SystemClock))),
            Arc::new(WindowPolicy(move || Snapshot {
                boot_id: BootId::parse(BOOT),
                monotonic_ns: sample.load(Ordering::SeqCst),
            })),
        );
        let Ok(Effect::Token(pre_rotate)) =
            apply(&pool, 10001, &SystemClock, &request("issue", "kos")).await
        else {
            panic!("pre-rotation custody value must be issued");
        };
        let principal = verifier.verify(&pre_rotate).await.unwrap();
        let tokens = ModuleId::parse("tokens").unwrap();
        let mut tx = ModuleTx::begin(
            &pool,
            TxContext {
                module: tokens,
                project: None,
                actor: Actor::Installation(principal.principal),
                request_id: RequestId::new(&SystemClock),
            },
            TxOptions::default(),
        )
        .await
        .unwrap();
        let snapshot = Snapshot {
            boot_id: BootId::parse(BOOT),
            monotonic_ns: 100,
        };
        let locked = lifecycle::lock(&mut tx, &principal, || snapshot.clone())
            .await
            .unwrap();
        let pending = locked
            .rotate(&mut tx, &SystemClock, &snapshot)
            .await
            .unwrap();
        tx.commit().await.unwrap();
        let mut admin = db.admin().await;
        assert!(verifier.verify(&pre_rotate).await.unwrap().overlap_old);
        let first_used: Option<String> = sqlx::query_scalar(
            "SELECT first_used_at::text FROM tokens.installation_credentials WHERE id = $1::text::uuid",
        )
        .bind(pending.id().to_string())
        .fetch_one(&mut admin)
        .await
        .unwrap();
        assert!(
            first_used.is_none(),
            "new credential is unused before handoff"
        );

        monotonic.store(100 + OVERLAP_NS, Ordering::SeqCst);
        assert!(matches!(
            verifier.verify(&pre_rotate).await,
            Err(AuthError::Revoked)
        ));
        let Ok(Effect::Token(recovered)) =
            apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await
        else {
            panic!("local recovery must issue a new value");
        };
        assert!(verifier.verify(&recovered).await.is_ok());
        assert!(matches!(
            verifier.verify(&pre_rotate).await,
            Err(AuthError::Revoked)
        ));
        assert!(matches!(
            verifier.verify(pending.token()).await,
            Err(AuthError::Revoked)
        ));
    }

    #[tokio::test]
    async fn h3_audit_failure_rolls_back_a_reissue() {
        let (db, pool) = fixture("h3_audit_rollback").await;
        let original = match apply(&pool, 10001, &SystemClock, &request("issue", "kos")).await {
            Ok(Effect::Token(token)) => mod_tokens::token::parse(token.expose()).unwrap().id(),
            _ => panic!("credential expected"),
        };
        sqlx::raw_sql(
            "ALTER TABLE audit.records ADD CONSTRAINT h3_fail_reissue \
             CHECK (installation_route <> 'local:install-credential.reissue')",
        )
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("reissue", "kos")).await,
            Err(Failure::Operational)
        ));
        let active: String = sqlx::query_scalar(
            "SELECT id::text FROM tokens.installation_credentials WHERE revoked_at IS NULL",
        )
        .fetch_one(&mut db.admin().await)
        .await
        .unwrap();
        assert_eq!(active, original.to_string());
    }

    async fn inventory_fixture(tag: &str) -> (TestDb, DbPool) {
        let (db, pool) = fixture(tag).await;
        let mut admin = db.admin().await;
        sqlx::raw_sql(
            "BEGIN; \
             INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) VALUES \
              ('0193e6a0-0000-7000-8000-000000000002', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000004', 'kos'), \
              ('0193e6a0-0000-7000-8000-000000000003', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000005', 'nuvo'); \
             INSERT INTO identity.workers (id, project_id, kind) VALUES \
              ('0193e6a0-0000-7000-8000-000000000004', '0193e6a0-0000-7000-8000-000000000002', 'worker'), \
              ('0193e6a0-0000-7000-8000-000000000005', '0193e6a0-0000-7000-8000-000000000003', 'worker'); \
             INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current) VALUES \
              ('project', '0193e6a0-0000-7000-8000-000000000002', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000002', 'owned', 'Owned', true), \
              ('project', '0193e6a0-0000-7000-8000-000000000003', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000003', 'other', 'Other', true); \
             COMMIT;",
        ).execute(&mut admin).await.unwrap();
        (db, pool)
    }

    #[tokio::test]
    async fn h3_local_inventory_contains_only_its_label_and_schema_name() {
        let (db, pool) = inventory_fixture("h3_list").await;
        let outcome = apply(&pool, 10001, &SystemClock, &request("list-projects", "kos")).await;
        assert!(matches!(outcome, Ok(Effect::Inventory(lines))
            if lines == "0193e6a0-0000-7000-8000-000000000002 owned\n"));
        let route: String = sqlx::query_scalar("SELECT installation_route FROM audit.records")
            .fetch_one(&mut db.admin().await)
            .await
            .unwrap();
        assert_eq!(route, "local:install-credential.list-projects");
    }

    #[tokio::test]
    async fn h5_ic18_inventory_reports_empty_restore_and_every_extra_labelled_project() {
        let (_empty_db, empty_pool) = fixture("h5_ic18_empty_restore").await;
        assert!(matches!(
            apply(
                &empty_pool,
                10001,
                &SystemClock,
                &request("list-projects", "kos")
            )
            .await,
            Ok(Effect::Inventory(lines)) if lines.is_empty()
        ));

        let (db, pool) = inventory_fixture("h5_ic18_extra_label").await;
        sqlx::raw_sql(
            "BEGIN; \
             INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) \
             VALUES ('0193e6a0-0000-7000-8000-00000000000a', \
                     '0193e6a0-0000-7000-8000-000000000001', \
                     '0193e6a0-0000-7000-8000-00000000000b', 'kos'); \
             INSERT INTO identity.workers (id, project_id, kind) \
             VALUES ('0193e6a0-0000-7000-8000-00000000000b', \
                     '0193e6a0-0000-7000-8000-00000000000a', 'worker'); \
             INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current) \
             VALUES ('project', '0193e6a0-0000-7000-8000-00000000000a', \
                     '0193e6a0-0000-7000-8000-000000000001', \
                     '0193e6a0-0000-7000-8000-00000000000a', 'extra', 'Extra', true); \
             COMMIT;",
        )
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("list-projects", "kos")).await,
            Ok(Effect::Inventory(lines)) if lines == concat!(
                "0193e6a0-0000-7000-8000-000000000002 owned\n",
                "0193e6a0-0000-7000-8000-00000000000a extra\n"
            )
        ));
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &request("list-projects", "nuvo")).await,
            Ok(Effect::Inventory(lines)) if lines == "0193e6a0-0000-7000-8000-000000000003 other\n"
        ));
    }

    #[tokio::test]
    async fn h5_ic19_inventory_outputs_name_key_instead_of_display_name() {
        let (db, pool) = inventory_fixture("h5_ic19_name_key").await;
        sqlx::query(
            "INSERT INTO identity.install_project_metadata (project_id, display_name) \
             VALUES ('0193e6a0-0000-7000-8000-000000000002', 'private-display')",
        )
        .execute(&mut db.admin().await)
        .await
        .unwrap();
        let outcome = apply(&pool, 10001, &SystemClock, &request("list-projects", "kos")).await;
        assert!(matches!(outcome, Ok(Effect::Inventory(lines))
            if lines == "0193e6a0-0000-7000-8000-000000000002 owned\n"));
    }

    #[tokio::test]
    async fn h5_ic19_inventory_refuses_a_missing_current_name_before_output() {
        let (db, pool) = inventory_fixture("h5_ic19_inventory").await;
        let mut admin = db.admin().await;
        sqlx::raw_sql(
            "BEGIN; \
             INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) VALUES \
              ('0193e6a0-0000-7000-8000-000000000006', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000008', NULL), \
              ('0193e6a0-0000-7000-8000-000000000007', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000009', 'kos'); \
             INSERT INTO identity.workers (id, project_id, kind) VALUES \
              ('0193e6a0-0000-7000-8000-000000000008', '0193e6a0-0000-7000-8000-000000000006', 'worker'), \
              ('0193e6a0-0000-7000-8000-000000000009', '0193e6a0-0000-7000-8000-000000000007', 'worker'); \
             INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current) VALUES \
              ('project', '0193e6a0-0000-7000-8000-000000000006', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000006', 'legacy', 'Legacy', true), \
              ('project', '0193e6a0-0000-7000-8000-000000000007', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-000000000007', 'before', 'Before', false); \
             COMMIT;",
        )
        .execute(&mut admin)
        .await
        .unwrap();
        let kos = request("list-projects", "kos");
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &kos).await,
            Err(Failure::Operational)
        ));
        let denials: Vec<(String, String, String, Option<String>)> = sqlx::query_as(
            "SELECT installation_label, on_behalf_of, installation_outcome, installation_reason_text \
             FROM audit.records WHERE installation_route = 'local:install-credential.list-projects' \
             AND outcome = 'denied'",
        )
        .fetch_all(&mut admin)
        .await
        .unwrap();
        assert_eq!(
            denials,
            [(
                "kos".into(),
                "person:fixture".into(),
                "inventory_invalid".into(),
                None
            )]
        );
        let nuvo = request("list-projects", "nuvo");
        assert!(matches!(
            apply(&pool, 10001, &SystemClock, &nuvo).await,
            Ok(Effect::Inventory(lines)) if lines == "0193e6a0-0000-7000-8000-000000000003 other\n"
        ));
    }

    #[tokio::test]
    async fn h3_preprincipal_refusal_stores_only_validated_fields() {
        use mod_audit::installation::LocalRefusalCode;

        let (db, pool) = fixture("h3_preprincipal").await;
        let refusal = LocalRefusal {
            operation: Some(Operation::Issue),
            label: Some(InstallationLabel::Kos),
            actor: None,
            reason_key: Some("install.issue_credential"),
            code: LocalRefusalCode::OperatorInvalid,
        };
        audit_refusal(&pool, 10001, &SystemClock, refusal)
            .await
            .unwrap();
        let mut admin = db.admin().await;
        let row = sqlx::query(
            "SELECT actor_id, actor_uid, on_behalf_of, installation_reason_key, \
                 installation_reason_text, installation_outcome, outcome \
                 FROM audit.records WHERE installation_route = 'local:install-credential.issue'",
        )
        .fetch_one(&mut admin)
        .await
        .unwrap();
        use sqlx::Row;
        assert_eq!(row.get::<String, _>("actor_id"), "installation:kos");
        assert_eq!(row.get::<i64, _>("actor_uid"), 10001);
        assert_eq!(row.get::<Option<String>, _>("on_behalf_of"), None);
        assert_eq!(
            row.get::<String, _>("installation_reason_key"),
            "install.issue_credential"
        );
        assert_eq!(
            row.get::<Option<String>, _>("installation_reason_text"),
            None
        );
        assert_eq!(
            row.get::<String, _>("installation_outcome"),
            "operator_invalid"
        );
        assert_eq!(row.get::<String, _>("outcome"), "denied");
        let principals: i64 =
            sqlx::query_scalar("SELECT count(*) FROM identity.installation_principals")
                .fetch_one(&mut admin)
                .await
                .unwrap();
        assert_eq!(principals, 0);
    }
}
