//! H2 installation-interface inputs, separate from worker `Ctx`/scope authority.
//! Contract r9 47118e00 plus W1-317 installer-issue key; cells first, execution waits for END.
use std::fmt;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr};

use axum::Json;
use axum::extract::{ConnectInfo, Request};
use axum::http::header::{AUTHORIZATION, CACHE_CONTROL, CONTENT_TYPE, WWW_AUTHENTICATE};
use axum::http::{HeaderMap, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use cortex_module::installation::{
    AttributionError, InstallationVerifier, Principal, VerificationFailure,
};
use cortex_module::{AuthError, TokenVerifier};
use cortex_types::{InstallationId, InstallationLabel};
use serde::Serialize;
use sha2::{Digest, Sha256};

use crate::bearer::bearer;
use crate::problem::PROBLEM_JSON;

mod failure_audit;
mod limit;
pub use failure_audit::{AuditEvent, Peer as AuditPeer};
pub mod routes;

#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct FailedBearerKey([u8; 8]);

impl fmt::Debug for FailedBearerKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("FailedBearerKey(<redacted>)")
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum AuthRefusal {
    /// Only this outcome counts toward the failed-credential limiter.
    Invalid(Option<FailedBearerKey>),
    PeerNotAllowed {
        installation: InstallationId,
        label: InstallationLabel,
    },
    MissingScope,
    OverlapEndedByReboot(Principal),
    Unavailable,
}

/// Consume the bearer and select installation authority using only the accepted socket peer.
/// A verified credential presented from the wrong peer is still excluded from rate limiting.
pub async fn authenticate(
    request: &mut Request,
    installation: &dyn InstallationVerifier,
    ordinary: &dyn TokenVerifier,
) -> Result<Principal, AuthRefusal> {
    let parsed = bearer(request.headers());
    request.headers_mut().remove(AUTHORIZATION);
    let secret = parsed.map_err(|_| AuthRefusal::Invalid(None))?;

    let peer = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0);
    let trusted = |principal: Principal| {
        if peer_allowed(peer) {
            Ok(principal)
        } else {
            Err(AuthRefusal::PeerNotAllowed {
                installation: principal.installation,
                label: principal.label,
            })
        }
    };
    match installation.verify_for_request(&secret).await {
        Ok(principal) => return trusted(principal),
        Err(VerificationFailure::OverlapEndedByReboot(principal)) => {
            return Err(AuthRefusal::OverlapEndedByReboot(trusted(principal)?));
        }
        Err(VerificationFailure::Invalid(AuthError::Unavailable)) => {
            return Err(AuthRefusal::Unavailable);
        }
        Err(VerificationFailure::Invalid(AuthError::Unknown)) => {
            match ordinary.classify_read_only(&secret).await {
                Ok(()) => return Err(AuthRefusal::MissingScope),
                Err(AuthError::Unavailable) => return Err(AuthRefusal::Unavailable),
                Err(_) => {}
            }
        }
        Err(_) => {}
    }

    let digest = Sha256::digest(secret.expose().as_bytes());
    let mut prefix = [0; 8];
    prefix.copy_from_slice(&digest[..8]);
    Err(AuthRefusal::Invalid(Some(FailedBearerKey(prefix))))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InstallError {
    ActorOrReasonMissing,
    TokenInvalid,
    MissingScope,
    NotFound,
    NameTaken,
    IdempotencyConflict,
    ConsoleTokenExists,
    ConsoleTokenNotIssued,
    ValidationFailed,
    ReasonNotAllowed,
    IdempotencyKeyRequired,
    TooManyFailedAuthentications,
}

#[derive(Serialize)]
struct ProblemBody {
    #[serde(rename = "type")]
    type_uri: String,
    title: &'static str,
    status: u16,
    code: &'static str,
}

impl InstallError {
    pub fn code(self) -> &'static str {
        match self {
            Self::ActorOrReasonMissing => "actor_or_reason_missing",
            Self::TokenInvalid => "token_invalid",
            Self::MissingScope => "missing_scope",
            Self::NotFound => "not_found",
            Self::NameTaken => "name_taken",
            Self::IdempotencyConflict => "idempotency_conflict",
            Self::ConsoleTokenExists => "console_token_exists",
            Self::ConsoleTokenNotIssued => "console_token_not_issued",
            Self::ValidationFailed => "validation_failed",
            Self::ReasonNotAllowed => "reason_not_allowed",
            Self::IdempotencyKeyRequired => "idempotency_key_required",
            Self::TooManyFailedAuthentications => "too_many_failed_authentications",
        }
    }

    pub fn status(self) -> u16 {
        match self {
            Self::ActorOrReasonMissing => 400,
            Self::TokenInvalid => 401,
            Self::MissingScope => 403,
            Self::NotFound => 404,
            Self::NameTaken
            | Self::IdempotencyConflict
            | Self::ConsoleTokenExists
            | Self::ConsoleTokenNotIssued => 409,
            Self::ValidationFailed | Self::ReasonNotAllowed => 422,
            Self::IdempotencyKeyRequired => 428,
            Self::TooManyFailedAuthentications => 429,
        }
    }

    pub fn type_uri(self) -> String {
        format!("urn:cortex:problem:{}", self.code())
    }

    pub fn into_response(self) -> Response {
        problem_response(
            StatusCode::from_u16(self.status()).expect("fixed installation status"),
            self.code(),
        )
    }
}

pub(crate) fn problem_response(status: StatusCode, code: &'static str) -> Response {
    let body = ProblemBody {
        type_uri: format!("urn:cortex:problem:{code}"),
        title: status.canonical_reason().unwrap_or("Request refused"),
        status: status.as_u16(),
        code,
    };
    let mut response = (status, Json(body)).into_response();
    let headers = response.headers_mut();
    headers.insert(CONTENT_TYPE, HeaderValue::from_static(PROBLEM_JSON));
    headers.insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    if status == StatusCode::UNAUTHORIZED {
        headers.insert(WWW_AUTHENTICATE, HeaderValue::from_static("Bearer"));
    }
    crate::log::facts_mut(&mut response).code = Some(code);
    response
}

pub use cortex_module::installation::{AttributedActor as Actor, Attribution, Reason};

/// Validate the unique HTTP attribution headers with the server's configured secret scanner.
pub fn attribution(
    headers: &HeaderMap,
    contains_secret: impl Fn(&str) -> bool,
) -> Result<Attribution, InstallError> {
    let actor = one(headers, "x-on-behalf-of")?;
    let reason = one(headers, "x-reason")?;
    Attribution::parse(actor, reason, contains_secret).map_err(|error| match error {
        AttributionError::Malformed => InstallError::ActorOrReasonMissing,
        AttributionError::ReasonNotAllowed => InstallError::ReasonNotAllowed,
        AttributionError::SecretInReason => InstallError::ValidationFailed,
    })
}

fn one<'a>(headers: &'a HeaderMap, name: &str) -> Result<&'a str, InstallError> {
    let mut values = headers.get_all(name).iter();
    let first = values.next().ok_or(InstallError::ActorOrReasonMissing)?;
    if values.next().is_some() {
        return Err(InstallError::ActorOrReasonMissing);
    }
    first
        .to_str()
        .map_err(|_| InstallError::ActorOrReasonMissing)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyError {
    Missing,
    Malformed,
}
pub struct IdempotencyKey(String);
impl IdempotencyKey {
    pub fn as_str(&self) -> &str {
        &self.0
    }

    pub fn digest(&self) -> [u8; 32] {
        Sha256::digest(self.0.as_bytes()).into()
    }
}
impl fmt::Debug for IdempotencyKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("IdempotencyKey(<redacted>)")
    }
}

/// Returns a typed input error; unspecified malformed-key HTTP mapping is not chosen here.
pub fn idempotency_key(headers: &HeaderMap) -> Result<IdempotencyKey, KeyError> {
    let mut values = headers.get_all("idempotency-key").iter();
    let first = values.next().ok_or(KeyError::Missing)?;
    if values.next().is_some() {
        return Err(KeyError::Malformed);
    }
    let value = first.to_str().map_err(|_| KeyError::Malformed)?;
    if !(16..=128).contains(&value.len()) || !value.bytes().all(|b| (0x20..=0x7e).contains(&b)) {
        return Err(KeyError::Malformed);
    }
    Ok(IdempotencyKey(value.to_owned()))
}

/// Input is the accepted socket's peer, never a forwarded header; absent peer fails closed.
pub fn peer_allowed(peer: Option<SocketAddr>) -> bool {
    match peer.map(|peer| peer.ip()) {
        Some(IpAddr::V4(ip)) => ip == Ipv4Addr::LOCALHOST,
        Some(IpAddr::V6(ip)) => ip == Ipv6Addr::LOCALHOST,
        None => false,
    }
}
