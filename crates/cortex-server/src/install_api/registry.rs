//! Installation registry composition. SQL effects live with identity and token owners.
use cortex_db::{DbError, ModuleTx};
use cortex_http::install::InstallError;
use cortex_http::install::routes::{Call, Target};
use cortex_http::install_reply::TokenReplay;
use cortex_module::installation::HttpOperation as Op;
use cortex_types::{Clock, ProjectId, Secret, WorkerId};
use mod_audit::installation::{Outcome, Target as AuditTarget};
use mod_identity::install_registry::{self as store, OwnedProject, input, writes};
use mod_tokens::installation::{replay, worker};
use mod_tokens::issue::{IssueTarget, issue_in_installation_tx};
use serde_json::{Value, json};

use super::Effect;

enum Scope {
    NewProject,
    Project(OwnedProject),
    Worker(OwnedProject, WorkerId, bool),
}

impl Scope {
    fn project(&self) -> Option<ProjectId> {
        match self {
            Self::NewProject => None,
            Self::Project(project) | Self::Worker(project, ..) => Some(project.id),
        }
    }
}

pub(super) async fn execute(
    tx: &mut ModuleTx,
    call: &Call,
    clock: &dyn Clock,
) -> Result<(Effect, Outcome, AuditTarget), DbError> {
    let target = match call.target {
        Target::Project(Some(id)) => AuditTarget::Project(id),
        Target::Worker(Some(id)) => AuditTarget::Worker(id),
        _ => AuditTarget::None,
    };
    let Some(scope) = resolve(tx, call).await? else {
        return Ok(denied(InstallError::NotFound, target));
    };
    let key = call.key.as_ref().ok_or_else(invariant)?.digest();
    let binding = replay::Binding {
        principal: call.context.principal().principal,
        key: &key,
        route: &call.route,
        project: scope.project(),
        body: &call.body_digest,
    };

    let body = if call.body.is_empty() || !needs_body(call.operation) {
        None
    } else {
        match input::parse(call.operation, &call.body) {
            Ok(input) => Some(input),
            Err(input::Error::Invalid | input::Error::Syntax) => {
                return Ok(denied(InstallError::ValidationFailed, target));
            }
        }
    };
    let effect = match replay::lookup(tx, &binding).await.map_err(token_error)? {
        replay::Replay::Conflict => return Ok(denied(InstallError::IdempotencyConflict, target)),
        replay::Replay::Registry(public) => {
            if call.operation == Op::CreateProject {
                let id = public["project"]["id"]
                    .as_str()
                    .and_then(|id| ProjectId::parse(id).ok())
                    .ok_or_else(invariant)?;
                if store::owned_project(tx, id).await?.is_none() {
                    return Ok(denied(InstallError::NotFound, target));
                }
            }
            return Ok((Effect::Registry(public), Outcome::Replayed, target));
        }
        replay::Replay::Saved(None) => {
            return Ok((Effect::RevocationReplay, Outcome::Replayed, target));
        }
        replay::Replay::Saved(Some(_)) => return Err(invariant()),
        replay::Replay::Fresh => apply(tx, call, scope, body, clock).await?,
    };

    match &effect {
        Effect::Denied(error) => return Ok(denied(*error, target)),
        Effect::Revoked => replay::save(tx, &binding, None)
            .await
            .map_err(token_error)?,
        Effect::Registry(public) | Effect::Issued { public, .. } => {
            replay::save_registry(tx, &binding, public)
                .await
                .map_err(token_error)?
        }
        _ => return Err(invariant()),
    }
    Ok((effect, Outcome::Allowed, target))
}

async fn resolve(tx: &mut ModuleTx, call: &Call) -> Result<Option<Scope>, DbError> {
    match call.target {
        Target::None if call.operation == Op::CreateProject => Ok(Some(Scope::NewProject)),
        Target::Project(Some(id)) => Ok(store::owned_project(tx, id).await?.map(Scope::Project)),
        Target::Worker(Some(id)) => {
            if store::owned_worker(tx, id).await?.is_none() {
                return Ok(None);
            }
            worker::lock(tx, id).await?;
            store::lock_worker(tx, id).await?;
            Ok(store::owned_worker(tx, id)
                .await?
                .map(|(scope, active)| Scope::Worker(scope, id, active)))
        }
        _ => Ok(None),
    }
}

async fn apply(
    tx: &mut ModuleTx,
    call: &Call,
    scope: Scope,
    body: Option<input::Input>,
    clock: &dyn Clock,
) -> Result<Effect, DbError> {
    match (scope, call.operation, body) {
        (Scope::NewProject, Op::CreateProject, Some(input::Input::CreateProject(data))) => {
            let created = writes::create_project(tx, call.context.principal(), data, clock).await?;
            let scope = store::owned_project(tx, created.id)
                .await?
                .ok_or_else(invariant)?;
            worker::lock(tx, created.lead).await?;
            let issued = issue(tx, &scope, created.lead, clock).await?;
            let project = project_reply(tx, scope.id).await?;
            let lead = worker_reply(tx, scope.id, created.lead).await?;
            Ok(issued_reply(
                json!({"project": project, "lead": lead, "token_returned": false}),
                issued.token,
                "lead_token",
                true,
            ))
        }
        (Scope::Project(scope), operation, body) => {
            project_change(tx, scope, operation, body, clock).await
        }
        (Scope::Worker(scope, id, active), operation, body) => {
            worker_change(tx, scope, id, active, operation, body, clock).await
        }
        _ => Err(invariant()),
    }
}

async fn project_change(
    tx: &mut ModuleTx,
    scope: OwnedProject,
    operation: Op,
    body: Option<input::Input>,
    clock: &dyn Clock,
) -> Result<Effect, DbError> {
    if !scope.active && operation != Op::RetireProject {
        return Ok(Effect::Denied(InstallError::ValidationFailed));
    }
    match (operation, body) {
        (Op::RenameProject, Some(input::Input::Rename(data))) => {
            writes::rename(tx, scope.id, None, data.name).await?
        }
        (Op::UpdateProject, Some(input::Input::UpdateProject(data))) => {
            writes::update_project(tx, scope.id, data).await?
        }
        (Op::RetireProject, None) => {
            writes::seal_project(tx, scope.id).await?;
            let roster = store::workers(tx, scope.id).await?.ok_or_else(invariant)?;
            for row in roster {
                let id = row["id"]
                    .as_str()
                    .and_then(|id| WorkerId::parse(id).ok())
                    .ok_or_else(invariant)?;
                worker::lock(tx, id).await?;
            }
            writes::retire(tx, scope.id, None).await?;
            worker::revoke(tx, scope.id, None).await?;
        }
        (Op::CreateWorker, Some(input::Input::CreateWorker(data))) => {
            let id = match writes::create_worker(tx, scope.id, data, clock).await? {
                writes::Change::Applied(id) => id,
                writes::Change::Invalid => {
                    return Ok(Effect::Denied(InstallError::ValidationFailed));
                }
                writes::Change::NotFound => return Ok(Effect::Denied(InstallError::NotFound)),
            };
            worker::lock(tx, id).await?;
            let issued = issue(tx, &scope, id, clock).await?;
            let worker = worker_reply(tx, scope.id, id).await?;
            return Ok(issued_reply(
                json!({"worker": worker, "token_returned": false}),
                issued.token,
                "token",
                true,
            ));
        }
        _ => return Err(invariant()),
    }
    project_reply(tx, scope.id).await.map(Effect::Registry)
}

async fn worker_change(
    tx: &mut ModuleTx,
    scope: OwnedProject,
    id: WorkerId,
    active: bool,
    operation: Op,
    body: Option<input::Input>,
    clock: &dyn Clock,
) -> Result<Effect, DbError> {
    if (!scope.active || !active) && !matches!(operation, Op::RetireWorker | Op::RevokeWorkerTokens)
    {
        return Ok(Effect::Denied(InstallError::ValidationFailed));
    }
    match (operation, body) {
        (Op::RenameWorker, Some(input::Input::Rename(data))) => {
            writes::rename(tx, scope.id, Some(id), data.name).await?
        }
        (Op::UpdateWorker, Some(input::Input::UpdateWorker(data))) => {
            match writes::update_worker(tx, scope.id, id, data).await? {
                writes::Change::Applied(()) => {}
                writes::Change::Invalid => {
                    return Ok(Effect::Denied(InstallError::ValidationFailed));
                }
                writes::Change::NotFound => return Ok(Effect::Denied(InstallError::NotFound)),
            }
        }
        (Op::RetireWorker, None) => {
            if id == scope.lead || store::worker_leads_team(tx, id).await? {
                return Ok(Effect::Denied(InstallError::ValidationFailed));
            }
            writes::retire(tx, scope.id, Some(id)).await?;
            worker::revoke(tx, scope.id, Some(id)).await?;
        }
        (Op::RotateWorkerToken, None) => {
            let issued = issue(tx, &scope, id, clock).await?;
            let expiry = mod_tokens::time::rfc3339_micros(issued.expires_at_micros);
            let marker = TokenReplay::new(issued.id, Some(&expiry)).map_err(token_error)?;
            let public = serde_json::to_value(marker).map_err(token_error)?;
            return Ok(issued_reply(public, issued.token, "token", false));
        }
        (Op::RevokeWorkerTokens, None) => {
            worker::revoke(tx, scope.id, Some(id)).await?;
            return Ok(Effect::Revoked);
        }
        _ => return Err(invariant()),
    }
    worker_reply(tx, scope.id, id).await.map(Effect::Registry)
}

fn issued_reply(public: Value, secret: Secret, field: &'static str, created: bool) -> Effect {
    Effect::Issued {
        public,
        secret,
        field,
        created,
    }
}

async fn issue(
    tx: &mut ModuleTx,
    scope: &OwnedProject,
    worker: WorkerId,
    clock: &dyn Clock,
) -> Result<mod_tokens::Issued, DbError> {
    issue_in_installation_tx(
        tx,
        IssueTarget {
            id: scope.id,
            installation: scope.installation,
            worker,
            lifetime_days: scope.lifetime_days,
        },
        clock,
    )
    .await
    .map_err(token_error)
}

async fn project_reply(tx: &mut ModuleTx, id: ProjectId) -> Result<Value, DbError> {
    store::projects(tx, Some(id))
        .await?
        .into_iter()
        .next()
        .ok_or_else(invariant)
}

async fn worker_reply(
    tx: &mut ModuleTx,
    project: ProjectId,
    id: WorkerId,
) -> Result<Value, DbError> {
    store::workers(tx, project)
        .await?
        .and_then(|workers| {
            workers.into_iter().find(|worker| {
                worker["id"]
                    .as_str()
                    .and_then(|id| WorkerId::parse(id).ok())
                    == Some(id)
            })
        })
        .ok_or_else(invariant)
}

fn needs_body(operation: Op) -> bool {
    matches!(
        operation,
        Op::CreateProject
            | Op::RenameProject
            | Op::UpdateProject
            | Op::CreateWorker
            | Op::RenameWorker
            | Op::UpdateWorker
    )
}

fn denied(error: InstallError, target: AuditTarget) -> (Effect, Outcome, AuditTarget) {
    (
        Effect::Denied(error),
        Outcome::Rejected(error.code()),
        target,
    )
}

fn token_error<T>(_: T) -> DbError {
    DbError::Other("installation token effect failed".into())
}

fn invariant() -> DbError {
    DbError::Other("installation registry transaction invariant".into())
}
