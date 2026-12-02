//! Installation calls use validated attribution and their own append path.
use cortex_db::{Actor, DbError, ModuleTx};
use cortex_module::PortError;
use cortex_module::installation::{
    AttributedActor, Attribution, Ctx, HttpOperation, LocalOperation, Reason,
};
use cortex_types::{
    InstallationId, InstallationLabel, ModuleId, ProjectId, Timestamp, TokenId, WorkerId,
};
use serde_json::json;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Target {
    None,
    Project(ProjectId),
    Worker(WorkerId),
    Token(TokenId),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalOutcome {
    Allowed { revoked: Option<u64> },
    CredentialExists,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalRefusalCode {
    InvalidCommand,
    OperatorInvalid,
    ReasonNotAllowed,
    OutputNotPrivate,
    OutputUnavailable,
    InventoryInvalid,
}

pub struct LocalRefusal<'a> {
    pub operation: Option<LocalOperation>,
    pub label: Option<InstallationLabel>,
    pub actor: Option<&'a AttributedActor>,
    pub reason_key: Option<&'static str>,
    pub code: LocalRefusalCode,
}

pub async fn record_local_refusal(
    tx: &mut ModuleTx,
    installation: InstallationId,
    refusal: LocalRefusal<'_>,
) -> Result<(), PortError> {
    let audit = ModuleId::parse("audit").expect("valid module id");
    tx.delegate(&audit, async move |tx| {
        let context = tx.context();
        let Actor::HostOperator { uid } = &context.actor else {
            return Err(DbError::Other(
                "local installation audit requires a host actor".into(),
            ));
        };
        if context.project.is_some() {
            return Err(DbError::Other(
                "local installation audit requires install scope".into(),
            ));
        }
        let uid = i64::from(*uid);
        let request_id = context.request_id.to_string();
        let label = refusal.label.map(InstallationLabel::as_str);
        let outcome = match refusal.code {
            LocalRefusalCode::InvalidCommand => "invalid_command",
            LocalRefusalCode::OperatorInvalid => "operator_invalid",
            LocalRefusalCode::ReasonNotAllowed => "reason_not_allowed",
            LocalRefusalCode::OutputNotPrivate => "output_not_private",
            LocalRefusalCode::OutputUnavailable => "output_unavailable",
            LocalRefusalCode::InventoryInvalid => "inventory_invalid",
        };
        sqlx::query(
            "INSERT INTO audit.records (id, installation_id, actor_kind, actor_id, actor_uid, \
                 action, outcome, request_id, installation_label, on_behalf_of, \
                 installation_reason_key, installation_route, installation_outcome) \
             VALUES ($1, $2::text::uuid, 'installation', $3, $4, 'install.call', 'denied', \
                 $5::text::uuid, $6, $7, $8, $9, $10)",
        )
        .bind(uuid::Uuid::now_v7())
        .bind(installation.to_string())
        .bind(label.map(|label| format!("installation:{label}")))
        .bind(uid)
        .bind(request_id)
        .bind(label)
        .bind(refusal.actor.map(AttributedActor::as_str))
        .bind(refusal.reason_key.and_then(Reason::known_key))
        .bind(refusal.operation.map(LocalOperation::audit_route))
        .bind(outcome)
        .execute(tx.executor()?)
        .await
        .map_err(DbError::from)?;
        Ok(())
    })
    .await
    .map_err(PortError::from)
}

/// Append to an install-level host transaction, preserving the asserted actor and the process uid.
/// Mutations call this while holding the installation row through commit.
pub async fn record_local(
    tx: &mut ModuleTx,
    installation: InstallationId,
    label: InstallationLabel,
    operation: LocalOperation,
    attribution: &Attribution,
    outcome: LocalOutcome,
    observed_at: Timestamp,
) -> Result<(), PortError> {
    let ordered_at = match (operation, &tx.context().actor, tx.context().project) {
        (LocalOperation::ListProjects, _, _) => None,
        (_, Actor::HostOperator { .. }, None) => {
            // The host can read the previous committed event while it holds the row.
            // Use its successor when the observed clock ties or moves backwards.
            let micros: i64 = sqlx::query_scalar(
                "SELECT greatest($2::bigint, ( \
                    SELECT (extract(epoch FROM at) * 1000000)::bigint + 1 \
                    FROM audit.records \
                    WHERE installation_id = $1::text::uuid AND project_id IS NULL \
                      AND action = 'install.call' \
                      AND installation_route IN ('local:install-credential.issue', \
                          'local:install-credential.reissue', 'local:install-credential.revoke') \
                      AND installation_outcome IN ('allowed', 'installation_credential_exists') \
                    ORDER BY at DESC LIMIT 1))",
            )
            .bind(installation.to_string())
            .bind(observed_at.unix_micros())
            .fetch_one(tx.executor().map_err(PortError::from)?)
            .await
            .map_err(DbError::from)
            .map_err(PortError::from)?;
            Some(micros)
        }
        _ => None,
    };
    let audit = ModuleId::parse("audit").expect("valid module id");
    tx.delegate(&audit, async move |tx| {
        let context = tx.context();
        let Actor::HostOperator { uid } = &context.actor else {
            return Err(DbError::Other("local installation audit requires a host actor".into()));
        };
        if context.project.is_some() {
            return Err(DbError::Other("local installation audit requires install scope".into()));
        }
        let (disposition, installation_outcome, revoked, text) = match outcome {
            LocalOutcome::Allowed { revoked } =>
                ("allowed", "allowed", revoked, attribution.reason().text()),
            LocalOutcome::CredentialExists =>
                ("denied", "installation_credential_exists", None, None),
        };
        let details = revoked.map_or_else(|| json!({}), |count| json!({"revoked": count}));
        let label = label.as_str();
        let request_id = context.request_id.to_string();
        sqlx::query(
            "INSERT INTO audit.records (id, installation_id, actor_kind, actor_id, actor_uid, \
                 action, outcome, request_id, installation_label, on_behalf_of, \
                 installation_reason_key, installation_reason_text, installation_route, \
                 installation_outcome, details, at) \
             VALUES ($1, $2::text::uuid, 'installation', $3, $4, 'install.call', $5, $6::text::uuid, \
                 $7, $8, $9, $10, $11, $12, $13::text::jsonb, timestamptz 'epoch' + \
                 coalesce($14::bigint, current_setting('cortex.now')::bigint) * interval '1 microsecond')",
        )
        .bind(uuid::Uuid::now_v7())
        .bind(installation.to_string())
        .bind(format!("installation:{label}"))
        .bind(i64::from(*uid))
        .bind(disposition)
        .bind(request_id)
        .bind(label)
        .bind(attribution.actor().as_str())
        .bind(attribution.reason().key())
        .bind(text)
        .bind(operation.audit_route())
        .bind(installation_outcome)
        .bind(details.to_string())
        .bind(ordered_at)
        .execute(tx.executor()?)
        .await
        .map_err(DbError::from)?;
        Ok(())
    })
    .await
    .map_err(PortError::from)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Allowed,
    Replayed,
    NotFound,
    IdempotencyConflict,
    Rejected(&'static str),
    Lifecycle(&'static str),
}

/// Append an authenticated call inside its transaction. A failed append poisons the transaction.
pub async fn record(
    tx: &mut ModuleTx,
    request: &Ctx,
    operation: HttpOperation,
    attribution: &Attribution,
    target: Target,
    outcome: Outcome,
) -> Result<(), PortError> {
    let audit = ModuleId::parse("audit").expect("valid module id");
    tx.delegate(&audit, async move |tx| {
        let context = tx.context();
        let principal = request.principal();
        if context.project.is_some()
            || context.actor != Actor::Installation(principal.principal)
            || context.request_id != request.request_id()
        {
            return Err(DbError::Other("installation audit context mismatch".into()));
        }

        let target = match target {
            Target::None => json!({}),
            Target::Project(id) => json!({"project": id}),
            Target::Worker(id) => json!({"worker": id}),
            Target::Token(id) => json!({"token": id}),
        };
        let (disposition, installation_outcome) = match outcome {
            Outcome::Allowed => ("allowed", "allowed"),
            Outcome::Replayed => ("allowed", "replayed"),
            Outcome::NotFound => ("denied", "not_found"),
            Outcome::IdempotencyConflict => ("denied", "idempotency_conflict"),
            Outcome::Rejected(code) => ("denied", code),
            Outcome::Lifecycle(code) => ("allowed", code),
        };
        let label = principal.label.as_str();
        sqlx::query(
            "INSERT INTO audit.records (id, installation_id, actor_kind, actor_id, action, target, \
                 outcome, request_id, installation_label, on_behalf_of, installation_reason_key, \
                 installation_reason_text, installation_route, installation_outcome, overlap_old) \
             VALUES ($1, $2::text::uuid, 'installation', $3, 'install.call', $4::text::jsonb, \
                 $5, $6::text::uuid, $7, $8, $9, $10, $11, $12, $13)",
        )
        .bind(uuid::Uuid::now_v7())
        .bind(principal.installation.to_string())
        .bind(format!("installation:{label}"))
        .bind(target.to_string())
        .bind(disposition)
        .bind(request.request_id().to_string())
        .bind(label)
        .bind(attribution.actor().as_str())
        .bind(attribution.reason().key())
        .bind(attribution.reason().text())
        .bind(operation.audit_route())
        .bind(installation_outcome)
        .bind(principal.overlap_old)
        .execute(tx.executor()?)
        .await
        .map_err(DbError::from)?;
        Ok(())
    })
    .await
    .map_err(PortError::from)
}

/// Reportable source of a refused installation request. No request text is accepted.
#[derive(Clone, Copy)]
pub enum Peer {
    Socket(std::net::IpAddr),
    Overflow,
}

impl Peer {
    fn audit_value(self) -> String {
        match self {
            Self::Socket(ip) => ip.to_string(),
            Self::Overflow => "overflow".into(),
        }
    }
}

pub enum Refusal {
    Call {
        peer: Peer,
        operation: HttpOperation,
        label: Option<cortex_types::InstallationLabel>,
        code: &'static str,
        overlap_old: bool,
    },
    Summary {
        peer: Peer,
        minute: u64,
        first_unix_seconds: u64,
        last_unix_seconds: u64,
        suppressed: u64,
        distinct: usize,
        complete: bool,
        evicted: u64,
        degraded: u64,
    },
}

/// Append a refusal or an immutable per-peer summary. Retrying a summary uses the same
/// ID and performs no update even if the first commit succeeded without acknowledgement.
pub async fn refusal(
    pool: &cortex_db::DbPool,
    request_id: cortex_types::RequestId,
    refusal: Refusal,
) -> Result<(), DbError> {
    prepare_refusal(pool, request_id, refusal)
        .await?
        .commit()
        .await
}

pub async fn prepare_refusal(
    pool: &cortex_db::DbPool,
    request_id: cortex_types::RequestId,
    refusal: Refusal,
) -> Result<ModuleTx, DbError> {
    let module = ModuleId::parse("audit").expect("static module id");
    let mut tx = ModuleTx::begin(
        pool,
        cortex_db::TxContext {
            actor: Actor::System(module.clone()),
            project: None,
            module,
            request_id,
        },
        cortex_db::TxOptions::default(),
    )
    .await?;

    append_refusal(&mut tx, request_id, refusal).await?;
    Ok(tx)
}

pub async fn record_refusal_in_tx(
    tx: &mut ModuleTx,
    request_id: cortex_types::RequestId,
    refusal: Refusal,
) -> Result<(), DbError> {
    if tx.context().request_id != request_id {
        return Err(DbError::Other(
            "installation refusal request mismatch".into(),
        ));
    }
    let audit = ModuleId::parse("audit").expect("static module id");
    tx.delegate(&audit, async move |tx| {
        append_refusal(tx, request_id, refusal).await
    })
    .await
}

async fn append_refusal(
    tx: &mut ModuleTx,
    request_id: cortex_types::RequestId,
    refusal: Refusal,
) -> Result<(), DbError> {
    let (action, code, route, label, details, overlap_old) = match refusal {
        Refusal::Call {
            peer,
            operation,
            label,
            code,
            overlap_old,
        } => (
            "install.call",
            code,
            Some(operation.audit_route()),
            label,
            json!({"peer": peer.audit_value()}),
            overlap_old,
        ),
        Refusal::Summary {
            peer,
            minute,
            first_unix_seconds,
            last_unix_seconds,
            suppressed,
            distinct,
            complete,
            evicted,
            degraded,
        } => (
            "install.failed_auth_summary",
            "failed_auth_summary",
            None,
            None,
            json!({
                "peer": peer.audit_value(),
                "minute": minute,
                "first_unix_seconds": first_unix_seconds,
                "last_unix_seconds": last_unix_seconds,
                "suppressed": suppressed,
                "distinct": distinct,
                "distinct_complete": complete,
                "evicted": evicted,
                "audit_degraded": degraded,
            }),
            false,
        ),
    };
    let result = sqlx::query(
        "INSERT INTO audit.records
           (id, installation_id, actor_kind, actor_id, action, outcome, request_id,
            installation_label, installation_route, installation_outcome, details, overlap_old)
         VALUES ($1, (SELECT id FROM identity.installations), 'installation', $2, $3, 'denied',
                 $4::text::uuid, $5, $6, $7, $8::text::jsonb, $9)
         ON CONFLICT DO NOTHING",
    )
    .bind(uuid::Uuid::now_v7())
    .bind(label.map_or("installation:unknown".into(), |label| {
        format!("installation:{}", label.as_str())
    }))
    .bind(action)
    .bind(request_id.to_string())
    .bind(label.map(|label| label.as_str()))
    .bind(route)
    .bind(code)
    .bind(details.to_string())
    .bind(overlap_old)
    .execute(tx.executor()?)
    .await?;
    if result.rows_affected() == 0 && action != "install.failed_auth_summary" {
        return Err(DbError::Other("duplicate installation refusal id".into()));
    }
    Ok(())
}
