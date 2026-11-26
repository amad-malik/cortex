//! Connect the bounded failure counters to the audit writer without retaining request secrets.
use std::collections::VecDeque;
use std::net::IpAddr;
use std::sync::{Arc, Mutex, Once};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use cortex_module::installation::HttpOperation;
use cortex_types::{InstallationLabel, RequestId, SystemClock};

use super::FailedBearerKey;
use super::limit::{BucketId, Decision, FailureLimiter, Summary};
use super::routes::{CommitProgress, Service};

#[derive(Clone, Copy)]
pub enum Peer {
    Socket(IpAddr),
    Overflow,
}

impl From<BucketId> for Peer {
    fn from(bucket: BucketId) -> Self {
        match bucket {
            BucketId::Peer(ip) => Self::Socket(ip),
            BucketId::Overflow => Self::Overflow,
        }
    }
}

#[derive(Clone, Copy)]
pub enum AuditEvent {
    Call {
        peer: Peer,
        operation: HttpOperation,
        label: Option<InstallationLabel>,
        code: &'static str,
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

pub(super) struct AuditFailures {
    limit: Mutex<FailureLimiter>,
    elapsed: Instant,
    unix_started: u64,
    injected_seconds: Option<Arc<dyn Fn() -> u64 + Send + Sync>>,
    runner: Once,
}

impl AuditFailures {
    pub(super) fn new(injected_seconds: Option<Arc<dyn Fn() -> u64 + Send + Sync>>) -> Arc<Self> {
        Arc::new(Self {
            limit: Mutex::new(FailureLimiter::default()),
            elapsed: Instant::now(),
            unix_started: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs(),
            injected_seconds,
            runner: Once::new(),
        })
    }

    pub(super) fn failed(
        self: &Arc<Self>,
        service: &Arc<dyn Service>,
        peer: Option<IpAddr>,
        key: Option<FailedBearerKey>,
    ) -> Decision {
        self.start(service);
        self.limit
            .lock()
            .expect("failure limiter state")
            .failed(peer, key, self.now())
    }

    pub(super) fn degraded(self: &Arc<Self>, service: &Arc<dyn Service>, bucket: BucketId) {
        self.start(service);
        self.limit
            .lock()
            .expect("failure limiter state")
            .outage(bucket, self.now());
    }

    fn now(&self) -> u64 {
        if let Some(clock) = &self.injected_seconds {
            return clock();
        }
        self.unix_started
            .saturating_add(self.elapsed.elapsed().as_secs())
    }

    fn start(self: &Arc<Self>, service: &Arc<dyn Service>) {
        self.runner.call_once(|| {
            let audit = Arc::downgrade(self);
            let service = Arc::downgrade(service);
            tokio::spawn(async move {
                let mut pending = VecDeque::new();
                let mut tick = tokio::time::interval(Duration::from_secs(1));
                loop {
                    tick.tick().await;
                    let (Some(audit), Some(service)) = (audit.upgrade(), service.upgrade()) else {
                        return;
                    };
                    audit.flush(service.as_ref(), &mut pending).await;
                }
            });
        });
    }

    async fn flush(&self, service: &dyn Service, pending: &mut VecDeque<(RequestId, AuditEvent)>) {
        let ready = self
            .limit
            .lock()
            .expect("failure limiter state")
            .closed(self.now());
        for summary in ready {
            if pending.len() >= 514 {
                // Keep the older stable IDs for reconciliation. Count overflow for a later minute.
                self.limit
                    .lock()
                    .expect("failure limiter state")
                    .outage(BucketId::Overflow, self.now());
                continue;
            }
            pending.push_back((RequestId::new(&SystemClock), self.summary_event(summary)));
        }
        while let Some(&(id, event)) = pending.front() {
            match tokio::time::timeout(
                Duration::from_secs(2),
                service.audit_failure(id, event, CommitProgress::default()),
            )
            .await
            {
                Ok(Ok(())) => {
                    pending.pop_front();
                }
                _ => return,
            }
        }
    }

    fn summary_event(&self, summary: Summary) -> AuditEvent {
        AuditEvent::Summary {
            peer: summary.bucket.into(),
            minute: summary.minute,
            first_unix_seconds: summary.first,
            last_unix_seconds: summary.last,
            suppressed: summary.suppressed,
            distinct: summary.distinct,
            complete: summary.complete,
            evicted: summary.evicted,
            degraded: summary.degraded,
        }
    }
}
