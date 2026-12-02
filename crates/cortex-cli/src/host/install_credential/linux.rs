use std::ffi::{OsStr, OsString};
use std::fs::{self, File, OpenOptions, Permissions};
use std::io::{self, Read, Write};
use std::os::fd::{AsRawFd, OwnedFd};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::time::{Duration, Instant};

use cortex_client::env::Lookup;
use cortex_types::{ProjectId, Secret, TokenId};

use super::{
    Core, CredentialStatus, EXISTS, FAILED, LINGERING_OFF, OPERATOR_INVALID, OUTPUT_NOT_PRIVATE,
    REASON_NOT_ALLOWED, RECOVER, Request, Result,
};

// These Linux flags have different bit values on ARM and on x86.
#[cfg(any(target_arch = "arm", target_arch = "aarch64"))]
const O_DIRECTORY: i32 = 0o40000;
#[cfg(any(target_arch = "arm", target_arch = "aarch64"))]
const O_NOFOLLOW: i32 = 0o100000;
#[cfg(not(any(target_arch = "arm", target_arch = "aarch64")))]
const O_DIRECTORY: i32 = 0o200000;
#[cfg(not(any(target_arch = "arm", target_arch = "aarch64")))]
const O_NOFOLLOW: i32 = 0o400000;
const O_NONBLOCK: i32 = 0o4000;
const INVENTORY_LIMIT: usize = 64 * 1024;
const TOKEN_LIMIT: usize = 512;
const PODMAN: &str = "/usr/bin/podman";
const TRANSPORT_TIMEOUT: Duration = Duration::from_secs(30);
const CLEANUP_TIMEOUT: Duration = Duration::from_secs(10);
const POLL_INTERVAL: Duration = Duration::from_millis(10);
const REVOKED_REISSUE: &str = "The credential from this reissue was revoked or invalidated. No credential was written. Run reissue again.";
const SUPERSEDED_REISSUE: &str = "The credential from this reissue was superseded. No credential was written. Run reissue again.";
const UNVERIFIED_REISSUE: &str = "Could not verify the credential from this reissue. No credential was written. Run reissue again.";
const REVOKED_ISSUE: &str = "The credential from this issue was revoked or invalidated. No credential was written. Run reissue.";
const SUPERSEDED_ISSUE: &str =
    "The credential from this issue was superseded. No credential was written. Run reissue.";
const UNVERIFIED_ISSUE: &str =
    "Could not verify the credential from this issue. No credential was written. Run reissue.";
const INTERRUPTED: &str = "installation credential operation interrupted";

mod reservation;
use reservation::{Reservation, Signals};

#[derive(Default)]
pub(super) struct State {
    reservation: Option<Reservation>,
    signals: Option<Signals>,
    transport_uncertain: bool,
    published: bool,
}

impl State {
    pub(super) fn finish(mut self, exit: u8) -> u8 {
        match self.reservation.take() {
            Some(reservation) if self.transport_uncertain => reservation.preserve(),
            reservation => drop(reservation),
        }
        if self.published {
            exit
        } else {
            self.signals
                .as_ref()
                .map_or(exit, |signals| signals.exit(exit))
        }
    }
}

pub(super) fn execute(
    request: &Request<'_>,
    output_file: Option<&OsString>,
    env: Lookup<'_>,
    stdout: Option<File>,
    state: &mut State,
) -> Result<String> {
    let sink = if request.issues() && output_file.is_none() {
        Some(Sink::stdout(stdout.ok_or(OUTPUT_NOT_PRIVATE)?)?)
    } else {
        None
    };
    // Match the effective UID source used by the other Linux host operations.
    let uid = fs::metadata("/proc/self").map_err(|_| LINGERING_OFF)?.uid();
    if uid == 0 {
        return Err(LINGERING_OFF);
    }
    let expected_runtime = PathBuf::from(format!("/run/user/{uid}"));
    let host = Host {
        uid,
        expected_runtime: &expected_runtime,
        loginctl: "/usr/bin/loginctl",
        podman: PODMAN,
    };
    execute_for_host(request, output_file, env, sink, state, &host)
}

struct Host<'a> {
    uid: u32,
    expected_runtime: &'a Path,
    loginctl: &'a str,
    podman: &'a str,
}

fn execute_for_host(
    request: &Request<'_>,
    output_file: Option<&OsString>,
    env: Lookup<'_>,
    mut sink: Option<Sink>,
    state: &mut State,
    host: &Host<'_>,
) -> Result<String> {
    let uid = host.uid;
    let runtime = env("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .ok_or(LINGERING_OFF)?;
    if runtime != host.expected_runtime {
        return Err(LINGERING_OFF);
    }
    let runtime_dir = PrivateDirectory::open(&runtime, uid).map_err(|_| LINGERING_OFF)?;
    if !lingering_enabled(host.loginctl, uid) {
        return Err(LINGERING_OFF);
    }
    let home = env("HOME")
        .filter(|path| Path::new(path).is_absolute())
        .ok_or(FAILED)?;
    if request.issues() {
        state.signals = Some(Signals::arm().map_err(|_| FAILED)?);
        state.reservation = Some(Reservation::acquire(
            &runtime_dir,
            uid,
            &Path::new(&home).join("cortex-v2"),
        )?);
    }
    let mut core = Podman {
        program: host.podman,
        runtime,
        home,
        signals: state.signals.as_ref(),
        uncertain: &mut state.transport_uncertain,
    };
    let interrupted = || state.signals.as_ref().is_some_and(Signals::interrupted);
    if interrupted() {
        return Err(INTERRUPTED);
    }
    if let Some(path) = output_file {
        sink = Some(Sink::create(Path::new(path), uid).map_err(|_| OUTPUT_NOT_PRIVATE)?);
    }
    let result = run_core(&mut core, request, sink.as_mut(), interrupted);
    // The last interrupted() check in run_core is the cancellation cutoff.
    // Once publication starts, a successful complete write wins over a later
    // signal for both a new file and borrowed regular-file stdout.
    // A failed write still reports failure and retains no published result.
    state.published = request.issues() && result.is_ok();
    result
}

fn lingering_enabled(program: &str, uid: u32) -> bool {
    let mut command = Command::new(program);
    command
        .args(["show-user", &uid.to_string(), "-p", "Linger", "--value"])
        .env_clear()
        .stdin(Stdio::null());
    capture(
        command,
        Some(4),
        128,
        Duration::from_secs(5),
        || false,
        &mut false,
    )
    .is_ok_and(|(status, stdout, stderr)| {
        status.success() && stdout == b"yes\n" && stderr.is_empty()
    })
}

fn run_core(
    core: &mut impl Core,
    request: &Request<'_>,
    sink: Option<&mut Sink>,
    interrupted: impl Fn() -> bool,
) -> Result<String> {
    if request.lists() {
        return inventory(core.call(request)?);
    }
    if !request.issues() {
        core.call(request)?;
        return Ok(String::new());
    }

    let sink = sink.ok_or(OUTPUT_NOT_PRIVATE)?;
    let path = request.token_file();
    if interrupted() {
        return Err(INTERRUPTED);
    }
    core.remove_file(path, false).map_err(|_| FAILED)?;
    if interrupted() {
        return Err(INTERRUPTED);
    }
    let result = core.call(request).and_then(|_| {
        if interrupted() {
            Err(RECOVER)
        } else {
            core.copy_file(path)
        }
    });
    let cleanup = core.remove_file(path, true).map_err(|_| RECOVER);
    let secret = result.and_then(token);
    cleanup?;
    if interrupted() {
        return Err(RECOVER);
    }
    let secret = secret?;
    let (revoked, superseded, unverified) = if request.operation == "reissue" {
        (REVOKED_REISSUE, SUPERSEDED_REISSUE, UNVERIFIED_REISSUE)
    } else {
        (REVOKED_ISSUE, SUPERSEDED_ISSUE, UNVERIFIED_ISSUE)
    };
    let id = token_id(&secret).ok_or(unverified)?;
    match core
        .credential_status(request.label, id)
        .map_err(|_| unverified)?
    {
        CredentialStatus::Current => {}
        CredentialStatus::Revoked => return Err(revoked),
        CredentialStatus::Superseded => return Err(superseded),
        CredentialStatus::Unknown => return Err(unverified),
    }
    // This is the authoritative cancellation cutoff. After it returns false,
    // writing to borrowed stdout cannot be rolled back, and even a new file
    // has entered the same publication step. A complete write reports success.
    if interrupted() {
        return Err(RECOVER);
    }
    sink.write(secret.expose().as_bytes())
        .map_err(|_| RECOVER)?;
    Ok(String::new())
}

fn token(mut bytes: Vec<u8>) -> Result<Secret> {
    if valid_token(&bytes) {
        // The grammar is ASCII, so Rust can move the allocation into the zeroizing Secret.
        return String::from_utf8(bytes)
            .map(Secret::new)
            .map_err(|_| RECOVER);
    }
    bytes.fill(0);
    std::hint::black_box(bytes.as_slice());
    Err(RECOVER)
}

fn token_id(token: &Secret) -> Option<TokenId> {
    let text = token.expose();
    // The copied file was already validated as ASCII with exactly 32 hex digits for its ID.
    let id = format!(
        "{}-{}-{}-{}-{}",
        &text[5..13],
        &text[13..17],
        &text[17..21],
        &text[21..25],
        &text[25..37]
    );
    TokenId::parse(&id).ok()
}

fn valid_token(bytes: &[u8]) -> bool {
    bytes.len() == 81
        && bytes.starts_with(b"ctx2_")
        && bytes[5..37]
            .iter()
            .all(|byte| byte.is_ascii_digit() || (b'a'..=b'f').contains(byte))
        && bytes[37] == b'.'
        && bytes[38..]
            .iter()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
}

fn inventory(bytes: Vec<u8>) -> Result<String> {
    let inventory = String::from_utf8(bytes).map_err(|_| FAILED)?;
    if !inventory.is_empty() && !inventory.ends_with('\n') {
        return Err(FAILED);
    }
    let mut previous = None;
    for line in inventory.split_terminator('\n') {
        let (id, name) = line.split_once(' ').ok_or(FAILED)?;
        let id = ProjectId::parse(id).map_err(|_| FAILED)?;
        if previous.is_some_and(|previous| previous >= id)
            || !(1..=32).contains(&name.len())
            || !name.as_bytes()[0].is_ascii_lowercase()
            || !name
                .bytes()
                .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
        {
            return Err(FAILED);
        }
        previous = Some(id);
    }
    Ok(inventory)
}

struct PrivateDirectory(File);

impl PrivateDirectory {
    fn open(path: &Path, uid: u32) -> io::Result<Self> {
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(O_DIRECTORY | O_NOFOLLOW)
            .open(path)?;
        let meta = file.metadata()?;
        if meta.uid() != uid || meta.mode() & 0o7777 != 0o700 {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        Ok(Self(file))
    }

    fn entry(&self, name: &OsStr) -> PathBuf {
        // Linux's descriptor path keeps subsequent entry operations in the verified directory.
        PathBuf::from(format!("/proc/self/fd/{}", self.0.as_raw_fd())).join(name)
    }

    fn identity(&self) -> io::Result<(u64, u64)> {
        let metadata = self.0.metadata()?;
        Ok((metadata.dev(), metadata.ino()))
    }
}

struct Sink {
    file: File,
    new_file: Option<(PrivateDirectory, PathBuf)>,
}

impl Sink {
    fn stdout(mut file: File) -> Result<Self> {
        let meta = file.metadata().map_err(|_| OUTPUT_NOT_PRIVATE)?;
        if !meta.is_file() || meta.mode() & 0o077 != 0 || !matches!(file.write(&[]), Ok(0)) {
            return Err(OUTPUT_NOT_PRIVATE);
        }
        Ok(Self {
            file,
            new_file: None,
        })
    }

    fn create(path: &Path, uid: u32) -> io::Result<Self> {
        let name = path.file_name().ok_or(io::ErrorKind::InvalidInput)?;
        let last = path
            .as_os_str()
            .as_bytes()
            .rsplit(|byte| *byte == b'/')
            .next();
        if last != Some(name.as_bytes()) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let parent = path
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        let directory = PrivateDirectory::open(parent, uid)?;
        let entry = directory.entry(name);
        let file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(O_NOFOLLOW)
            .open(&entry)?;
        let sink = Self {
            file,
            new_file: Some((directory, entry)),
        };
        sink.file.set_permissions(Permissions::from_mode(0o600))?;
        Ok(sink)
    }

    fn write(&mut self, bytes: &[u8]) -> io::Result<()> {
        #[cfg(test)]
        if let Some(root) = cortex_client::env::process_env("CORTEX_H3_TEST_PUBLISH_GATE") {
            let root = PathBuf::from(root);
            fs::write(root.join("at-publication"), [])?;
            let deadline = Instant::now() + Duration::from_secs(3);
            while !root.join("resume-publication").exists() {
                if Instant::now() >= deadline {
                    return Err(io::ErrorKind::TimedOut.into());
                }
                std::thread::sleep(POLL_INTERVAL);
            }
        }
        self.file.write_all(bytes)?;
        if self.new_file.is_some() {
            self.file.sync_all()?;
        }
        self.new_file = None;
        Ok(())
    }
}

impl Drop for Sink {
    fn drop(&mut self) {
        if let Some((_, path)) = &self.new_file
            && let (Ok(metadata), Ok(entry)) = (self.file.metadata(), path.symlink_metadata())
            && (metadata.dev(), metadata.ino()) == (entry.dev(), entry.ino())
        {
            let _ = fs::remove_file(path);
        }
    }
}

struct Podman<'a> {
    program: &'a str,
    runtime: PathBuf,
    home: OsString,
    signals: Option<&'a Signals>,
    uncertain: &'a mut bool,
}

impl Podman<'_> {
    fn exec(&self, binary: &str) -> Command {
        let mut child = Command::new(self.program);
        child
            .args(["exec", "cv2-s5-server", binary])
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .env("HOME", &self.home)
            .env("XDG_RUNTIME_DIR", &self.runtime)
            .stdin(Stdio::null());
        child
    }
}

impl Core for Podman<'_> {
    fn remove_file(&mut self, path: &str, cleanup: bool) -> Result<()> {
        let mut command = self.exec("/usr/bin/rm");
        command.args(["-f", "--", path]);
        match capture(
            command,
            None,
            0,
            CLEANUP_TIMEOUT,
            || !cleanup && self.signals.is_some_and(Signals::interrupted),
            self.uncertain,
        ) {
            Ok((status, _, _)) if status.success() => Ok(()),
            Ok((status, _, _)) if !cleanup && status.code() == Some(1) => Err(FAILED),
            _ => {
                *self.uncertain = true;
                Err(FAILED)
            }
        }
    }

    fn call(&mut self, request: &Request<'_>) -> Result<Vec<u8>> {
        let mut child = self.exec("/usr/local/bin/cortex-server");
        child.args(core_arguments(request));
        let limit = request.lists().then_some(INVENTORY_LIMIT);
        let result = capture(
            child,
            limit,
            128,
            TRANSPORT_TIMEOUT,
            || self.signals.is_some_and(Signals::interrupted),
            self.uncertain,
        );
        // Losing the Podman client leaves completion of a mutating exec unproven.
        if request.issues()
            && !result
                .as_ref()
                .is_ok_and(|(status, _, _)| matches!(status.code(), Some(0 | 1)))
        {
            *self.uncertain = true;
        }
        let (status, stdout, stderr) =
            result.map_err(|_| if request.issues() { RECOVER } else { FAILED })?;
        core_result(request, status.success(), stdout, &stderr)
    }

    fn copy_file(&mut self, path: &str) -> Result<Vec<u8>> {
        let mut child = self.exec("/usr/bin/dd");
        child.args([
            format!("if={path}").as_str(),
            "iflag=nofollow,nonblock,fullblock",
            "bs=512",
            "count=1",
            "status=none",
        ]);
        let (status, bytes, _) = capture(
            child,
            Some(TOKEN_LIMIT),
            0,
            TRANSPORT_TIMEOUT,
            || self.signals.is_some_and(Signals::interrupted),
            self.uncertain,
        )
        .map_err(|_| RECOVER)?;
        if status.success() {
            Ok(bytes)
        } else {
            Err(RECOVER)
        }
    }

    fn credential_status(&mut self, label: &str, token_id: TokenId) -> Result<CredentialStatus> {
        let mut child = self.exec("/usr/local/bin/cortex-server");
        child.args([
            "install-credential",
            "status",
            "--label",
            label,
            "--token-id",
        ]);
        child.arg(token_id.to_string());
        let (status, stdout, stderr) = capture(
            child,
            Some(32),
            32,
            TRANSPORT_TIMEOUT,
            || self.signals.is_some_and(Signals::interrupted),
            self.uncertain,
        )
        .map_err(|_| FAILED)?;
        status_result(status.success(), &stdout, &stderr)
    }
}

fn core_arguments<'a>(request: &'a Request<'_>) -> Vec<&'a str> {
    let mut args = vec![
        super::COMMAND,
        request.operation,
        "--label",
        request.label,
        "--operator",
        request.operator,
        "--reason",
        request.reason,
    ];
    if request.issues() {
        args.extend(["--token-file", request.token_file()]);
    }
    args
}

fn core_result(
    request: &Request<'_>,
    success: bool,
    stdout: Vec<u8>,
    stderr: &[u8],
) -> Result<Vec<u8>> {
    if success && stderr.is_empty() {
        return Ok(stdout);
    }
    if !success {
        match stderr {
            b"installation_credential_exists\n" => return Err(EXISTS),
            b"operator_invalid\n" => return Err(OPERATOR_INVALID),
            b"reason_not_allowed\n" => return Err(REASON_NOT_ALLOWED),
            b"output_not_private\n" => return Err(OUTPUT_NOT_PRIVATE),
            _ => {}
        }
    }
    Err(if request.issues() { RECOVER } else { FAILED })
}

fn status_result(success: bool, stdout: &[u8], stderr: &[u8]) -> Result<CredentialStatus> {
    if !success || !stderr.is_empty() {
        return Err(UNVERIFIED_REISSUE);
    }
    match stdout {
        b"current\n" => Ok(CredentialStatus::Current),
        b"revoked\n" => Ok(CredentialStatus::Revoked),
        b"superseded\n" => Ok(CredentialStatus::Superseded),
        b"unknown\n" => Ok(CredentialStatus::Unknown),
        _ => Err(UNVERIFIED_REISSUE),
    }
}

fn capture(
    command: Command,
    stdout_limit: Option<usize>,
    stderr_limit: usize,
    timeout: Duration,
    interrupted: impl Fn() -> bool,
    uncertain: &mut bool,
) -> io::Result<(ExitStatus, Vec<u8>, Vec<u8>)> {
    capture_with_hook(
        command,
        stdout_limit,
        stderr_limit,
        timeout,
        interrupted,
        uncertain,
        || {},
    )
}

fn capture_with_hook(
    mut command: Command,
    stdout_limit: Option<usize>,
    stderr_limit: usize,
    timeout: Duration,
    interrupted: impl Fn() -> bool,
    uncertain: &mut bool,
    mut after_drain: impl FnMut(),
) -> io::Result<(ExitStatus, Vec<u8>, Vec<u8>)> {
    if interrupted() {
        return Err(io::ErrorKind::Interrupted.into());
    }
    let (mut stdout, child_stdout) = Captured::new(stdout_limit)?;
    let (mut stderr, child_stderr) = Captured::new((stderr_limit > 0).then_some(stderr_limit))?;
    let mut child = command
        .process_group(0)
        .stdout(child_stdout)
        .stderr(child_stderr)
        .spawn()?;
    drop(command);
    let deadline = Instant::now() + timeout;
    let error = loop {
        if interrupted() {
            break io::ErrorKind::Interrupted.into();
        }
        if Instant::now() >= deadline {
            break io::ErrorKind::TimedOut.into();
        }
        if let Err(error) = stdout.drain().and_then(|()| stderr.drain()) {
            break error;
        }
        after_drain();
        // An unreaped leader keeps its PID reserved. If a writer survives it,
        // observe the leader's exit without giving up ownership of the group.
        if stdout.reader.is_none() && stderr.reader.is_none() {
            match child.try_wait() {
                Ok(Some(status)) => return Ok((status, stdout.bytes, stderr.bytes)),
                Ok(None) => {}
                Err(error) => {
                    *uncertain = true;
                    return Err(error);
                }
            }
        } else {
            match leader_exited(child.id()) {
                Ok(false) => {}
                Ok(true) => {
                    // The leader can finish its last write between the first
                    // nonblocking drain and this exit observation. Drain again
                    // while the unreaped leader still owns the process group.
                    if let Err(error) = stdout.drain().and_then(|()| stderr.drain()) {
                        break error;
                    }
                    if stdout.reader.is_none() && stderr.reader.is_none() {
                        match child.try_wait() {
                            Ok(Some(status)) => {
                                return Ok((status, stdout.bytes, stderr.bytes));
                            }
                            Ok(None) => {}
                            Err(error) => {
                                *uncertain = true;
                                return Err(error);
                            }
                        }
                    } else {
                        break io::Error::other("transport left child output open");
                    }
                }
                Err(error) => break error,
            }
        }
        std::thread::sleep(POLL_INTERVAL);
    };
    if let Err(cleanup_error) = stop_transport(&mut child, &mut stdout, &mut stderr) {
        *uncertain = true;
        return Err(cleanup_error);
    }
    Err(error)
}

fn stop_transport(
    child: &mut Child,
    stdout: &mut Captured,
    stderr: &mut Captured,
) -> io::Result<()> {
    // Keep the group leader unreaped until after signalling its group.
    let group = format!("-{}", child.id());
    let signalled = Command::new("/usr/bin/kill")
        .args(["-KILL", "--", &group])
        .env_clear()
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success());
    if !signalled {
        let _ = child.kill();
    }
    let deadline = Instant::now() + Duration::from_secs(1);
    let verified = wait_for_transport_stop(child.id(), stdout, stderr, deadline);
    // This is the first reap attempt on this path, after all group signals.
    let status = child.try_wait()?;
    verified?;
    status.ok_or_else(|| io::Error::other("transport could not be reaped"))?;
    Ok(())
}

fn wait_for_transport_stop(
    leader: u32,
    stdout: &mut Captured,
    stderr: &mut Captured,
    deadline: Instant,
) -> io::Result<()> {
    loop {
        stdout.discard()?;
        stderr.discard()?;
        if stdout.reader.is_none()
            && stderr.reader.is_none()
            && leader_exited(leader)?
            && transport_group_empty(leader, deadline)?
        {
            return Ok(());
        }
        if Instant::now() >= deadline {
            return Err(io::Error::other("transport teardown could not be verified"));
        }
        std::thread::sleep(POLL_INTERVAL);
    }
}

fn process_state(pid: u32) -> io::Result<(bool, u32)> {
    let stat = fs::read(format!("/proc/{pid}/stat"))?;
    let invalid = || {
        io::Error::new(
            io::ErrorKind::InvalidData,
            "invalid transport process record",
        )
    };
    // comm can include spaces and parentheses. State, parent and group follow it.
    let end = stat
        .iter()
        .rposition(|&byte| byte == b')')
        .ok_or_else(invalid)?;
    let fields = stat.get(end + 2..).ok_or_else(invalid)?;
    let mut fields = fields.split(|&byte| byte == b' ');
    let Some([state]) = fields.next() else {
        return Err(invalid());
    };
    let group = fields
        .nth(1)
        .and_then(|group| std::str::from_utf8(group).ok())
        .and_then(|group| group.parse().ok())
        .ok_or_else(invalid)?;
    Ok((matches!(state, b'Z' | b'X'), group))
}

fn leader_exited(leader: u32) -> io::Result<bool> {
    let (exited, group) = process_state(leader)?;
    if group != leader {
        return Err(io::Error::other("transport leader left its group"));
    }
    Ok(exited)
}

fn transport_group_empty(leader: u32, deadline: Instant) -> io::Result<bool> {
    for entry in fs::read_dir("/proc")? {
        if Instant::now() >= deadline {
            return Err(io::ErrorKind::TimedOut.into());
        }
        let name = entry?.file_name();
        let Some(pid) = name.to_str().and_then(|name| name.parse::<u32>().ok()) else {
            continue;
        };
        match process_state(pid) {
            Ok((false, group)) if group == leader => return Ok(false),
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
    }
    Ok(true)
}

struct Captured {
    reader: Option<UnixStream>,
    bytes: Vec<u8>,
    limit: usize,
}

impl Captured {
    fn new(limit: Option<usize>) -> io::Result<(Self, Stdio)> {
        let (reader, stdio) = if limit.is_some() {
            let (reader, writer) = UnixStream::pair()?;
            reader.set_nonblocking(true)?;
            (Some(reader), Stdio::from(OwnedFd::from(writer)))
        } else {
            (None, Stdio::null())
        };
        Ok((
            Self {
                reader,
                bytes: Vec::new(),
                limit: limit.unwrap_or(0),
            },
            stdio,
        ))
    }

    fn drain(&mut self) -> io::Result<()> {
        let Some(reader) = &mut self.reader else {
            return Ok(());
        };
        let mut buffer = [0; 4096];
        loop {
            let remaining = (self.limit + 1 - self.bytes.len()).min(buffer.len());
            match reader.read(&mut buffer[..remaining]) {
                Ok(0) => {
                    self.reader = None;
                    return Ok(());
                }
                Ok(count) => self.bytes.extend_from_slice(&buffer[..count]),
                Err(error)
                    if matches!(
                        error.kind(),
                        io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                    ) =>
                {
                    return Ok(());
                }
                Err(error) => return Err(error),
            }
            if self.bytes.len() > self.limit {
                return Err(io::ErrorKind::InvalidData.into());
            }
        }
    }

    fn discard(&mut self) -> io::Result<()> {
        let Some(reader) = &mut self.reader else {
            return Ok(());
        };
        match reader.read(&mut [0; 4096]) {
            Ok(0) => self.reader = None,
            Ok(_) => {}
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                ) => {}
            Err(error) => return Err(error),
        }
        Ok(())
    }
}

fn read_bounded(pipe: impl Read, limit: usize) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    pipe.take(limit as u64 + 1).read_to_end(&mut bytes)?;
    if bytes.len() > limit {
        return Err(io::ErrorKind::InvalidData.into());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests;
