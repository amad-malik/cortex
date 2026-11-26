//! The same mkdir reservation and owner record that the Linux installer uses.
use std::ffi::OsStr;
use std::fs::{self, DirBuilder, OpenOptions, Permissions};
use std::io::{self, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use cortex_types::{Timestamp, datetime};
use signal_hook::consts::{SIGHUP, SIGINT, SIGTERM};
use signal_hook::{SigId, flag, low_level};

use super::{O_NOFOLLOW, O_NONBLOCK, PrivateDirectory, Result, read_bounded};

const NAME: &str = "cortex-mint.reservation";
const BUSY: &str = "mint_busy: another install or token reissue is running for this user account";
const STALE: &str = "mint_stale: the mint reservation needs checking; nothing was removed";
const MKDIR: &str = "mint_reservation_mkdir: could not create the mint reservation";
const FAILED: &str = "mint_reservation_failed: could not prepare the mint reservation";

pub(super) struct Signals {
    code: Arc<AtomicUsize>,
    handles: Vec<SigId>,
}

impl Signals {
    pub(super) fn arm() -> io::Result<Self> {
        let mut flags = Self {
            code: Arc::new(AtomicUsize::new(0)),
            handles: Vec::new(),
        };
        for signal in [SIGHUP, SIGINT, SIGTERM] {
            flags.handles.push(flag::register_usize(
                signal,
                Arc::clone(&flags.code),
                128 + signal as usize,
            )?);
        }
        Ok(flags)
    }

    pub(super) fn interrupted(&self) -> bool {
        self.code.load(Ordering::Relaxed) != 0
    }

    pub(super) fn exit(&self, fallback: u8) -> u8 {
        let code = self.code.load(Ordering::Relaxed) as u8;
        if code == 0 { fallback } else { code }
    }
}

impl Drop for Signals {
    fn drop(&mut self) {
        for handle in self.handles.drain(..) {
            low_level::unregister(handle);
        }
    }
}

pub(super) struct Reservation {
    directory: PrivateDirectory,
    path: PathBuf,
    // Keep the runtime directory descriptor behind path alive until after release.
    _runtime: PrivateDirectory,
    identity: (u64, u64),
    uid: u32,
    preserve: bool,
}

impl Reservation {
    pub(super) fn acquire(runtime: &PrivateDirectory, uid: u32, home: &Path) -> Result<Self> {
        let parent = PrivateDirectory(runtime.0.try_clone().map_err(|_| FAILED)?);
        let path = parent.entry(OsStr::new(NAME));
        let host = hostname().ok_or(FAILED)?;
        let home = home
            .to_str()
            .filter(|home| valid_home(home))
            .ok_or(FAILED)?;
        let pid = std::process::id();
        let start = start_time(pid).ok_or(FAILED)?;
        let record = format!("pid={pid}\nstarted_at={start}\nhost={host}\nhome={home}\n");
        if record.len() > 512 {
            return Err(FAILED);
        }

        if let Err(error) = DirBuilder::new().mode(0o700).create(&path) {
            return Err(if error.kind() == io::ErrorKind::AlreadyExists {
                if is_busy(&path, uid, &host) {
                    BUSY
                } else {
                    STALE
                }
            } else {
                MKDIR
            });
        }
        let created = path.symlink_metadata().map_err(|_| FAILED)?;
        let identity = (created.dev(), created.ino());
        let directory = match PrivateDirectory::open(&path, uid) {
            Ok(directory) if directory.identity().ok() == Some(identity) => directory,
            _ => {
                if created.is_dir()
                    && created.uid() == uid
                    && path
                        .symlink_metadata()
                        .is_ok_and(|meta| (meta.dev(), meta.ino()) == identity)
                {
                    let _ = fs::remove_dir(&path);
                }
                return Err(FAILED);
            }
        };
        let reservation = Self {
            directory,
            path,
            _runtime: parent,
            identity,
            uid,
            preserve: false,
        };
        let mut file = OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .custom_flags(O_NOFOLLOW)
            .open(reservation.owner())
            .map_err(|_| FAILED)?;
        file.set_permissions(Permissions::from_mode(0o600))
            .map_err(|_| FAILED)?;
        file.write_all(record.as_bytes()).map_err(|_| FAILED)?;
        Ok(reservation)
    }

    fn owner(&self) -> PathBuf {
        self.directory.entry(OsStr::new("owner"))
    }

    pub(super) fn preserve(mut self) {
        self.preserve = true;
        let _ = writeln!(
            io::stderr(),
            "cortex: warning: could not confirm container command or staging cleanup; check the mint reservation before another install"
        );
    }

    fn release(&self) -> io::Result<()> {
        let current = self.path.symlink_metadata()?;
        if !current.is_dir()
            || current.uid() != self.uid
            || current.mode() & 0o7777 != 0o700
            || (current.dev(), current.ino()) != self.identity
        {
            return Err(io::ErrorKind::PermissionDenied.into());
        }
        let owner = self.owner();
        match owner.symlink_metadata() {
            Ok(meta) if private_record(&meta, self.uid) => fs::remove_file(owner)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            _ => return Err(io::ErrorKind::PermissionDenied.into()),
        }
        fs::remove_dir(&self.path)
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        if !self.preserve && self.release().is_err() {
            let _ = writeln!(
                io::stderr(),
                "cortex: warning: the owned mint reservation could not be released; check it before another install"
            );
        }
    }
}

fn is_busy(path: &Path, uid: u32, host: &str) -> bool {
    let record = || -> Option<bool> {
        let directory = PrivateDirectory::open(path, uid).ok()?;
        let file = OpenOptions::new()
            .read(true)
            .custom_flags(O_NOFOLLOW | O_NONBLOCK)
            .open(directory.entry(OsStr::new("owner")))
            .ok()?;
        let metadata = file.metadata().ok()?;
        if !private_record(&metadata, uid) || metadata.nlink() != 1 {
            return None;
        }
        let bytes = read_bounded(file, 512).ok()?;
        let packet = std::str::from_utf8(&bytes).ok()?;
        let mut lines = packet.strip_suffix('\n')?.split('\n');
        let pid_text = lines.next()?.strip_prefix("pid=")?;
        let start = lines.next()?.strip_prefix("started_at=")?;
        let recorded_host = lines.next()?.strip_prefix("host=")?;
        let home = lines.next()?.strip_prefix("home=")?;
        let pid: u32 = pid_text.parse().ok()?;
        if lines.next().is_some()
            || pid == 0
            || pid.to_string() != pid_text
            || !valid_start(start)
            || !valid_host(recorded_host)
            || !valid_home(home)
        {
            return None;
        }
        Some(recorded_host == host && is_alive(pid) && start_time(pid).as_deref() == Some(start))
    };
    record().unwrap_or(false)
}

fn private_record(meta: &fs::Metadata, uid: u32) -> bool {
    meta.is_file() && meta.uid() == uid && meta.mode() & 0o7777 == 0o600
}

fn valid_start(start: &str) -> bool {
    start.len() == 16
        && start.bytes().enumerate().all(|(i, byte)| match i {
            8 => byte == b'T',
            15 => byte == b'Z',
            _ => byte.is_ascii_digit(),
        })
}

fn valid_host(host: &str) -> bool {
    (1..=253).contains(&host.len())
        && host
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'-'))
}

fn valid_home(home: &str) -> bool {
    home.len() > 1
        && home.starts_with('/')
        && home
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'.' | b'_' | b'-' | b'/'))
}

fn hostname() -> Option<String> {
    let host = command_value("/usr/bin/uname", "-n")?;
    valid_host(&host).then_some(host)
}

fn is_alive(pid: u32) -> bool {
    Command::new("/usr/bin/kill")
        .args(["-0", &pid.to_string()])
        .env_clear()
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .status()
        .is_ok_and(|status| status.success())
}

fn start_time(pid: u32) -> Option<String> {
    let process = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let ticks: i64 = process
        .rsplit_once(')')?
        .1
        .split_ascii_whitespace()
        .nth(19)?
        .parse()
        .ok()?;
    let rate: i64 = command_value("/usr/bin/getconf", "CLK_TCK")?.parse().ok()?;
    let boot: i64 = fs::read_to_string("/proc/stat")
        .ok()?
        .lines()
        .find_map(|line| line.strip_prefix("btime "))?
        .parse()
        .ok()?;
    let seconds = boot.checked_add(ticks.checked_div(rate)?)?;
    let at = datetime::format(Timestamp::from_unix_micros(seconds.checked_mul(1_000_000)?));
    let compact = at.replace(['-', ':'], "");
    valid_start(&compact).then_some(compact)
}

fn command_value(program: &str, arg: &str) -> Option<String> {
    let output = Command::new(program)
        .arg(arg)
        .env_clear()
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    if !output.status.success() {
        return None;
    }
    String::from_utf8(output.stdout)
        .ok()
        .map(|value| value.trim_end_matches('\n').to_owned())
}
