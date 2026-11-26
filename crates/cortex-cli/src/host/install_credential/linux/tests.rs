use std::sync::atomic::{AtomicU64, Ordering};

use super::*;

const KOS_FILE: &str = "/run/cortex/installation.kos.token";
const UUID_A: &str = "0198d2c0-7000-7000-8000-00000000000a";
const UUID_B: &str = "0198d2c0-7000-7000-8000-00000000000b";

type Call = (String, String);

struct Fake {
    calls: Vec<Call>,
    output: Result<Vec<u8>>,
    token: Result<Vec<u8>>,
    cleanup_fails: bool,
    reissue_status: Result<CredentialStatus>,
    checked_id: Option<TokenId>,
}

impl Fake {
    fn new() -> Self {
        Self {
            calls: Vec::new(),
            output: Ok(Vec::new()),
            token: Ok(format!("ctx2_{}.{}", UUID_A.replace('-', ""), "A".repeat(43)).into_bytes()),
            cleanup_fails: false,
            reissue_status: Ok(CredentialStatus::Current),
            checked_id: None,
        }
    }
}

impl Core for Fake {
    fn remove_file(&mut self, path: &str, _cleanup: bool) -> Result<()> {
        self.calls.push(("remove".into(), path.into()));
        if self.cleanup_fails && self.calls.len() > 1 {
            return Err(FAILED);
        }
        Ok(())
    }

    fn call(&mut self, request: &Request<'_>) -> Result<Vec<u8>> {
        self.calls
            .push((request.operation.into(), request.label.into()));
        self.output.clone()
    }

    fn copy_file(&mut self, path: &str) -> Result<Vec<u8>> {
        self.calls.push(("copy".into(), path.into()));
        self.token.clone()
    }

    fn credential_status(&mut self, label: &str, token_id: TokenId) -> Result<CredentialStatus> {
        assert_eq!(label, "kos");
        assert_eq!(
            self.calls
                .last()
                .map(|(op, path)| (op.as_str(), path.as_str())),
            Some(("remove", KOS_FILE))
        );
        self.checked_id = Some(token_id);
        self.reissue_status
    }
}

fn request(operation: &str) -> Request<'_> {
    Request {
        operation,
        label: "kos",
        operator: "operator",
        reason: "install.custody_issue",
    }
}

struct Directory(PathBuf);

impl Directory {
    fn new() -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let sequence = NEXT.fetch_add(1, Ordering::Relaxed);
        let path =
            std::env::temp_dir().join(format!("cortex-h3-{}-{sequence}", std::process::id()));
        fs::DirBuilder::new()
            .mode(0o700)
            .create(&path)
            .expect("create private test directory");
        Self(path)
    }

    fn output(&self) -> PathBuf {
        self.0.join("destination")
    }

    fn uid(&self) -> u32 {
        fs::metadata(&self.0).unwrap().uid()
    }
}

impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

use std::os::unix::fs::DirBuilderExt;

#[test]
fn issue_and_reissue_only_write_the_private_destination_after_copy_and_cleanup() {
    for operation in ["issue", "reissue"] {
        let directory = Directory::new();
        let path = directory.output();
        let mut sink = Sink::create(&path, directory.uid()).unwrap();
        let mut fake = Fake::new();
        assert_eq!(
            run_core(&mut fake, &request(operation), Some(&mut sink), || false),
            Ok(String::new())
        );
        let calls: Vec<_> = fake
            .calls
            .iter()
            .map(|(op, path)| (op.as_str(), path.as_str()))
            .collect();
        assert_eq!(
            calls,
            [
                ("remove", KOS_FILE),
                (operation, "kos"),
                ("copy", KOS_FILE),
                ("remove", KOS_FILE)
            ]
        );
        assert!(fs::read(&path).unwrap() == fake.token.unwrap());
        assert_eq!(fs::metadata(&path).unwrap().mode() & 0o7777, 0o600);
    }
}

#[test]
fn missing_destination_leaves_the_fake_untouched() {
    let mut fake = Fake::new();
    assert_eq!(
        run_core(&mut fake, &request("reissue"), None, || false),
        Err(OUTPUT_NOT_PRIVATE)
    );
    assert!(fake.calls.is_empty());
}

#[test]
fn refusal_copy_failure_and_cleanup_failure_remove_the_reserved_host_file() {
    for (copy, cleanup, refusal) in [
        (false, false, true),
        (true, false, false),
        (false, true, false),
    ] {
        let directory = Directory::new();
        let path = directory.output();
        let mut fake = Fake::new();
        if refusal {
            fake.output = Err(EXISTS);
        }
        if copy {
            fake.token = Err(RECOVER);
        }
        fake.cleanup_fails = cleanup;
        let mut sink = Sink::create(&path, directory.uid()).unwrap();
        let expected = if refusal { EXISTS } else { RECOVER };
        assert_eq!(
            run_core(&mut fake, &request("issue"), Some(&mut sink), || false),
            Err(expected)
        );
        drop(sink);
        assert!(!path.exists());
        assert_eq!(fake.calls.last().map(|(op, _)| op.as_str()), Some("remove"));
    }
}

#[test]
fn revoke_only_calls_the_core_and_inventory_is_validated_in_full() {
    let mut fake = Fake::new();
    assert_eq!(
        run_core(&mut fake, &request("revoke"), None, || false),
        Ok(String::new())
    );
    assert_eq!(fake.calls, [(String::from("revoke"), String::from("kos"))]);

    let good = format!("{UUID_A} alpha\n{UUID_B} beta\n");
    let mut fake = Fake::new();
    fake.output = Ok(good.as_bytes().to_vec());
    assert_eq!(
        run_core(&mut fake, &request("list-projects"), None, || false),
        Ok(good.clone())
    );
    for bad in [
        format!("{good}unexpected field\n"),
        format!("{UUID_A} display name\n"),
        format!("{UUID_A} alpha"),
        format!("{UUID_B} beta\n{UUID_A} alpha\n"),
    ] {
        fake.output = Ok(bad.into_bytes());
        assert_eq!(
            run_core(&mut fake, &request("list-projects"), None, || false),
            Err(FAILED)
        );
    }
}

#[test]
fn output_file_refuses_an_existing_entry_and_a_nonprivate_parent() {
    let directory = Directory::new();
    let path = directory.output();
    fs::write(&path, b"existing").unwrap();
    assert!(Sink::create(&path, directory.uid()).is_err());
    assert_eq!(fs::read(&path).unwrap(), b"existing");
    fs::remove_file(&path).unwrap();
    std::os::unix::fs::symlink("nowhere", &path).unwrap();
    assert!(Sink::create(&path, directory.uid()).is_err());
    fs::set_permissions(&directory.0, Permissions::from_mode(0o750)).unwrap();
    assert!(Sink::create(&directory.0.join("other"), directory.uid()).is_err());
}

#[test]
fn core_arguments_and_diagnostics_follow_the_frozen_interface() {
    let mut nuvo = request("reissue");
    nuvo.label = "nuvo";
    assert_eq!(
        core_arguments(&nuvo),
        [
            "install-credential",
            "reissue",
            "--label",
            "nuvo",
            "--operator",
            "operator",
            "--reason",
            "install.custody_issue",
            "--token-file",
            "/run/cortex/installation.nuvo.token"
        ]
    );
    for operation in ["revoke", "list-projects"] {
        assert_eq!(core_arguments(&request(operation)).len(), 8);
    }

    for (stderr, expected) in [
        (b"operator_invalid\n".as_slice(), OPERATOR_INVALID),
        (b"reason_not_allowed\n".as_slice(), REASON_NOT_ALLOWED),
        (b"output_not_private\n".as_slice(), OUTPUT_NOT_PRIVATE),
        (b"installation_credential_exists\n".as_slice(), EXISTS),
        (b"operator_invalid".as_slice(), RECOVER),
        (b"operator_invalid\nextra diagnostic\n".as_slice(), RECOVER),
        (b"".as_slice(), RECOVER),
    ] {
        assert_eq!(core_result(&nuvo, false, Vec::new(), stderr), Err(expected));
    }
    assert_eq!(core_result(&nuvo, true, Vec::new(), b""), Ok(Vec::new()));
    assert_eq!(
        core_result(&nuvo, true, Vec::new(), b"unexpected\n"),
        Err(RECOVER)
    );
}

const RESERVATION_NAME: &str = "cortex-mint.reservation";

#[test]
fn cli_rc_1_refuses_an_installer_reservation_and_preserves_stale_state() {
    let fixture = Directory::new();
    let runtime = PrivateDirectory::open(&fixture.0, fixture.uid()).unwrap();
    let path = fixture.0.join(RESERVATION_NAME);
    let home = Path::new("/home/cortex-user/cortex-v2");

    let owner = Reservation::acquire(&runtime, fixture.uid(), home).unwrap();
    let record_path = path.join("owner");
    let record = fs::read_to_string(&record_path).unwrap();
    assert!(record.starts_with(&format!("pid={}\nstarted_at=", std::process::id())));
    assert!(record.ends_with("\nhome=/home/cortex-user/cortex-v2\n"));
    assert_eq!(record.lines().count(), 4);
    assert_eq!(fs::metadata(&record_path).unwrap().mode() & 0o7777, 0o600);

    let installer_source = include_str!(concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../deploy/install.sh"
    ));
    let metadata_helpers = installer_source
        .split_once("mint_process_started() {")
        .unwrap()
        .1
        .split_once("mint_runtime_dir() {")
        .unwrap()
        .0;
    let installer_check = format!(
        "set -e\nmint_process_started() {{{metadata_helpers}\nmint_reservation_dir=$1\nmint_reservation_record\nmint_process_started \"$2\""
    );
    let installer = Command::new("/bin/bash")
        .args(["-c", &installer_check, "installer-owner-record-check"])
        .arg(&path)
        .arg(std::process::id().to_string())
        .output()
        .unwrap();
    assert!(installer.status.success());
    let expected = format!(
        "{record}{}\n",
        &record.lines().nth(1).unwrap()["started_at=".len()..]
    );
    assert_eq!(installer.stdout, expected.as_bytes());

    let busy = Reservation::acquire(&runtime, fixture.uid(), home)
        .err()
        .unwrap();
    assert!(busy.starts_with("mint_busy:"));
    assert_eq!(fs::read_to_string(&record_path).unwrap(), record);

    let stale = record.replacen("started_at=", "started_at=00000000T000000Z\nignored=", 1);
    fs::write(&record_path, &stale).unwrap();
    let refused = Reservation::acquire(&runtime, fixture.uid(), home)
        .err()
        .unwrap();
    assert!(refused.starts_with("mint_stale:"));
    assert_eq!(fs::read_to_string(&record_path).unwrap(), stale);
    drop(owner);
    assert!(!path.exists());
}

#[test]
fn cli_rc_1_exactly_one_fake_mint_can_pass_the_shared_reservation() {
    use std::sync::{Arc, Barrier};

    let fixture = Directory::new();
    let barrier = Arc::new(Barrier::new(2));
    let contention = Arc::new(Barrier::new(2));
    let home = Path::new("/home/cortex-user/cortex-v2");
    let result = std::thread::scope(|scope| {
        let attempt = || {
            let runtime = PrivateDirectory::open(&fixture.0, fixture.uid()).unwrap();
            barrier.wait();
            let reservation = Reservation::acquire(&runtime, fixture.uid(), home);
            contention.wait();
            let Ok(_reservation) = reservation else {
                return 0;
            };
            let mut sink = Sink::create(&fixture.output(), fixture.uid()).unwrap();
            let mut fake = Fake::new();
            run_core(&mut fake, &request("issue"), Some(&mut sink), || false).unwrap();
            fake.calls
                .iter()
                .filter(|(operation, _)| operation == "issue")
                .count()
        };
        let first = scope.spawn(attempt);
        attempt() + first.join().unwrap()
    });
    assert_eq!(result, 1);
    assert!(!fixture.0.join(RESERVATION_NAME).exists());
}

#[test]
fn cli_rc_1_signal_child() {
    let Some(path) = cortex_client::env::process_env("CORTEX_H3_TEST_SIGNAL_DIR") else {
        return;
    };
    let path = PathBuf::from(path);
    let uid = fs::metadata(&path).unwrap().uid();
    let runtime = PrivateDirectory::open(&path, uid).unwrap();
    let signals = Signals::arm().unwrap();
    let reservation =
        Reservation::acquire(&runtime, uid, Path::new("/home/cortex-user/cortex-v2")).unwrap();
    fs::write(path.join("ready"), []).unwrap();
    wait_for(|| signals.interrupted());
    drop(reservation);
    assert!(!path.join(RESERVATION_NAME).exists());
}

#[test]
fn cli_rc_1_releases_after_hup_and_term() {
    for signal in ["-HUP", "-TERM"] {
        let fixture = Directory::new();
        let mut child = Command::new(std::env::current_exe().unwrap())
            .args(["cli_rc_1_signal_child", "--nocapture"])
            .env("CORTEX_H3_TEST_SIGNAL_DIR", &fixture.0)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
            .unwrap();
        wait_for(|| fixture.0.join("ready").exists());
        assert!(
            Command::new("/usr/bin/kill")
                .args([signal, &child.id().to_string()])
                .status()
                .unwrap()
                .success()
        );
        assert!(child.wait().unwrap().success());
        assert!(!fixture.0.join(RESERVATION_NAME).exists());
    }
}

fn wait_for(observe: impl Fn() -> bool) {
    use std::time::{Duration, Instant};
    let end = Instant::now() + Duration::from_secs(3);
    while !observe() {
        assert!(Instant::now() < end, "waiting for other process timed out");
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn script(directory: &Path, name: &str, body: &str) -> PathBuf {
    let path = directory.join(name);
    fs::write(&path, format!("#!/bin/sh\nset -eu\n{body}\n")).unwrap();
    fs::set_permissions(&path, Permissions::from_mode(0o700)).unwrap();
    path
}

const HOST_CHILD_DIR: &str = "CORTEX_H3_TEST_HOST_DIR";

fn host_child(fixture: &Directory, actor: &str) -> Command {
    let mut command = Command::new(std::env::current_exe().unwrap());
    command
        .args(["cli_rc_1_host_child", "--nocapture"])
        .env(HOST_CHILD_DIR, &fixture.0)
        .env("CORTEX_H3_TEST_HOST_ACTOR", actor)
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    command
}

fn host_fixture() -> Directory {
    let fixture = Directory::new();
    script(&fixture.0, "loginctl", "echo yes");
    let synthetic = format!("ctx2_{}.{}", UUID_A.replace('-', ""), "A".repeat(43));
    script(
        &fixture.0,
        "podman",
        &format!(
            r#"
case "$3" in
    /usr/bin/rm)
        test -f "$HOME/cortex-mint.reservation/owner"
        if [ -f "$HOME/preclean-125-once" ] && [ ! -f "$HOME/mint-calls" ] && [ ! -f "$HOME/preclean-125-seen" ]; then
            touch "$HOME/preclean-125-seen"
            exit 125
        fi
        if [ -f "$HOME/preclean-known-1" ] && [ ! -f "$HOME/mint-calls" ]; then
            exit 1
        fi
        if [ -f "$HOME/cleanup-125-once" ] && [ -f "$HOME/mint-calls" ] && [ ! -f "$HOME/cleanup-125-seen" ]; then
            touch "$HOME/cleanup-125-seen"
            exit 125
        fi
        if [ -f "$HOME/cleanup-known-1" ] && [ -f "$HOME/mint-calls" ]; then
            exit 1
        fi
        if [ -f "$HOME/stage" ]; then
            if [ -f "$HOME/copy-writer" ]; then
                writer=$(cat "$HOME/copy-writer")
                writer_state=$(awk '{{print $3}}' "/proc/$writer/stat" 2>/dev/null || :)
                case "$writer_state" in
                    Z|X|'') touch "$HOME/writer-ended-before-cleanup" ;;
                esac
            fi
            rm "$HOME/stage"
            touch "$HOME/cleaned-under-reservation"
        fi
        ;;
    /usr/local/bin/cortex-server)
        if [ "$5" = status ]; then
            if [ -f "$HOME/block-status" ]; then
                touch "$HOME/status-started"
                n=0
                while [ -f "$HOME/block-status" ] && [ "$n" -lt 150 ]; do
                    sleep 0.02
                    n=$((n + 1))
                done
            fi
            printf '%s\n' current
        else
            if [ -f "$HOME/core-known-refusal" ]; then
                printf '%s\n' installation_credential_exists >&2
                exit 1
            fi
            printf '%s\n' call >> "$HOME/mint-calls"
            printf '%s' '{synthetic}' > "$HOME/stage"
            n=0
            while [ -f "$HOME/block-mint" ] && [ "$n" -lt 150 ]; do
                sleep 0.02
                n=$((n + 1))
            done
        fi
        ;;
    /usr/bin/dd)
        if [ -f "$HOME/leave-detached-copy-writer" ]; then
            setsid sh -c 'touch "$HOME/copy-detached"; exec sleep 3' &
            echo "$!" > "$HOME/copy-writer"
            n=0
            while [ ! -f "$HOME/copy-detached" ] && [ "$n" -lt 50 ]; do
                sleep 0.01
                n=$((n + 1))
            done
            test -f "$HOME/copy-detached"
            exit 0
        fi
        if [ -f "$HOME/leave-copy-writer" ]; then
            sleep 2.5 &
            echo "$!" > "$HOME/copy-writer"
            exit 0
        fi
        if [ -f "$HOME/block-copy" ]; then
            touch "$HOME/copy-started"
            exec sleep 15
        fi
        cat "$HOME/stage"
        ;;
    *) exit 1 ;;
esac
"#
        ),
    );
    fixture
}

#[test]
fn cli_rc_1_host_child() {
    let Some(directory) = cortex_client::env::process_env(HOST_CHILD_DIR).map(PathBuf::from) else {
        return;
    };
    let actor = cortex_client::env::process_env("CORTEX_H3_TEST_HOST_ACTOR")
        .unwrap()
        .into_string()
        .unwrap();
    let uid = fs::metadata(&directory).unwrap().uid();
    if actor == "abandon" {
        let runtime = PrivateDirectory::open(&directory, uid).unwrap();
        let _reservation =
            Reservation::acquire(&runtime, uid, Path::new("/home/cortex-user/cortex-v2")).unwrap();
        std::process::exit(19);
    }
    let loginctl = directory.join("loginctl");
    let podman = directory.join("podman");
    let host = Host {
        uid,
        expected_runtime: &directory,
        loginctl: loginctl.to_str().unwrap(),
        podman: podman.to_str().unwrap(),
    };
    let env = |name: &str| match name {
        "HOME" | "XDG_RUNTIME_DIR" => Some(directory.clone().into_os_string()),
        _ => None,
    };
    let mut state = State::default();
    let output = directory.join(format!("{actor}.token")).into_os_string();
    let borrowed = actor.contains("inherited");
    let sink = if borrowed {
        fs::write(&output, []).unwrap();
        fs::set_permissions(&output, Permissions::from_mode(0o600)).unwrap();
        Some(Sink::stdout(OpenOptions::new().write(true).open(&output).unwrap()).unwrap())
    } else {
        None
    };
    let result = execute_for_host(
        &request("issue"),
        if borrowed { None } else { Some(&output) },
        &env,
        sink,
        &mut state,
        &host,
    );
    if cortex_client::env::process_env("CORTEX_H3_TEST_PUBLISH_GATE").is_some() {
        wait_for(|| state.signals.as_ref().unwrap().interrupted());
    }
    assert_eq!(state.published, result.is_ok());
    fs::write(
        directory.join(format!("{actor}.result")),
        result.as_ref().map_or_else(|error| *error, String::as_str),
    )
    .unwrap();
    std::process::exit(i32::from(state.finish(u8::from(result.is_err()))));
}

#[test]
fn cli_rc_1_preserves_valid_owner_record_after_owner_exits() {
    let fixture = host_fixture();
    let mut abandoned = host_child(&fixture, "abandon").spawn().unwrap();
    let pid = abandoned.id();
    assert_eq!(abandoned.wait().unwrap().code(), Some(19));
    let owner = fixture.0.join(RESERVATION_NAME).join("owner");
    let saved = fs::read_to_string(&owner).unwrap();
    assert!(saved.starts_with(&format!("pid={pid}\nstarted_at=")));
    assert_eq!(saved.lines().count(), 4);

    assert_eq!(
        host_child(&fixture, "contender").status().unwrap().code(),
        Some(1)
    );
    assert!(
        fs::read_to_string(fixture.0.join("contender.result"))
            .unwrap()
            .starts_with("mint_stale:")
    );
    assert_eq!(fs::read_to_string(&owner).unwrap(), saved);
    assert!(!fixture.0.join("mint-calls").exists());
}

#[test]
fn cli_rc_1_two_processes_call_core_only_once() {
    let fixture = host_fixture();
    let block = fixture.0.join("block-mint");
    fs::write(&block, []).unwrap();
    let mut first = host_child(&fixture, "first").spawn().unwrap();
    wait_for(|| fixture.0.join("stage").exists());
    let second = host_child(&fixture, "second").status().unwrap();
    fs::remove_file(&block).unwrap();
    assert!(first.wait().unwrap().success());
    assert_eq!(second.code(), Some(1));
    assert!(
        fs::read_to_string(fixture.0.join("second.result"))
            .unwrap()
            .starts_with("mint_busy:")
    );
    assert_eq!(
        fs::read_to_string(fixture.0.join("mint-calls")).unwrap(),
        "call\n"
    );
    assert!(fixture.0.join("first.token").exists());
    assert!(!fixture.0.join("second.token").exists());
    assert!(!fixture.0.join(RESERVATION_NAME).exists());
}

#[test]
fn cli_rc_1_cancel_during_copy_cleans_staging_before_releasing() {
    for (signal, code) in [("-HUP", 129), ("-TERM", 143)] {
        let fixture = host_fixture();
        fs::write(fixture.0.join("block-copy"), []).unwrap();
        let mut child = host_child(&fixture, "cancelled").spawn().unwrap();
        wait_for(|| fixture.0.join("copy-started").exists());
        assert!(fixture.0.join(RESERVATION_NAME).exists());
        let start = Instant::now();
        assert!(
            Command::new("/usr/bin/kill")
                .args([signal, &child.id().to_string()])
                .status()
                .unwrap()
                .success()
        );
        assert_eq!(child.wait().unwrap().code(), Some(code));
        assert!(start.elapsed() < Duration::from_secs(3));
        assert!(fixture.0.join("cleaned-under-reservation").exists());
        assert!(!fixture.0.join("stage").exists());
        assert!(!fixture.0.join("cancelled.token").exists());
        assert!(!fixture.0.join(RESERVATION_NAME).exists());
    }
}

#[test]
fn cli_rc_1_cancel_during_unconfirmed_mint_preserves_reservation() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("block-mint"), []).unwrap();
    let mut command = host_child(&fixture, "cancelled");
    let child = command.stderr(Stdio::piped()).spawn().unwrap();
    wait_for(|| fixture.0.join("stage").exists());
    let reservation = fixture.0.join(RESERVATION_NAME);
    let before = fs::symlink_metadata(&reservation).unwrap();
    let owner = fs::read(reservation.join("owner")).unwrap();
    let start = Instant::now();
    assert!(
        Command::new("/usr/bin/kill")
            .args(["-TERM", &child.id().to_string()])
            .status()
            .unwrap()
            .success()
    );
    let output = child.wait_with_output().unwrap();
    assert_eq!(output.status.code(), Some(143));
    assert!(start.elapsed() < Duration::from_secs(3));
    assert!(fixture.0.join("cleaned-under-reservation").exists());
    assert!(!fixture.0.join("stage").exists());
    assert!(!fixture.0.join("cancelled.token").exists());
    assert!(
        reservation.exists(),
        "d4a: lost core transport released reservation"
    );
    assert!(
        String::from_utf8(output.stderr)
            .unwrap()
            .contains("could not confirm container command or staging cleanup")
    );
    let after = fs::symlink_metadata(&reservation).unwrap();
    assert_eq!((after.dev(), after.ino()), (before.dev(), before.ino()));
    assert_eq!(fs::read(reservation.join("owner")).unwrap(), owner);
    assert_eq!(
        host_child(&fixture, "after-cancel")
            .status()
            .unwrap()
            .code(),
        Some(1)
    );
    assert!(
        fs::read_to_string(fixture.0.join("after-cancel.result"))
            .unwrap()
            .starts_with("mint_stale:")
    );
    assert!(!fixture.0.join("after-cancel.token").exists());
    assert_eq!(
        fs::read_to_string(fixture.0.join("mint-calls")).unwrap(),
        "call\n"
    );
}

#[test]
fn cli_rc_1_unconfirmed_cleanup_stays_uncertain_after_successful_retry() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("cleanup-125-once"), []).unwrap();
    let runtime = PrivateDirectory::open(&fixture.0, fixture.uid()).unwrap();
    let reservation = Reservation::acquire(
        &runtime,
        fixture.uid(),
        Path::new("/home/cortex-user/cortex-v2"),
    )
    .unwrap();
    let path = fixture.0.join(RESERVATION_NAME);
    let before = fs::symlink_metadata(&path).unwrap();
    let owner = fs::read(path.join("owner")).unwrap();
    let program = fixture.0.join("podman");
    let mut uncertain = false;
    {
        let mut core = Podman {
            program: program.to_str().unwrap(),
            runtime: fixture.0.clone(),
            home: fixture.0.clone().into_os_string(),
            signals: None,
            uncertain: &mut uncertain,
        };
        core.call(&request("issue")).unwrap();
        assert!(core.remove_file(KOS_FILE, true).is_err());
        assert!(fixture.0.join("cleanup-125-seen").exists());
        assert!(core.remove_file(KOS_FILE, true).is_ok());
    }
    assert!(
        uncertain,
        "a successful retry erased the first uncertain cleanup"
    );
    State {
        reservation: Some(reservation),
        transport_uncertain: uncertain,
        ..Default::default()
    }
    .finish(1);
    let after = fs::symlink_metadata(&path).unwrap();
    assert_eq!((after.dev(), after.ino()), (before.dev(), before.ino()));
    assert_eq!(fs::read(path.join("owner")).unwrap(), owner);
}

#[test]
fn cli_rc_1_unconfirmed_preclean_stays_uncertain_after_later_successes() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("preclean-125-once"), []).unwrap();
    let runtime = PrivateDirectory::open(&fixture.0, fixture.uid()).unwrap();
    let reservation = Reservation::acquire(
        &runtime,
        fixture.uid(),
        Path::new("/home/cortex-user/cortex-v2"),
    )
    .unwrap();
    let path = fixture.0.join(RESERVATION_NAME);
    let before = fs::symlink_metadata(&path).unwrap();
    let owner = fs::read(path.join("owner")).unwrap();
    let program = fixture.0.join("podman");
    let mut uncertain = false;
    {
        let mut core = Podman {
            program: program.to_str().unwrap(),
            runtime: fixture.0.clone(),
            home: fixture.0.clone().into_os_string(),
            signals: None,
            uncertain: &mut uncertain,
        };
        assert!(core.remove_file(KOS_FILE, false).is_err());
        assert!(fixture.0.join("preclean-125-seen").exists());
        core.call(&request("issue")).unwrap();
        assert!(!core.copy_file(KOS_FILE).unwrap().is_empty());
        core.remove_file(KOS_FILE, true).unwrap();
    }
    assert_eq!(
        fs::read_to_string(fixture.0.join("mint-calls")).unwrap(),
        "call\n"
    );
    assert!(
        uncertain,
        "later successful execs erased the pre-clean uncertainty"
    );
    State {
        reservation: Some(reservation),
        transport_uncertain: uncertain,
        ..Default::default()
    }
    .finish(1);
    let after = fs::symlink_metadata(&path).unwrap();
    assert_eq!((after.dev(), after.ino()), (before.dev(), before.ino()));
    assert_eq!(fs::read(path.join("owner")).unwrap(), owner);
}

#[test]
fn cli_rc_1_known_postmint_cleanup_failure_preserves_and_suppresses_publication() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("cleanup-known-1"), []).unwrap();
    let mut command = host_child(&fixture, "known-cleanup-failure");
    let output = command.stderr(Stdio::piped()).output().unwrap();
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        fs::read_to_string(fixture.0.join("known-cleanup-failure.result")).unwrap(),
        RECOVER
    );
    assert_eq!(
        fs::read_to_string(fixture.0.join("mint-calls")).unwrap(),
        "call\n"
    );
    assert!(!fixture.0.join("known-cleanup-failure.token").exists());
    assert!(
        fixture.0.join(RESERVATION_NAME).join("owner").exists(),
        "d4e: known cleanup failure released reservation"
    );
    assert!(
        String::from_utf8(output.stderr)
            .unwrap()
            .contains("could not confirm container command or staging cleanup")
    );
}

#[test]
fn cli_rc_1_known_core_refusal_with_successful_cleanup_releases() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("core-known-refusal"), []).unwrap();
    let mut command = host_child(&fixture, "known-core-refusal");
    let output = command.stderr(Stdio::piped()).output().unwrap();
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        fs::read_to_string(fixture.0.join("known-core-refusal.result")).unwrap(),
        EXISTS
    );
    assert!(!fixture.0.join("mint-calls").exists());
    assert!(!fixture.0.join("known-core-refusal.token").exists());
    assert!(
        !fixture.0.join(RESERVATION_NAME).exists(),
        "d4e: known core refusal retained reservation"
    );
    assert!(
        !String::from_utf8(output.stderr)
            .unwrap()
            .contains("could not confirm container command or staging cleanup")
    );
}

#[test]
fn cli_rc_1_known_preclean_refusal_stops_before_mint_and_releases() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("preclean-known-1"), []).unwrap();
    let mut command = host_child(&fixture, "known-preclean-refusal");
    let output = command.stderr(Stdio::piped()).output().unwrap();
    assert!(
        !fixture.0.join("mint-calls").exists(),
        "d4e: known pre-clean refusal reached mint"
    );
    assert_eq!(output.status.code(), Some(1));
    assert_eq!(
        fs::read_to_string(fixture.0.join("known-preclean-refusal.result")).unwrap(),
        FAILED
    );
    assert!(!fixture.0.join("known-preclean-refusal.token").exists());
    assert!(!fixture.0.join(RESERVATION_NAME).exists());
    assert!(
        !String::from_utf8(output.stderr)
            .unwrap()
            .contains("could not confirm container command or staging cleanup")
    );
}

#[test]
fn publication_signal_child() {
    let Some(root) = cortex_client::env::process_env("CORTEX_H3_PUBLICATION_TEST_DIR") else {
        return;
    };
    let root = PathBuf::from(root);
    let mode = cortex_client::env::process_env("CORTEX_H3_PUBLICATION_TEST_MODE")
        .unwrap()
        .into_string()
        .unwrap();
    let uid = fs::metadata(&root).unwrap().uid();
    let output = root.join("credential");
    let mut state = State {
        signals: Some(Signals::arm().unwrap()),
        ..Default::default()
    };
    let mut sink = match mode.as_str() {
        "created" => Sink::create(&output, uid).unwrap(),
        "inherited" => {
            fs::write(&output, []).unwrap();
            fs::set_permissions(&output, Permissions::from_mode(0o600)).unwrap();
            Sink::stdout(OpenOptions::new().write(true).open(&output).unwrap()).unwrap()
        }
        _ => panic!("unexpected publication test mode"),
    };
    sink.write(b"synthetic-credential").unwrap();
    state.published = true;
    signal_hook::low_level::raise(signal_hook::consts::SIGTERM).unwrap();
    wait_for(|| state.signals.as_ref().unwrap().interrupted());
    let code = state.finish(0);
    fs::write(root.join("exit-code"), code.to_string()).unwrap();
}

#[test]
fn cli_rc_1_reports_success_for_a_credential_published_before_signal() {
    for mode in ["created", "inherited"] {
        let fixture = Directory::new();
        let child = Command::new(std::env::current_exe().unwrap())
            .args(["publication_signal_child", "--nocapture"])
            .env("CORTEX_H3_PUBLICATION_TEST_DIR", &fixture.0)
            .env("CORTEX_H3_PUBLICATION_TEST_MODE", mode)
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .unwrap();
        assert!(child.success(), "{mode}");
        assert_eq!(
            fs::read_to_string(fixture.0.join("exit-code")).unwrap(),
            "0",
            "{mode} published a credential but reported cancellation"
        );
        assert_eq!(
            fs::read(fixture.0.join("credential")).unwrap(),
            b"synthetic-credential",
            "{mode}"
        );
    }
}

#[test]
fn cli_rc_1_signal_on_either_side_of_publication_cutoff() {
    for mode in ["created", "inherited"] {
        let before = host_fixture();
        fs::write(before.0.join("block-status"), []).unwrap();
        let before_actor = format!("before-{mode}");
        let mut child = host_child(&before, &before_actor).spawn().unwrap();
        wait_for(|| before.0.join("status-started").exists());
        assert!(
            Command::new("/usr/bin/kill")
                .args(["-TERM", &child.id().to_string()])
                .status()
                .unwrap()
                .success()
        );
        assert_eq!(child.wait().unwrap().code(), Some(143), "before {mode}");
        let destination = before.0.join(format!("{before_actor}.token"));
        if mode == "inherited" {
            assert!(fs::read(destination).unwrap().is_empty());
        } else {
            assert!(!destination.exists());
        }
        assert!(!before.0.join(RESERVATION_NAME).exists());

        let after = host_fixture();
        let after_actor = format!("after-{mode}");
        let mut command = host_child(&after, &after_actor);
        command.env("CORTEX_H3_TEST_PUBLISH_GATE", &after.0);
        let mut child = command.spawn().unwrap();
        wait_for(|| after.0.join("at-publication").exists());
        assert!(
            Command::new("/usr/bin/kill")
                .args(["-TERM", &child.id().to_string()])
                .status()
                .unwrap()
                .success()
        );
        fs::write(after.0.join("resume-publication"), []).unwrap();
        assert_eq!(child.wait().unwrap().code(), Some(0), "after {mode}");
        assert_eq!(
            fs::read(after.0.join(format!("{after_actor}.token"))).unwrap(),
            Fake::new().token.unwrap()
        );
        assert!(!after.0.join(RESERVATION_NAME).exists());
    }
}

#[test]
fn cli_rc_1_copy_writer_exits_before_staging_cleanup_and_release() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("leave-copy-writer"), []).unwrap();
    let start = Instant::now();
    assert_eq!(
        host_child(&fixture, "orphaned-copy")
            .status()
            .unwrap()
            .code(),
        Some(1)
    );
    assert!(start.elapsed() < Duration::from_secs(2));
    assert!(fixture.0.join("copy-writer").exists());
    assert!(
        fixture.0.join("writer-ended-before-cleanup").exists(),
        "staging cleanup began while the transport writer was still running"
    );
    assert!(fixture.0.join("cleaned-under-reservation").exists());
    assert!(!fixture.0.join("stage").exists());
    assert!(!fixture.0.join("orphaned-copy.token").exists());
    assert!(!fixture.0.join(RESERVATION_NAME).exists());
}

#[test]
fn cli_rc_1_copy_writer_outside_the_owned_group_preserves_reservation() {
    let fixture = host_fixture();
    fs::write(fixture.0.join("leave-detached-copy-writer"), []).unwrap();
    assert_eq!(
        host_child(&fixture, "detached-copy")
            .status()
            .unwrap()
            .code(),
        Some(1)
    );
    assert!(fixture.0.join("copy-detached").exists());
    assert!(fixture.0.join("cleaned-under-reservation").exists());
    assert!(!fixture.0.join("detached-copy.token").exists());
    assert!(
        fixture.0.join(RESERVATION_NAME).join("owner").exists(),
        "d4c: detached transport writer released reservation"
    );
}

#[test]
fn live_runtime_with_lingering_disabled_never_calls_podman() {
    let fixture = Directory::new();
    let loginctl = script(&fixture.0, "loginctl", "echo no");
    let podman = script(&fixture.0, "podman", "touch \"$HOME/podman-called\"");
    let machine = Host {
        uid: fixture.uid(),
        expected_runtime: &fixture.0,
        loginctl: loginctl.to_str().unwrap(),
        podman: podman.to_str().unwrap(),
    };
    let env = |name: &str| match name {
        "HOME" | "XDG_RUNTIME_DIR" => Some(fixture.0.clone().into_os_string()),
        _ => None,
    };
    for operation in ["issue", "reissue", "revoke", "list-projects"] {
        let mut state = State::default();
        let output = fixture.output().into_os_string();
        let output = request(operation).issues().then_some(&output);
        assert_eq!(
            execute_for_host(
                &request(operation),
                output,
                &env,
                None,
                &mut state,
                &machine
            ),
            Err(LINGERING_OFF),
            "{operation}"
        );
        assert!(!fixture.0.join("podman-called").exists(), "{operation}");
        assert!(!fixture.0.join(RESERVATION_NAME).exists(), "{operation}");
    }
}

#[test]
fn cancellation_reaps_a_stalled_transport_with_an_open_output() {
    use std::time::Instant;

    let fixture = Directory::new();
    let sleeper = script(&fixture.0, "transport", "sleep 1.5");
    let mut command = Command::new(sleeper);
    command.process_group(0);
    let start = Instant::now();
    let mut uncertain = false;
    let captured = capture(
        command,
        Some(32),
        32,
        Duration::from_secs(3),
        || start.elapsed() >= Duration::from_millis(100),
        &mut uncertain,
    );
    assert_eq!(captured.unwrap_err().kind(), io::ErrorKind::Interrupted);
    assert!(!uncertain);
    assert!(start.elapsed() < Duration::from_secs(1));
}

#[test]
fn clean_exit_after_initial_would_block_keeps_final_transport_output() {
    let fixture = Directory::new();
    let program = script(
        &fixture.0,
        "late-transport",
        "printf '%s' \"$$\" > \"$HOME/transport-pid\"\nwhile [ ! -f \"$HOME/release-transport\" ]; do sleep 0.01; done\nprintf 'final\\n'",
    );
    let mut command = Command::new(program);
    command.env("HOME", &fixture.0);
    let mut uncertain = false;
    let mut released = false;
    let (status, stdout, stderr) = capture_with_hook(
        command,
        Some(32),
        32,
        Duration::from_secs(3),
        || false,
        &mut uncertain,
        || {
            if released {
                return;
            }
            let pid_file = fixture.0.join("transport-pid");
            wait_for(|| pid_file.exists());
            let pid: u32 = fs::read_to_string(pid_file).unwrap().parse().unwrap();
            fs::write(fixture.0.join("release-transport"), []).unwrap();
            wait_for(|| process_state(pid).is_ok_and(|(exited, _)| exited));
            released = true;
        },
    )
    .unwrap();
    assert!(status.success());
    assert_eq!(stdout, b"final\n");
    assert!(stderr.is_empty());
    assert!(!uncertain);
}

#[test]
fn inventory_output_errors_return_a_fixed_failure() {
    struct BrokenInventoryOutput {
        during_flush: bool,
    }
    impl Write for BrokenInventoryOutput {
        fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
            if self.during_flush {
                return Ok(bytes.len());
            }
            Err(io::Error::other("untrusted write detail"))
        }
        fn flush(&mut self) -> io::Result<()> {
            Err(io::Error::other("untrusted flush detail"))
        }
    }
    let mut fake = Fake::new();
    fake.output = Ok(format!("{UUID_A} example\n").into_bytes());
    let output = crate::registry::Output {
        stdout: run_core(&mut fake, &request("list-projects"), None, || false).unwrap(),
        ..Default::default()
    };
    for during_flush in [false, true] {
        let mut diagnostic = Vec::new();
        let mut sink = BrokenInventoryOutput { during_flush };
        assert_eq!(
            super::super::report(&output, true, &mut sink, &mut diagnostic),
            1
        );
        assert_eq!(
            diagnostic,
            b"cortex: could not write installation project inventory\n"
        );
    }
}

#[test]
fn issue_never_publishes_a_credential_revoked_after_core_issue() {
    let fixture = Directory::new();
    let mut sink = Sink::create(&fixture.output(), fixture.uid()).unwrap();
    let mut fake = Fake::new();
    fake.reissue_status = Ok(CredentialStatus::Revoked);
    let reported = run_core(&mut fake, &request("issue"), Some(&mut sink), || false);
    assert!(
        reported.is_err(),
        "issue claimed success for a revoked credential"
    );
    assert!(fs::read(fixture.output()).unwrap().is_empty());
    drop(sink);
    assert!(!fixture.output().exists());
}

#[test]
fn reissue_refusal_keeps_a_revoked_or_unverified_bearer_out_of_the_host_file() {
    for (status, refusal) in [
        (Ok(CredentialStatus::Revoked), REVOKED_REISSUE),
        (Ok(CredentialStatus::Superseded), SUPERSEDED_REISSUE),
        (Ok(CredentialStatus::Unknown), UNVERIFIED_REISSUE),
        (Err("test-only unrecognized result"), UNVERIFIED_REISSUE),
    ] {
        let directory = Directory::new();
        let path = directory.output();
        let mut sink = Sink::create(&path, directory.uid()).unwrap();
        let mut fake = Fake::new();
        fake.reissue_status = status;

        assert_eq!(
            run_core(&mut fake, &request("reissue"), Some(&mut sink), || false),
            Err(refusal)
        );
        assert_eq!(fake.checked_id, Some(TokenId::parse(UUID_A).unwrap()));
        drop(sink);
        assert!(!path.exists());
    }
}

#[test]
fn reissue_status_protocol_requires_one_exact_line_and_success() {
    assert_eq!(
        status_result(true, b"current\n", b""),
        Ok(CredentialStatus::Current)
    );
    for (success, stdout, stderr) in [
        (false, b"current\n".as_slice(), b"".as_slice()),
        (true, b"current".as_slice(), b"".as_slice()),
        (true, b"current\nother\n".as_slice(), b"".as_slice()),
        (true, b"current\n".as_slice(), b"diagnostic".as_slice()),
    ] {
        assert_eq!(
            status_result(success, stdout, stderr),
            Err(UNVERIFIED_REISSUE)
        );
    }
}
