//! H2 pure input cells; committed against explicit API stubs before their implementation.
//! No executed RED/GREEN claim until the maintainer's Linux-release END row permits the admitted runs.
use std::net::SocketAddr;

use async_trait::async_trait;
use axum::body::{Body, to_bytes};
use axum::extract::{ConnectInfo, Request};
use axum::http::{
    HeaderMap, HeaderValue,
    header::{AUTHORIZATION, CACHE_CONTROL, CONTENT_TYPE, WWW_AUTHENTICATE},
};
use cortex_http::install::{self, AuthRefusal, InstallError, KeyError};
use cortex_module::installation::{InstallationVerifier, Principal as InstallationPrincipal};
use cortex_module::{AuthError, Principal, Role, TokenVerifier, WorkerKind};
use cortex_types::{
    InstallationId, InstallationLabel, InstallationPrincipalId, ProjectId, Secret, Timestamp,
    TokenId, WorkerId,
};

fn headers(actor: &str, reason: &str) -> HeaderMap {
    let mut h = HeaderMap::new();
    h.insert(
        "x-on-behalf-of",
        HeaderValue::from_str(actor).expect("fixture actor header"),
    );
    h.insert(
        "x-reason",
        HeaderValue::from_str(reason).expect("fixture reason header"),
    );
    h
}

#[test]
fn ic_actor_forms_are_exact_and_bounded() {
    for actor in [
        "person:operator",
        "ai_worker:developer-a;person:operator",
        &format!("person:{}", "x".repeat(64)),
    ] {
        let a = install::attribution(&headers(actor, "install.interface_probe"), |_| false)
            .expect("actor");
        assert_eq!(a.actor().as_str(), actor);
    }
    for actor in [
        "root",
        "person:",
        "person:bad.id",
        "ai_worker:developer-a",
        "person:x;person:y",
        "ai_worker:a;person:x;person:y",
        &format!("person:{}", "x".repeat(65)),
    ] {
        assert_eq!(
            install::attribution(&headers(actor, "install.interface_probe"), |_| false)
                .unwrap_err(),
            InstallError::ActorOrReasonMissing
        );
    }
}

#[test]
fn ic_missing_duplicate_and_non_ascii_attribution_headers_are_refused() {
    assert_eq!(
        install::attribution(&HeaderMap::new(), |_| false).unwrap_err(),
        InstallError::ActorOrReasonMissing
    );
    for duplicate in ["x-on-behalf-of", "x-reason"] {
        let mut h = headers("person:operator", "install.interface_probe");
        let value = h.get(duplicate).unwrap().clone();
        h.append(duplicate, value);
        assert_eq!(
            install::attribution(&h, |_| false).unwrap_err(),
            InstallError::ActorOrReasonMissing
        );
    }
    let mut h = headers("person:operator", "install.interface_probe");
    h.insert("x-on-behalf-of", HeaderValue::from_bytes(&[0x80]).unwrap());
    assert_eq!(
        install::attribution(&h, |_| false).unwrap_err(),
        InstallError::ActorOrReasonMissing
    );
}

#[test]
fn ic_17_the_seventeen_versioned_reason_keys_are_allowed_and_other_keys_are_not() {
    // Check the supported reasons against a list independent of the implementation.
    for key in [
        "install.interface_probe",
        "install.create_project",
        "install.read_project",
        "install.issue_console_token",
        "install.issue_credential",
        "install.custody_issue",
        "install.custody_first_use",
        "install.custody_rotate",
        "install.recover_create",
        "install.recover_console_token",
        "install.recover_custody_rotate",
        "update.interface_probe",
        "update.read_project",
        "update.first_use",
        "update.rotate_credential",
        "uninstall.retire_project",
        "uninstall.revoke_credential",
    ] {
        let a = install::attribution(&headers("person:operator", key), |_| false)
            .expect("versioned key");
        assert_eq!(a.reason().key(), key);
        assert_eq!(a.reason().text(), None);
    }
    assert_eq!(
        install::attribution(&headers("person:operator", "update.not_allowed"), |_| false)
            .unwrap_err(),
        InstallError::ReasonNotAllowed
    );
}

#[test]
fn ic_reason_text_bounds_scanner_and_redacted_debug_are_enforced() {
    let value = format!("install.read_project: {}", "x".repeat(200));
    let a = install::attribution(&headers("person:operator", &value), |_| false).unwrap();
    assert_eq!(a.reason().text().unwrap().len(), 200);
    for reason in [
        "install.read_project: ".to_owned(),
        "install.read_project:no-space".to_owned(),
        format!("install.read_project: {}", "x".repeat(201)),
    ] {
        assert_eq!(
            install::attribution(&headers("person:operator", &reason), |_| false).unwrap_err(),
            InstallError::ActorOrReasonMissing
        );
    }
    let h = headers("person:operator", "install.read_project: private-sentinel");
    assert_eq!(
        install::attribution(&h, |text| text.contains("private-sentinel")).unwrap_err(),
        InstallError::ValidationFailed
    );
    let a = install::attribution(&h, |_| false).unwrap();
    assert!(!format!("{a:?}").contains("private-sentinel"));
}

#[test]
fn ic_installation_idempotency_keys_use_sixteen_to_128_ascii_bytes_and_one_header() {
    assert_eq!(
        install::idempotency_key(&HeaderMap::new()).unwrap_err(),
        KeyError::Missing
    );
    for len in [16, 128] {
        let mut h = HeaderMap::new();
        h.insert(
            "idempotency-key",
            HeaderValue::from_str(&"x".repeat(len)).unwrap(),
        );
        assert_eq!(install::idempotency_key(&h).unwrap().as_str().len(), len);
        h.append(
            "idempotency-key",
            HeaderValue::from_static("second-key-value"),
        );
        assert_eq!(
            install::idempotency_key(&h).unwrap_err(),
            KeyError::Malformed
        );
    }
    for len in [0, 8, 15, 129] {
        let mut h = HeaderMap::new();
        h.insert(
            "idempotency-key",
            HeaderValue::from_str(&"x".repeat(len)).unwrap(),
        );
        assert_eq!(
            install::idempotency_key(&h).unwrap_err(),
            KeyError::Malformed
        );
    }
    let mut h = HeaderMap::new();
    h.insert(
        "idempotency-key",
        HeaderValue::from_static("private-key-sentinel"),
    );
    assert!(
        !format!("{:?}", install::idempotency_key(&h).unwrap()).contains("private-key-sentinel")
    );
}

#[test]
fn ic_15_only_the_contracts_trusted_loopback_addresses_are_accepted() {
    assert!(!install::peer_allowed(None));
    for peer in ["127.0.0.1:31000", "[::1]:31000"] {
        assert!(install::peer_allowed(Some(peer.parse().unwrap())));
    }
    for peer in [
        "127.0.0.2:31000",
        "0.0.0.0:0",
        "192.0.2.1:31000",
        "[::]:31000",
        "[::ffff:127.0.0.1]:31000",
    ] {
        assert!(!install::peer_allowed(Some(peer.parse().unwrap())));
    }
}

struct InstallationAuth(Result<InstallationPrincipal, AuthError>);

#[async_trait]
impl InstallationVerifier for InstallationAuth {
    async fn verify(&self, _: &Secret) -> Result<InstallationPrincipal, AuthError> {
        self.0.clone()
    }
}

struct WorkerAuth(Result<Principal, AuthError>);

#[async_trait]
impl TokenVerifier for WorkerAuth {
    async fn verify(&self, _: &Secret) -> Result<Principal, AuthError> {
        panic!("installation authentication must not track ordinary usage")
    }

    async fn classify_read_only(&self, _: &Secret) -> Result<(), AuthError> {
        self.0.as_ref().map(|_| ()).map_err(|error| *error)
    }
}

fn installation_principal() -> InstallationPrincipal {
    InstallationPrincipal {
        principal: InstallationPrincipalId::parse("0193e6a0-0000-7000-8000-000000000001").unwrap(),
        installation: InstallationId::parse("0193e6a0-0000-7000-8000-000000000002").unwrap(),
        label: InstallationLabel::Kos,
        token: TokenId::parse("0193e6a0-0000-7000-8000-000000000003").unwrap(),
        generation: 7,
        overlap_old: false,
    }
}

fn worker_principal() -> Principal {
    Principal {
        worker: WorkerId::parse("0193e6a0-0000-7000-8000-000000000004").unwrap(),
        project: ProjectId::parse("0193e6a0-0000-7000-8000-000000000005").unwrap(),
        kind: WorkerKind::Worker,
        role: Role::ProjectLead,
        token: TokenId::parse("0193e6a0-0000-7000-8000-000000000006").unwrap(),
        expires_at: Timestamp::from_unix_micros(4_102_444_799_000_000),
        renew_due: false,
    }
}

fn install_request(bearer: Option<&str>, peer: Option<&str>) -> Request {
    let mut request = Request::new(Body::empty());
    if let Some(bearer) = bearer {
        request
            .headers_mut()
            .insert(AUTHORIZATION, bearer.parse().unwrap());
    }
    request
        .headers_mut()
        .insert("x-forwarded-for", HeaderValue::from_static("127.0.0.1"));
    if let Some(peer) = peer {
        request
            .extensions_mut()
            .insert(ConnectInfo(peer.parse::<SocketAddr>().unwrap()));
    }
    request
}

#[tokio::test]
async fn verified_installation_authority_uses_the_socket_peer_and_consumes_the_bearer() {
    let principal = installation_principal();
    let install_verifier = InstallationAuth(Ok(principal.clone()));
    let worker_verifier = WorkerAuth(Err(AuthError::Unavailable));
    let mut allowed = install_request(Some("Bearer install-fixture"), Some("[::1]:31000"));
    assert_eq!(
        install::authenticate(&mut allowed, &install_verifier, &worker_verifier).await,
        Ok(principal.clone())
    );
    assert!(!allowed.headers().contains_key(AUTHORIZATION));

    for peer in [None, Some("192.0.2.1:31000"), Some("127.0.0.2:31000")] {
        let mut request = install_request(Some("Bearer install-fixture"), peer);
        assert_eq!(
            install::authenticate(&mut request, &install_verifier, &worker_verifier).await,
            Err(AuthRefusal::PeerNotAllowed {
                installation: principal.installation,
                label: principal.label,
            })
        );
        assert!(!request.headers().contains_key(AUTHORIZATION));
    }
}

#[tokio::test]
async fn worker_and_unavailable_verifiers_do_not_supply_installation_authority() {
    let install_unknown = InstallationAuth(Err(AuthError::Unknown));
    let install_unavailable = InstallationAuth(Err(AuthError::Unavailable));
    let worker = WorkerAuth(Ok(worker_principal()));
    let worker_unavailable = WorkerAuth(Err(AuthError::Unavailable));
    for (install_verifier, worker_verifier, expected) in [
        (&install_unknown, &worker, AuthRefusal::MissingScope),
        (&install_unavailable, &worker, AuthRefusal::Unavailable),
        (
            &install_unknown,
            &worker_unavailable,
            AuthRefusal::Unavailable,
        ),
    ] {
        let mut request = install_request(Some("Bearer worker-fixture"), Some("127.0.0.1:31000"));
        assert_eq!(
            install::authenticate(&mut request, install_verifier, worker_verifier).await,
            Err(expected)
        );
        assert!(!request.headers().contains_key(AUTHORIZATION));
    }

    let install_revoked = InstallationAuth(Err(AuthError::Revoked));
    let mut request = install_request(Some("Bearer revoked-fixture"), Some("127.0.0.1:31000"));
    assert!(matches!(
        install::authenticate(&mut request, &install_revoked, &worker).await,
        Err(AuthRefusal::Invalid(Some(_)))
    ));
}

#[tokio::test]
async fn failures_supply_a_stable_redacted_limiter_key_only_for_a_parsed_bearer() {
    let install_verifier = InstallationAuth(Err(AuthError::Unknown));
    let worker_verifier = WorkerAuth(Err(AuthError::Unknown));
    for bearer in [
        None,
        Some("Basic fixture"),
        Some("Bearer invalid,duplicate"),
    ] {
        let mut request = install_request(bearer, Some("127.0.0.1:31000"));
        assert_eq!(
            install::authenticate(&mut request, &install_verifier, &worker_verifier).await,
            Err(AuthRefusal::Invalid(None))
        );
        assert!(!request.headers().contains_key(AUTHORIZATION));
    }
    let mut outcomes = Vec::new();
    for bearer in [
        "Bearer fixture-one",
        "bearer fixture-one",
        "Bearer fixture-two",
    ] {
        let mut request = install_request(Some(bearer), Some("127.0.0.1:31000"));
        let refusal = install::authenticate(&mut request, &install_verifier, &worker_verifier)
            .await
            .unwrap_err();
        assert!(matches!(refusal, AuthRefusal::Invalid(Some(_))));
        assert!(!format!("{refusal:?}").contains("fixture"));
        assert!(!request.headers().contains_key(AUTHORIZATION));
        outcomes.push(refusal);
    }
    assert_eq!(outcomes[0], outcomes[1]);
    assert_ne!(outcomes[0], outcomes[2]);
}

#[tokio::test]
async fn ic_8_closed_problem_codes_have_the_contracts_status_and_type_uri() {
    use InstallError::*;
    for (error, status, code) in [
        (ActorOrReasonMissing, 400, "actor_or_reason_missing"),
        (TokenInvalid, 401, "token_invalid"),
        (MissingScope, 403, "missing_scope"),
        (NotFound, 404, "not_found"),
        (NameTaken, 409, "name_taken"),
        (IdempotencyConflict, 409, "idempotency_conflict"),
        (ConsoleTokenExists, 409, "console_token_exists"),
        (ConsoleTokenNotIssued, 409, "console_token_not_issued"),
        (ValidationFailed, 422, "validation_failed"),
        (ReasonNotAllowed, 422, "reason_not_allowed"),
        (IdempotencyKeyRequired, 428, "idempotency_key_required"),
        (
            TooManyFailedAuthentications,
            429,
            "too_many_failed_authentications",
        ),
    ] {
        assert_eq!(error.code(), code);
        assert_eq!(error.status(), status);
        assert_eq!(error.type_uri(), format!("urn:cortex:problem:{code}"));
        let response = error.into_response();
        assert_eq!(response.status().as_u16(), status);
        assert_eq!(response.headers()[CONTENT_TYPE], "application/problem+json");
        assert_eq!(response.headers()[CACHE_CONTROL], "no-store");
        if status == 401 {
            assert_eq!(response.headers()[WWW_AUTHENTICATE], "Bearer");
        }
        let bytes = to_bytes(response.into_body(), 1024).await.unwrap();
        let body: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(body["status"], status);
        assert_eq!(body["code"], code);
        assert_eq!(body["type"], format!("urn:cortex:problem:{code}"));
        assert!(
            body["title"]
                .as_str()
                .is_some_and(|title| !title.is_empty())
        );
    }
}
