//! Serialize HTTP lifecycle effects with the H3 local commands before checking authority again.
use cortex_db::{Actor, ModuleTx};
use cortex_module::AuthError;
use cortex_module::installation::Principal;
use cortex_types::{Clock, RequestId, TokenId};
use sqlx::{FromRow, Row, postgres::PgRow};

use crate::overlap::{Decision, Side, Snapshot, Start, Window, stored_window};
use crate::token::{self, Generated};

/// The calling credential's state at the installation-row serialization boundary.
pub struct LockedCredential {
    principal: Principal,
    request: RequestId,
    predecessor: Option<TokenId>,
    overlap_old: bool,
}

struct CredentialState {
    installation: String,
    label: String,
    principal_id: String,
    generation: i64,
    current_generation: i64,
    revoked: bool,
    predecessor_id: Option<String>,
    overlap_boot_id: Option<String>,
    overlap_deadline_ns: Option<i64>,
}

impl FromRow<'_, PgRow> for CredentialState {
    fn from_row(row: &PgRow) -> Result<Self, sqlx::Error> {
        Ok(Self {
            installation: row.try_get("installation")?,
            label: row.try_get("label")?,
            principal_id: row.try_get("principal_id")?,
            generation: row.try_get("generation")?,
            current_generation: row.try_get("current_generation")?,
            revoked: row.try_get("revoked")?,
            predecessor_id: row.try_get("predecessor_id")?,
            overlap_boot_id: row.try_get("overlap_boot_id")?,
            overlap_deadline_ns: row.try_get("overlap_deadline_ns")?,
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LockError {
    Revoked,
    EndedByReboot,
    Unavailable,
}

/// Obtain the installation-row lock used by local issue/reissue/revoke and refresh credential
/// state after any waiter. The clock is sampled after the lock has been obtained.
pub async fn lock(
    tx: &mut ModuleTx,
    principal: &Principal,
    snapshot: impl FnOnce() -> Snapshot,
) -> Result<LockedCredential, LockError> {
    if !lock_scope(tx, principal)
        .await
        .map_err(|_| LockError::Unavailable)?
    {
        return Err(LockError::Revoked);
    }

    let state = sqlx::query_as::<_, CredentialState>(
        "SELECT v.installation_id::text AS installation, v.label, v.principal_id::text, \
                v.install_gen AS generation, v.current_install_gen AS current_generation, \
                (v.revoked_at IS NOT NULL OR v.principal_revoked_at IS NOT NULL) AS revoked, \
                c.predecessor_id::text, c.overlap_boot_id::text, c.overlap_deadline_ns \
         FROM tokens.installation_verify_lookup($1::text::uuid) v \
         JOIN tokens.installation_credentials c ON c.id = v.id",
    )
    .bind(principal.token.to_string())
    .fetch_optional(tx.executor().map_err(|_| LockError::Unavailable)?)
    .await
    .map_err(|_| LockError::Unavailable)?
    .ok_or(LockError::Revoked)?;

    if state.revoked
        || state.generation != principal.generation
        || state.generation != state.current_generation
        || state.installation != principal.installation.to_string()
        || state.principal_id != principal.principal.to_string()
        || state.label != principal.label.as_str()
    {
        return Err(LockError::Revoked);
    }
    let window = stored_window(state.overlap_boot_id.as_deref(), state.overlap_deadline_ns)
        .map_err(|_| LockError::Unavailable)?;
    let overlap_old = match window.map(|window| window.check(Side::Old, &snapshot(), false)) {
        None => false,
        Some(Decision::OverlapOld) => true,
        Some(Decision::EndedByReboot) => return Err(LockError::EndedByReboot),
        Some(_) => return Err(LockError::Revoked),
    };
    let predecessor = state
        .predecessor_id
        .as_deref()
        .map(TokenId::parse)
        .transpose()
        .map_err(|_| LockError::Unavailable)?;
    Ok(LockedCredential {
        principal: principal.clone(),
        request: tx.context().request_id,
        predecessor,
        overlap_old,
    })
}

async fn lock_scope(tx: &mut ModuleTx, principal: &Principal) -> Result<bool, AuthError> {
    if tx.context().actor != Actor::Installation(principal.principal)
        || tx.context().project.is_some()
    {
        return Err(AuthError::Unavailable);
    }

    let matches_installation: bool =
        sqlx::query_scalar("SELECT tokens.lock_installation_credential_scope($1::text::uuid)")
            .bind(principal.installation.to_string())
            .fetch_one(tx.executor().map_err(unavailable)?)
            .await
            .map_err(unavailable)?;
    Ok(matches_installation)
}

pub async fn end_by_reboot(tx: &mut ModuleTx, principal: &Principal) -> Result<bool, AuthError> {
    if !lock_scope(tx, principal).await? {
        return Ok(false);
    }
    let changed = sqlx::query(
        "UPDATE tokens.installation_credentials c
         SET revoked_at = platform.now(), revoke_reason = 'overlap_ended_by_reboot'
         WHERE c.id = $1::text::uuid AND c.principal_id = $2::text::uuid
           AND c.overlap_deadline_ns IS NOT NULL AND c.revoked_at IS NULL
           AND c.install_gen = $3 AND EXISTS (
               SELECT 1 FROM tokens.installation_verify_lookup(c.id) v
               WHERE v.current_install_gen = $3 AND v.principal_revoked_at IS NULL
           )",
    )
    .bind(principal.token.to_string())
    .bind(principal.principal.to_string())
    .bind(principal.generation)
    .execute(tx.executor().map_err(unavailable)?)
    .await
    .map_err(unavailable)?
    .rows_affected();
    Ok(changed == 1)
}

impl LockedCredential {
    pub fn overlap_old(&self) -> bool {
        self.overlap_old
    }

    fn check_transaction(&self, tx: &ModuleTx) -> Result<(), AuthError> {
        if tx.context().actor == Actor::Installation(self.principal.principal)
            && tx.context().request_id == self.request
            && tx.context().project.is_none()
        {
            Ok(())
        } else {
            Err(AuthError::Unavailable)
        }
    }

    /// Record first use in the caller's effect-and-audit transaction. A rollback preserves
    /// both the pending first-use marker and the old credential.
    pub async fn mark_used(&self, tx: &mut ModuleTx) -> Result<(), AuthError> {
        self.check_transaction(tx)?;
        let changed = sqlx::query(
            "UPDATE tokens.installation_credentials SET first_used_at = platform.now() \
             WHERE id = $1::text::uuid AND revoked_at IS NULL AND first_used_at IS NULL",
        )
        .bind(self.principal.token.to_string())
        .execute(tx.executor().map_err(unavailable)?)
        .await
        .map_err(unavailable)?
        .rows_affected();
        if let Some(predecessor) = self.predecessor
            && changed != 0
        {
            retire(tx, predecessor, "overlap_ended_by_first_use").await?;
        }
        Ok(())
    }

    /// Revoke every credential for this principal, including both overlap values.
    pub async fn revoke(&self, tx: &mut ModuleTx) -> Result<(), AuthError> {
        self.check_transaction(tx)?;
        sqlx::query(
            "UPDATE tokens.installation_credentials
             SET revoked_at = platform.now(), revoke_reason = 'self_revoke'
             WHERE principal_id = $1::text::uuid AND revoked_at IS NULL",
        )
        .bind(self.principal.principal.to_string())
        .execute(tx.executor().map_err(unavailable)?)
        .await
        .map_err(unavailable)?;
        Ok(())
    }

    /// A fresh-key retry by the old value replaces only the pending successor and keeps
    /// the persisted deadline. Return the token to the caller for publication after commit.
    pub async fn rotate(
        &self,
        tx: &mut ModuleTx,
        clock: &dyn Clock,
        snapshot: &Snapshot,
    ) -> Result<Generated, AuthError> {
        self.check_transaction(tx)?;
        if self.overlap_old {
            sqlx::query(
                "UPDATE tokens.installation_credentials \
                 SET revoked_at = platform.now(), revoke_reason = 'overlap_replaced' \
                 WHERE predecessor_id = $1::text::uuid AND install_gen = $2 \
                   AND first_used_at IS NULL AND revoked_at IS NULL",
            )
            .bind(self.principal.token.to_string())
            .bind(self.principal.generation)
            .execute(tx.executor().map_err(unavailable)?)
            .await
            .map_err(unavailable)?;
        } else {
            match Window::start(snapshot).map_err(unavailable)? {
                Start::Window(window) => {
                    sqlx::query(
                        "UPDATE tokens.installation_credentials \
                         SET overlap_boot_id = $2::text::uuid, overlap_deadline_ns = $3 \
                         WHERE id = $1::text::uuid AND revoked_at IS NULL",
                    )
                    .bind(self.principal.token.to_string())
                    .bind(window.boot_id().as_str())
                    .bind(i64::try_from(window.deadline_ns()).map_err(unavailable)?)
                    .execute(tx.executor().map_err(unavailable)?)
                    .await
                    .map_err(unavailable)?;
                }
                Start::EndOldByReboot => {
                    retire(tx, self.principal.token, "overlap_ended_by_reboot").await?;
                }
            }
        }

        let token = token::generate(clock).map_err(unavailable)?;
        sqlx::query(
            "INSERT INTO tokens.installation_credentials \
                 (id, principal_id, digest, install_gen, predecessor_id) \
             VALUES ($1::text::uuid, $2::text::uuid, $3, $4, $5::text::uuid)",
        )
        .bind(token.id().to_string())
        .bind(self.principal.principal.to_string())
        .bind(token.digest().as_slice())
        .bind(self.principal.generation)
        .bind(self.principal.token.to_string())
        .execute(tx.executor().map_err(unavailable)?)
        .await
        .map_err(unavailable)?;
        Ok(token)
    }
}

async fn retire(tx: &mut ModuleTx, token: TokenId, reason: &'static str) -> Result<(), AuthError> {
    sqlx::query(
        "UPDATE tokens.installation_credentials SET revoked_at = platform.now(), revoke_reason = $2 \
         WHERE id = $1::text::uuid AND revoked_at IS NULL",
    )
    .bind(token.to_string())
    .bind(reason)
    .execute(tx.executor().map_err(unavailable)?)
    .await
    .map_err(unavailable)?;
    Ok(())
}

fn unavailable<T>(_: T) -> AuthError {
    AuthError::Unavailable
}
