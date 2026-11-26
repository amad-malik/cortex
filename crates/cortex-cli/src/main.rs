//! The `cortex` binary: arguments from the process, the environment through `cortex_client::env::process_env`.
use std::os::fd::AsFd;

fn main() {
    let args: Vec<std::ffi::OsString> = std::env::args_os().collect();
    let mut stdout = std::io::stdout();
    let descriptor = stdout
        .as_fd()
        .try_clone_to_owned()
        .ok()
        .map(std::fs::File::from);
    let code = cortex_cli::run_with_stdout(
        args,
        &cortex_client::env::process_env,
        &mut stdout,
        &mut std::io::stderr(),
        descriptor,
    );
    std::process::exit(i32::from(code));
}
