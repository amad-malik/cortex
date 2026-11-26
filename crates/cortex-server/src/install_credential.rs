//! The local installation-credential command. The host and installers are its callers.
use std::ffi::{OsStr, OsString};
use std::fmt::Write as _;
use std::fs::{self, File, OpenOptions};
use std::io::{self, ErrorKind, Write as _};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::sync::Arc;

use cortex_config::Env;
use cortex_db::DbPool;
use cortex_module::installation::{
    AttributedActor, Attribution, LocalOperation as Operation, Reason,
};
use cortex_types::{InstallationLabel, ProjectId, SystemClock};
use mod_audit::installation::{LocalRefusal, LocalRefusalCode};

use crate::assembly::{assemble, db_config};
use crate::cli::{DEFAULT_CONFIG, EXIT_FAILURE, EXIT_OK};
use crate::tokenfile;

mod store;
use store::Effect;

const MAX_INVENTORY_BYTES: usize = 65_536;
const MAX_INVENTORY_ROWS: i64 = (MAX_INVENTORY_BYTES / 39 + 1) as i64;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Failure {
    Exists,
    OutputNotPrivate,
    OperatorInvalid,
    ReasonNotAllowed,
    Operational,
}

impl Failure {
    fn name(self) -> Option<&'static str> {
        match self {
            Self::Exists => Some("installation_credential_exists"),
            Self::OutputNotPrivate => Some("output_not_private"),
            Self::OperatorInvalid => Some("operator_invalid"),
            Self::ReasonNotAllowed => Some("reason_not_allowed"),
            Self::Operational => None,
        }
    }
}

#[derive(Debug)]
struct Request {
    operation: Operation,
    label: InstallationLabel,
    attribution: Attribution,
}

fn operation(value: &OsStr) -> Option<Operation> {
    match value.to_str()? {
        "issue" => Some(Operation::Issue),
        "reissue" => Some(Operation::Reissue),
        "revoke" => Some(Operation::Revoke),
        "list-projects" => Some(Operation::ListProjects),
        _ => None,
    }
}

#[derive(Default)]
struct Fields<'a> {
    label: Option<&'a OsStr>,
    operator: Option<&'a OsStr>,
    reason: Option<&'a OsStr>,
    token_file: Option<&'a OsStr>,
}

fn flags(rest: &[OsString]) -> Result<Fields<'_>, Failure> {
    let mut fields = Fields::default();
    let (pairs, remainder) = rest.as_chunks::<2>();
    if !remainder.is_empty() {
        return Err(Failure::Operational);
    }
    for [name, value] in pairs {
        let field = match name.to_str() {
            Some("--label") => &mut fields.label,
            Some("--operator") => &mut fields.operator,
            Some("--reason") => &mut fields.reason,
            Some("--token-file") => &mut fields.token_file,
            _ => return Err(Failure::Operational),
        };
        if field.replace(value.as_os_str()).is_some() {
            return Err(Failure::Operational);
        }
    }
    Ok(fields)
}

fn known_label(value: &OsStr) -> Option<InstallationLabel> {
    InstallationLabel::parse(value.to_str()?).ok()
}

fn local_operator(value: &OsStr) -> Option<&str> {
    let id = value.to_str()?;
    (id != "root"
        && (1..=64).contains(&id.len())
        && id
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'_' | b'-')))
    .then_some(id)
}

fn parse(
    args: &[OsString],
    contains_secret: impl FnOnce(&str) -> bool,
) -> Result<Request, Failure> {
    let (name, rest) = args.split_first().ok_or(Failure::Operational)?;
    let operation = operation(name).ok_or(Failure::Operational)?;
    let fields = flags(rest)?;
    let label = fields
        .label
        .and_then(known_label)
        .ok_or(Failure::Operational)?;
    let operator = fields.operator.ok_or(Failure::Operational)?;
    let reason = fields.reason.ok_or(Failure::Operational)?;
    let operator = local_operator(operator).ok_or(Failure::OperatorInvalid)?;
    let reason = reason.to_str().ok_or(Failure::ReasonNotAllowed)?;
    let actor = format!("person:{operator}");
    let attribution = Attribution::parse(&actor, reason, contains_secret)
        .map_err(|_| Failure::ReasonNotAllowed)?;
    if let Some(path) = fields.token_file
        && (!operation.mints() || path != tokenfile::installation_path(label).as_os_str())
    {
        return Err(Failure::OutputNotPrivate);
    }
    Ok(Request {
        operation,
        label,
        attribution,
    })
}

struct RuntimeDirectory(File);

impl RuntimeDirectory {
    fn open(path: &Path, uid: u32) -> Result<Self, Failure> {
        let directory = OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_DIRECTORY | libc::O_NOFOLLOW)
            .open(path)
            .map_err(|_| Failure::OutputNotPrivate)?;
        let meta = directory
            .metadata()
            .map_err(|_| Failure::OutputNotPrivate)?;
        if !meta.is_dir() || meta.uid() != uid || meta.mode() & 0o7777 != 0o700 {
            return Err(Failure::OutputNotPrivate);
        }
        Ok(Self(directory))
    }

    // The fd remains owned by self until the output has been written. Resolve names inside
    // that directory even if its original pathname was renamed after preflight.
    fn child(&self, name: impl AsRef<Path>) -> PathBuf {
        PathBuf::from(format!("/proc/self/fd/{}", self.0.as_raw_fd())).join(name)
    }

    fn token_path(&self, label: InstallationLabel) -> PathBuf {
        let path = tokenfile::installation_path(label);
        self.child(path.file_name().expect("fixed installation token filename"))
    }

    fn require_absent(&self, label: InstallationLabel) -> Result<(), Failure> {
        match fs::symlink_metadata(self.token_path(label)) {
            Err(error) if error.kind() == ErrorKind::NotFound => Ok(()),
            _ => Err(Failure::OutputNotPrivate),
        }
    }

    fn lock_output(&self, label: InstallationLabel, uid: u32) -> Result<File, Failure> {
        let path = self.child(format!(".installation.{}.lock", label.as_str()));
        let options = || {
            let mut options = OpenOptions::new();
            options
                .read(true)
                .write(true)
                .mode(0o600)
                .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
            options
        };
        let file = match options().create_new(true).open(&path) {
            Ok(file) => {
                file.set_permissions(fs::Permissions::from_mode(0o600))
                    .map_err(|_| Failure::Operational)?;
                file
            }
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {
                options().open(&path).map_err(|_| Failure::Operational)?
            }
            Err(_) => return Err(Failure::Operational),
        };
        let metadata = file.metadata().map_err(|_| Failure::Operational)?;
        if !metadata.is_file()
            || metadata.uid() != uid
            || metadata.nlink() != 1
            || metadata.mode() & 0o7777 != 0o600
        {
            return Err(Failure::Operational);
        }
        // Keep the label's output slot locked through commit and the subsequent file write.
        file.try_lock().map_err(|_| Failure::Operational)?;
        Ok(file)
    }
}

fn format_inventory(
    rows: impl IntoIterator<Item = (String, Option<String>)>,
) -> Result<String, Failure> {
    let mut output = String::new();
    let mut previous = None;
    for (id, name) in rows {
        let id = ProjectId::parse(&id).map_err(|_| Failure::Operational)?;
        let name = name.ok_or(Failure::Operational)?;
        if !(1..=32).contains(&name.len())
            || !name.as_bytes()[0].is_ascii_lowercase()
            || !name
                .bytes()
                .all(|byte| byte.is_ascii_lowercase() || byte.is_ascii_digit() || byte == b'-')
            || previous.is_some_and(|previous| previous >= id)
            || output.len() + 38 + name.len() > MAX_INVENTORY_BYTES
        {
            return Err(Failure::Operational);
        }
        writeln!(output, "{id} {name}").map_err(|_| Failure::Operational)?;
        previous = Some(id);
    }
    Ok(output)
}

fn finish(
    effect: Effect,
    directory: Option<&RuntimeDirectory>,
    label: InstallationLabel,
) -> Result<String, Failure> {
    match effect {
        Effect::None => Ok(String::new()),
        Effect::Inventory(lines) => Ok(lines),
        Effect::Token(secret) => {
            let directory = directory.ok_or(Failure::Operational)?;
            tokenfile::write_fresh_with(
                &directory.token_path(label),
                secret.expose().as_bytes(),
                |file, bytes| {
                    file.set_permissions(fs::Permissions::from_mode(0o600))?;
                    file.write_all(bytes)?;
                    file.sync_all()
                },
            )
            .map_err(|_| Failure::Operational)?;
            Ok(String::new())
        }
    }
}

fn contains_credential_shape(text: &str) -> bool {
    // Hex is a subset of both alphabets. The identifier and secret portions of the
    // dedicated bearer each reach the threshold even with their dot separator.
    [b"+/=", b"-_="].iter().any(|extra| {
        text.as_bytes()
            .split(|byte| !byte.is_ascii_alphanumeric() && !extra.contains(byte))
            .any(|part| part.len() >= 32)
    })
}

fn process_uid() -> Result<u32, Failure> {
    fs::metadata("/proc/self")
        .map(|meta| meta.uid())
        .map_err(|_| Failure::Operational)
}

fn installed_pool() -> Result<(tokio::runtime::Runtime, DbPool), Failure> {
    // This is the mounted server configuration. Caller flags and environment cannot redirect it.
    let cfg = cortex_config::load(
        Path::new(DEFAULT_CONFIG),
        &Env::from_pairs(&[("HOME", "/tmp")]),
    )
    .map_err(|_| Failure::Operational)?;
    let registry = assemble(&cfg).map_err(|_| Failure::Operational)?;
    let database =
        db_config(&cfg, &registry, Arc::new(SystemClock)).map_err(|_| Failure::Operational)?;
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .map_err(|_| Failure::Operational)?;
    let pool = runtime
        .block_on(DbPool::connect(&database))
        .map_err(|_| Failure::Operational)?;
    Ok((runtime, pool))
}

fn audit_rejected(uid: u32, refusal: LocalRefusal<'_>) {
    if let Ok((runtime, pool)) = installed_pool() {
        // A refusal stays a failure, including when the audit store cannot record it.
        let _ = runtime.block_on(store::audit_refusal(&pool, uid, &SystemClock, refusal));
    }
}

fn audit_bad_arguments(args: &[OsString], failure: Failure) {
    let (name, rest) = args.split_first().map_or((None, &[][..]), |(name, rest)| {
        (Some(name.as_os_str()), rest)
    });
    let Ok(uid) = process_uid() else { return };
    let fields = flags(rest).unwrap_or_default();
    let actor = fields
        .operator
        .and_then(local_operator)
        .and_then(|id| AttributedActor::parse(&format!("person:{id}")).ok());
    let reason = fields
        .reason
        .and_then(OsStr::to_str)
        .map(|value| value.split_once(": ").map_or(value, |(key, _)| key))
        .and_then(Reason::known_key);
    let code = match failure {
        Failure::OperatorInvalid => LocalRefusalCode::OperatorInvalid,
        Failure::ReasonNotAllowed => LocalRefusalCode::ReasonNotAllowed,
        Failure::OutputNotPrivate => LocalRefusalCode::OutputNotPrivate,
        _ => LocalRefusalCode::InvalidCommand,
    };
    audit_rejected(
        uid,
        LocalRefusal {
            operation: name.and_then(operation),
            label: fields.label.and_then(known_label),
            actor: actor.as_ref(),
            reason_key: reason,
            code,
        },
    );
}

fn installed(request: &Request) -> Result<String, Failure> {
    let uid = process_uid()?;
    // Publication protects the mint file. Revoke takes effect at database commit
    // even if a mint is still publishing or the runtime directory is unavailable.
    let prepared = request
        .operation
        .mints()
        .then(|| {
            let directory = RuntimeDirectory::open(Path::new("/run/cortex"), uid)?;
            let lock = directory.lock_output(request.label, uid)?;
            directory.require_absent(request.label)?;
            Ok::<_, Failure>((directory, lock))
        })
        .transpose();
    let prepared = match prepared {
        Ok(value) => value,
        Err(failure) => {
            audit_rejected(
                uid,
                LocalRefusal {
                    operation: Some(request.operation),
                    label: Some(request.label),
                    actor: Some(request.attribution.actor()),
                    reason_key: Some(request.attribution.reason().key()),
                    code: if failure == Failure::OutputNotPrivate {
                        LocalRefusalCode::OutputNotPrivate
                    } else {
                        LocalRefusalCode::OutputUnavailable
                    },
                },
            );
            return Err(failure);
        }
    };
    let (runtime, pool) = installed_pool()?;
    let effect = runtime.block_on(store::apply(&pool, uid, &SystemClock, request))?;
    finish(
        effect,
        prepared.as_ref().map(|(directory, _)| directory),
        request.label,
    )
}

fn has_config_flag(args: &[OsString]) -> bool {
    let Some((first, rest)) = args.split_first() else {
        return false;
    };
    let forbidden =
        |flag: &OsString| flag == "--config" || flag.as_encoded_bytes().starts_with(b"--config=");
    forbidden(first) || rest.iter().step_by(2).any(forbidden)
}

/// Execute the local core subcommand and emit only its frozen output protocol.
pub fn run_command(args: &[OsString]) -> i32 {
    // Reject caller configuration before any path that could connect to a database.
    if has_config_flag(args) {
        return EXIT_FAILURE;
    }
    let result = match parse(args, contains_credential_shape) {
        Ok(request) => installed(&request),
        Err(failure) => {
            audit_bad_arguments(args, failure);
            Err(failure)
        }
    };
    match result {
        Ok(output) => {
            if !output.is_empty() && io::stdout().lock().write_all(output.as_bytes()).is_err() {
                return EXIT_FAILURE;
            }
            EXIT_OK
        }
        Err(failure) => {
            if let Some(name) = failure.name() {
                let _ = writeln!(io::stderr().lock(), "{name}");
            }
            EXIT_FAILURE
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::os::unix::ffi::OsStringExt;
    use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
    use std::path::PathBuf;

    const ID: &str = "0193e6a0-0000-7000-8000-000000000001";

    fn args(op: &str) -> Vec<OsString> {
        [
            op,
            "--label",
            "kos",
            "--operator",
            "case-7",
            "--reason",
            "install.issue_credential",
        ]
        .into_iter()
        .map(OsString::from)
        .collect()
    }

    #[test]
    fn h3_parse_exact_operations_and_output_files() {
        for (op, operation) in [
            ("issue", Operation::Issue),
            ("reissue", Operation::Reissue),
            ("revoke", Operation::Revoke),
            ("list-projects", Operation::ListProjects),
        ] {
            let parsed = parse(&args(op), |_| panic!("no text to scan")).unwrap();
            assert_eq!(parsed.operation, operation);
            assert_eq!(parsed.label, InstallationLabel::Kos);
            assert_eq!(parsed.attribution.actor().as_str(), "person:case-7");
        }
        for (op, path, expected) in [
            ("issue", "/run/cortex/installation.kos.token", Ok(())),
            (
                "reissue",
                "/run/cortex/installation.nuvo.token",
                Err(Failure::OutputNotPrivate),
            ),
            (
                "issue",
                "/run/cortex/./installation.kos.token",
                Err(Failure::OutputNotPrivate),
            ),
            (
                "revoke",
                "/run/cortex/installation.kos.token",
                Err(Failure::OutputNotPrivate),
            ),
        ] {
            let mut argv = args(op);
            argv.extend(["--token-file", path].map(OsString::from));
            assert_eq!(parse(&argv, |_| false).map(|_| ()), expected);
        }
    }

    #[test]
    fn h3_parse_fixed_refusals_and_empty_usage_failure() {
        for (index, bad, expected) in [
            (0, "other-op", Failure::Operational),
            (2, "other-label", Failure::Operational),
            (4, "root", Failure::OperatorInvalid),
            (4, "bad.id", Failure::OperatorInvalid),
            (6, "install.unlisted", Failure::ReasonNotAllowed),
            (
                6,
                "install.read_project: scanner-canary",
                Failure::ReasonNotAllowed,
            ),
        ] {
            let mut argv = args("issue");
            argv[index] = bad.into();
            assert_eq!(
                parse(&argv, |s| s == "scanner-canary").unwrap_err(),
                expected
            );
        }
        for (index, bad, expected) in [
            (4, "bad.id", Failure::OperatorInvalid),
            (6, "install.unlisted", Failure::ReasonNotAllowed),
        ] {
            let mut argv = args("reissue");
            argv[index] = bad.into();
            assert_eq!(parse(&argv, |_| false).unwrap_err(), expected);
        }
        let mut duplicate = args("issue");
        duplicate.extend(["--label", "nuvo"].map(OsString::from));
        assert_eq!(
            parse(&duplicate, |_| false).unwrap_err(),
            Failure::Operational
        );
        let mut alternate = args("issue");
        alternate.extend(["--config", "/tmp/alien.toml"].map(OsString::from));
        assert_eq!(
            parse(&alternate, |_| false).unwrap_err(),
            Failure::Operational
        );
        let mut non_utf8 = args("issue");
        non_utf8[4] = OsString::from_vec(vec![0xff]);
        assert_eq!(
            parse(&non_utf8, |_| false).unwrap_err(),
            Failure::OperatorInvalid
        );
        assert_eq!(
            Failure::Exists.name(),
            Some("installation_credential_exists")
        );
        assert_eq!(Failure::Operational.name(), None);
    }

    pub(super) struct Scratch(pub(super) PathBuf);

    impl Scratch {
        pub(super) fn new(name: &str) -> Self {
            let path = std::env::temp_dir()
                .join(format!("install-credential-{name}-{}", std::process::id()));
            fs::create_dir(&path).unwrap();
            Self(path)
        }
    }

    impl Drop for Scratch {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn h3_require_owned_private_directory_and_absent_output() {
        let scratch = Scratch::new("preflight");
        let path = scratch.0.join("run");
        fs::create_dir(&path).unwrap();
        let uid = fs::metadata(&path).unwrap().uid();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o770)).unwrap();
        assert!(matches!(
            RuntimeDirectory::open(&path, uid),
            Err(Failure::OutputNotPrivate)
        ));
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).unwrap();
        assert!(RuntimeDirectory::open(&path, uid ^ 1).is_err());
        let linked = scratch.0.join("alias");
        symlink(&path, &linked).unwrap();
        assert!(RuntimeDirectory::open(&linked, uid).is_err());
        let directory = RuntimeDirectory::open(&path, uid).unwrap();
        directory.require_absent(InstallationLabel::Kos).unwrap();
        let file = path.join("installation.kos.token");
        symlink(path.join("absent"), &file).unwrap();
        assert_eq!(
            directory.require_absent(InstallationLabel::Kos),
            Err(Failure::OutputNotPrivate)
        );
        assert!(
            fs::symlink_metadata(&file)
                .unwrap()
                .file_type()
                .is_symlink()
        );
    }

    #[test]
    fn h3_inventory_is_complete_validated_and_bounded_before_output() {
        assert_eq!(
            format_inventory([(ID.into(), Some("one-project".into()))]).unwrap(),
            format!("{ID} one-project\n")
        );
        for name in [
            None,
            Some("has space"),
            Some("UPPER"),
            Some("contains\ncontrol"),
        ] {
            assert_eq!(
                format_inventory([(ID.into(), name.map(str::to_owned))]),
                Err(Failure::Operational)
            );
        }
        assert_eq!(
            format_inventory([("not-a-uuid".into(), Some("ok".into()))]),
            Err(Failure::Operational)
        );
        let rows = (0..MAX_INVENTORY_ROWS).map(|index| {
            let id = format!("0193e6a0-0000-7000-8000-{index:012x}");
            (id, Some("x".into()))
        });
        assert_eq!(format_inventory(rows), Err(Failure::Operational));
    }

    #[test]
    fn h3_finished_token_is_file_only_and_failure_is_operational() {
        use cortex_types::Secret;

        let scratch = Scratch::new("output");
        fs::set_permissions(&scratch.0, fs::Permissions::from_mode(0o700)).unwrap();
        let uid = fs::metadata(&scratch.0).unwrap().uid();
        let runtime = RuntimeDirectory::open(&scratch.0, uid).unwrap();
        let label = InstallationLabel::Kos;
        let fixture = "synthetic-credential-bytes";
        let output = finish(Effect::Token(Secret::new(fixture)), Some(&runtime), label).unwrap();
        assert!(output.is_empty());
        let file = scratch.0.join("installation.kos.token");
        assert_eq!(fs::read(&file).unwrap(), fixture.as_bytes());
        assert_eq!(fs::metadata(&file).unwrap().mode() & 0o7777, 0o600);
        let retry = finish(
            Effect::Token(Secret::new("second-fixture")),
            Some(&runtime),
            label,
        );
        assert_eq!(retry, Err(Failure::Operational));
        assert_eq!(fs::read(&file).unwrap(), fixture.as_bytes());
    }

    #[test]
    fn h3_private_output_lock_excludes_the_same_label_until_released() {
        let scratch = Scratch::new("lock");
        fs::set_permissions(&scratch.0, fs::Permissions::from_mode(0o700)).unwrap();
        let uid = fs::metadata(&scratch.0).unwrap().uid();
        let runtime = RuntimeDirectory::open(&scratch.0, uid).unwrap();
        let held = runtime.lock_output(InstallationLabel::Kos, uid).unwrap();
        assert!(runtime.lock_output(InstallationLabel::Kos, uid).is_err());
        assert!(runtime.lock_output(InstallationLabel::Nuvo, uid).is_ok());
        drop(held);
        assert!(runtime.lock_output(InstallationLabel::Kos, uid).is_ok());
    }

    #[test]
    fn h3_reason_scanner_accepts_prose_and_refuses_credential_like_runs() {
        let mut argv = args("reissue");
        argv[6] = "install.custody_issue: rotate after a planned maintenance window".into();
        assert!(parse(&argv, contains_credential_shape).is_ok());
        for encoded in [
            "A".repeat(31),
            format!("{}.{}", "A".repeat(16), "A".repeat(16)),
            format!("A{}_", "+".repeat(30)),
        ] {
            argv[6] = format!("install.custody_issue: note {encoded}").into();
            assert!(parse(&argv, contains_credential_shape).is_ok());
        }
        for text in [
            "A".repeat(32),
            format!("{}+/", "A".repeat(30)),
            format!("{}_-", "A".repeat(30)),
            format!("synthetic ctx2_{}.{}", "0".repeat(32), "A".repeat(43)),
            format!("identifier {}", "a".repeat(40)),
        ] {
            argv[6] = format!("install.custody_issue: {text}").into();
            assert_eq!(
                parse(&argv, contains_credential_shape).unwrap_err(),
                Failure::ReasonNotAllowed
            );
        }
    }
}
