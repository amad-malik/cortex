//! Local installation-credential policy. The server core alone changes credentials.
use std::ffi::OsString;
use std::fs::File;
use std::io::Write;

use clap::{Arg, ArgMatches, Command, value_parser};
use cortex_client::env::Lookup;

use crate::registry::Output;

pub(crate) const COMMAND: &str = "install-credential";

const OPERATIONS: [&str; 4] = ["issue", "reissue", "revoke", "list-projects"];
const REASONS: [&str; 17] = [
    "install.interface_probe",
    "install.create_project",
    "install.read_project",
    "install.issue_console_token",
    "install.issue_credential",
    "install.custody_issue",
    "install.custody_first_use",
    "install.custody_rotate",
    "install.recover_create",
    "install.recover_console_token",
    "install.recover_custody_rotate",
    "update.interface_probe",
    "update.read_project",
    "update.first_use",
    "update.rotate_credential",
    "uninstall.retire_project",
    "uninstall.revoke_credential",
];

pub(crate) fn command() -> Command {
    let mut group = clap::Command::new(COMMAND)
        .about("Manage local installation credentials")
        .subcommand_required(true);
    for name in OPERATIONS {
        let mut operation = clap::Command::new(name).args([
            value_arg("label").required(true),
            value_arg("operator").allow_hyphen_values(true),
            value_arg("reason"),
        ]);
        if matches!(name, "issue" | "reissue") {
            operation = operation.arg(
                value_arg("output-file")
                    .allow_hyphen_values(true)
                    .value_name("PATH"),
            );
        }
        group = group.subcommand(operation);
    }
    group
}

fn value_arg(name: &'static str) -> Arg {
    Arg::new(name)
        .long(name)
        .value_parser(value_parser!(OsString))
}

const OPERATOR_INVALID: &str = "operator_invalid";
const REASON_NOT_ALLOWED: &str = "reason_not_allowed";
#[cfg(target_os = "linux")]
const OUTPUT_NOT_PRIVATE: &str = "output_not_private";
#[cfg(target_os = "linux")]
const LINGERING_OFF: &str = "lingering_off: configure the Cortex user with loginctl enable-linger";
const FAILED: &str = "installation credential operation failed";
#[cfg(target_os = "linux")]
const RECOVER: &str = "installation credential operation failed; a credential may exist without its file; run reissue";
#[cfg(target_os = "linux")]
const EXISTS: &str = "installation_credential_exists: run reissue";

type Result<T> = std::result::Result<T, &'static str>;

struct Request<'a> {
    operation: &'a str,
    label: &'static str,
    operator: &'a str,
    reason: &'a str,
}

#[cfg(target_os = "linux")]
impl Request<'_> {
    fn issues(&self) -> bool {
        matches!(self.operation, "issue" | "reissue")
    }

    fn lists(&self) -> bool {
        self.operation == "list-projects"
    }

    fn token_file(&self) -> &'static str {
        match self.label {
            "kos" => "/run/cortex/installation.kos.token",
            _ => "/run/cortex/installation.nuvo.token",
        }
    }
}

#[cfg(target_os = "linux")]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum CredentialStatus {
    Current,
    Revoked,
    Superseded,
    Unknown,
}

#[cfg(target_os = "linux")]
trait Core {
    fn remove_file(&mut self, path: &str, cleanup: bool) -> Result<()>;
    fn call(&mut self, request: &Request<'_>) -> Result<Vec<u8>>;
    fn copy_file(&mut self, path: &str) -> Result<Vec<u8>>;
    fn credential_status(
        &mut self,
        label: &str,
        token_id: cortex_types::TokenId,
    ) -> Result<CredentialStatus>;
}

fn operator_valid(operator: &str) -> bool {
    operator != "root"
        && (1..=64).contains(&operator.len())
        && operator
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_'))
}

fn reason_valid(reason: &str) -> bool {
    let (key, text) = reason
        .split_once(": ")
        .map_or((reason, None), |(key, text)| (key, Some(text)));
    REASONS.contains(&key)
        && text.is_none_or(|text| {
            (1..=200).contains(&text.len())
                && text.bytes().all(|byte| (b' '..=b'~').contains(&byte))
                && !encoded_secret_run(text)
                && !["ctx2_", "Bearer ", "-----BEGIN "]
                    .iter()
                    .any(|marker| text.contains(marker))
        })
}

fn encoded_secret_run(text: &str) -> bool {
    let (mut standard, mut url, mut hex) = (0, 0, 0);
    for byte in text.bytes() {
        let common = byte.is_ascii_alphanumeric() || byte == b'=';
        standard = if common || matches!(byte, b'+' | b'/') {
            standard + 1
        } else {
            0
        };
        url = if common || matches!(byte, b'-' | b'_') {
            url + 1
        } else {
            0
        };
        hex = if byte.is_ascii_hexdigit() { hex + 1 } else { 0 };
        if standard >= 32 || url >= 32 || hex >= 32 {
            return true;
        }
    }
    false
}

pub(crate) fn run(
    matches: &ArgMatches,
    env: Lookup<'_>,
    stdout: Option<File>,
    report: impl FnOnce(&Output) -> u8,
) -> Output {
    let mut state = LocalState::default();
    let output = match execute(matches, env, stdout, &mut state) {
        Ok(stdout) => Output {
            stdout,
            ..Output::default()
        },
        Err(error) => Output {
            stderr: format!("cortex: {error}\n"),
            exit: 1,
            ..Output::default()
        },
    };
    let exit = report(&output);
    #[cfg(target_os = "linux")]
    let exit = state.finish(exit);
    Output { exit, ..output }
}

pub(crate) fn report(
    output: &Output,
    inventory: bool,
    out: &mut dyn Write,
    err: &mut dyn Write,
) -> u8 {
    if inventory
        && output.exit == 0
        && (out.write_all(output.stdout.as_bytes()).is_err() || out.flush().is_err())
    {
        let _ = writeln!(
            err,
            "cortex: could not write installation project inventory"
        );
        return 1;
    }
    let _ = err.write_all(output.stderr.as_bytes());
    output.exit
}

#[cfg(target_os = "linux")]
use linux::State as LocalState;

#[cfg(not(target_os = "linux"))]
#[derive(Default)]
struct LocalState {}

fn execute(
    matches: &ArgMatches,
    env: Lookup<'_>,
    stdout: Option<File>,
    state: &mut LocalState,
) -> Result<String> {
    let (operation, args) = matches.subcommand().ok_or(FAILED)?;
    let string = |id| {
        args.get_one::<OsString>(id)
            .and_then(|value| value.to_str())
    };
    let label = match string("label") {
        Some("kos") => "kos",
        Some("nuvo") => "nuvo",
        _ => return Err("installation label must be kos or nuvo"),
    };
    let operator = string("operator")
        .filter(|value| operator_valid(value))
        .ok_or(OPERATOR_INVALID)?;
    let reason = string("reason")
        .filter(|value| reason_valid(value))
        .ok_or(REASON_NOT_ALLOWED)?;
    let request = Request {
        operation,
        label,
        operator,
        reason,
    };

    #[cfg(target_os = "linux")]
    {
        linux::execute(
            &request,
            args.try_get_one::<OsString>("output-file").ok().flatten(),
            env,
            stdout,
            state,
        )
    }
    #[cfg(not(target_os = "linux"))]
    {
        let Request {
            operation,
            label,
            operator,
            reason,
        } = request;
        let _ = (operation, label, operator, reason, env, stdout, state);
        Err("installation credential commands require a local Linux Cortex installation")
    }
}

#[cfg(target_os = "linux")]
mod linux;
