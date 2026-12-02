//! H2's installation verifier: distinct authority, mandatory lifetime policy, no worker role.
//! API/cells first; first execution waits for the maintainer END, not an estimated time.
pub mod lifecycle;
pub mod replay;
pub mod worker;

use crate::overlap::{Decision, Side, Snapshot, Window, stored_window};
use crate::verify::{DigestCompare, StoreError, SubtleCompare};
use async_trait::async_trait;
use cortex_db::{Actor, DbPool, ModuleTx, TxContext, TxOptions};
use cortex_module::AuthError;
use cortex_module::installation::{InstallationVerifier, Principal, VerificationFailure};
use cortex_types::{
    Clock, InstallationId, InstallationLabel, InstallationPrincipalId, ModuleId, RequestId, Secret,
    TokenId,
};
use sqlx::Row;
use sqlx::postgres::PgRow;
use std::fmt;
use std::sync::Arc;
use std::time::Duration;

#[derive(Clone)]
pub struct StoredCredential {
    pub id: TokenId,
    pub principal: InstallationPrincipalId,
    pub installation: InstallationId,
    pub label: InstallationLabel,
    pub digest: [u8; 32],
    pub generation: i64,
    pub current_generation: i64,
    pub revoked: bool,
    pub principal_revoked: bool,
    pub window: Option<Window>,
}
impl fmt::Debug for StoredCredential {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("StoredCredential")
            .field("id", &self.id)
            .field("principal", &self.principal)
            .finish_non_exhaustive()
    }
}

#[async_trait]
pub trait Store: Send + Sync {
    async fn lookup(&self, token: &TokenId) -> Result<Option<StoredCredential>, StoreError>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Eligibility {
    Current,
    OverlapOld,
    EndedByReboot,
}

/// Mandatory live lifecycle decision. No implementation defaults to accepting every unrevoked row.
/// The request transaction must recheck generation/lifetime under its mutation locks as well.
#[async_trait]
pub trait LifetimePolicy: Send + Sync {
    async fn check(&self, credential: &StoredCredential) -> Result<Eligibility, AuthError>;
}

pub struct WindowPolicy<F>(pub F);

#[async_trait]
impl<F> LifetimePolicy for WindowPolicy<F>
where
    F: Fn() -> Snapshot + Send + Sync,
{
    async fn check(&self, credential: &StoredCredential) -> Result<Eligibility, AuthError> {
        match credential
            .window
            .as_ref()
            .map(|window| window.check(Side::Old, &(self.0)(), false))
        {
            None => Ok(Eligibility::Current),
            Some(Decision::OverlapOld) => Ok(Eligibility::OverlapOld),
            Some(Decision::EndedByReboot) => Ok(Eligibility::EndedByReboot),
            Some(_) => Err(AuthError::Revoked),
        }
    }
}

pub struct Verifier {
    store: Arc<dyn Store>,
    lifetime: Arc<dyn LifetimePolicy>,
    compare: Arc<dyn DigestCompare>,
}
impl Verifier {
    pub fn new(store: Arc<dyn Store>, lifetime: Arc<dyn LifetimePolicy>) -> Self {
        Self {
            store,
            lifetime,
            compare: Arc::new(SubtleCompare),
        }
    }
    pub fn with_compare(
        store: Arc<dyn Store>,
        lifetime: Arc<dyn LifetimePolicy>,
        compare: Arc<dyn DigestCompare>,
    ) -> Self {
        Self {
            store,
            lifetime,
            compare,
        }
    }
}
#[async_trait]
impl InstallationVerifier for Verifier {
    async fn verify(&self, bearer: &Secret) -> Result<Principal, AuthError> {
        self.verify_for_request(bearer)
            .await
            .map_err(|error| match error {
                VerificationFailure::Invalid(error) => error,
                VerificationFailure::OverlapEndedByReboot(_) => AuthError::Revoked,
            })
    }

    async fn verify_for_request(&self, bearer: &Secret) -> Result<Principal, VerificationFailure> {
        let parsed = crate::token::parse(bearer.expose()).map_err(|_| AuthError::Malformed)?;
        let id = parsed.id();
        let row = self
            .store
            .lookup(&id)
            .await
            .map_err(|_| AuthError::Unavailable)?;
        // Compare once even for an absent row. State is examined only after possession matched.
        let zero = [0_u8; 32];
        let digest = row.as_ref().map_or(&zero, |row| &row.digest);
        let same = self.compare.equal(digest, &parsed.digest());
        let row = match row {
            Some(row) if same => row,
            _ => return Err(AuthError::Unknown.into()),
        };
        if row.id != id || row.generation < 0 || row.current_generation < 0 {
            return Err(AuthError::Unavailable.into());
        }
        if row.revoked || row.principal_revoked || row.generation != row.current_generation {
            return Err(AuthError::Revoked.into());
        }
        let eligibility = self.lifetime.check(&row).await?;
        let principal = Principal {
            principal: row.principal,
            installation: row.installation,
            label: row.label,
            token: row.id,
            generation: row.generation,
            overlap_old: eligibility == Eligibility::OverlapOld,
        };
        if eligibility == Eligibility::EndedByReboot {
            return Err(VerificationFailure::OverlapEndedByReboot(principal));
        }
        Ok(principal)
    }
}

/// Read-only private lookup as the tokens module, before any installation request context exists.
pub struct SqlStore {
    pool: Arc<DbPool>,
    clock: Arc<dyn Clock>,
    timeout: Duration,
}
impl SqlStore {
    pub fn new(pool: Arc<DbPool>, clock: Arc<dyn Clock>) -> Self {
        Self {
            pool,
            clock,
            timeout: crate::store::DEFAULT_STATEMENT_TIMEOUT,
        }
    }
}
#[async_trait]
impl Store for SqlStore {
    async fn lookup(&self, token: &TokenId) -> Result<Option<StoredCredential>, StoreError> {
        let module = ModuleId::parse(crate::ID).map_err(|_| StoreError)?;
        let ctx = TxContext {
            actor: Actor::System(module.clone()),
            module,
            project: None,
            request_id: RequestId::new(self.clock.as_ref()),
        };
        let mut tx = ModuleTx::begin(
            &self.pool,
            ctx,
            TxOptions {
                statement_timeout: Some(self.timeout),
            },
        )
        .await
        .map_err(|_| StoreError)?;
        let row: Option<PgRow> = sqlx::query(
            "SELECT l.id::text AS id, l.principal_id::text AS principal_id, \
                    l.installation_id::text AS installation_id, l.label, l.digest, \
                    l.install_gen AS generation, l.current_install_gen AS current_generation, \
                    (l.revoked_at IS NOT NULL) AS revoked, \
                    (l.principal_revoked_at IS NOT NULL) AS principal_revoked, \
                    o.boot_id::text AS overlap_boot_id, o.deadline_ns AS overlap_deadline_ns \
             FROM tokens.installation_verify_lookup($1::uuid) l \
             LEFT JOIN LATERAL tokens.installation_overlap_deadline(l.id) o ON true",
        )
        .bind(token.to_string())
        .fetch_optional(tx.executor().map_err(|_| StoreError)?)
        .await
        .map_err(|_| StoreError)?;
        let value = match row.as_ref().map(decode_row).transpose() {
            Ok(value) => value,
            Err(error) => {
                let _ = tx.rollback().await;
                return Err(error);
            }
        };
        tx.commit().await.map_err(|_| StoreError)?;
        Ok(value)
    }
}

fn decode_row(row: &PgRow) -> Result<StoredCredential, StoreError> {
    let e = |_: sqlx::Error| StoreError;
    let id: String = row.try_get("id").map_err(e)?;
    let principal: String = row.try_get("principal_id").map_err(e)?;
    let installation: String = row.try_get("installation_id").map_err(e)?;
    let label: String = row.try_get("label").map_err(e)?;
    let digest: Vec<u8> = row.try_get("digest").map_err(e)?;
    Ok(StoredCredential {
        id: TokenId::parse(&id).map_err(|_| StoreError)?,
        principal: InstallationPrincipalId::parse(&principal).map_err(|_| StoreError)?,
        installation: InstallationId::parse(&installation).map_err(|_| StoreError)?,
        label: InstallationLabel::parse(&label).map_err(|_| StoreError)?,
        digest: digest.try_into().map_err(|_| StoreError)?,
        generation: row.try_get("generation").map_err(e)?,
        current_generation: row.try_get("current_generation").map_err(e)?,
        revoked: row.try_get("revoked").map_err(e)?,
        principal_revoked: row.try_get("principal_revoked").map_err(e)?,
        window: stored_window(
            row.try_get("overlap_boot_id").map_err(e)?,
            row.try_get("overlap_deadline_ns").map_err(e)?,
        )
        .map_err(|_| StoreError)?,
    })
}
