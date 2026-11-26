//! IC-4 restart/reboot cells from Cox f39ba869. Committed before policy code; not executed yet.
use mod_tokens::overlap::{BootId, Decision, OVERLAP_NS, Side, Snapshot, Start, Window};
fn boot(n: u8) -> BootId {
    BootId::parse(&format!("00000000-0000-4000-8000-00000000000{n}")).unwrap()
}
fn snapshot(n: u8, ns: u64) -> Snapshot {
    Snapshot {
        boot_id: Some(boot(n)),
        monotonic_ns: ns,
    }
}
fn window() -> Window {
    match Window::start(&snapshot(1, 100)).unwrap() {
        Start::Window(w) => w,
        _ => panic!("readable boot"),
    }
}

#[test]
fn ic_4_same_boot_restart_preserves_the_exact_persisted_deadline() {
    let w = window();
    assert_eq!(w.deadline_ns(), 100 + OVERLAP_NS);
    // A newly constructed process object reads the saved tuple; it does not start a new timer.
    let restored = Window::from_persisted(w.boot_id().clone(), w.deadline_ns());
    assert_eq!(
        restored.check(Side::Old, &snapshot(1, 100 + OVERLAP_NS - 1), false),
        Decision::OverlapOld
    );
    assert_eq!(
        restored.check(Side::Old, &snapshot(1, 100 + OVERLAP_NS), false),
        Decision::EndedByDeadline
    );
    assert_eq!(restored.deadline_ns(), w.deadline_ns());
}

#[test]
fn ic_4_different_boot_ends_old_immediately_and_does_not_end_new() {
    let w = window();
    assert_eq!(
        w.check(Side::Old, &snapshot(2, 0), false),
        Decision::EndedByReboot
    );
    assert_eq!(
        w.check(Side::CurrentOrNew, &snapshot(2, 0), false),
        Decision::Current
    );
}

#[test]
fn ic_4_unreadable_boot_ends_old_immediately_and_does_not_end_new() {
    let w = window();
    let now = Snapshot {
        boot_id: None,
        monotonic_ns: 101,
    };
    assert_eq!(w.check(Side::Old, &now, false), Decision::EndedByReboot);
    assert_eq!(w.check(Side::CurrentOrNew, &now, false), Decision::Current);
    assert_eq!(Window::start(&now).unwrap(), Start::EndOldByReboot);
}

#[test]
fn ic_4_first_audited_new_use_ends_old_without_waiting_for_the_deadline() {
    let w = window();
    assert_eq!(
        w.check(Side::Old, &snapshot(1, 101), true),
        Decision::EndedByFirstUse
    );
    assert_eq!(
        w.check(Side::CurrentOrNew, &snapshot(1, 101), true),
        Decision::Current
    );
}

#[test]
fn ic_4_monotonic_arithmetic_does_not_wrap_or_create_an_unrepresentable_database_deadline() {
    assert!(Window::start(&snapshot(1, u64::MAX)).is_err());
    assert!(Window::start(&snapshot(1, i64::MAX as u64)).is_err());
}

#[test]
fn ic_4_boot_ids_are_canonical_bounded_identifiers_not_arbitrary_clock_labels() {
    assert!(BootId::parse("00000000-0000-4000-8000-000000000001").is_some());
    for bad in [
        "",
        "same-boot",
        "00000000-0000-4000-8000-00000000000A",
        "00000000-0000-4000-8000-000000000001\n",
    ] {
        assert!(BootId::parse(bad).is_none());
    }
}
