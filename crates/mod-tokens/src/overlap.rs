//! Pure persisted-overlap decision, Cox f39ba869 (r9 + build condition, queue item 12).
//! Production snapshots must use kernel boot_id and CLOCK_MONOTONIC, never wall time or
//! elapsed process time. The native clock and transaction adapters remain separate work.
pub const OVERLAP_NS: u64 = 15 * 60 * 1_000_000_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BootId(String);
impl BootId {
    pub fn parse(text: &str) -> Option<Self> {
        if text.len() != 36
            || !text.bytes().enumerate().all(|(i, b)| {
                if matches!(i, 8 | 13 | 18 | 23) {
                    b == b'-'
                } else {
                    b.is_ascii_digit() || (b'a'..=b'f').contains(&b)
                }
            })
        {
            return None;
        }
        Some(Self(text.to_owned()))
    }
    pub fn as_str(&self) -> &str {
        &self.0
    }
}
#[derive(Debug, Clone)]
pub struct Snapshot {
    pub boot_id: Option<BootId>,
    pub monotonic_ns: u64,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Window {
    boot_id: BootId,
    deadline_ns: u64,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Start {
    Window(Window),
    EndOldByReboot,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ClockRange;
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Side {
    CurrentOrNew,
    Old,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Decision {
    Current,
    OverlapOld,
    EndedByFirstUse,
    EndedByDeadline,
    EndedByReboot,
}

impl Window {
    pub fn start(snapshot: &Snapshot) -> Result<Start, ClockRange> {
        let Some(boot_id) = snapshot.boot_id.clone() else {
            return Ok(Start::EndOldByReboot);
        };
        let deadline_ns = snapshot
            .monotonic_ns
            .checked_add(OVERLAP_NS)
            .filter(|deadline| *deadline <= i64::MAX as u64)
            .ok_or(ClockRange)?;
        Ok(Start::Window(Self {
            boot_id,
            deadline_ns,
        }))
    }
    pub fn from_persisted(boot_id: BootId, deadline_ns: u64) -> Self {
        Self {
            boot_id,
            deadline_ns,
        }
    }
    pub fn deadline_ns(&self) -> u64 {
        self.deadline_ns
    }
    pub fn boot_id(&self) -> &BootId {
        &self.boot_id
    }
    pub fn check(&self, side: Side, snapshot: &Snapshot, new_first_used: bool) -> Decision {
        if side == Side::CurrentOrNew {
            return Decision::Current;
        }
        if new_first_used {
            return Decision::EndedByFirstUse;
        }
        if snapshot.boot_id.as_ref() != Some(&self.boot_id) {
            return Decision::EndedByReboot;
        }
        if snapshot.monotonic_ns >= self.deadline_ns {
            return Decision::EndedByDeadline;
        }
        Decision::OverlapOld
    }
}

/// Decode the paired database columns without substituting a new deadline.
pub(crate) fn stored_window(
    boot: Option<&str>,
    deadline: Option<i64>,
) -> Result<Option<Window>, ClockRange> {
    match (boot, deadline) {
        (None, None) => Ok(None),
        (Some(boot), Some(deadline)) => {
            let boot = BootId::parse(boot).ok_or(ClockRange)?;
            let deadline = u64::try_from(deadline).map_err(|_| ClockRange)?;
            Ok(Some(Window::from_persisted(boot, deadline)))
        }
        _ => Err(ClockRange),
    }
}
