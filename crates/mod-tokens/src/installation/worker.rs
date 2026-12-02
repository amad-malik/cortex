//! Ordinary token effects requested through installation authority. Ownership is enforced by RLS.
use cortex_db::{Actor, DbError, ModuleTx};
use cortex_types::{ProjectId, WorkerId};

pub async fn lock(tx: &mut ModuleTx, worker: WorkerId) -> Result<(), DbError> {
    check_context(tx)?;
    crate::issue::lock_worker(tx, worker).await
}

pub async fn revoke(
    tx: &mut ModuleTx,
    project: ProjectId,
    worker: Option<WorkerId>,
) -> Result<(), DbError> {
    check_context(tx)?;
    sqlx::query(
        "UPDATE tokens.tokens SET revoked_at = platform.now(), revoke_reason = 'installation_revoke'
         WHERE project_id = $1::text::uuid AND revoked_at IS NULL
           AND ($2::text::uuid IS NULL OR worker_id = $2::text::uuid)",
    )
    .bind(project.to_string())
    .bind(worker.map(|id| id.to_string()))
    .execute(tx.executor()?)
    .await?;
    Ok(())
}

fn check_context(tx: &ModuleTx) -> Result<(), DbError> {
    if matches!(tx.context().actor, Actor::Installation(_)) && tx.context().project.is_none() {
        Ok(())
    } else {
        Err(DbError::Other("installation token context required".into()))
    }
}
