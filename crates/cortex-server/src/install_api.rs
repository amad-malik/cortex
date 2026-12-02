//! Composition of installation HTTP requests with their credential transaction and audit.
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use axum::Json;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use cortex_db::{DbError, DbPool};
use cortex_http::install::routes::{
    Call, CommitProgress, Failure, InstallationRoutes, Service, Target as Requested,
};
use cortex_http::install::{AuditEvent, AuditPeer, InstallError};
use cortex_http::install_reply::{TokenReplay, TokenReply};
use cortex_module::BoxFuture;
use cortex_module::installation::{Attribution, Ctx, HttpOperation};
use cortex_types::{Clock, ModuleId, RequestId, Secret, TokenId};
use mod_audit::installation::{Outcome, Target, record};
use mod_tokens::installation::replay::{self, Binding, Replay};
use mod_tokens::installation::{SqlStore, Verifier, WindowPolicy, lifecycle};
use mod_tokens::overlap::{BootId, Snapshot};
use serde_json::json;

mod registry;

pub(crate) fn routes(
    pool: Arc<DbPool>,
    clock: Arc<dyn Clock>,
    version: String,
    overlap_alert: Arc<AtomicBool>,
) -> InstallationRoutes {
    routes_with_clocks(pool, clock, version, overlap_alert, None, None)
}

pub(crate) fn routes_with_clocks(
    pool: Arc<DbPool>,
    clock: Arc<dyn Clock>,
    version: String,
    overlap_alert: Arc<AtomicBool>,
    snapshot: Option<Arc<dyn Fn() -> Snapshot + Send + Sync>>,
    audit_seconds: Option<Arc<dyn Fn() -> u64 + Send + Sync>>,
) -> InstallationRoutes {
    let store = Arc::new(SqlStore::new(pool.clone(), clock.clone()));
    let snapshot = snapshot.unwrap_or_else(|| Arc::new(native_snapshot));
    let verifier_snapshot = Arc::clone(&snapshot);
    let verifier = Arc::new(Verifier::new(
        store,
        Arc::new(WindowPolicy(move || verifier_snapshot())),
    ));
    InstallationRoutes {
        verifier,
        audit_seconds,
        service: Arc::new(Api {
            pool,
            clock,
            version,
            overlap_alert,
            snapshot,
        }),
        operations: &[
            HttpOperation::Interface,
            HttpOperation::Readiness,
            HttpOperation::ListProjects,
            HttpOperation::ReadProject,
            HttpOperation::ListWorkers,
            HttpOperation::RotateSelf,
            HttpOperation::RevokeSelf,
            HttpOperation::CreateProject,
            HttpOperation::RenameProject,
            HttpOperation::UpdateProject,
            HttpOperation::RetireProject,
            HttpOperation::CreateWorker,
            HttpOperation::RenameWorker,
            HttpOperation::UpdateWorker,
            HttpOperation::RetireWorker,
            HttpOperation::RotateWorkerToken,
            HttpOperation::RevokeWorkerTokens,
        ],
    }
}

struct Api {
    pool: Arc<DbPool>,
    clock: Arc<dyn Clock>,
    version: String,
    overlap_alert: Arc<AtomicBool>,
    snapshot: Arc<dyn Fn() -> Snapshot + Send + Sync>,
}

impl Service for Api {
    fn audit_failure(
        &self,
        id: RequestId,
        event: AuditEvent,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>> {
        use mod_audit::installation::Refusal;
        let peer_of = |peer| match peer {
            AuditPeer::Socket(peer) => mod_audit::installation::Peer::Socket(peer),
            AuditPeer::Overflow => mod_audit::installation::Peer::Overflow,
        };
        let refusal = match event {
            AuditEvent::Call {
                peer,
                operation,
                label,
                code,
            } => Refusal::Call {
                peer: peer_of(peer),
                operation,
                label,
                code,
                overlap_old: false,
            },
            AuditEvent::Summary {
                peer,
                minute,
                first_unix_seconds,
                last_unix_seconds,
                suppressed,
                distinct,
                complete,
                evicted,
                degraded,
            } => Refusal::Summary {
                peer: peer_of(peer),
                minute,
                first_unix_seconds,
                last_unix_seconds,
                suppressed,
                distinct,
                complete,
                evicted,
                degraded,
            },
        };
        Box::pin(async move {
            let tx = mod_audit::installation::prepare_refusal(&self.pool, id, refusal)
                .await
                .map_err(unavailable)?;
            progress.commit(tx).await
        })
    }

    fn audit_ended_overlap(
        &self,
        context: Ctx,
        peer: AuditPeer,
        operation: HttpOperation,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>> {
        Box::pin(async move {
            let tokens = ModuleId::parse(mod_tokens::ID).expect("static module id");
            let mut tx = context
                .begin(&self.pool, &tokens)
                .await
                .map_err(unavailable)?;
            let principal = context.principal();
            let changed = lifecycle::end_by_reboot(&mut tx, principal)
                .await
                .map_err(unavailable)?;
            record_denial_in_tx(
                &mut tx,
                &context,
                peer,
                operation,
                if changed {
                    "overlap_ended_by_reboot"
                } else {
                    "token_invalid"
                },
            )
            .await?;
            progress.commit(tx).await
        })
    }

    fn audit_verified_denial(
        &self,
        context: Ctx,
        peer: AuditPeer,
        operation: HttpOperation,
        code: &'static str,
        attributed: Option<(Attribution, Requested)>,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<(), Failure>> {
        Box::pin(async move {
            let attributed = attributed.map(|(attribution, requested)| {
                let target = match requested {
                    Requested::Project(Some(project)) => Target::Project(project),
                    Requested::Worker(Some(worker)) => Target::Worker(worker),
                    _ => Target::None,
                };
                (attribution, target)
            });
            self.commit_verified_denial(
                &context,
                peer,
                operation,
                code,
                attributed
                    .as_ref()
                    .map(|(attribution, target)| (attribution, *target)),
                &progress,
            )
            .await
        })
    }

    fn reason_contains_secret(&self, reason: &str) -> bool {
        contains_credential_shape(reason)
    }

    fn call(
        &self,
        call: Call,
        progress: CommitProgress,
    ) -> BoxFuture<'_, Result<Option<Response>, Failure>> {
        Box::pin(async move { self.execute(call, &progress).await })
    }
}

impl Api {
    async fn commit_verified_denial(
        &self,
        context: &Ctx,
        peer: AuditPeer,
        operation: HttpOperation,
        code: &'static str,
        attributed: Option<(&Attribution, Target)>,
        progress: &CommitProgress,
    ) -> Result<(), Failure> {
        let tokens = ModuleId::parse(mod_tokens::ID).expect("static module id");
        let mut tx = context
            .begin(&self.pool, &tokens)
            .await
            .map_err(unavailable)?;
        let active = match lifecycle::lock(&mut tx, context.principal(), || (self.snapshot)()).await
        {
            Ok(active) => active,
            Err(error) => {
                return Err(
                    commit_locked_refusal(tx, context, peer, operation, error, progress).await?,
                );
            }
        };
        active.mark_used(&mut tx).await.map_err(unavailable)?;
        let observed = context.with_observed_overlap(active.overlap_old());
        if let Some((attribution, target)) = attributed {
            record(
                &mut tx,
                &observed,
                operation,
                attribution,
                target,
                Outcome::Rejected(code),
            )
            .await
            .map_err(unavailable)?;
        } else {
            record_denial_in_tx(&mut tx, &observed, peer, operation, code).await?;
        }
        progress.commit(tx).await
    }

    async fn execute(
        &self,
        call: Call,
        progress: &CommitProgress,
    ) -> Result<Option<Response>, Failure> {
        let operation = call.operation;
        let context = &call.context;
        let tokens = ModuleId::parse(mod_tokens::ID).expect("static module id");
        let mut tx = context
            .begin(&self.pool, &tokens)
            .await
            .map_err(unavailable)?;
        let locked = match lifecycle::lock(&mut tx, context.principal(), || (self.snapshot)()).await
        {
            Ok(locked) => locked,
            Err(error) => {
                return Err(commit_locked_refusal(
                    tx, context, call.peer, operation, error, progress,
                )
                .await?);
            }
        };
        locked.mark_used(&mut tx).await.map_err(unavailable)?;

        // A concurrent rotation may have changed the overlap state since initial authentication.
        let context = context.with_observed_overlap(locked.overlap_old());
        let mut outcome = Outcome::Allowed;
        let mut target = Target::None;
        let mut old_rotation = false;

        // The token stays in memory. Even successful serialization waits for audit and commit.
        let effect = match operation {
            HttpOperation::Interface => Effect::Interface,
            HttpOperation::Readiness => Effect::Readiness,
            HttpOperation::ListProjects => {
                let rows = mod_identity::install_registry::projects(&mut tx, None)
                    .await
                    .map_err(unavailable)?;
                Effect::Registry(serde_json::Value::Array(rows))
            }
            HttpOperation::ReadProject | HttpOperation::ListWorkers => {
                let value = match call.target {
                    Requested::Project(Some(project)) => {
                        target = Target::Project(project);
                        if operation == HttpOperation::ReadProject {
                            mod_identity::install_registry::projects(&mut tx, Some(project))
                                .await
                                .map_err(unavailable)?
                                .into_iter()
                                .next()
                        } else {
                            mod_identity::install_registry::workers(&mut tx, project)
                                .await
                                .map_err(unavailable)?
                                .map(serde_json::Value::Array)
                        }
                    }
                    _ => None,
                };
                match value {
                    Some(value) => Effect::Registry(value),
                    None => {
                        outcome = Outcome::NotFound;
                        Effect::NotFound
                    }
                }
            }
            HttpOperation::RotateSelf | HttpOperation::RevokeSelf => {
                let key_digest = call.key.as_ref().ok_or(Failure::Unavailable)?.digest();
                let binding = Binding {
                    principal: context.principal().principal,
                    key: &key_digest,
                    route: operation.audit_route(),
                    project: None,
                    body: &call.body_digest,
                };
                match replay::lookup(&mut tx, &binding)
                    .await
                    .map_err(unavailable)?
                {
                    Replay::Conflict => {
                        outcome = Outcome::IdempotencyConflict;
                        Effect::Conflict
                    }
                    Replay::Saved(id) => {
                        outcome = Outcome::Replayed;
                        match (operation, id) {
                            (HttpOperation::RotateSelf, Some(id)) => {
                                target = Target::Token(id);
                                Effect::Token(TokenReply::replay(token_marker(id)?))
                            }
                            (HttpOperation::RevokeSelf, None) => Effect::RevocationReplay,
                            _ => return Err(Failure::Unavailable),
                        }
                    }
                    Replay::Fresh if operation == HttpOperation::RotateSelf => {
                        let snapshot = (self.snapshot)();
                        let generated = locked
                            .rotate(&mut tx, self.clock.as_ref(), &snapshot)
                            .await
                            .map_err(unavailable)?;
                        let id = generated.id();
                        replay::save(&mut tx, &binding, Some(id))
                            .await
                            .map_err(unavailable)?;
                        target = Target::Token(id);
                        old_rotation = locked.overlap_old();
                        if !old_rotation && snapshot.boot_id.is_none() {
                            outcome = Outcome::Lifecycle("overlap_ended_by_reboot");
                        }
                        Effect::Token(TokenReply::fresh(token_marker(id)?, generated.into_token()))
                    }
                    Replay::Registry(_) => return Err(Failure::Unavailable),
                    Replay::Fresh => {
                        locked.revoke(&mut tx).await.map_err(unavailable)?;
                        replay::save(&mut tx, &binding, None)
                            .await
                            .map_err(unavailable)?;
                        Effect::Revoked
                    }
                }
            }
            _ => match registry::execute(&mut tx, &call, self.clock.as_ref()).await {
                Ok((reply, decision, audited_target)) => {
                    outcome = decision;
                    target = audited_target;
                    reply
                }
                Err(DbError::Constraint { name })
                    if matches!(name.as_str(), "names_unique" | "one_team_lead") =>
                {
                    let error = if name == "names_unique" {
                        InstallError::NameTaken
                    } else {
                        InstallError::ValidationFailed
                    };
                    tx.rollback().await.map_err(unavailable)?;
                    let requested = match call.target {
                        Requested::Project(Some(project)) => Target::Project(project),
                        Requested::Worker(Some(worker)) => Target::Worker(worker),
                        _ => Target::None,
                    };
                    self.commit_verified_denial(
                        &context,
                        call.peer,
                        operation,
                        error.code(),
                        Some((&call.attribution, requested)),
                        progress,
                    )
                    .await?;
                    return Err(Failure::Refused(error));
                }
                Err(_) => return Err(Failure::Unavailable),
            },
        };
        record(
            &mut tx,
            &context,
            operation,
            &call.attribution,
            target,
            outcome,
        )
        .await
        .map_err(unavailable)?;
        if old_rotation {
            let overlap_alert = Arc::clone(&self.overlap_alert);
            progress
                .commit_confirmed(tx, move || {
                    overlap_alert.store(true, Ordering::Relaxed);
                    eprintln!("cortex-server: installation credential rotated during overlap");
                })
                .await?;
        } else {
            progress.commit(tx).await?;
        }

        match effect {
            Effect::Interface => Ok(Some(
                Json(json!({
                    "interface": "install",
                    "versions": ["1.0"],
                    "cortex_version": self.version,
                }))
                .into_response(),
            )),
            Effect::Readiness => Ok(None),
            Effect::Registry(value) => Ok(Some(Json(value).into_response())),
            Effect::NotFound => Err(Failure::Refused(InstallError::NotFound)),
            Effect::Denied(error) => Err(Failure::Refused(error)),
            Effect::Token(token) => Ok(Some(Json(token).into_response())),
            Effect::Issued {
                mut public,
                secret,
                field,
                created,
            } => {
                let object = public.as_object_mut().ok_or(Failure::Unavailable)?;
                object.insert("token_returned".into(), true.into());
                object.insert(field.into(), secret.expose().into());
                let status = if created {
                    StatusCode::CREATED
                } else {
                    StatusCode::OK
                };
                Ok(Some((status, Json(public)).into_response()))
            }
            Effect::Revoked => Ok(Some(StatusCode::NO_CONTENT.into_response())),
            Effect::RevocationReplay => Ok(Some(StatusCode::OK.into_response())),
            Effect::Conflict => Err(Failure::Refused(InstallError::IdempotencyConflict)),
        }
    }
}

enum Effect {
    Interface,
    Readiness,
    Registry(serde_json::Value),
    Denied(InstallError),
    Issued {
        public: serde_json::Value,
        secret: Secret,
        field: &'static str,
        created: bool,
    },
    NotFound,
    Token(TokenReply),
    Revoked,
    RevocationReplay,
    Conflict,
}

async fn commit_locked_refusal(
    mut tx: cortex_db::ModuleTx,
    context: &Ctx,
    peer: AuditPeer,
    operation: HttpOperation,
    error: lifecycle::LockError,
    progress: &CommitProgress,
) -> Result<Failure, Failure> {
    let code = match error {
        lifecycle::LockError::Unavailable => return Err(Failure::Unavailable),
        lifecycle::LockError::Revoked => "token_invalid",
        lifecycle::LockError::EndedByReboot => {
            if lifecycle::end_by_reboot(&mut tx, context.principal())
                .await
                .map_err(unavailable)?
            {
                "overlap_ended_by_reboot"
            } else {
                "token_invalid"
            }
        }
    };
    record_denial_in_tx(
        &mut tx,
        &context.with_observed_overlap(false),
        peer,
        operation,
        code,
    )
    .await?;
    progress.commit(tx).await?;
    Ok(Failure::Refused(InstallError::TokenInvalid))
}

async fn record_denial_in_tx(
    tx: &mut cortex_db::ModuleTx,
    context: &Ctx,
    peer: AuditPeer,
    operation: HttpOperation,
    code: &'static str,
) -> Result<(), Failure> {
    let peer = match peer {
        AuditPeer::Socket(peer) => mod_audit::installation::Peer::Socket(peer),
        AuditPeer::Overflow => mod_audit::installation::Peer::Overflow,
    };
    mod_audit::installation::record_refusal_in_tx(
        tx,
        context.request_id(),
        mod_audit::installation::Refusal::Call {
            peer,
            operation,
            label: Some(context.principal().label),
            code,
            overlap_old: context.principal().overlap_old,
        },
    )
    .await
    .map_err(unavailable)
}

fn token_marker(id: TokenId) -> Result<TokenReplay, Failure> {
    TokenReplay::new(id, None).map_err(unavailable)
}

fn unavailable<T>(_: T) -> Failure {
    Failure::Unavailable
}

fn contains_credential_shape(reason: &str) -> bool {
    let base64 = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'+' | b'/' | b'=');
    let base64url = |b: u8| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'=');
    let hex = |b: u8| b.is_ascii_hexdigit();
    let has_run = |allowed: fn(u8) -> bool| {
        reason
            .as_bytes()
            .split(|byte| !allowed(*byte))
            .any(|run| run.len() >= 32)
    };
    has_run(base64) || has_run(base64url) || has_run(hex)
}

fn native_snapshot() -> Snapshot {
    use rustix::time::{ClockId, DynamicClockId, clock_gettime_dynamic};

    let monotonic_ns = clock_gettime_dynamic(DynamicClockId::Known(ClockId::Monotonic))
        .ok()
        .and_then(|instant| {
            u64::try_from(instant.tv_sec)
                .ok()?
                .checked_mul(1_000_000_000)?
                .checked_add(u64::try_from(instant.tv_nsec).ok()?)
        });
    let boot_id = monotonic_ns.and_then(|_| {
        std::fs::read_to_string("/proc/sys/kernel/random/boot_id")
            .ok()
            .and_then(|boot| BootId::parse(boot.trim_end_matches('\n')))
    });
    Snapshot {
        boot_id,
        monotonic_ns: monotonic_ns.unwrap_or(0),
    }
}

pub(crate) async fn sweep_expired_replays(pool: &DbPool) {
    let mut tick = tokio::time::interval(std::time::Duration::from_secs(60));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tick.tick().await;
        if replay::sweep_expired(pool).await.is_err() {
            eprintln!("cortex-server: installation replay expiry unavailable");
        }
    }
}
