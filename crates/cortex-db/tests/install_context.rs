//! H2 transaction-local installation identity; DB cells wait for actual the maintainer END.
mod common;
use cortex_db::{Actor, DbError, DbPool, ModuleTx, TxOptions};
use cortex_testkit::{ctx, module, same_session, session_identity, test_db, within};
use cortex_types::InstallationPrincipalId;

fn principal() -> InstallationPrincipalId {
    InstallationPrincipalId::parse("0193e6a0-0000-7000-8000-000000000001").unwrap()
}
fn context() -> cortex_db::TxContext {
    let mut context = ctx("test_a", None);
    context.actor = Actor::Installation(principal());
    context
}
async fn settings(conn: &mut sqlx::PgConnection) -> (String, Option<String>, Option<String>) {
    sqlx::query_as(
        "SELECT current_user::text, current_setting('cortex.project_id', true), \
         current_setting('cortex.installation_principal_id', true)",
    )
    .fetch_one(conn)
    .await
    .unwrap()
}

#[tokio::test]
async fn ic_tx_01_installation_uses_module_role_no_project_and_survives_delegation() {
    within(60, async {
        let (_db, pool) = common::pool(1).await;
        // A prior non-local setting is not authority for this request.
        let raw = cortex_db::testkit::raw_pool(&pool);
        let mut seed = raw.acquire().await.unwrap();
        sqlx::query("SELECT set_config('cortex.project_id', $1, false)")
            .bind(common::project().to_string())
            .execute(&mut *seed)
            .await
            .unwrap();
        drop(seed);
        let expected = context();
        let mut tx = ModuleTx::begin(&pool, expected.clone(), TxOptions::default())
            .await
            .unwrap();
        assert_eq!(tx.context().actor, expected.actor);
        assert_eq!(tx.context().request_id, expected.request_id);
        assert!(tx.context().project.is_none());
        let outside = settings(tx.executor().unwrap()).await;
        assert_eq!(outside.0, "cortex_m_test_a");
        assert!(outside.1.as_deref().unwrap_or("").is_empty());
        assert_eq!(outside.2.as_deref(), Some(principal().to_string().as_str()));
        let delegated = tx
            .delegate(&module("test_b"), async |tx| {
                assert_eq!(tx.context().actor, Actor::Installation(principal()));
                Ok(settings(tx.executor()?).await)
            })
            .await
            .unwrap();
        assert_eq!(delegated.0, "cortex_m_test_b");
        assert_eq!(
            (delegated.1, delegated.2),
            (outside.1.clone(), outside.2.clone())
        );
        assert_eq!(settings(tx.executor().unwrap()).await, outside);
        tx.rollback().await.unwrap();
    })
    .await;
}

#[tokio::test]
async fn ic_tx_02_installation_setting_cannot_leak_on_reuse_or_into_an_ordinary_request() {
    within(60, async {
        let (_db, pool) = common::pool(1).await;
        let raw = cortex_db::testkit::raw_pool(&pool);
        for ending in ["commit", "rollback", "error", "drop"] {
            let mut tx = ModuleTx::begin(&pool, context(), TxOptions::default())
                .await
                .unwrap();
            let before = session_identity(tx.executor().unwrap()).await;
            assert_eq!(
                settings(tx.executor().unwrap()).await.2,
                Some(principal().to_string())
            );
            match ending {
                "commit" => tx.commit().await.unwrap(),
                "rollback" => tx.rollback().await.unwrap(),
                "error" => {
                    assert!(
                        sqlx::query("SELECT 1/0")
                            .execute(tx.executor().unwrap())
                            .await
                            .is_err()
                    );
                    tx.rollback().await.unwrap();
                }
                _ => drop(tx),
            }
            let mut next = raw.begin().await.unwrap();
            let after = session_identity(&mut next).await;
            same_session(&before, &after).expect("physical reuse, not a fresh-session substitute");
            let after = settings(&mut next).await;
            assert_eq!(after.0, "cortex_app");
            assert!(
                after.2.as_deref().unwrap_or("").is_empty(),
                "principal leaked after {ending}"
            );
            next.rollback().await.unwrap();
        }
        // Even a stale session-level value is shadowed locally in a non-installation transaction.
        let mut seed = raw.acquire().await.unwrap();
        sqlx::query("SELECT set_config('cortex.installation_principal_id', $1, false)")
            .bind(principal().to_string())
            .execute(&mut *seed)
            .await
            .unwrap();
        let seeded_session = session_identity(&mut seed).await;
        drop(seed);
        let mut ordinary = ModuleTx::begin(&pool, ctx("test_a", None), TxOptions::default())
            .await
            .unwrap();
        same_session(
            &seeded_session,
            &session_identity(ordinary.executor().unwrap()).await,
        )
        .unwrap();
        assert!(
            settings(ordinary.executor().unwrap())
                .await
                .2
                .as_deref()
                .unwrap_or("")
                .is_empty()
        );
        ordinary.rollback().await.unwrap();
    })
    .await;
}

#[tokio::test]
async fn ic_tx_03_installation_cannot_smuggle_a_project_before_pool_acquisition() {
    within(60, async {
        let db = test_db().await;
        let dead = DbPool::connect_lazy(&db.dead_db_config(common::MODULES, common::clock()));
        let mut bad = context();
        bad.project = Some(common::project());
        let error = ModuleTx::begin(&dead, bad, TxOptions::default())
            .await
            .err()
            .unwrap();
        assert_eq!(
            error,
            DbError::Other("installation transaction must not carry a project".into())
        );
        let control = ModuleTx::begin(&dead, context(), TxOptions::default())
            .await
            .err()
            .unwrap();
        assert_eq!(
            control,
            DbError::Unavailable,
            "registered project-free request reaches acquisition"
        );
    })
    .await;
}
