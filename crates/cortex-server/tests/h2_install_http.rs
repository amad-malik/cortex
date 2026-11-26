//! The H2 router with the real SQL verifier, token effect, replay store and audit.
#![cfg(feature = "mod-policy")]

use std::net::SocketAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use axum::Router;
use axum::body::{Body, to_bytes};
use axum::extract::ConnectInfo;
use axum::http::{Method, Request, StatusCode};
use cortex_db::OwnerConn;
use cortex_db::migrate::{apply, platform_migrations};
use cortex_module::route::AppState;
use cortex_server::assembly::{assemble_with, compiled_with_wiring};
use cortex_server::fault::Fault;
use cortex_server::health_routes::{HealthState, Probe, ProbeSnapshot};
use cortex_testkit::empty_db;
use cortex_types::{ModuleId, ProblemCodeMinter, Secret, SystemClock};
use serde_json::Value;
use tower::ServiceExt;

/// IC18D: the same bearer reaches the real H2 router on both restored databases.
/// The shell drill supplies its expected outcome for the newer and older target.
#[tokio::test]
#[ignore = "requires the IC18D restored target container and its published loopback port"]
async fn h5_ic18_restored_target_http() {
    let port: u16 = std::env::var("H5_RESTORE_TARGET_PORT")
        .expect("restored target port")
        .parse()
        .unwrap();
    let password = std::env::var("H5_RESTORE_DB_PASSWORD").expect("restored app password");
    let token_file = std::env::var("H5_RESTORE_TOKEN_FILE").expect("post-newer token file");
    let project_id = std::env::var("H5_RESTORE_PROJECT_ID").expect("post-newer project id");
    let expected = std::env::var("H5_RESTORE_EXPECT").expect("expected accepted or refused");
    let token = Secret::new(std::fs::read_to_string(token_file).unwrap());
    let (pieces, wiring) = compiled_with_wiring();
    let modules: Vec<_> = pieces
        .iter()
        .map(|piece| ModuleId::parse(piece.manifest().id).unwrap())
        .collect();
    let minter = ProblemCodeMinter::take().unwrap();
    let mut registry = assemble_with(pieces, &modules, &minter).unwrap();
    let pool = Arc::new(
        cortex_db::DbPool::connect(&cortex_db::DbConfig {
            endpoint: cortex_db::DbEndpoint::Tcp {
                host: "127.0.0.1".into(),
                port,
            },
            database: "cortex".into(),
            app_user: "cortex_app".into(),
            app_password: Secret::new(password),
            max_connections: 4,
            statement_cache: true,
            registry: cortex_db::ModuleRegistry::new(modules),
            clock: Arc::new(SystemClock),
        })
        .await
        .unwrap(),
    );
    wiring.bind_pool(&pool);
    let router = cortex_server::serve::build_router_with_installation_clocks(
        &mut registry,
        Arc::new(HealthState {
            version: "0.2.3".into(),
            probe: Arc::new(Ready),
            last_good: None,
            clock: Arc::new(SystemClock),
            fault: Fault::None,
        }),
        AppState { pool },
        None,
        None,
    )
    .unwrap();
    let request = Request::builder()
        .method(Method::GET)
        .uri(format!("/v2/projects/{project_id}"))
        .extension(ConnectInfo(
            "127.0.0.1:34567".parse::<SocketAddr>().unwrap(),
        ))
        .header("authorization", format!("Bearer {}", token.expose()))
        .header("x-on-behalf-of", "person:fixture")
        .header("x-reason", "restore.post_newer_probe")
        .body(Body::empty())
        .unwrap();
    let response = router.clone().oneshot(request).await.unwrap();
    let status = response.status();
    assert!(response.headers().contains_key("cortex-request-id"));
    let body: Value = serde_json::from_slice(&to_bytes(response.into_body(), 65536).await.unwrap())
        .unwrap_or(Value::Null);
    match expected.as_str() {
        "accepted" => {
            assert_eq!(
                status,
                StatusCode::OK,
                "newer target must accept this exact bearer: {body}"
            );
            assert_eq!(body["id"], project_id);
        }
        "refused" => {
            assert_eq!(status, StatusCode::UNAUTHORIZED);
            assert_eq!(body["type"], "token_invalid");
        }
        _ => panic!("H5_RESTORE_EXPECT must be accepted or refused"),
    }
}

struct Ready;

#[async_trait::async_trait]
impl Probe for Ready {
    async fn snapshot(&self) -> ProbeSnapshot {
        ProbeSnapshot {
            reachable: true,
            current: true,
            pieces: vec![],
        }
    }
}

#[tokio::test]
async fn h2_http_rotation_replay_audit_rollback_and_readiness_first_use() {
    let db = empty_db("h2_http").await;
    let mut admin = db.admin().await;
    sqlx::raw_sql("GRANT cortex_m_audit, cortex_m_identity, cortex_m_tokens TO cortex_app")
        .execute(&mut admin)
        .await
        .unwrap();
    let (pieces, wiring) = compiled_with_wiring();
    let modules: Vec<_> = pieces
        .iter()
        .map(|piece| ModuleId::parse(piece.manifest().id).unwrap())
        .collect();
    let minter = ProblemCodeMinter::take().unwrap();
    let mut registry = assemble_with(pieces, &modules, &minter).unwrap();
    let mut owner = OwnerConn::connect(&db.owner_config()).await.unwrap();
    apply(&mut owner, &platform_migrations()).await.unwrap();
    for piece in registry.pieces() {
        let set = piece.migrations();
        if !set.steps.is_empty() {
            apply(&mut owner, &set).await.unwrap();
        }
    }

    const INSTALLATION: &str = "0193e6a0-0000-7000-8000-000000000001";
    const PRINCIPAL: &str = "0193e6a0-0000-7000-8000-000000000002";
    let old = mod_tokens::token::generate(&SystemClock).unwrap();
    sqlx::query(
        "INSERT INTO identity.installations (id, label) VALUES ($1::text::uuid, 'fixture')",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .unwrap();
    sqlx::query("INSERT INTO identity.installation_principals (id, installation_id, label) VALUES ($1::text::uuid, $2::text::uuid, 'kos')")
        .bind(PRINCIPAL).bind(INSTALLATION).execute(&mut admin).await.unwrap();
    sqlx::query("INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen) VALUES ($1::text::uuid, $2::text::uuid, $3, 0)")
        .bind(old.id().to_string()).bind(PRINCIPAL).bind(old.digest().as_slice())
        .execute(&mut admin).await.unwrap();
    let pool = Arc::new(
        cortex_db::DbPool::connect(&db.db_config(
            &["identity", "tokens", "audit", "policy"],
            Arc::new(SystemClock),
        ))
        .await
        .unwrap(),
    );
    wiring.bind_pool(&pool);
    let audit_seconds = Arc::new(AtomicU64::new(1));
    let audit_sample = Arc::clone(&audit_seconds);
    let health_state = Arc::new(HealthState {
        version: "0.2.3".into(),
        probe: Arc::new(Ready),
        last_good: None,
        clock: Arc::new(SystemClock),
        fault: Fault::None,
    });
    let router = cortex_server::serve::build_router_with_installation_clocks(
        &mut registry,
        Arc::clone(&health_state),
        AppState {
            pool: Arc::clone(&pool),
        },
        None,
        Some(Arc::new(move || audit_sample.load(Ordering::SeqCst))),
    )
    .unwrap();

    let (status, initial) = call(
        &router,
        Method::GET,
        "/v2/install/interface",
        old.token(),
        None,
        "install.interface_probe",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(initial["versions"], serde_json::json!(["1.0"]));
    let project = "0193e6a0-0000-7000-8000-0000000000d1";
    let (status, refusal) = call(
        &router,
        Method::GET,
        &format!("/v2/install/projects/{project}?unexpected=true"),
        old.token(),
        None,
        "install.read_project",
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(refusal["code"], "invalid_request");
    let attribution: (
        Option<String>,
        Option<String>,
        Option<String>,
        Option<String>,
    ) = sqlx::query_as(
        "SELECT on_behalf_of, installation_reason_key, target->>'project',
                    installation_outcome
             FROM audit.records
             WHERE installation_route = 'GET /v2/install/projects/{project_id}'
               AND installation_outcome = 'invalid_request'",
    )
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        attribution,
        (
            Some("person:fixture".into()),
            Some("install.read_project".into()),
            Some(project.into()),
            Some("invalid_request".into()),
        )
    );
    let rotate = "/v2/install/self/rotate";
    let key = "route-first-rotate-key";
    let (status, mut fresh) = call(
        &router,
        Method::POST,
        rotate,
        old.token(),
        Some(key),
        "install.custody_rotate",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(fresh["token_returned"], true);
    let new_token = match fresh.as_object_mut().unwrap().remove("token").unwrap() {
        Value::String(value) => Secret::new(value),
        _ => panic!("fresh response contains a token string"),
    };
    let (status, replay) = call(
        &router,
        Method::POST,
        rotate,
        old.token(),
        Some(key),
        "install.custody_rotate",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(replay["token_id"], fresh["token_id"]);
    assert_eq!(replay["token_returned"], false);
    assert!(replay.get("token").is_none());

    sqlx::raw_sql(
        "CREATE FUNCTION audit.fixture_refuse_rotation() RETURNS trigger LANGUAGE plpgsql AS $$
         BEGIN
           IF NEW.installation_reason_key = 'update.rotate_credential' THEN
             RAISE EXCEPTION 'fixture audit failure';
           END IF;
           RETURN NEW;
         END $$;
         CREATE TRIGGER fixture_refuse_rotation BEFORE INSERT ON audit.records
           FOR EACH ROW EXECUTE FUNCTION audit.fixture_refuse_rotation();",
    )
    .execute(&mut admin)
    .await
    .unwrap();
    let (status, failure) = call(
        &router,
        Method::POST,
        rotate,
        old.token(),
        Some("route-audit-failure-key"),
        "update.rotate_credential",
    )
    .await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(failure["code"], "unavailable");
    let state: (i64, i64) = sqlx::query_as(
        "SELECT (SELECT count(*) FROM tokens.installation_credentials WHERE revoked_at IS NULL),
                (SELECT count(*) FROM tokens.installation_replays)",
    )
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        state,
        (2, 1),
        "a refused audit cannot replace the pending token or save a replay"
    );

    let (status, mut replacement) = call(
        &router,
        Method::POST,
        rotate,
        old.token(),
        Some("route-recovery-rotate-key"),
        "install.recover_custody_rotate",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let replacement = Secret::new(
        replacement
            .as_object_mut()
            .unwrap()
            .remove("token")
            .and_then(|token| match token {
                Value::String(secret) => Some(secret),
                _ => None,
            })
            .unwrap(),
    );
    assert_eq!(
        call(
            &router,
            Method::GET,
            "/v2/install/interface",
            &new_token,
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
    let new_token = replacement;
    let health = router
        .clone()
        .oneshot(
            Request::builder()
                .uri("/v2/health")
                .body(Body::empty())
                .unwrap(),
        )
        .await
        .unwrap();
    let health: Value =
        serde_json::from_slice(&to_bytes(health.into_body(), 65536).await.unwrap()).unwrap();
    assert_eq!(health["installation_credential_overlap_alert"], true);

    let ready = "/v2/health/ready";
    let (status, refused) = call(
        &router,
        Method::GET,
        ready,
        old.token(),
        None,
        "install.unapproved",
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(refused["code"], "reason_not_allowed");
    let overlap_recorded = sqlx::query_scalar::<_, bool>(
        "SELECT overlap_old FROM audit.records
         WHERE installation_outcome = 'reason_not_allowed'
           AND installation_route = 'GET /v2/health/ready'",
    )
    .fetch_one(&mut admin)
    .await
    .unwrap();
    assert!(overlap_recorded);
    assert_eq!(
        call(
            &router,
            Method::GET,
            ready,
            &new_token,
            None,
            "install.custody_first_use"
        )
        .await
        .0,
        StatusCode::OK
    );
    for attempt in 0..11 {
        let status = call(
            &router,
            Method::GET,
            ready,
            old.token(),
            None,
            "install.custody_first_use",
        )
        .await
        .0;
        assert_eq!(
            status,
            if attempt < 10 {
                StatusCode::UNAUTHORIZED
            } else {
                StatusCode::TOO_MANY_REQUESTS
            }
        );
    }
    assert_eq!(
        call(
            &router,
            Method::GET,
            ready,
            &new_token,
            None,
            "install.custody_first_use"
        )
        .await
        .0,
        StatusCode::OK,
        "an authenticated credential is independent of prior invalid traffic"
    );

    let rows = sqlx::query_as::<_, (String, bool)>(
        "SELECT installation_outcome, overlap_old FROM audit.records
         WHERE installation_route = 'POST /v2/install/self/rotate' ORDER BY at, id",
    )
    .fetch_all(&mut admin)
    .await
    .unwrap();
    assert_eq!(
        rows,
        [
            ("allowed".into(), false),
            ("replayed".into(), true),
            ("allowed".into(), true)
        ]
    );
    h5_ic11_ic12_foreign_null_and_missing_http_targets(&router, &new_token, &mut admin).await;
    exercise_registry(&router, &new_token, &mut admin).await;
    let new_token = exercise_constraint_denial(&router, &new_token).await;

    let (status, mut next) = call(
        &router,
        Method::POST,
        rotate,
        &new_token,
        Some("route-rotate-then-denial"),
        "install.custody_rotate",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let pending = Secret::new(
        next.as_object_mut()
            .unwrap()
            .remove("token")
            .and_then(|token| match token {
                Value::String(secret) => Some(secret),
                _ => None,
            })
            .unwrap(),
    );
    let (status, refused) = call(
        &router,
        Method::GET,
        ready,
        &pending,
        None,
        "install.unapproved",
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(refused["code"], "reason_not_allowed");
    assert_eq!(
        call(
            &router,
            Method::GET,
            ready,
            &new_token,
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED,
        "an audited refusal also counts as first use"
    );
    let new_token = pending;

    h5_ic13_routed_past_monotonic_overlap(&registry, &health_state, &pool, &mut admin).await;
    h5_ic15_accepted_peer_audit_cap_and_summary(&router, &mut admin, &new_token, &audit_seconds)
        .await;

    sqlx::query(
        "INSERT INTO tokens.generations (scope, scope_id, gen) \
         VALUES ('install', $1::text::uuid, 1)",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .unwrap();
    let (status, refusal) = call(
        &router,
        Method::GET,
        "/v2/install/interface",
        &new_token,
        None,
        "install.interface_probe",
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(refusal["code"], "token_invalid");
    sqlx::query(
        "DELETE FROM tokens.generations WHERE scope = 'install' AND scope_id = $1::text::uuid",
    )
    .bind(INSTALLATION)
    .execute(&mut admin)
    .await
    .unwrap();

    assert_eq!(
        call(
            &router,
            Method::POST,
            "/v2/install/self/revoke",
            &new_token,
            Some("route-final-self-revoke"),
            "uninstall.revoke_credential"
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        call(
            &router,
            Method::GET,
            "/v2/install/interface",
            &new_token,
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED
    );
}

async fn call(
    router: &Router,
    method: Method,
    path: &str,
    token: &Secret,
    key: Option<&str>,
    reason: &str,
) -> (StatusCode, Value) {
    send(router, method, path, token, key, reason, None).await
}

async fn send(
    router: &Router,
    method: Method,
    path: &str,
    token: &Secret,
    key: Option<&str>,
    reason: &str,
    json: Option<&str>,
) -> (StatusCode, Value) {
    send_from(
        router,
        token,
        SendSpec {
            method,
            path,
            key,
            reason,
            json,
            peer: "127.0.0.1:34567".parse().unwrap(),
        },
    )
    .await
}

struct SendSpec<'a> {
    method: Method,
    path: &'a str,
    key: Option<&'a str>,
    reason: &'a str,
    json: Option<&'a str>,
    peer: SocketAddr,
}

impl SendSpec<'_> {
    fn interface_probe(peer: SocketAddr) -> Self {
        Self {
            method: Method::GET,
            path: "/v2/install/interface",
            key: None,
            reason: "install.interface_probe",
            json: None,
            peer,
        }
    }
}

async fn h5_ic13_routed_past_monotonic_overlap(
    registry: &cortex_module::Registry,
    health: &Arc<HealthState>,
    pool: &Arc<cortex_db::DbPool>,
    admin: &mut sqlx::PgConnection,
) {
    use cortex_db::{Actor, ModuleTx, TxContext, TxOptions};
    use cortex_module::installation::InstallationVerifier;
    use cortex_types::RequestId;
    use mod_tokens::installation::{SqlStore, Verifier, WindowPolicy, lifecycle};
    use mod_tokens::overlap::{BootId, OVERLAP_NS, Snapshot};

    const BOOT: &str = "00000000-0000-4000-8000-000000000001";
    const PRINCIPAL: &str = "0193e6a0-0000-7000-8000-000000000003";
    const INSTALLATION: &str = "0193e6a0-0000-7000-8000-000000000001";
    let old = mod_tokens::token::generate(&SystemClock).unwrap();
    sqlx::query(
        "INSERT INTO identity.installation_principals (id, installation_id, label)
         VALUES ($1::text::uuid, $2::text::uuid, 'nuvo')",
    )
    .bind(PRINCIPAL)
    .bind(INSTALLATION)
    .execute(&mut *admin)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO tokens.installation_credentials (id, principal_id, digest, install_gen)
         VALUES ($1::text::uuid, $2::text::uuid, $3, 0)",
    )
    .bind(old.id().to_string())
    .bind(PRINCIPAL)
    .bind(old.digest().as_slice())
    .execute(&mut *admin)
    .await
    .unwrap();

    let monotonic = Arc::new(AtomicU64::new(100));
    let sample = Arc::clone(&monotonic);
    let snapshot = Arc::new(move || Snapshot {
        boot_id: BootId::parse(BOOT),
        monotonic_ns: sample.load(Ordering::SeqCst),
    });
    let verifier_snapshot = Arc::clone(&snapshot);
    let verifier = Verifier::new(
        Arc::new(SqlStore::new(Arc::clone(pool), Arc::new(SystemClock))),
        Arc::new(WindowPolicy(move || verifier_snapshot())),
    );
    let principal = verifier.verify(old.token()).await.unwrap();
    let mut tx = ModuleTx::begin(
        pool,
        TxContext {
            module: ModuleId::parse("tokens").unwrap(),
            project: None,
            actor: Actor::Installation(principal.principal),
            request_id: RequestId::new(&SystemClock),
        },
        TxOptions::default(),
    )
    .await
    .unwrap();
    let initial = snapshot();
    let pending = lifecycle::lock(&mut tx, &principal, || initial.clone())
        .await
        .unwrap()
        .rotate(&mut tx, &SystemClock, &initial)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let router = cortex_server::serve::build_router_from_with_installation_clocks(
        registry,
        vec![],
        Arc::clone(health),
        AppState {
            pool: Arc::clone(pool),
        },
        Some(snapshot),
        None,
    )
    .unwrap();
    assert_eq!(
        call(
            &router,
            Method::GET,
            "/v2/install/interface",
            old.token(),
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::OK,
        "the pre-rotation value works during the overlap"
    );
    monotonic.store(100 + OVERLAP_NS, Ordering::SeqCst);
    let (status, body) = call(
        &router,
        Method::GET,
        "/v2/install/interface",
        old.token(),
        None,
        "install.interface_probe",
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(body["code"], "token_invalid");
    assert_eq!(
        call(
            &router,
            Method::GET,
            "/v2/install/interface",
            pending.token(),
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::OK,
        "the pending value remains usable after the old overlap ends"
    );
}

async fn send_from(router: &Router, token: &Secret, spec: SendSpec<'_>) -> (StatusCode, Value) {
    let (status, body, _) = send_from_with_id(router, token, spec).await;
    (status, body)
}

async fn send_from_with_id(
    router: &Router,
    token: &Secret,
    spec: SendSpec<'_>,
) -> (StatusCode, Value, String) {
    let mut request = Request::builder()
        .method(spec.method)
        .uri(spec.path)
        .extension(ConnectInfo(spec.peer))
        .header("authorization", format!("Bearer {}", token.expose()))
        .header("x-on-behalf-of", "person:fixture")
        .header("x-reason", spec.reason);
    if let Some(key) = spec.key {
        request = request.header("idempotency-key", key);
    }
    if spec.json.is_some() {
        request = request.header("content-type", "application/json");
    }
    let response = router
        .clone()
        .oneshot(
            request
                .body(
                    spec.json
                        .map_or_else(Body::empty, |json| Body::from(json.to_owned())),
                )
                .unwrap(),
        )
        .await
        .unwrap();
    let status = response.status();
    assert!(response.headers().contains_key("cortex-request-id"));
    let request_id = response.headers()["cortex-request-id"]
        .to_str()
        .unwrap()
        .to_owned();
    assert_eq!(response.headers()["cache-control"], "no-store");
    let body = to_bytes(response.into_body(), 65536).await.unwrap();
    (
        status,
        serde_json::from_slice(&body).unwrap_or(Value::Null),
        request_id,
    )
}

async fn h5_ic15_accepted_peer_audit_cap_and_summary(
    router: &Router,
    admin: &mut sqlx::PgConnection,
    valid: &Secret,
    audit_seconds: &AtomicU64,
) {
    use std::time::Duration;

    assert_eq!(audit_seconds.load(Ordering::SeqCst), 1);
    let peer: SocketAddr = "[::1]:34567".parse().unwrap();
    for _ in 0..70 {
        let wrong = mod_tokens::token::generate(&SystemClock).unwrap();
        let (status, _) = send_from(router, wrong.token(), SendSpec::interface_probe(peer)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
    }
    let details: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit.records WHERE action = 'install.call' \
         AND installation_outcome = 'token_invalid' AND details->>'peer' = '::1'",
    )
    .fetch_one(&mut *admin)
    .await
    .unwrap();
    assert_eq!(
        details, 60,
        "one accepted socket peer gets 60 detailed rows per minute"
    );
    let (status, _) = send_from(router, valid, SendSpec::interface_probe(peer)).await;
    assert_eq!(status, StatusCode::OK, "verified calls remain exempt");

    audit_seconds.store(60, Ordering::SeqCst);
    let summary: (i64, i64) = tokio::time::timeout(Duration::from_secs(75), async {
        loop {
            if let Some(row) = sqlx::query_as(
                "SELECT (details->>'suppressed')::bigint, (details->>'distinct')::bigint \
                 FROM audit.records WHERE action = 'install.failed_auth_summary' \
                   AND details->>'peer' = '::1'",
            )
            .fetch_optional(&mut *admin)
            .await
            .unwrap()
            {
                break row;
            }
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
    })
    .await
    .expect("one per-peer summary after the minute closes");
    assert_eq!(summary, (10, 70));
}

async fn h5_ic11_ic12_foreign_null_and_missing_http_targets(
    router: &Router,
    token: &Secret,
    admin: &mut sqlx::PgConnection,
) {
    sqlx::raw_sql(
        "BEGIN; \
         INSERT INTO identity.projects (id, installation_id, lead_worker_id, created_by_label) VALUES \
          ('0193e6a0-0000-7000-8000-0000000000b1', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-0000000000b2', 'nuvo'), \
          ('0193e6a0-0000-7000-8000-0000000000c1', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-0000000000c2', NULL); \
         INSERT INTO identity.workers (id, project_id, kind) VALUES \
          ('0193e6a0-0000-7000-8000-0000000000b2', '0193e6a0-0000-7000-8000-0000000000b1', 'worker'), \
          ('0193e6a0-0000-7000-8000-0000000000c2', '0193e6a0-0000-7000-8000-0000000000c1', 'worker'); \
         INSERT INTO identity.names (entity_kind, entity_id, scope_id, project_id, name_key, label, current) VALUES \
          ('project', '0193e6a0-0000-7000-8000-0000000000b1', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-0000000000b1', 'foreign', 'Foreign', true), \
          ('project', '0193e6a0-0000-7000-8000-0000000000c1', '0193e6a0-0000-7000-8000-000000000001', '0193e6a0-0000-7000-8000-0000000000c1', 'unclaimed', 'Unclaimed', true); \
         COMMIT;",
    )
    .execute(&mut *admin)
    .await
    .unwrap();
    let before = h5_registry_and_token_state(admin).await;
    let audit_before: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit.records WHERE installation_outcome = 'not_found'",
    )
    .fetch_one(&mut *admin)
    .await
    .unwrap();

    let mut expected_refusals = 0_i64;
    let mut request_ids = std::collections::HashSet::new();
    for (project, worker) in [
        (
            "0193e6a0-0000-7000-8000-0000000000b1",
            "0193e6a0-0000-7000-8000-0000000000b2",
        ),
        (
            "0193e6a0-0000-7000-8000-0000000000c1",
            "0193e6a0-0000-7000-8000-0000000000c2",
        ),
        (
            "0193e6a0-0000-7000-8000-0000000000f1",
            "0193e6a0-0000-7000-8000-0000000000f2",
        ),
    ] {
        for (method, path, body, reason) in [
            (
                Method::GET,
                format!("/v2/install/projects/{project}"),
                None,
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/projects/{project}/rename"),
                Some(r#"{"name":"hidden-new"}"#),
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/projects/{project}/update"),
                Some(r#"{"labels":{"key":"hidden"}}"#),
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/projects/{project}/retire"),
                None,
                "uninstall.retire_project",
            ),
            (
                Method::GET,
                format!("/v2/install/projects/{project}/workers"),
                None,
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/projects/{project}/workers"),
                Some(r#"{"name":"hidden-new-worker"}"#),
                "install.create_project",
            ),
            (
                Method::POST,
                format!("/v2/install/workers/{worker}/rename"),
                Some(r#"{"name":"hidden-new"}"#),
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/workers/{worker}/update"),
                Some(r#"{"mode":"deterministic"}"#),
                "install.read_project",
            ),
            (
                Method::POST,
                format!("/v2/install/workers/{worker}/retire"),
                None,
                "uninstall.retire_project",
            ),
            (
                Method::POST,
                format!("/v2/install/workers/{worker}/tokens/rotate"),
                None,
                "install.recover_create",
            ),
            (
                Method::POST,
                format!("/v2/install/workers/{worker}/tokens/revoke"),
                None,
                "uninstall.revoke_credential",
            ),
        ] {
            let key = format!("h5-hidden-target-{expected_refusals}");
            let (status, body, request_id) = send_from_with_id(
                router,
                token,
                SendSpec {
                    method: method.clone(),
                    path: &path,
                    key: (method == Method::POST).then_some(key.as_str()),
                    reason,
                    json: body,
                    peer: "127.0.0.1:34567".parse().unwrap(),
                },
            )
            .await;
            assert_eq!(status, StatusCode::NOT_FOUND, "{path}: {body}");
            assert_eq!(body["code"], "not_found", "{path}");
            assert!(
                request_ids.insert(request_id.clone()),
                "distinct request IDs"
            );
            type RefusalAudit = (
                Option<String>,
                Option<String>,
                String,
                Option<String>,
                Option<String>,
                String,
            );
            let rows: Vec<RefusalAudit> = sqlx::query_as(
                "SELECT on_behalf_of, installation_reason_key, installation_route,
                        target->>'project', target->>'worker', installation_outcome
                 FROM audit.records WHERE request_id = $1::uuid",
            )
            .bind(&request_id)
            .fetch_all(&mut *admin)
            .await
            .unwrap();
            assert_eq!(rows.len(), 1, "one durable audit for {request_id}");
            let (actor, recorded_reason, route, recorded_project, recorded_worker, outcome) =
                &rows[0];
            let canonical = path
                .replace(project, "{project_id}")
                .replace(worker, "{worker_id}");
            assert_eq!(actor.as_deref(), Some("person:fixture"), "{request_id}");
            assert_eq!(recorded_reason.as_deref(), Some(reason), "{request_id}");
            assert_eq!(route, &format!("{method} {canonical}"), "{request_id}");
            assert_eq!(
                recorded_project.as_deref(),
                path.contains(project).then_some(project),
                "{request_id}"
            );
            assert_eq!(
                recorded_worker.as_deref(),
                path.contains(worker).then_some(worker),
                "{request_id}"
            );
            assert_eq!(outcome, "not_found", "{request_id}");
            expected_refusals += 1;
        }
    }
    let after = h5_registry_and_token_state(admin).await;
    assert!(
        after == before,
        "the refusal batch changed persisted installation, authorization, replay, registry or token state"
    );
    let audit_after: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM audit.records WHERE installation_outcome = 'not_found'",
    )
    .fetch_one(&mut *admin)
    .await
    .unwrap();
    assert_eq!(audit_after - audit_before, expected_refusals);
}

async fn h5_registry_and_token_state(admin: &mut sqlx::PgConnection) -> String {
    // Capture all persisted business rows, including fields a refused update might change.
    // Compare without printing token digests or other row data on failure.
    sqlx::query_scalar(
        "SELECT jsonb_build_object(
           'projects', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.projects t),
           'installations', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.installations t),
           'principals', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.installation_principals t),
           'workers', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.workers t),
           'names', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.names t),
           'teams', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.teams t),
           'team_members', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.team_members t),
           'project_metadata', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.install_project_metadata t),
           'worker_metadata', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM identity.install_worker_metadata t),
           'worker_tokens', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM tokens.tokens t),
           'installation_credentials', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM tokens.installation_credentials t),
           'generations', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM tokens.generations t),
           'installation_replays', (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY to_jsonb(t)::text), '[]'::jsonb) FROM tokens.installation_replays t))::text",
    )
    .fetch_one(admin)
    .await
    .unwrap()
}

async fn exercise_constraint_denial(router: &Router, active: &Secret) -> Secret {
    let (status, mut response) = call(
        router,
        Method::POST,
        "/v2/install/self/rotate",
        active,
        Some("route-constraint-overlap"),
        "install.custody_rotate",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let pending = Secret::new(match response.as_object_mut().unwrap().remove("token") {
        Some(Value::String(secret)) => secret,
        _ => panic!("the pending credential was not returned"),
    });
    let duplicate = br#"{"name":"new-project","lead":{"name":"other-lead"}}"#;
    let duplicate = std::str::from_utf8(duplicate).unwrap();
    let (status, body) = send(
        router,
        Method::POST,
        "/v2/install/projects",
        &pending,
        Some("route-constraint-audit-failure"),
        "update.rotate_credential",
        Some(duplicate),
    )
    .await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE);
    assert_eq!(body["code"], "unavailable");
    assert_eq!(
        call(
            router,
            Method::GET,
            "/v2/install/interface",
            active,
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::OK,
        "an unaudited denial must preserve the old credential"
    );
    let (status, body) = send(
        router,
        Method::POST,
        "/v2/install/projects",
        &pending,
        Some("route-constraint-audit-success"),
        "install.create_project",
        Some(duplicate),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["code"], "name_taken");
    assert_eq!(
        call(
            router,
            Method::GET,
            "/v2/install/interface",
            active,
            None,
            "install.interface_probe"
        )
        .await
        .0,
        StatusCode::UNAUTHORIZED,
        "an audited constraint denial consumes first use"
    );
    pending
}

async fn exercise_registry(router: &Router, token: &Secret, admin: &mut sqlx::PgConnection) {
    let path = "/v2/install/projects";
    let key = "registry-create-project";
    let data = r#"{"name":"new-project","lead":{"name":"lead"},"labels":{"key":"example"}}"#;
    let (status, mut fresh) = send(
        router,
        Method::POST,
        path,
        token,
        Some(key),
        "install.create_project",
        Some(data),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(fresh["token_returned"], true);
    assert!(
        fresh
            .as_object_mut()
            .unwrap()
            .remove("lead_token")
            .is_some()
    );
    let id = fresh["project"]["id"].as_str().unwrap();
    let lead = fresh["lead"]["id"].as_str().unwrap();
    assert_eq!(fresh["project"]["display_name"], "new-project");

    let (status, repeat) = send(
        router,
        Method::POST,
        path,
        token,
        Some(key),
        "install.create_project",
        Some(data),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(repeat["token_returned"], false);
    assert!(repeat.get("lead_token").is_none());
    assert_eq!(repeat["project"]["id"], id);

    let (status, taken) = send(
        router,
        Method::POST,
        path,
        token,
        Some("registry-duplicate-key"),
        "install.create_project",
        Some(data),
    )
    .await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(taken["code"], "name_taken");

    let rename = format!("{path}/{id}/rename");
    let (status, renamed) = send(
        router,
        Method::POST,
        &rename,
        token,
        Some("registry-project-rename"),
        "install.read_project",
        Some(r#"{"name":"renamed"}"#),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(renamed["name"], "renamed");
    assert_eq!(renamed["display_name"], "new-project");

    let update = format!("{path}/{id}/update");
    let (status, changed) = send(
        router,
        Method::POST,
        &update,
        token,
        Some("registry-project-update"),
        "install.read_project",
        Some(r#"{"labels":{"turnkey.ref":"first"}}"#),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(
        changed["labels"],
        serde_json::json!({"turnkey.ref":"first"})
    );

    let worker_route = format!("{path}/{id}/workers");
    let worker_request =
        serde_json::json!({"name":"assistant","reports_to":lead,"mode":"deterministic"});
    let (status, worker) = send(
        router,
        Method::POST,
        &worker_route,
        token,
        Some("registry-create-worker"),
        "install.create_project",
        Some(&worker_request.to_string()),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let worker_id = worker["worker"]["id"].as_str().unwrap();
    assert_eq!(worker["worker"]["reports_to"], lead);
    assert_eq!(worker["worker"]["mode"], "deterministic");

    let team = "0193e6a0-0000-7000-8000-0000000000ed";
    sqlx::query(
        "INSERT INTO identity.teams (id, project_id) VALUES ($1::text::uuid, $2::text::uuid)",
    )
    .bind(team)
    .bind(id)
    .execute(admin)
    .await
    .unwrap();
    let team_lead_request =
        serde_json::json!({"name":"team-lead","team_id":team,"role":"team_lead"});
    let (status, team_lead) = send(
        router,
        Method::POST,
        &worker_route,
        token,
        Some("registry-create-team-lead"),
        "install.create_project",
        Some(&team_lead_request.to_string()),
    )
    .await;
    assert_eq!(status, StatusCode::CREATED);
    let team_lead_id = team_lead["worker"]["id"].as_str().unwrap();
    let (status, refused) = call(
        router,
        Method::POST,
        &format!("/v2/install/workers/{team_lead_id}/retire"),
        token,
        Some("registry-retire-team-lead"),
        "uninstall.retire_project",
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(refused["code"], "validation_failed");

    let cycle = serde_json::json!({"reports_to":worker_id});
    let lead_update = format!("/v2/install/workers/{lead}/update");
    let (status, refused) = send(
        router,
        Method::POST,
        &lead_update,
        token,
        Some("registry-reporting-cycle"),
        "install.read_project",
        Some(&cycle.to_string()),
    )
    .await;
    assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
    assert_eq!(refused["code"], "validation_failed");

    let rotate = format!("/v2/install/workers/{worker_id}/tokens/rotate");
    let (status, token_reply) = call(
        router,
        Method::POST,
        &rotate,
        token,
        Some("registry-worker-rotate"),
        "install.recover_create",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(token_reply["token_returned"], true);
    let (status, marker) = call(
        router,
        Method::POST,
        &rotate,
        token,
        Some("registry-worker-rotate"),
        "install.recover_create",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(marker["token_returned"], false);
    assert_eq!(marker["expires_at"], token_reply["expires_at"]);

    let rename_worker = format!("/v2/install/workers/{worker_id}/rename");
    let (status, renamed) = send(
        router,
        Method::POST,
        &rename_worker,
        token,
        Some("registry-worker-rename"),
        "install.read_project",
        Some(r#"{"name":"operator"}"#),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(renamed["display_name"], "assistant");

    let revoke = format!("/v2/install/workers/{worker_id}/tokens/revoke");
    assert_eq!(
        call(
            router,
            Method::POST,
            &revoke,
            token,
            Some("registry-revoke-worker"),
            "uninstall.revoke_credential"
        )
        .await
        .0,
        StatusCode::NO_CONTENT
    );
    let retire_worker = format!("/v2/install/workers/{worker_id}/retire");
    let (status, retired_worker) = call(
        router,
        Method::POST,
        &retire_worker,
        token,
        Some("registry-retire-worker"),
        "uninstall.retire_project",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(retired_worker["status"], "retired");

    for (key, report) in [
        ("registry-reporting-malformed", "invalid-id"),
        (
            "registry-reporting-absent",
            "0193e6a0-0000-7000-8000-0000000000fe",
        ),
        ("registry-reporting-retired", worker_id),
    ] {
        let body = serde_json::json!({"reports_to": report});
        let (status, response) = send(
            router,
            Method::POST,
            &lead_update,
            token,
            Some(key),
            "install.read_project",
            Some(&body.to_string()),
        )
        .await;
        assert_eq!(status, StatusCode::UNPROCESSABLE_ENTITY);
        assert_eq!(response, refused);
    }

    for suffix in [
        "kos-console-token",
        "kos-console-token/rotate",
        "kos-console-token/revoke",
    ] {
        let route = format!("{path}/{id}/{suffix}");
        assert_eq!(
            call(
                router,
                Method::POST,
                &route,
                token,
                Some("parked-console-key"),
                "install.issue_console_token"
            )
            .await
            .0,
            StatusCode::NOT_FOUND
        );
    }

    let retire = format!("{path}/{id}/retire");
    let (status, retired) = call(
        router,
        Method::POST,
        &retire,
        token,
        Some("registry-project-retire"),
        "uninstall.retire_project",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(retired["status"], "retired");
    let (status, roster) = call(
        router,
        Method::GET,
        &worker_route,
        token,
        None,
        "install.read_project",
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    let roster = roster.as_array().unwrap();
    assert_eq!(roster.len(), 3);
    assert!(roster.iter().all(|worker| worker["status"] == "retired"));
}
