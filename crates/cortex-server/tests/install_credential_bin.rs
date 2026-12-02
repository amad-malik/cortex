use std::ffi::OsString;
use std::os::unix::ffi::OsStringExt;
use std::path::Path;
use std::process::{Command, Output};

fn call(args: &[OsString]) -> Output {
    assert!(
        !Path::new(cortex_server::cli::DEFAULT_CONFIG).exists(),
        "run binary refusal tests off the installed server: refusals append to its audit database"
    );
    Command::new(env!("CARGO_BIN_EXE_cortex-server"))
        .arg("install-credential")
        .args(args)
        .output()
        .expect("run the server binary")
}

#[test]
fn h3_binary_guards_emit_only_the_frozen_refusal_line() {
    for (index, value, stderr) in [
        (0, "unknown-fixture", ""),
        (2, "other-fixture", ""),
        (4, "bad.fixture", "operator_invalid\n"),
        (6, "install.unlisted_fixture", "reason_not_allowed\n"),
        (8, "/tmp/private-path-fixture", "output_not_private\n"),
    ] {
        let mut args = [
            "issue",
            "--label",
            "kos",
            "--operator",
            "fixture",
            "--reason",
            "install.issue_credential",
            "--token-file",
            "/run/cortex/installation.kos.token",
        ]
        .map(OsString::from);
        args[index] = value.into();
        let output = call(&args);
        assert_eq!(output.status.code(), Some(1));
        assert!(output.stdout.is_empty());
        assert_eq!(output.stderr, stderr.as_bytes());
    }
}

#[test]
fn h3_binary_rejects_non_utf8_without_panicking_or_echoing() {
    let mut args = [
        "revoke",
        "--label",
        "kos",
        "--operator",
        "replace",
        "--reason",
        "uninstall.revoke_credential",
    ]
    .map(OsString::from);
    args[4] = OsString::from_vec(vec![0xff]);
    let output = call(&args);
    assert_eq!(output.status.code(), Some(1));
    assert!(output.stdout.is_empty());
    assert_eq!(output.stderr, b"operator_invalid\n");
}

#[test]
fn h3_binary_never_accepts_an_alternate_config() {
    for args in [
        vec!["issue", "--config", "/tmp/not-the-installed-config"],
        vec!["--config", "/tmp/not-the-installed-config"],
        vec!["issue", "--config=/tmp/not-the-installed-config"],
    ] {
        let output = call(&args.into_iter().map(OsString::from).collect::<Vec<_>>());
        assert_eq!(output.status.code(), Some(1));
        assert!(output.stdout.is_empty());
        assert!(output.stderr.is_empty());
    }
}

#[cfg(target_os = "linux")]
#[tokio::test]
#[ignore = "run explicitly under the admitted PostgreSQL supervisor with bwrap and strace"]
async fn h3_config_override_never_opens_config_database_or_audit() {
    use cortex_db::{DbEndpoint, OwnerConn, migrate};
    use cortex_module::Piece;
    use cortex_testkit::empty_db;
    use cortex_types::SystemClock;
    use std::fs::{self, DirBuilder};
    use std::os::unix::fs::DirBuilderExt;
    use std::path::PathBuf;
    use std::sync::Arc;

    struct FixtureDirectory(PathBuf);
    impl Drop for FixtureDirectory {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    let db = empty_db("h3_config_override").await;
    let mut owner = OwnerConn::connect(&db.owner_config()).await.unwrap();
    migrate::apply(&mut owner, &migrate::platform_migrations())
        .await
        .unwrap();
    for set in [
        mod_audit::AuditPiece::new().migrations(),
        mod_identity::ModIdentity::new().migrations(),
        mod_tokens::ModTokens::new().migrations(),
    ] {
        migrate::apply(&mut owner, &set).await.unwrap();
    }
    let mut admin = db.admin().await;
    sqlx::raw_sql(
        "GRANT cortex_m_audit, cortex_m_identity, cortex_m_tokens TO cortex_app; \
         INSERT INTO identity.installations (id, label) \
         VALUES ('0193e6a0-0000-7000-8000-000000000001', 'fixture')",
    )
    .execute(&mut admin)
    .await
    .unwrap();

    let path = PathBuf::from(env!("CARGO_TARGET_TMPDIR"))
        .join(format!("h3-config-{}", std::process::id()));
    fs::create_dir_all(path.parent().unwrap()).unwrap();
    DirBuilder::new().mode(0o700).create(&path).unwrap();
    let fixture = FixtureDirectory(path);
    let app = db.db_config(&[], Arc::new(SystemClock));
    let DbEndpoint::Tcp { host, port } = &app.endpoint else {
        panic!("expected the supervisor's loopback database");
    };
    fs::write(fixture.0.join("app.password"), app.app_password.expose()).unwrap();
    let enabled = if cfg!(feature = "mod-policy") {
        "[\"audit\", \"identity\", \"tokens\", \"policy\"]"
    } else {
        "[\"audit\", \"identity\", \"tokens\"]"
    };
    let config = format!(
        "[modules]\nenabled = {enabled}\n\
         [database]\nhost = {host:?}\nport = {port}\nname = {:?}\napp_user = {:?}\n\
         app_password_file = \"/etc/cortex/app.password\"\n",
        app.database, app.app_user,
    );
    fs::write(fixture.0.join("cortex.toml"), &config).unwrap();
    fs::write(fixture.0.join("alternate.toml"), &config).unwrap();

    let trace = fixture.0.join("syscalls");
    let run = |arguments: &[&str]| {
        let output = Command::new("/usr/bin/bwrap")
            .args(["--die-with-parent", "--ro-bind", "/", "/", "--bind"])
            .arg(&fixture.0)
            .arg(&fixture.0)
            .args(["--tmpfs", "/etc", "--dir", "/etc/cortex", "--ro-bind"])
            .arg(&fixture.0)
            .arg("/etc/cortex")
            .args([
                "--",
                "/usr/bin/strace",
                "-f",
                "-qq",
                "-e",
                "trace=%file,connect",
                "-o",
            ])
            .arg(&trace)
            .args([env!("CARGO_BIN_EXE_cortex-server"), "install-credential"])
            .args(arguments)
            .env_clear()
            .output()
            .expect("trace the binary in an isolated mount namespace");
        let syscalls = fs::read_to_string(&trace).unwrap_or_else(|error| {
            panic!(
                "missing strace output ({error}): {}",
                String::from_utf8_lossy(&output.stderr)
            )
        });
        let accesses = syscalls
            .lines()
            .filter(|line| !line.contains("execve"))
            .collect::<Vec<_>>()
            .join("\n");
        (output, accesses)
    };

    for args in [
        &["issue", "--config", "/etc/cortex/alternate.toml"][..],
        &["--config", "/etc/cortex/alternate.toml"],
        &["issue", "--config=/etc/cortex/alternate.toml"],
    ] {
        let (output, accesses) = run(args);
        assert_eq!(output.status.code(), Some(1));
        assert!(output.stdout.is_empty());
        assert!(output.stderr.is_empty(), "{:?}", output.stderr);
        assert!(!accesses.contains("/etc/cortex"), "{accesses}");
        assert!(!accesses.contains("connect("), "{accesses}");
    }
    let records: i64 = sqlx::query_scalar("SELECT count(*) FROM audit.records")
        .fetch_one(&mut admin)
        .await
        .unwrap();
    assert_eq!(records, 0, "config override must leave no audit row");

    // An ordinary refusal in the same environment must exercise every observation.
    let (output, accesses) = run(&[
        "revoke",
        "--label",
        "kos",
        "--operator",
        "bad.fixture",
        "--reason",
        "uninstall.revoke_credential",
    ]);
    assert_eq!(output.status.code(), Some(1));
    assert!(output.stdout.is_empty());
    assert_eq!(output.stderr, b"operator_invalid\n");
    assert!(accesses.contains("/etc/cortex/cortex.toml"), "{accesses}");
    assert!(accesses.contains(&format!("htons({port})")), "{accesses}");
    let rows: Vec<String> = sqlx::query_scalar("SELECT installation_outcome FROM audit.records")
        .fetch_all(&mut admin)
        .await
        .unwrap();
    assert_eq!(rows, ["operator_invalid"]);
}
