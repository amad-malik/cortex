//! The dedicated installation boundary shares the ordinary router's request ID and limits.
use std::{
    future::Future,
    net::SocketAddr,
    panic::AssertUnwindSafe,
    sync::{Arc, Mutex},
};

use std::sync::atomic::{AtomicBool, Ordering};

use axum::body::{Body, Bytes, to_bytes};
use axum::extract::{ConnectInfo, Request, State};
use axum::http::header::{AUTHORIZATION, CACHE_CONTROL, CONTENT_TYPE, RETRY_AFTER};
use axum::http::{HeaderValue, Method, StatusCode};
use axum::middleware::Next;
use axum::response::Response;
use cortex_module::BoxFuture;
use cortex_module::installation::{
    Attribution, Ctx, HttpOperation, InstallationVerifier, Principal,
};
use cortex_types::{ProjectId, RequestId, WorkerId};
use futures_util::FutureExt;
use tokio::sync::Semaphore;

use crate::chain::{Chain, request_id_of};
use crate::{idem, log, problem};

use super::failure_audit::{AuditEvent, AuditFailures, Peer};
use super::limit::BucketId;
use super::{
    AuthRefusal, IdempotencyKey, InstallError, KeyError, attribution, authenticate,
    idempotency_key, problem_response,
};

const DETACHED_COMMIT_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);

pub struct Call {
    pub context: Ctx,
    pub attribution: Attribution,
    pub operation: HttpOperation,
    pub key: Option<IdempotencyKey>,
    pub body_digest: [u8; 32],
    pub body: Bytes,
    pub route: String,
    pub peer: Peer,
    pub target: Target,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Target {
    None,
    Project(Option<ProjectId>),
    Worker(Option<WorkerId>),
}

impl Target {
    fn from_path(operation: HttpOperation, path: &str) -> Self {
        let id = path.split('/').nth(4);
        let route = operation.audit_route();
        if route.contains("{project_id}") {
            Self::Project(id.and_then(|id| ProjectId::parse(id).ok()))
        } else if route.contains("{worker_id}") {
            Self::Worker(id.and_then(|id| WorkerId::parse(id).ok()))
        } else {
            Self::None
        }
    }
}

pub enum Failure {
    Refused(InstallError),
    Framework(problem::Refusal),
    Unavailable,
    CommitUnknown,
}

/// A dropped commit future leaves its outcome unconfirmed at the request boundary.
#[derive(Clone, Default)]
pub struct CommitProgress(Arc<RequestProgress>);

#[derive(Default)]
struct RequestProgress {
    committing: AtomicBool,
    commit_unacknowledged: AtomicBool,
    failed_bucket: Mutex<Option<BucketId>>,
}

impl CommitProgress {
    pub(crate) fn mark_started(&self) {
        self.0.committing.store(true, Ordering::Relaxed);
        self.0.commit_unacknowledged.store(true, Ordering::Relaxed);
    }

    pub async fn commit(&self, tx: cortex_db::ModuleTx) -> Result<(), Failure> {
        self.mark_started();
        let result = tx.commit().await;
        self.0.committing.store(false, Ordering::Relaxed);
        self.0.commit_unacknowledged.store(false, Ordering::Relaxed);
        result.map_err(|_| Failure::CommitUnknown)
    }

    /// Keep commit ownership and confirmed-success effects outside the request future.
    pub async fn commit_confirmed<F>(
        &self,
        tx: cortex_db::ModuleTx,
        confirmed: F,
    ) -> Result<(), Failure>
    where
        F: FnOnce() + Send + 'static,
    {
        self.run_confirmed(
            async move {
                tx.commit_confirmed(confirmed)
                    .await
                    .map_err(|_| Failure::CommitUnknown)
            },
            || {},
        )
        .await
    }

    async fn run_confirmed<C, F>(&self, commit: C, confirmed: F) -> Result<(), Failure>
    where
        C: Future<Output = Result<(), Failure>> + Send + 'static,
        F: FnOnce() + Send + 'static,
    {
        self.run_confirmed_with_deadline(commit, confirmed, DETACHED_COMMIT_TIMEOUT)
            .await
    }

    async fn run_confirmed_with_deadline<C, F>(
        &self,
        commit: C,
        confirmed: F,
        deadline: std::time::Duration,
    ) -> Result<(), Failure>
    where
        C: Future<Output = Result<(), Failure>> + Send + 'static,
        F: FnOnce() + Send + 'static,
    {
        self.mark_started();
        let state = Arc::clone(&self.0);
        let result = tokio::spawn(async move {
            let result = tokio::time::timeout(deadline, commit)
                .await
                .unwrap_or(Err(Failure::CommitUnknown));
            if result.is_ok() {
                confirmed();
            }
            state.committing.store(false, Ordering::Relaxed);
            result
        })
        .await
        .map_err(|_| Failure::CommitUnknown);
        self.0.commit_unacknowledged.store(false, Ordering::Relaxed);
        result?
    }

    fn outstanding(&self) -> bool {
        self.0.commit_unacknowledged.load(Ordering::Relaxed)
    }
    #[cfg(test)]
    fn task_running(&self) -> bool {
        self.0.committing.load(Ordering::Relaxed)
    }
    fn track_failure_bucket(&self, bucket: BucketId) {
        *self.0.failed_bucket.lock().expect("request audit bucket") = Some(bucket);
    }

    fn outage_bucket(&self, peer: Option<std::net::IpAddr>) -> BucketId {
        self.0
            .failed_bucket
            .lock()
            .expect("request audit bucket")
            .unwrap_or_else(|| peer.map_or(BucketId::Overflow, BucketId::Peer))
    }
}

pub trait Service: Send + Sync {
    fn reason_contains_secret(&self, reason: &str) -> bool;
    fn call(
        &self,
        call: Call,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<Option<Response>, Failure>>;
    fn audit_failure(
        &self,
        id: RequestId,
        event: AuditEvent,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>>;
    fn audit_ended_overlap(
        &self,
        context: Ctx,
        peer: Peer,
        operation: HttpOperation,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>>;
    fn audit_verified_denial(
        &self,
        context: Ctx,
        peer: Peer,
        operation: HttpOperation,
        code: &'static str,
        attributed: Option<(Attribution, Target)>,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>>;
}

pub struct InstallationRoutes {
    pub verifier: Arc<dyn InstallationVerifier>,
    pub service: Arc<dyn Service>,
    pub operations: &'static [HttpOperation],
    /// Optional monotonic-seconds source for a deterministic router fixture.
    /// Production leaves this unset and uses its own anchored monotonic clock.
    pub audit_seconds: Option<Arc<dyn Fn() -> u64 + Send + Sync>>,
}

pub(crate) struct Gate {
    routes: InstallationRoutes,
    chain: Arc<Chain>,
    in_flight: Arc<Semaphore>,
    audit: Arc<AuditFailures>,
}

impl Gate {
    pub(crate) fn new(
        routes: InstallationRoutes,
        chain: Arc<Chain>,
        in_flight: Arc<Semaphore>,
    ) -> Self {
        let audit = AuditFailures::new(routes.audit_seconds.clone());
        Self {
            routes,
            chain,
            in_flight,
            audit,
        }
    }

    pub(crate) fn operations(&self) -> &'static [HttpOperation] {
        self.routes.operations
    }

    pub(crate) fn method_path(operation: HttpOperation) -> (Method, &'static str) {
        let (method, path) = operation
            .audit_route()
            .split_once(' ')
            .expect("static route");
        (
            Method::from_bytes(method.as_bytes()).expect("static route method"),
            path,
        )
    }

    pub(crate) async fn endpoint(&self, operation: HttpOperation, request: Request) -> Response {
        self.respond(operation, request, None).await
    }

    async fn respond(
        &self,
        operation: HttpOperation,
        request: Request,
        mut ready: Option<Next>,
    ) -> Response {
        let (method, path) = Self::method_path(operation);
        let peer = socket_peer(&request);
        let guarded = ready.is_none() || request.headers().contains_key(AUTHORIZATION);
        let progress = CommitProgress::default();
        let timed = tokio::time::timeout(self.chain.limits.request_timeout, async {
            if !guarded {
                return Ok(ready
                    .take()
                    .expect("anonymous readiness")
                    .run(request)
                    .await);
            }
            let (response, request) = self.dispatch(operation, method, request, &progress).await?;
            match response {
                Some(response) => Ok(response),
                None => match ready.take() {
                    Some(next) => {
                        let ready = next.run(request).await;
                        if ready.status() == StatusCode::SERVICE_UNAVAILABLE {
                            Ok(problem_response(
                                StatusCode::SERVICE_UNAVAILABLE,
                                "capability_unavailable",
                            ))
                        } else {
                            Ok(ready)
                        }
                    }
                    None => Err(Failure::Unavailable),
                },
            }
        });
        let result = match AssertUnwindSafe(timed).catch_unwind().await {
            Ok(Err(_)) if progress.outstanding() => Ok(Ok(Err(Failure::CommitUnknown))),
            result => result,
        };
        let mut response = match result {
            Ok(Ok(Ok(response))) => response,
            Ok(Ok(Err(Failure::Refused(error)))) => error.into_response(),
            Ok(Ok(Err(Failure::Framework(error)))) => framework_response(error),
            Ok(Ok(Err(Failure::CommitUnknown))) => {
                let bucket = progress.outage_bucket(peer);
                self.audit.degraded(&self.routes.service, bucket);
                let mut refusal = problem::unavailable();
                refusal.internal =
                    Some(Box::new(("installation_commit", "outcome_unknown".into())));
                framework_response(refusal)
            }
            Ok(Ok(Err(Failure::Unavailable))) | Ok(Err(_)) => {
                if guarded {
                    let bucket = progress.outage_bucket(peer);
                    self.audit.degraded(&self.routes.service, bucket);
                }
                framework_response(problem::unavailable())
            }
            Err(_) => framework_response(problem::internal_error()),
        };
        if guarded {
            response
                .headers_mut()
                .insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
        }
        if response.status() == StatusCode::TOO_MANY_REQUESTS {
            response
                .headers_mut()
                .insert(RETRY_AFTER, HeaderValue::from_static("60"));
        }
        log::facts_mut(&mut response).route = Some(path);
        response
    }

    async fn dispatch(
        &self,
        operation: HttpOperation,
        method: Method,
        mut request: Request,
        progress: &CommitProgress,
    ) -> Result<(Option<Response>, Request), Failure> {
        let _permit = self
            .in_flight
            .acquire()
            .await
            .map_err(|_| Failure::Unavailable)?;
        let peer = socket_peer(&request);
        let id = request_id_of(&request);
        let audit_peer = peer.map_or(Peer::Overflow, Peer::Socket);
        let principal = match authenticate(
            &mut request,
            self.routes.verifier.as_ref(),
            self.chain.verifier.as_ref(),
        )
        .await
        {
            Ok(principal) => principal,
            Err(AuthRefusal::MissingScope) => {
                let error = InstallError::MissingScope;
                self.audit_denial(id, audit_peer, operation, None, error.code(), progress)
                    .await?;
                return Err(Failure::Refused(error));
            }
            Err(AuthRefusal::Unavailable) => return Err(Failure::Unavailable),
            Err(AuthRefusal::PeerNotAllowed { label, .. }) => {
                let error = InstallError::TokenInvalid;
                self.audit_denial(
                    id,
                    audit_peer,
                    operation,
                    Some(label),
                    error.code(),
                    progress,
                )
                .await?;
                return Err(Failure::Refused(error));
            }
            Err(AuthRefusal::OverlapEndedByReboot(principal)) => {
                self.routes
                    .service
                    .audit_ended_overlap(
                        Ctx::new(principal, id),
                        audit_peer,
                        operation,
                        progress.clone(),
                    )
                    .await?;
                return Err(Failure::Refused(InstallError::TokenInvalid));
            }
            Err(AuthRefusal::Invalid(key)) => {
                let next = self.audit.failed(&self.routes.service, peer, key);
                progress.track_failure_bucket(next.bucket);
                let error = if next.limited {
                    InstallError::TooManyFailedAuthentications
                } else {
                    InstallError::TokenInvalid
                };
                if next.detailed {
                    self.audit_denial(
                        id,
                        next.bucket.into(),
                        operation,
                        None,
                        error.code(),
                        progress,
                    )
                    .await?;
                }
                return Err(Failure::Refused(error));
            }
        };
        let attribution = match attribution(request.headers(), |reason| {
            self.routes.service.reason_contains_secret(reason)
        }) {
            Ok(attribution) => attribution,
            Err(error) => {
                let code = error.code();
                let failure = Failure::Refused(error);
                self.routes
                    .service
                    .audit_verified_denial(
                        Ctx::new(principal, id),
                        audit_peer,
                        operation,
                        code,
                        None,
                        progress.clone(),
                    )
                    .await?;
                return Err(failure);
            }
        };
        let target = Target::from_path(operation, request.uri().path());
        let (call, request) = match self
            .parse_call(
                operation,
                method,
                request,
                &principal,
                attribution.clone(),
                target,
            )
            .await
        {
            Ok(parsed) => parsed,
            Err(failure) => {
                let code = match &failure {
                    Failure::Refused(error) => error.code(),
                    Failure::Framework(error) => error.code,
                    Failure::Unavailable | Failure::CommitUnknown => return Err(failure),
                };
                self.routes
                    .service
                    .audit_verified_denial(
                        Ctx::new(principal, id),
                        audit_peer,
                        operation,
                        code,
                        Some((attribution, target)),
                        progress.clone(),
                    )
                    .await?;
                return Err(failure);
            }
        };
        let response = self.routes.service.call(call, progress.clone()).await?;
        Ok((response, request))
    }

    async fn audit_denial(
        &self,
        id: RequestId,
        peer: Peer,
        operation: HttpOperation,
        label: Option<cortex_types::InstallationLabel>,
        code: &'static str,
        progress: &CommitProgress,
    ) -> Result<(), Failure> {
        self.routes
            .service
            .audit_failure(
                id,
                AuditEvent::Call {
                    peer,
                    operation,
                    label,
                    code,
                },
                progress.clone(),
            )
            .await
    }

    async fn parse_call(
        &self,
        operation: HttpOperation,
        method: Method,
        request: Request,
        principal: &Principal,
        attribution: Attribution,
        target: Target,
    ) -> Result<(Call, Request), Failure> {
        let key = if method == Method::POST {
            Some(idempotency_key(request.headers()).map_err(|error| {
                Failure::Refused(match error {
                    KeyError::Missing => InstallError::IdempotencyKeyRequired,
                    KeyError::Malformed => InstallError::ValidationFailed,
                })
            })?)
        } else {
            None
        };
        if request.uri().query().is_some() {
            return Err(Failure::Framework(problem::invalid_request(
                StatusCode::BAD_REQUEST,
                "This operation takes no query parameters.",
            )));
        }
        let context = Ctx::new(principal.clone(), request_id_of(&request));
        let peer = socket_peer(&request).map_or(Peer::Overflow, Peer::Socket);
        let (parts, body) = request.into_parts();
        let payload = to_bytes(body, MAX_BODY).await.map_err(|error| {
            let too_large = std::error::Error::source(&error)
                .is_some_and(|source| source.is::<http_body_util::LengthLimitError>());
            Failure::Framework(if too_large {
                problem::body_too_large(MAX_BODY as u64)
            } else {
                problem::invalid_request(StatusCode::BAD_REQUEST, "The body could not be read.")
            })
        })?;
        if !payload.is_empty()
            && parts.headers.get(CONTENT_TYPE).is_some_and(|content| {
                content
                    .to_str()
                    .ok()
                    .and_then(|text| text.split(';').next())
                    .is_none_or(|mime| !mime.trim().eq_ignore_ascii_case("application/json"))
            })
        {
            return Err(Failure::Framework(problem::invalid_request(
                StatusCode::UNSUPPORTED_MEDIA_TYPE,
                "The body must be application/json.",
            )));
        }
        let (value, digest) = idem::body_hash(&payload).map_err(Failure::Framework)?;
        use HttpOperation as Op;
        let has_body = matches!(
            operation,
            Op::CreateProject
                | Op::RenameProject
                | Op::UpdateProject
                | Op::CreateWorker
                | Op::RenameWorker
                | Op::UpdateWorker
        );
        if has_body && payload.is_empty() {
            return Err(Failure::Framework(problem::invalid_request(
                StatusCode::BAD_REQUEST,
                "This operation requires a JSON object.",
            )));
        }
        if !has_body
            && !payload.is_empty()
            && !value.as_object().is_some_and(|fields| fields.is_empty())
        {
            return Err(Failure::Framework(problem::invalid_request(
                StatusCode::BAD_REQUEST,
                "This operation takes an empty body or an empty JSON object.",
            )));
        }
        let call = Call {
            context,
            attribution,
            operation,
            key,
            body_digest: digest.0,
            body: payload,
            route: idem::route(&method, parts.uri.path()),
            peer,
            target,
        };
        Ok((call, Request::from_parts(parts, Body::empty())))
    }
}

pub(crate) async fn readiness(
    State(gate): State<Arc<Gate>>,
    request: Request,
    next: Next,
) -> Response {
    gate.respond(HttpOperation::Readiness, request, Some(next))
        .await
}

const MAX_BODY: usize = 65_536;

fn socket_peer(request: &Request) -> Option<std::net::IpAddr> {
    request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|peer| peer.0.ip())
}

fn framework_response(refusal: problem::Refusal) -> Response {
    let mut response = problem_response(refusal.status, refusal.code);
    log::facts_mut(&mut response).internal = refusal.internal.map(|detail| *detail);
    response
}

#[cfg(test)]
mod tests {
    use super::*;

    struct DropWitness(Arc<AtomicBool>);

    impl Drop for DropWitness {
        fn drop(&mut self) {
            self.0.store(true, Ordering::Relaxed);
        }
    }

    struct CleanupConfirmed {
        release: Option<tokio::sync::oneshot::Receiver<()>>,
        health: Arc<AtomicBool>,
        log: Arc<AtomicBool>,
    }

    impl Drop for CleanupConfirmed {
        fn drop(&mut self) {
            let release = self.release.take().expect("one cleanup handoff");
            let health = Arc::clone(&self.health);
            let log = Arc::clone(&self.log);
            tokio::spawn(async move {
                release.await.expect("cleanup released");
                health.store(true, Ordering::Relaxed);
                log.store(true, Ordering::Relaxed);
            });
        }
    }

    #[tokio::test]
    async fn confirmed_commit_effect_survives_request_cancellation_and_rollback_stays_silent() {
        let progress = CommitProgress::default();
        let committed = Arc::new(AtomicBool::new(false));
        let observed = Arc::clone(&committed);
        let callback_progress = progress.clone();
        let (release, wait) = tokio::sync::oneshot::channel();
        let request = tokio::spawn({
            let progress = progress.clone();
            async move {
                progress
                    .run_confirmed(
                        async move {
                            wait.await.expect("commit fixture released");
                            Ok(())
                        },
                        move || {
                            assert!(callback_progress.outstanding());
                            observed.store(true, Ordering::Relaxed);
                        },
                    )
                    .await
            }
        });
        tokio::task::yield_now().await;
        assert!(progress.outstanding());
        request.abort();
        release.send(()).unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(1), async {
            while !committed.load(Ordering::Relaxed) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("confirmed commit effect survives the dropped request");
        assert!(progress.outstanding());

        let progress = CommitProgress::default();
        let rolled_back = Arc::new(AtomicBool::new(false));
        let observed = Arc::clone(&rolled_back);
        let result = progress
            .run_confirmed(async { Err(Failure::CommitUnknown) }, move || {
                observed.store(true, Ordering::Relaxed);
            })
            .await;
        assert!(result.is_err());
        assert!(!rolled_back.load(Ordering::Relaxed));
    }

    #[tokio::test]
    async fn stalled_confirmed_commit_expires_and_drops_commit_ownership() {
        let progress = CommitProgress::default();
        let dropped = Arc::new(AtomicBool::new(false));
        let witness = DropWitness(Arc::clone(&dropped));
        let confirmed = Arc::new(AtomicBool::new(false));
        let observed = Arc::clone(&confirmed);

        let result = progress
            .run_confirmed_with_deadline(
                async move {
                    let _witness = witness;
                    std::future::pending::<Result<(), Failure>>().await
                },
                move || observed.store(true, Ordering::Relaxed),
                std::time::Duration::from_millis(10),
            )
            .await;

        assert!(matches!(result, Err(Failure::CommitUnknown)));
        assert!(dropped.load(Ordering::Relaxed));
        assert!(!confirmed.load(Ordering::Relaxed));
        assert!(!progress.outstanding());
    }

    #[tokio::test]
    async fn owned_deadline_returns_unknown_before_cleanup_confirms_operator_signals() {
        let progress = CommitProgress::default();
        let health = Arc::new(AtomicBool::new(false));
        let log = Arc::new(AtomicBool::new(false));
        let (release, wait) = tokio::sync::oneshot::channel();
        let cleanup = CleanupConfirmed {
            release: Some(wait),
            health: Arc::clone(&health),
            log: Arc::clone(&log),
        };

        let result = progress
            .run_confirmed_with_deadline(
                async move {
                    let _cleanup = cleanup;
                    std::future::pending::<Result<(), Failure>>().await
                },
                || {},
                std::time::Duration::from_millis(10),
            )
            .await;

        assert!(matches!(result, Err(Failure::CommitUnknown)));
        assert!(!health.load(Ordering::Relaxed));
        assert!(!log.load(Ordering::Relaxed));
        release.send(()).expect("release cleanup confirmation");
        tokio::time::timeout(std::time::Duration::from_secs(1), async {
            while !health.load(Ordering::Relaxed) || !log.load(Ordering::Relaxed) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("cleanup confirms both operator signals after the request deadline");
        assert!(!progress.outstanding());
    }

    #[tokio::test]
    async fn completed_detached_commit_stays_unknown_until_request_consumes_result() {
        let progress = CommitProgress::default();
        let (release, wait) = tokio::sync::oneshot::channel();
        let mut request = Box::pin(progress.run_confirmed(
            async move {
                wait.await.expect("commit fixture released");
                Ok(())
            },
            || {},
        ));

        let first =
            std::future::poll_fn(|cx| std::task::Poll::Ready(request.as_mut().poll(cx))).await;
        assert!(first.is_pending());
        release.send(()).unwrap();
        tokio::time::timeout(std::time::Duration::from_secs(1), async {
            while progress.task_running() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .expect("detached commit task finishes before request consumes its result");

        assert!(progress.outstanding());
        assert!(request.await.is_ok());
        assert!(!progress.outstanding());
    }
}
