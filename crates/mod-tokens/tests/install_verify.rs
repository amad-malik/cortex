//! H2 authentication cells committed before verifier implementation. Execution deferred to END.
use async_trait::async_trait;
use cortex_module::AuthError;
use cortex_module::installation::InstallationVerifier;
use cortex_types::{
    InstallationId, InstallationLabel, InstallationPrincipalId, Secret, SystemClock, TokenId,
};
use mod_tokens::installation::{Eligibility, LifetimePolicy, Store, StoredCredential, Verifier};
use mod_tokens::verify::{DigestCompare, StoreError};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

struct Memory {
    row: Mutex<Option<StoredCredential>>,
    reads: AtomicUsize,
    fail: bool,
}
#[async_trait]
impl Store for Memory {
    async fn lookup(&self, _: &TokenId) -> Result<Option<StoredCredential>, StoreError> {
        self.reads.fetch_add(1, Ordering::SeqCst);
        if self.fail {
            Err(StoreError)
        } else {
            Ok(self.row.lock().unwrap().clone())
        }
    }
}
struct Lifetime {
    result: Result<Eligibility, AuthError>,
    calls: AtomicUsize,
}
#[async_trait]
impl LifetimePolicy for Lifetime {
    async fn check(&self, _: &StoredCredential) -> Result<Eligibility, AuthError> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.result
    }
}
#[derive(Default)]
struct Compare(AtomicUsize);
impl DigestCompare for Compare {
    fn equal(&self, stored: &[u8; 32], presented: &[u8; 32]) -> bool {
        self.0.fetch_add(1, Ordering::SeqCst);
        stored == presented // A counting test double only; production uses SubtleCompare.
    }
}
fn fixture() -> (Secret, StoredCredential) {
    let g = mod_tokens::token::generate(&SystemClock).unwrap();
    let row = StoredCredential {
        id: g.id(),
        principal: InstallationPrincipalId::new(&SystemClock),
        installation: InstallationId::new(&SystemClock),
        label: InstallationLabel::Kos,
        digest: g.digest(),
        generation: 7,
        current_generation: 7,
        revoked: false,
        principal_revoked: false,
        window: None,
    };
    (g.into_token(), row)
}
fn store(row: Option<StoredCredential>) -> Arc<Memory> {
    Arc::new(Memory {
        row: Mutex::new(row),
        reads: AtomicUsize::new(0),
        fail: false,
    })
}
fn policy(result: Result<Eligibility, AuthError>) -> Arc<Lifetime> {
    Arc::new(Lifetime {
        result,
        calls: AtomicUsize::new(0),
    })
}

#[tokio::test]
async fn install_auth_malformed_bearers_do_not_reach_storage_or_lifecycle() {
    let s = store(None);
    let p = policy(Ok(Eligibility::Current));
    let v = Verifier::new(s.clone(), p.clone());
    for raw in ["", "not-a-token", "ctx2_"] {
        assert_eq!(
            v.verify(&Secret::new(raw)).await.err(),
            Some(AuthError::Malformed)
        );
    }
    assert_eq!(s.reads.load(Ordering::SeqCst), 0);
    assert_eq!(p.calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn install_auth_unknown_and_wrong_secret_each_compare_once_and_reveal_no_state() {
    let (token, mut row) = fixture();
    let c = Arc::new(Compare::default());
    let p = policy(Ok(Eligibility::Current));
    let s = store(None);
    let v = Verifier::with_compare(s.clone(), p.clone(), c.clone());
    assert_eq!(v.verify(&token).await.err(), Some(AuthError::Unknown));
    assert_eq!(c.0.load(Ordering::SeqCst), 1);
    row.digest = [0; 32];
    row.revoked = true;
    row.current_generation = 99;
    *s.row.lock().unwrap() = Some(row);
    assert_eq!(v.verify(&token).await.err(), Some(AuthError::Unknown));
    assert_eq!(c.0.load(Ordering::SeqCst), 2);
    assert_eq!(p.calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn install_auth_revocation_and_generation_mismatch_refuse_before_lifecycle() {
    let (token, row) = fixture();
    let p = policy(Ok(Eligibility::Current));
    for variant in 0..3 {
        let mut changed = row.clone();
        match variant {
            0 => changed.revoked = true,
            1 => changed.principal_revoked = true,
            _ => changed.current_generation += 1,
        }
        let v = Verifier::new(store(Some(changed)), p.clone());
        assert_eq!(v.verify(&token).await.err(), Some(AuthError::Revoked));
    }
    assert_eq!(p.calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn install_auth_negative_generation_or_wrong_lookup_id_is_corruption_not_authority() {
    let (token, row) = fixture();
    let p = policy(Ok(Eligibility::Current));
    for variant in 0..3 {
        let mut changed = row.clone();
        match variant {
            0 => changed.generation = -1,
            1 => changed.current_generation = -1,
            _ => changed.id = TokenId::new(&SystemClock),
        }
        let v = Verifier::new(store(Some(changed)), p.clone());
        assert_eq!(v.verify(&token).await.err(), Some(AuthError::Unavailable));
    }
    assert_eq!(p.calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn install_auth_scope_and_overlap_come_from_separate_installation_authority() {
    let (token, row) = fixture();
    for (eligibility, old) in [
        (Eligibility::Current, false),
        (Eligibility::OverlapOld, true),
    ] {
        let v = Verifier::new(store(Some(row.clone())), policy(Ok(eligibility)));
        let principal = v.verify(&token).await.unwrap();
        assert_eq!(principal.scope_class(), "install");
        assert_eq!(principal.principal, row.principal);
        assert_eq!(principal.installation, row.installation);
        assert_eq!(principal.label, InstallationLabel::Kos);
        assert_eq!(principal.token, row.id);
        assert_eq!(principal.generation, 7);
        assert_eq!(principal.overlap_old, old);
    }
}

#[tokio::test]
async fn install_auth_lifetime_denial_or_unavailability_never_falls_back_to_allow() {
    let (token, row) = fixture();
    for error in [AuthError::Revoked, AuthError::Unavailable] {
        let p = policy(Err(error));
        let v = Verifier::new(store(Some(row.clone())), p.clone());
        assert_eq!(v.verify(&token).await.err(), Some(error));
        assert_eq!(p.calls.load(Ordering::SeqCst), 1);
    }
}

#[tokio::test]
async fn install_auth_store_failure_is_unavailable_and_debug_contains_no_digest() {
    let (token, row) = fixture();
    let s = Arc::new(Memory {
        row: Mutex::new(Some(row.clone())),
        reads: AtomicUsize::new(0),
        fail: true,
    });
    let p = policy(Ok(Eligibility::Current));
    let v = Verifier::new(s, p.clone());
    assert_eq!(v.verify(&token).await.err(), Some(AuthError::Unavailable));
    assert_eq!(p.calls.load(Ordering::SeqCst), 0);
    let debug = format!("{row:?}");
    assert!(!debug.contains("digest"));
    assert!(!debug.contains(token.expose()));
}

#[tokio::test]
async fn persisted_window_is_enforced_during_bearer_verification() {
    use mod_tokens::installation::WindowPolicy;
    use mod_tokens::overlap::{BootId, Snapshot, Start, Window};

    let (token, mut row) = fixture();
    let boot_id = BootId::parse("12345678-1234-1234-1234-123456789abc");
    let Start::Window(window) = Window::start(&Snapshot {
        boot_id: boot_id.clone(),
        monotonic_ns: 10,
    })
    .unwrap() else {
        panic!("valid boot id");
    };
    let deadline = window.deadline_ns();
    row.window = Some(window);
    let memory = store(Some(row));
    for (snapshot, valid) in [
        (
            Snapshot {
                boot_id: boot_id.clone(),
                monotonic_ns: deadline - 1,
            },
            true,
        ),
        (
            Snapshot {
                boot_id,
                monotonic_ns: deadline,
            },
            false,
        ),
        (
            Snapshot {
                boot_id: None,
                monotonic_ns: 1,
            },
            false,
        ),
    ] {
        let verify = Verifier::new(
            memory.clone(),
            Arc::new(WindowPolicy(move || snapshot.clone())),
        );
        match verify.verify(&token).await {
            Ok(principal) => assert!(valid && principal.overlap_old),
            Err(error) => assert!(!valid && error == AuthError::Revoked),
        }
    }
}
