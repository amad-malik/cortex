//! EN-01 and DP-06 (source scans): the environment is read in ONE module; the library shells out to nothing, has no
//! build script and no unsafe. A scan is a guard, not a proof: it reads our source, not our dependencies (a dependency
//! may read its own variables; RT-05 pins the proxy case).
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};

fn rs_files(dir: &Path, out: &mut Vec<PathBuf>) {
    for e in fs::read_dir(dir).unwrap() {
        let p = e.unwrap().path();
        if p.is_dir() {
            rs_files(&p, out);
        } else if p.extension().is_some_and(|x| x == "rs") {
            out.push(p);
        }
    }
}

/// The code of a line: everything before a `//` comment. Naive on purpose (a `//` inside a string hides the rest of
/// that line); a violation on its own line is always seen.
fn code(line: &str) -> &str {
    line.split("//").next().unwrap_or("")
}

fn own_sources() -> Vec<PathBuf> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut v = Vec::new();
    rs_files(&root.join("src"), &mut v);
    let cli = root.join("../cortex-cli/src");
    if cli.is_dir() {
        rs_files(&cli, &mut v);
    }
    v
}

fn spawn_violation(line: &str) -> Option<&'static str> {
    // clap's builder is not a process spawn. Qualify it at call sites so an
    // unqualified Command::new planted in any other CLI file remains red.
    let c = line.replace("clap::Command::new", "");
    [
        "std::process::{",
        "std::process::Command",
        "process::CommandExt",
        "process::Command",
        "Command::new",
    ]
    .into_iter()
    .find(|b| c.contains(b))
}

fn scan_dp_06_file(file: &Path, host_executor: &Path) -> Result<(), String> {
    let text = fs::read_to_string(file).unwrap();
    for (i, line) in text.lines().enumerate() {
        let c = code(line);
        for b in ["unsafe ", "unsafe{"] {
            if c.contains(b) {
                return Err(format!(
                    "DP-06: {}:{} uses {b}: {line}",
                    file.display(),
                    i + 1
                ));
            }
        }
        if !file.starts_with(host_executor)
            && let Some(b) = spawn_violation(c)
        {
            return Err(format!(
                "DP-06: {}:{} uses {b}: {line}",
                file.display(),
                i + 1
            ));
        }
    }
    Ok(())
}

#[test]
fn en_01_only_env_rs_reads_the_environment() {
    let files = own_sources();
    let names: Vec<String> = files
        .iter()
        .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
        .collect();
    for must in ["lib.rs", "env.rs", "token.rs"] {
        assert!(
            names.iter().any(|n| n == must),
            "the scan did not see {must}: {names:?}"
        );
    }
    let banned = ["env::var", "env::vars", "var_os", "set_var", "remove_var"];
    let mut env_rs_reads = false;
    for f in &files {
        let is_env_rs = f.ends_with("cortex-client/src/env.rs");
        let text = fs::read_to_string(f).unwrap();
        for (i, line) in text.lines().enumerate() {
            let c = code(line);
            for b in banned {
                if c.contains(b) {
                    assert!(
                        is_env_rs,
                        "EN-01: {}:{} reads the environment outside env.rs: {line}",
                        f.display(),
                        i + 1
                    );
                    env_rs_reads = true;
                }
            }
        }
    }
    assert!(
        env_rs_reads,
        "positive control: env.rs itself must read the environment"
    );
}

#[test]
fn dp_06_no_process_spawn_no_unsafe_no_build_script() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    // H3's Linux host executor is the sole CLI spawn boundary (Cox H5 DP-06 ruling).
    let host_executor = root.join("../cortex-cli/src/host/install_credential");
    for f in own_sources() {
        scan_dp_06_file(&f, &host_executor).unwrap_or_else(|issue| panic!("{issue}"));
    }
    assert!(
        !root.join("build.rs").exists(),
        "DP-06: cortex-client has a build script"
    );
    assert!(
        !root.join("../cortex-cli/build.rs").exists(),
        "DP-06: cortex-cli has a build script"
    );
}

#[test]
fn dp_06_planted_spawn_forms_are_red() {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let host_executor = root.join("../cortex-cli/src/host/install_credential");
    let source = root.join("../cortex-cli/src/registry.rs");
    // Cargo can put target outside this checkout; use the active test target.
    let scratch =
        Path::new(env!("CARGO_TARGET_TMPDIR")).join(format!("dp06-control-{}", std::process::id()));
    fs::create_dir_all(&scratch).unwrap();
    let copied = scratch.join("registry.rs");
    for (pattern, line) in [
        ("std::process::{", "use std::process::{Command, Stdio};"),
        (
            "std::process::Command",
            "use std::process::Command as SpawnCommand;",
        ),
        (
            "process::CommandExt",
            "use std::os::unix::process::CommandExt;",
        ),
        ("process::Command", "use process::Command as SpawnCommand;"),
        ("Command::new", "let child = Command::new(program);"),
    ] {
        fs::copy(&source, &copied).unwrap();
        scan_dp_06_file(&copied, &host_executor).unwrap();
        writeln!(
            fs::OpenOptions::new().append(true).open(&copied).unwrap(),
            "{line}"
        )
        .unwrap();
        let issue = scan_dp_06_file(&copied, &host_executor).unwrap_err();
        assert!(
            issue.contains(pattern),
            "wrong detector for {line}: {issue}"
        );
        eprintln!("DP-06 planted {pattern}: RED");
    }
    fs::remove_file(copied).unwrap();
    fs::remove_dir(scratch).unwrap();
    assert!(spawn_violation("clap::Command::new(\"doctor\")").is_none());
}
