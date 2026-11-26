//! Secret-free installation idempotency, in the already serialized effect transaction.
use cortex_db::{Actor, ModuleTx};
use cortex_module::AuthError;
use cortex_types::{InstallationPrincipalId, ProjectId, TokenId};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Replay {
    Fresh,
    Conflict,
    Saved(Option<TokenId>),
    Registry(serde_json::Value),
}

pub struct Binding<'a> {
    pub principal: InstallationPrincipalId,
    pub key: &'a [u8; 32],
    pub route: &'a str,
    pub project: Option<ProjectId>,
    pub body: &'a [u8; 32],
}

pub async fn lookup(tx: &mut ModuleTx, binding: &Binding<'_>) -> Result<Replay, AuthError> {
    check_context(tx, binding)?;
    let row = sqlx::query_as::<_, (bool, Option<String>, Option<String>)>(
        "SELECT (route = $3 AND project_id IS NOT DISTINCT FROM $4::text::uuid AND body_digest = $5),
                reply_token_id::text, reply_data::text
         FROM tokens.installation_replays
         WHERE principal_id = $1::text::uuid AND key_digest = $2 AND expires_at > platform.now()",
    )
    .bind(binding.principal.to_string())
    .bind(binding.key.as_slice())
    .bind(binding.route)
    .bind(binding.project.map(|id| id.to_string()))
    .bind(binding.body.as_slice())
    .fetch_optional(tx.executor().map_err(unavailable)?)
    .await
    .map_err(unavailable)?;
    match row {
        None => Ok(Replay::Fresh),
        Some((false, _, _)) => Ok(Replay::Conflict),
        Some((true, _, Some(value))) => serde_json::from_str(&value)
            .map(Replay::Registry)
            .map_err(unavailable),
        Some((true, id, None)) => id
            .as_deref()
            .map(TokenId::parse)
            .transpose()
            .map(Replay::Saved)
            .map_err(unavailable),
    }
}

pub async fn save(
    tx: &mut ModuleTx,
    binding: &Binding<'_>,
    reply_token: Option<TokenId>,
) -> Result<(), AuthError> {
    save_reply(tx, binding, reply_token, None).await
}

pub async fn save_registry(
    tx: &mut ModuleTx,
    binding: &Binding<'_>,
    public: &serde_json::Value,
) -> Result<(), AuthError> {
    save_reply(tx, binding, None, Some(public.to_string())).await
}

async fn save_reply(
    tx: &mut ModuleTx,
    binding: &Binding<'_>,
    reply_token: Option<TokenId>,
    public: Option<String>,
) -> Result<(), AuthError> {
    check_context(tx, binding)?;
    sqlx::query(
        "DELETE FROM tokens.installation_replays
         WHERE principal_id = $1::text::uuid AND expires_at <= platform.now()",
    )
    .bind(binding.principal.to_string())
    .execute(tx.executor().map_err(unavailable)?)
    .await
    .map_err(unavailable)?;
    sqlx::query(
        "INSERT INTO tokens.installation_replays
          (principal_id, key_digest, route, project_id, body_digest, reply_token_id, reply_data)
         VALUES ($1::text::uuid, $2, $3, $4::text::uuid, $5, $6::text::uuid, $7::text::jsonb)",
    )
    .bind(binding.principal.to_string())
    .bind(binding.key.as_slice())
    .bind(binding.route)
    .bind(binding.project.map(|id| id.to_string()))
    .bind(binding.body.as_slice())
    .bind(reply_token.map(|id| id.to_string()))
    .bind(public)
    .execute(tx.executor().map_err(unavailable)?)
    .await
    .map_err(unavailable)?;
    Ok(())
}

fn check_context(tx: &ModuleTx, binding: &Binding<'_>) -> Result<(), AuthError> {
    if tx.context().actor == Actor::Installation(binding.principal)
        && tx.context().project.is_none()
    {
        Ok(())
    } else {
        Err(AuthError::Unavailable)
    }
}

fn unavailable<T>(_: T) -> AuthError {
    AuthError::Unavailable
}

/// Purge expired markers independently of any installation principal's traffic.
pub async fn sweep_expired(pool: &cortex_db::DbPool) -> Result<i64, cortex_db::DbError> {
    use cortex_db::{TxContext, TxOptions};
    use cortex_types::{ModuleId, RequestId, SystemClock};
    let module = ModuleId::parse(crate::ID).expect("static module id");
    let mut tx = ModuleTx::begin(
        pool,
        TxContext {
            actor: Actor::System(module.clone()),
            module,
            project: None,
            request_id: RequestId::new(&SystemClock),
        },
        TxOptions {
            statement_timeout: Some(crate::store::DEFAULT_STATEMENT_TIMEOUT),
        },
    )
    .await?;
    let count = sqlx::query_scalar("SELECT tokens.sweep_installation_replays()")
        .fetch_one(tx.executor()?)
        .await?;
    tx.commit().await?;
    Ok(count)
}
