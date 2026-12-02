//! H3 host entry point, independent of a server, container engine, or credential.
mod common;

use common::cortex;

#[cfg(target_os = "linux")]
#[test]
fn reissue_with_piped_stdout_refuses_before_contacting_the_core() {
    let run = cortex(
        &[
            "install-credential",
            "reissue",
            "--label",
            "kos",
            "--operator",
            "rowan",
            "--reason",
            "install.custody_issue",
        ],
        &[],
    );
    assert_ne!(run.code, 0);
    assert!(run.stdout.is_empty());
    assert!(run.stderr.contains("output_not_private"), "{}", run.stderr);
}

#[test]
fn invalid_operator_and_reason_are_reported_without_echoing_input() {
    for (operator, reason, expected) in [
        ("bad operator", "install.custody_issue", "operator_invalid"),
        ("root", "install.custody_issue", "operator_invalid"),
        ("rowan", "unlisted.reason", "reason_not_allowed"),
    ] {
        let run = cortex(
            &[
                "install-credential",
                "revoke",
                "--label",
                "kos",
                "--operator",
                operator,
                "--reason",
                reason,
            ],
            &[],
        );
        assert_ne!(run.code, 0);
        assert!(run.stdout.is_empty());
        assert!(run.stderr.contains(expected), "{}", run.stderr);
        assert!(!run.stderr.contains(operator));
        assert!(!run.stderr.contains(reason));
    }
}

#[cfg(target_os = "linux")]
#[test]
fn private_inherited_stdout_reaches_the_lingering_check_without_writing() {
    use std::fs::File;
    use std::process::{Command, Stdio};

    let directory = common::support::dir("h3-host-stdout");
    let path = common::support::write(&directory, "destination", b"", 0o600);
    let run = Command::new(env!("CARGO_BIN_EXE_cortex"))
        .args([
            "install-credential",
            "reissue",
            "--label",
            "kos",
            "--operator",
            "rowan",
            "--reason",
            "install.custody_issue",
        ])
        .env_clear()
        .stdout(Stdio::from(
            File::options().write(true).open(&path).unwrap(),
        ))
        .output()
        .unwrap();
    assert!(!run.status.success());
    let stderr = String::from_utf8_lossy(&run.stderr);
    assert!(stderr.contains("lingering_off"), "{stderr}");
    assert!(stderr.contains("loginctl enable-linger"), "{stderr}");
    assert_eq!(std::fs::metadata(&path).unwrap().len(), 0);
}

#[test]
fn parser_refuses_an_unexpected_argument_without_echoing_it() {
    let marker = "input-that-must-not-appear-in-diagnostics";
    let run = cortex(&["install-credential", "revoke", marker], &[]);
    assert_ne!(run.code, 0);
    assert!(run.stdout.is_empty());
    assert!(run.stderr.contains("invalid install-credential arguments"));
    assert!(!run.stderr.contains(marker));
}

#[test]
fn reason_scanner_uses_separate_alphabets_at_the_31_32_boundary() {
    for (text, rejected) in [
        ("A".repeat(31), false),
        ("A".repeat(32), true),
        (format!("{}.{}", "B".repeat(31), "C".repeat(31)), false),
        (format!("{}{}", "+".repeat(16), "_".repeat(16)), false),
        ("f".repeat(32), true),
        ("=".repeat(32), true),
        ("repair after local restore".into(), false),
    ] {
        let reason = format!("install.custody_issue: {text}");
        let run = cortex(
            &[
                "install-credential",
                "revoke",
                "--label",
                "kos",
                "--operator",
                "rowan",
                "--reason",
                &reason,
            ],
            &[],
        );
        assert_ne!(run.code, 0);
        assert!(run.stdout.is_empty());
        assert_eq!(
            run.stderr.contains("reason_not_allowed"),
            rejected,
            "{}",
            run.stderr
        );
        assert!(!run.stderr.contains(&reason));
    }
}
