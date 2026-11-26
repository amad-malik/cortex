//! Bounded, in-memory state for refused credentials only. Time inputs are monotonic seconds.
use std::collections::HashMap;
use std::net::IpAddr;

use super::FailedBearerKey;

const MINUTE: u64 = 60;
const PER_KEY: u8 = 10;
const DETAIL_LIMIT: u16 = 60;
const KEY_LIMIT: usize = 1024;
const PEER_LIMIT: usize = 256;
const IDLE_LIMIT: u64 = 2 * MINUTE;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) enum BucketId {
    Peer(IpAddr),
    Overflow,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Decision {
    pub bucket: BucketId,
    pub detailed: bool,
    pub limited: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct Summary {
    pub bucket: BucketId,
    pub minute: u64,
    pub suppressed: u64,
    pub distinct: usize,
    pub complete: bool,
    pub evicted: u64,
    pub degraded: u64,
    pub first: u64,
    pub last: u64,
}

#[derive(Default)]
pub(super) struct FailureLimiter {
    peers: HashMap<IpAddr, Bucket>,
    overflow: Bucket,
    closed: Vec<Summary>,
}

#[derive(Default)]
struct Bucket {
    seen: u64,
    keys: HashMap<Option<FailedBearerKey>, KeyWindow>,
    sequence: u64,
    saturation_until: u64,
    latest_until: u64,
    minute: Option<Minute>,
}

struct KeyWindow {
    order: u64,
    until: u64,
    attempts: u8,
    blocked: bool,
    seen_minute: Option<u64>,
}

struct Minute {
    id: u64,
    first: u64,
    last: u64,
    detailed: u16,
    suppressed: u64,
    distinct: usize,
    complete: bool,
    evicted: u64,
    degraded: u64,
}

impl FailureLimiter {
    pub(super) fn failed(
        &mut self,
        peer: Option<IpAddr>,
        key: Option<FailedBearerKey>,
        now: u64,
    ) -> Decision {
        let id = peer
            .filter(|peer| {
                self.peers.contains_key(peer)
                    || self.peers.len() < PEER_LIMIT && now >= self.overflow.latest_until
            })
            .map_or(BucketId::Overflow, BucketId::Peer);
        let bucket = match id {
            BucketId::Peer(peer) => self.peers.entry(peer).or_default(),
            BucketId::Overflow => &mut self.overflow,
        };
        bucket.advance(id, now, &mut self.closed);
        bucket.seen = now;
        let (limited, evicted) = bucket.rate(key, now);
        if let Some(window) = bucket.keys.get(&key) {
            bucket.latest_until = bucket.latest_until.max(window.until);
        }

        let stats = bucket.minute.get_or_insert_with(|| Minute::new(now));
        stats.last = now;
        stats.evicted += u64::from(evicted);
        // Stop counting after a key is forgotten so its return cannot inflate the lower bound.
        stats.complete &= !evicted;
        if stats.complete {
            match bucket.keys.get_mut(&key) {
                Some(window) if window.seen_minute != Some(stats.id) => {
                    window.seen_minute = Some(stats.id);
                    stats.distinct += 1;
                }
                Some(_) => {}
                None => stats.complete = false,
            }
        }
        let detailed = stats.detailed < DETAIL_LIMIT;
        if detailed {
            stats.detailed += 1;
        } else {
            stats.suppressed = stats.suppressed.saturating_add(1);
        }
        Decision {
            bucket: id,
            detailed,
            limited,
        }
    }

    pub(super) fn outage(&mut self, id: BucketId, now: u64) {
        let (id, bucket) = match id {
            BucketId::Peer(peer) => self
                .peers
                .get_mut(&peer)
                .map_or((BucketId::Overflow, &mut self.overflow), |bucket| {
                    (id, bucket)
                }),
            BucketId::Overflow => (BucketId::Overflow, &mut self.overflow),
        };
        bucket.advance(id, now, &mut self.closed);
        let minute = bucket.minute.get_or_insert_with(|| Minute::new(now));
        minute.degraded = minute.degraded.saturating_add(1);
        minute.last = now;
        bucket.seen = now;
    }

    pub(super) fn closed(&mut self, now: u64) -> Vec<Summary> {
        for (peer, bucket) in &mut self.peers {
            bucket.advance(BucketId::Peer(*peer), now, &mut self.closed);
        }
        self.overflow
            .advance(BucketId::Overflow, now, &mut self.closed);
        self.peers
            .retain(|_, bucket| now.saturating_sub(bucket.seen) < IDLE_LIMIT);
        std::mem::take(&mut self.closed)
    }
}

impl Minute {
    fn new(now: u64) -> Self {
        Self {
            id: now / MINUTE,
            first: now,
            last: now,
            detailed: 0,
            suppressed: 0,
            distinct: 0,
            complete: true,
            evicted: 0,
            degraded: 0,
        }
    }
}

impl Bucket {
    fn advance(&mut self, id: BucketId, now: u64, output: &mut Vec<Summary>) {
        if self
            .minute
            .as_ref()
            .is_none_or(|minute| minute.id == now / MINUTE)
        {
            return;
        }
        let minute = self.minute.take().expect("checked open minute");
        if minute.suppressed != 0 || minute.evicted != 0 || minute.degraded != 0 {
            // If the writer is unavailable, preserve a bounded amount of already-closed data.
            // Each bucket can close at most once between periodic drains in normal operation.
            if output.len() < 2 * (PEER_LIMIT + 1) {
                output.push(Summary {
                    bucket: id,
                    minute: minute.id,
                    suppressed: minute.suppressed,
                    distinct: minute.distinct,
                    complete: minute.complete,
                    evicted: minute.evicted,
                    degraded: minute.degraded,
                    first: minute.first,
                    last: minute.last,
                });
            }
        }
    }

    fn rate(&mut self, key: Option<FailedBearerKey>, now: u64) -> (bool, bool) {
        if let Some(window) = self.keys.get_mut(&key) {
            return (window.attempt(now), false);
        }
        if now < self.saturation_until {
            // The forgotten key cannot receive a fresh allowance. Existing keys continue
            // with their exact windows; new or forgotten keys share the overflow refusal.
            return (true, false);
        }

        let mut evicted = false;
        if self.keys.len() == KEY_LIMIT {
            let minute = now / MINUTE;
            self.keys
                .retain(|_, entry| now < entry.until || entry.seen_minute == Some(minute));
            if self.keys.len() == KEY_LIMIT {
                let oldest = self
                    .keys
                    .iter()
                    .min_by_key(|(_, entry)| entry.order)
                    .map(|(key, _)| *key)
                    .expect("the bounded map is full");
                let old = self.keys.remove(&oldest).expect("oldest still present");
                self.saturation_until = old.until;
                evicted = true;
            }
        }
        self.sequence = self.sequence.saturating_add(1);
        self.keys.insert(
            key,
            KeyWindow {
                order: self.sequence,
                until: now.saturating_add(MINUTE),
                attempts: 1,
                blocked: false,
                seen_minute: None,
            },
        );
        (false, evicted)
    }
}

impl KeyWindow {
    fn attempt(&mut self, now: u64) -> bool {
        if now >= self.until {
            self.attempts = 0;
            self.blocked = false;
            self.until = now.saturating_add(MINUTE);
        }
        if self.blocked {
            return true;
        }
        if self.attempts == PER_KEY {
            self.blocked = true;
            self.until = now.saturating_add(MINUTE);
            return true;
        }
        self.attempts += 1;
        false
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(id: u64) -> FailedBearerKey {
        FailedBearerKey(id.to_be_bytes())
    }

    #[test]
    fn failed_authentication_uses_ip_and_key_fixed_cooldown() {
        let mut limiter = FailureLimiter::default();
        let peer = Some("127.0.0.1".parse().unwrap());
        let other = Some("::1".parse().unwrap());
        for _ in 0..10 {
            assert!(!limiter.failed(peer, Some(key(1)), 0).limited);
        }
        assert!(limiter.failed(peer, Some(key(1)), 3).limited);
        assert!(limiter.failed(peer, Some(key(1)), 62).limited);
        assert!(!limiter.failed(peer, Some(key(1)), 63).limited);
        assert!(!limiter.failed(other, Some(key(1)), 3).limited);
        assert!(!limiter.failed(peer, Some(key(2)), 3).limited);
    }

    #[test]
    fn failed_authentication_caps_audit_and_flushes_after_quiet_minute() {
        let mut limiter = FailureLimiter::default();
        let ip = "127.0.0.1".parse().unwrap();
        let peer = Some(ip);
        for id in 0..61 {
            let decision = limiter.failed(peer, Some(key(id)), 1);
            assert_eq!(decision.detailed, id < 60);
            assert!(!decision.limited);
        }
        assert!(limiter.closed(59).is_empty());
        let summaries = limiter.closed(60);
        assert_eq!(summaries.len(), 1);
        let summary = &summaries[0];
        assert_eq!(summary.bucket, BucketId::Peer(ip));
        assert_eq!((summary.minute, summary.first, summary.last), (0, 1, 1));
        assert_eq!(
            (
                summary.suppressed,
                summary.distinct,
                summary.complete,
                summary.evicted
            ),
            (1, 61, true, 0)
        );
        assert!(limiter.closed(61).is_empty());
    }

    #[test]
    fn failed_authentication_eviction_preserves_cooldown_and_marks_summary_incomplete() {
        let mut limiter = FailureLimiter::default();
        let peer = Some("127.0.0.1".parse().unwrap());
        for _ in 0..11 {
            limiter.failed(peer, Some(key(0)), 1);
        }
        for id in 1..1024 {
            assert!(!limiter.failed(peer, Some(key(id)), 1).limited);
        }
        limiter.failed(peer, Some(key(1024)), 1);
        assert!(limiter.failed(peer, Some(key(0)), 2).limited);
        let summary = limiter.closed(60).pop().unwrap();
        assert_eq!(summary.evicted, 1);
        assert!(!summary.complete);
        assert_eq!(summary.distinct, 1024);
    }
    #[test]
    fn truncated_distinct_count_stays_a_lower_bound_when_a_key_returns() {
        let mut limiter = FailureLimiter::default();
        let peer = Some("127.0.0.1".parse().unwrap());
        for id in 0..1024 {
            limiter.failed(peer, Some(key(id)), 59);
        }
        limiter.failed(peer, Some(key(0)), 60);
        limiter.failed(peer, Some(key(1024)), 60);
        limiter.failed(peer, Some(key(0)), 119);

        let summary = limiter
            .closed(120)
            .into_iter()
            .find(|summary| summary.minute == 1)
            .unwrap();
        assert_eq!(summary.evicted, 1);
        assert!(!summary.complete);
        assert_eq!(summary.distinct, 1);
    }
    #[test]
    fn failed_authentication_peer_churn_uses_one_bounded_overflow_bucket() {
        use std::net::Ipv6Addr;

        let mut limiter = FailureLimiter::default();
        for index in 1..=PEER_LIMIT as u128 {
            let ip = IpAddr::V6(Ipv6Addr::from(index));
            assert_eq!(
                limiter.failed(Some(ip), Some(key(1)), 0).bucket,
                BucketId::Peer(ip)
            );
        }
        for index in 0..11 {
            let new = IpAddr::V6(Ipv6Addr::from((PEER_LIMIT + index + 1) as u128));
            let decision = limiter.failed(Some(new), Some(key(2)), 0);
            assert_eq!(decision.bucket, BucketId::Overflow);
            assert_eq!(decision.limited, index >= 10);
        }
        let existing = IpAddr::V6(Ipv6Addr::from(1_u128));
        assert_eq!(
            limiter.failed(Some(existing), Some(key(2)), 0).bucket,
            BucketId::Peer(existing)
        );
        assert_eq!(limiter.peers.len(), PEER_LIMIT);
    }
    #[test]
    fn delayed_outage_closes_the_overflow_minute_under_its_own_identity() {
        let mut limiter = FailureLimiter::default();
        let raw_peer = "192.0.2.10".parse().unwrap();
        limiter.outage(BucketId::Overflow, 1);
        limiter.outage(BucketId::Peer(raw_peer), 61);
        let closed = limiter.closed(61);
        assert_eq!(closed.len(), 1);
        assert_eq!(
            (closed[0].bucket, closed[0].minute, closed[0].degraded),
            (BucketId::Overflow, 0, 1)
        );
        let next = limiter.closed(120);
        assert_eq!(
            (next[0].bucket, next[0].minute, next[0].degraded),
            (BucketId::Overflow, 1, 1)
        );
    }
    #[test]
    fn freeing_a_peer_slot_does_not_clear_an_overflow_cooldown() {
        use std::net::Ipv6Addr;

        let mut limiter = FailureLimiter::default();
        for index in 1..=PEER_LIMIT as u128 {
            limiter.failed(Some(IpAddr::V6(Ipv6Addr::from(index))), Some(key(1)), 0);
        }
        let extra = Some("192.0.2.20".parse().unwrap());
        for _ in 0..11 {
            limiter.failed(extra, Some(key(2)), 119);
        }
        limiter.closed(120);
        assert!(limiter.peers.is_empty());
        let still_blocked = limiter.failed(extra, Some(key(2)), 120);
        assert_eq!(still_blocked.bucket, BucketId::Overflow);
        assert!(still_blocked.limited);
        assert!(!limiter.failed(extra, Some(key(2)), 179).limited);
    }
}
