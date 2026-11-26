//! Installation authentication is a separate hook, never a worker `Principal` or `Role`.
//! The composition root supplies this hook to the dedicated installation chain.
use crate::AuthError;
use async_trait::async_trait;
use cortex_db::{Actor, DbError, DbPool, ModuleTx, TxContext, TxOptions};
use cortex_types::{
    InstallationId, InstallationLabel, InstallationPrincipalId, ModuleId, RequestId, Secret,
    TokenId,
};
use std::{fmt, sync::Arc};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Principal {
    pub principal: InstallationPrincipalId,
    pub installation: InstallationId,
    pub label: InstallationLabel,
    pub token: TokenId,
    pub generation: i64,
    pub overlap_old: bool,
}

impl Principal {
    pub fn scope_class(&self) -> &'static str {
        "install"
    }
}

pub enum VerificationFailure {
    Invalid(AuthError),
    OverlapEndedByReboot(Principal),
}

impl From<AuthError> for VerificationFailure {
    fn from(error: AuthError) -> Self {
        Self::Invalid(error)
    }
}

#[async_trait]
pub trait InstallationVerifier: Send + Sync {
    async fn verify(&self, bearer: &Secret) -> Result<Principal, AuthError>;

    async fn verify_for_request(&self, bearer: &Secret) -> Result<Principal, VerificationFailure> {
        self.verify(bearer)
            .await
            .map_err(VerificationFailure::Invalid)
    }
}

#[derive(Debug)]
struct Authority {
    principal: Principal,
    request_id: RequestId,
}

/// Immutable installation request context, distinct from the worker `crate::Ctx`.
/// The chain constructs this only after verification; existing `Ctx::new` fitness applies.
/// No worker ID, project role, host identity or target proof can be obtained from it.
#[derive(Debug, Clone)]
pub struct Ctx {
    authority: Arc<Authority>,
}
impl Ctx {
    pub fn new(principal: Principal, request_id: RequestId) -> Self {
        Self {
            authority: Arc::new(Authority {
                principal,
                request_id,
            }),
        }
    }
    pub fn principal(&self) -> &Principal {
        &self.authority.principal
    }
    pub fn request_id(&self) -> RequestId {
        self.authority.request_id
    }
    /// Preserve the authenticated request while carrying the overlap state observed under lock.
    pub fn with_observed_overlap(&self, overlap_old: bool) -> Self {
        let mut principal = self.principal().clone();
        principal.overlap_old = overlap_old;
        Self::new(principal, self.request_id())
    }

    pub async fn begin(&self, pool: &DbPool, piece: &ModuleId) -> Result<ModuleTx, DbError> {
        ModuleTx::begin(
            pool,
            TxContext {
                module: piece.clone(),
                project: None,
                actor: Actor::Installation(self.principal().principal),
                request_id: self.request_id(),
            },
            TxOptions::default(),
        )
        .await
    }
}

/// The authenticated HTTP operations that can append an installation call record.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HttpOperation {
    Interface,
    ListProjects,
    CreateProject,
    ReadProject,
    RenameProject,
    UpdateProject,
    RetireProject,
    ListWorkers,
    CreateWorker,
    RenameWorker,
    UpdateWorker,
    RetireWorker,
    RotateWorkerToken,
    RevokeWorkerTokens,
    IssueConsoleToken,
    RotateConsoleToken,
    RevokeConsoleToken,
    RotateSelf,
    RevokeSelf,
    Readiness,
}

/// Operations of the local server core. The host wrapper and installers invoke these.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalOperation {
    Issue,
    Reissue,
    Revoke,
    ListProjects,
}

impl LocalOperation {
    pub fn mints(self) -> bool {
        matches!(self, Self::Issue | Self::Reissue)
    }

    pub fn audit_route(self) -> &'static str {
        match self {
            Self::Issue => "local:install-credential.issue",
            Self::Reissue => "local:install-credential.reissue",
            Self::Revoke => "local:install-credential.revoke",
            Self::ListProjects => "local:install-credential.list-projects",
        }
    }
}

impl HttpOperation {
    pub fn audit_route(self) -> &'static str {
        match self {
            Self::Interface => "GET /v2/install/interface",
            Self::ListProjects => "GET /v2/install/projects",
            Self::CreateProject => "POST /v2/install/projects",
            Self::ReadProject => "GET /v2/install/projects/{project_id}",
            Self::RenameProject => "POST /v2/install/projects/{project_id}/rename",
            Self::UpdateProject => "POST /v2/install/projects/{project_id}/update",
            Self::RetireProject => "POST /v2/install/projects/{project_id}/retire",
            Self::ListWorkers => "GET /v2/install/projects/{project_id}/workers",
            Self::CreateWorker => "POST /v2/install/projects/{project_id}/workers",
            Self::RenameWorker => "POST /v2/install/workers/{worker_id}/rename",
            Self::UpdateWorker => "POST /v2/install/workers/{worker_id}/update",
            Self::RetireWorker => "POST /v2/install/workers/{worker_id}/retire",
            Self::RotateWorkerToken => "POST /v2/install/workers/{worker_id}/tokens/rotate",
            Self::RevokeWorkerTokens => "POST /v2/install/workers/{worker_id}/tokens/revoke",
            Self::IssueConsoleToken => "POST /v2/install/projects/{project_id}/kos-console-token",
            Self::RotateConsoleToken => {
                "POST /v2/install/projects/{project_id}/kos-console-token/rotate"
            }
            Self::RevokeConsoleToken => {
                "POST /v2/install/projects/{project_id}/kos-console-token/revoke"
            }
            Self::RotateSelf => "POST /v2/install/self/rotate",
            Self::RevokeSelf => "POST /v2/install/self/revoke",
            Self::Readiness => "GET /v2/health/ready",
        }
    }
}

/// The caller's asserted person or worker-and-person identity.
#[derive(Clone)]
pub struct AttributedActor(String);
impl AttributedActor {
    pub fn parse(actor: &str) -> Result<Self, AttributionError> {
        let valid = if let Some(id) = actor.strip_prefix("person:") {
            valid_id(id)
        } else if let Some(pair) = actor.strip_prefix("ai_worker:") {
            pair.split_once(";person:")
                .is_some_and(|(worker, person)| valid_id(worker) && valid_id(person))
        } else {
            false
        };
        if !valid {
            return Err(AttributionError::Malformed);
        }
        Ok(Self(actor.to_owned()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}
impl fmt::Debug for AttributedActor {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("Actor(<redacted>)")
    }
}

#[derive(Clone)]
pub struct Reason {
    key: &'static str,
    text: Option<String>,
}
impl Reason {
    pub fn known_key(key: &str) -> Option<&'static str> {
        REASON_KEYS.iter().copied().find(|known| *known == key)
    }

    pub fn key(&self) -> &'static str {
        self.key
    }
    pub fn text(&self) -> Option<&str> {
        self.text.as_deref()
    }
}
impl fmt::Debug for Reason {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Reason")
            .field("key", &self.key)
            .field("text", &"<redacted>")
            .finish()
    }
}

#[derive(Debug, Clone)]
pub struct Attribution {
    actor: AttributedActor,
    reason: Reason,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AttributionError {
    Malformed,
    ReasonNotAllowed,
    SecretInReason,
}

impl Attribution {
    pub fn actor(&self) -> &AttributedActor {
        &self.actor
    }

    pub fn reason(&self) -> &Reason {
        &self.reason
    }

    /// Validate raw attribution through the configured reason-text scanner.
    pub fn parse(
        actor: &str,
        reason: &str,
        contains_secret: impl FnOnce(&str) -> bool,
    ) -> Result<Self, AttributionError> {
        let actor = AttributedActor::parse(actor)?;

        if reason.is_empty() || reason.len() > 262 {
            return Err(AttributionError::Malformed);
        }
        let (key, text) = match reason.split_once(": ") {
            Some((key, text)) => {
                if text.is_empty()
                    || text.len() > 200
                    || !text.bytes().all(|b| (0x20..=0x7e).contains(&b))
                {
                    return Err(AttributionError::Malformed);
                }
                (key, Some(text))
            }
            None => (reason, None),
        };
        let Some((domain, suffix)) = key.split_once('.') else {
            return Err(AttributionError::Malformed);
        };
        if !matches!(domain, "install" | "update" | "uninstall")
            || suffix.is_empty()
            || suffix.len() > 48
            || !suffix.bytes().all(|b| b.is_ascii_lowercase() || b == b'_')
        {
            return Err(AttributionError::Malformed);
        }
        let key = Reason::known_key(key).ok_or(AttributionError::ReasonNotAllowed)?;
        if text.is_some_and(contains_secret) {
            return Err(AttributionError::SecretInReason);
        }
        Ok(Self {
            actor,
            reason: Reason {
                key,
                text: text.map(str::to_owned),
            },
        })
    }
}

fn valid_id(id: &str) -> bool {
    (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-'))
}

const REASON_KEYS: [&str; 17] = [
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
];
