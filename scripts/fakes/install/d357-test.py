"""Offline regression cells with disposable fixtures and local fakes."""

import ast
import io
import os
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path
from types import SimpleNamespace
from urllib import error, request
from urllib.parse import urljoin, urlsplit


# the maintainer's offline runner maps only the current UID. Give these two fixtures the
# known owner of the host's /home entry while keeping its real mode and every
# other ownership observation. No ownership rule in install.sh is bypassed.
FIXTURE_HOME_OWNER = r'''
stat() {
  if [ "$#" -eq 4 ] && [ "$1" = -c ] && [ "$2" = '%u:%a' ] &&
    [ "$3" = -- ] && [ "$4" = /home ]; then
    fixture_stat=$(command stat "$@") || return
    if IFS=' ' read -r fixture_inside fixture_outside fixture_range </proc/self/uid_map &&
      [ "$fixture_range" = 1 ] && [ "$fixture_inside" = "$(id -u)" ] &&
      [ "$fixture_outside" = "$fixture_inside" ] && [ "$fixture_inside" != 0 ]; then
      fixture_overflow=$(cat /proc/sys/kernel/overflowuid) || return
      if [ "${fixture_stat%%:*}" = "$fixture_overflow" ]; then
        fixture_stat=0:${fixture_stat#*:}
      fi
    fi
    printf '%s\n' "$fixture_stat"
  else
    command stat "$@"
  fi
}
'''


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def function_text(source, name):
    header = re.search(rf"^{name}\(\)[ \t]+([{{(])[^\n]*\n", source, re.M)
    require(header is not None, f"could not identify {name} in installer source")
    closing = "}" if header[1] == "{" else ")"
    end = re.search(rf"^{re.escape(closing)}[ \t]*$", source[header.end():], re.M)
    require(end is not None, f"could not identify the end of {name}")
    return source[header.start():header.end() + end.end()]


def check_export_policy(source):
    initial, cutoff, _ = source.partition("for f in $(compgen -A function")
    require(cutoff, "the startup function cleanup boundary is missing")
    policy = re.search(r"^[ \t]*set \+(?:a|o allexport)[ \t]*(?:#[^\n]*)?$", initial, re.M)
    require(not re.search(r"^\s*set (?:-[a-z]*a[a-z]*|-o allexport)(?:\s|$)", source, re.M),
            "automatic export is re-enabled in installer code")

    # Execute only the option setting from the startup policy, with an inert
    # canary and an unrelated child. The child reports presence, never a value.
    observation = r'''
unset d357_canary
d357_canary=fixture
/bin/sh -c 'if [ "${d357_canary+x}" = x ]; then echo present; else echo absent; fi'
'''
    control = run_shell("set -a\n" + observation)
    require(control.returncode == 0 and control.stdout == "present\n" and not control.stderr,
            "automatic-export positive control did not report presence")
    setting = policy.group() if policy else ":"
    result = run_shell("set -a\n" + setting + "\n" + observation)
    require(result.returncode == 0 and not result.stderr, "startup policy fixture did not complete")
    require(policy and result.stdout == "absent\n",
            "startup does not disable automatic export before an unrelated child")


def check_publication_policy(source):
    failures = []
    for label, target, mode in (
        ("provider record", "$cprec", "644"),
        ("backup script", "$home_dir/bin/$f", "755"),
        ("user unit", "$unit_dir/$u", "644"),
    ):
        call = rf'^[ \t]*install_private_file[ \t]+[^\n]*"{re.escape(target)}"(?:[ \t]|$)'
        match = re.search(call + r"[^\n]*", source, re.M)
        if not match or not re.search(rf"(?<!\d)0?{mode}(?!\d)", match.group()):
            failures.append(label)
    require(not failures, "private staging or final mode is missing for " + ", ".join(failures))
    helper = function_text(source, "install_directory") + "\n" + function_text(source, "install_private_file")

    # Contract for the writer seam: DEST MODE WRITER [ARGS...], with WRITER's
    # stdout bound to the private file. Use regular fixture files only.
    fakes = r'''
fixture_dir=$PWD/destination
fixture_dest=$fixture_dir/file
fixture_trace=$PWD/events
mkdir "$fixture_dir"
printf '%s\n' original > "$fixture_dest"
chmod 0600 "$fixture_dest"
command stat -c 'original %d:%i %a' -- "$fixture_dest" >> "$fixture_trace"
mktemp() {
  fixture_stage=$(command mktemp "$@") || return
  [ "${fixture_stage%/*}" = "$fixture_dir" ] || return 96
  command stat -c 'stage %d:%i %a' -- "$fixture_stage" >> "$fixture_trace"
  printf '%s\n' "$fixture_stage"
}
mv() {
  fixture_from='' fixture_to='' fixture_exact=0
  for fixture_arg in "$@"; do
    case $fixture_arg in --no-target-directory|-T|-[!-]*T*) fixture_exact=1 ;; esac
    fixture_from=$fixture_to fixture_to=$fixture_arg
  done
  [ "$fixture_exact" = 1 ] && [ "$fixture_to" = "$fixture_dest" ] || return 97
  command stat -c 'rename %d:%i %a' -- "$fixture_from" >> "$fixture_trace"
  command mv "$@"
}
fixture_writer() {
  command stat -Lc 'write %d:%i %a' /dev/fd/3 3>&1 >> "$fixture_trace"
  printf '%s\n' replacement
  [ "$1" = publish ]
}
'''
    action = r'''
fixture_status=0
install_private_file "$fixture_dest" "$1" fixture_writer "$2" || fixture_status=$?
command stat -c 'final %d:%i %a' -- "$fixture_dest" >> "$fixture_trace"
cat "$fixture_trace"
printf 'status %s\n' "$fixture_status"
printf 'contents '
cat "$fixture_dest"
for fixture_file in "$fixture_dir"/* "$fixture_dir"/.[!.]*; do
  [ ! -e "$fixture_file" ] || [ "$fixture_file" = "$fixture_dest" ] || echo leftover
done
'''
    for mode in ("0644", "0755"):
        for operation in ("publish", "reject"):
            result = run_shell(FIXTURE_HOME_OWNER + fakes + "\n" + helper + "\n" + action, mode, operation)
            records = [line.split() for line in result.stdout.splitlines() if line]
            events = {record[0]: record[1:] for record in records}
            context = f"{operation} mode {mode}"
            expected_order = ["original", "stage", "write"]
            if operation == "publish":
                expected_order.append("rename")
            expected_order += ["final", "status", "contents"]
            require(result.returncode == 0 and [record[0] for record in records] == expected_order,
                    f"{context}: unexpected publication events {records!r}, "
                    f"exit {result.returncode}, stderr {result.stderr.strip()!r}")
            original, stage = events["original"], events["stage"]
            require(stage[1] == "600" and stage[0] != original[0]
                    and stage[0].split(":")[0] == original[0].split(":")[0]
                    and events["write"] == stage,
                    f"{context}: writer did not use the private same-filesystem staging inode")
            if operation == "publish":
                final_inode = [stage[0], mode[1:]]
                require(events.get("rename") == final_inode and events["final"] == final_inode
                        and events["status"] == ["0"] and events["contents"] == ["replacement"],
                        f"{context}: exact rename did not publish the staged inode and mode")
            else:
                require("rename" not in events and events["final"] == original
                        and events["status"] != ["0"] and events["contents"] == ["original"],
                        f"{context}: writer failure did not preserve the original inode, mode and bytes")


def check_reuse_policy(source):
    sequence = source.split("# ---- the sequence", 1)[1]
    first_reuse = sequence.index("&& install_finished;")
    require(re.search(r"^installed_release_precheck(?:\s|$)", sequence[:first_reuse], re.M),
            "no installed-release precheck precedes the finished-install path")
    helpers = "\n".join(function_text(source, name) for name in (
        "install_directory", "release_verified", "release_unpublished", "installed_release_precheck", "valid_semver",
    ))
    entry = re.search(r"^summary_active=1\n.*?(?=^# A release to install)", sequence, re.M | re.S)
    require(entry is not None, "could not identify the common installed entry sequence")
    fakes = r'''
route=$1
proof=$2
home_dir=$PWD/home
HOME=$PWD
CORTEX_RELEASE=0.2.3
CORTEX_ANCHOR_PRINCIPAL=fixture-principal
CORTEX_ANCHOR_KEY=fixture-key
CORTEX_ANCHOR_FPR=fixture-fingerprint
CORTEX_ANCHOR_FILE=$PWD/anchor
fixture_events=$PWD/reuse-events
EX_MACHINE=2
EX_USAGE=1
EX_TRUST=4
EX_FETCH=5
inst_cred_given=0
port=8601
reissue=0
[ "$route" != reissue ] || reissue=1
[ "$route" != credential ] || inst_cred_given=1
[ "$route" != reissue ] || CORTEX_RELEASE=''
umask 077
mkdir "$home_dir"
if [ "$route" != fresh ]; then
  mkdir -p "$home_dir/releases/0.2.3"
  ln -s releases/0.2.3 "$home_dir/current"
  printf '%s\n' fixture-config > "$home_dir/current/stack.env"
fi
printf '%s ssh-ed25519 %s\n' "$CORTEX_ANCHOR_PRINCIPAL" "$CORTEX_ANCHOR_KEY" > "$CORTEX_ANCHOR_FILE"
key_file=$CORTEX_ANCHOR_FILE
: > "$fixture_events"
record() { printf '%s\n' "$*" >> "$fixture_events"; }
check_fixture() {
  [ "$route" != fresh ] || return 0
  [ "$(readlink "$home_dir/current")" = releases/0.2.3 ] &&
    [ "$(cat "$home_dir/releases/0.2.3/stack.env")" = fixture-config ] || record installed-changed
}
trap 'check_fixture' EXIT
id() { command id "$@"; }
token_nonprivate_warn() { :; }
home_check() { :; }
anchor_ok() { :; }
podman() { return 1; }
rel_fetch() { record fresh-fetch; return 98; }
rel_load() { record load; return 98; }
verify_release_dir() { record local-consistency; return 0; }
read_stack_env() { record config; sv=0.2.3; }
install_finished() { record finished-check; [ "$route" = finished ]; }
require_release_stack() { :; }
report_strays() { :; }
summary_finish() { record finished; }
stop() { printf 'stop %s\n' "$1" >&2; exit "$1"; }
fail() { stop "$@"; }
msg() { :; }
if [ "$proof" != no-verifier ]; then
  rel_verify_installed_release() {
    record "verify $proof"
    [ "$#" = 5 ] && [ "$1" = "$home_dir" ] && cmp -s -- "$3" "$CORTEX_ANCHOR_FILE" &&
      [ "$4" = "$CORTEX_ANCHOR_PRINCIPAL" ] &&
      [ "$5" = "$CORTEX_ANCHOR_FPR" ] || return 98
    if [ "$route" = reissue ]; then [ -z "$2" ] || return 98;
    else [ "$2" = 0.2.3 ] || return 98; fi
    case $proof in
      valid) printf '%s/releases/.verified-runtime/0.2.3\n' "$home_dir" ;;
      publication-path) printf '%s/releases/0.2.3\n' "$home_dir" ;;
      different-directory) printf '%s/other/0.2.3\n' "$home_dir" ;;
      unsafe-ancestor|absent-proof) return 4 ;;
    esac
  }
fi
'''
    program = FIXTURE_HOME_OWNER + fakes + "\n" + helpers + "\n" + entry.group()
    program += '\nrecord "proceed $route"\n'
    for route in ("finished", "repair", "credential", "reissue"):
        for proof in ("valid", "publication-path", "different-directory", "unsafe-ancestor", "absent-proof", "no-verifier"):
            result = run_shell(program, route, proof, receipt="reuse-events")
            observed = result.stdout.splitlines()
            context = f"{route}, {proof}"
            if proof == "valid":
                expected = "finished" if route == "finished" else f"proceed {route}"
                require(result.returncode == 0 and observed and observed[0] == "verify valid"
                        and expected in observed and "installed-changed" not in observed and not result.stderr,
                        f"{context}: trusted reuse did not reach its route after verification. "
                        f"Events {observed!r}, exit {result.returncode}, stderr {result.stderr.strip()!r}")
            else:
                expected = [] if proof == "no-verifier" else [f"verify {proof}"]
                require(result.returncode == 4 and observed == expected,
                        f"{context}: expected exit 4 before config, helper, repair, load or fresh fetch")
    fresh = run_shell(program, "fresh", "no-verifier", receipt="reuse-events")
    require(fresh.returncode == 0 and "proceed fresh" in fresh.stdout.splitlines() and not fresh.stderr,
            "a genuinely fresh home did not reach its separate route")


def run_shell(source, *arguments, receipt=None):
    with tempfile.TemporaryDirectory() as scratch:
        result = subprocess.run(
            ["/bin/sh", "-eu", "-c", source, "d357", *arguments], text=True,
            capture_output=True, cwd=scratch, timeout=12, check=False,
        )
        if receipt and (path := Path(scratch, receipt)).is_file():
            result.stdout = path.read_text(encoding="utf-8") + result.stdout
        return result


def check_home_lookup(source):
    helpers = ["install_directory", "release_verified", "installed_release_precheck", "valid_semver"]
    if "release_unpublished()" in source:
        helpers.append("release_unpublished")
    fakes = r'''
HOME=$PWD
home_dir=$PWD/install
CORTEX_RELEASE=0.2.3
CORTEX_ANCHOR_PRINCIPAL=fixture-principal
CORTEX_ANCHOR_KEY=fixture-key
CORTEX_ANCHOR_FPR=fixture-fingerprint
EX_TRUST=4
umask 077
case $1 in
  missing) home_dir=$PWD/missing/installation ;;
  unsearchable-home) mkdir "$home_dir"; blocked=$home_dir; chmod 600 "$blocked" ;;
  unsearchable-ancestor) mkdir "$PWD/parent"; blocked=$PWD/parent; chmod 600 "$blocked"; home_dir=$blocked/install ;;
  writable-ancestor) mkdir "$PWD/parent"; chmod 0770 "$PWD/parent"; home_dir=$PWD/parent/install ;;
esac
trap '[ -z "${blocked:-}" ] || chmod 700 "$blocked"' EXIT
anchor_ok() { :; }
msg() { :; }
fail() { exit "$1"; }
stop() { exit "$1"; }
rel_verify_installed_release() { return 4; }
'''
    program = FIXTURE_HOME_OWNER + fakes + "\n" + "\n".join(function_text(source, name) for name in helpers)
    program += "\ninstalled_release_precheck\nprintf '%s\\n' proceeded\n"
    failures = []
    for case in ("missing", "unsearchable-home", "unsearchable-ancestor", "writable-ancestor"):
        result = run_shell(program, case)
        if case == "missing":
            good = result.returncode == 0 and result.stdout == "proceeded\n"
        else:
            good = result.returncode == 4 and not result.stdout
        if not good or result.stderr:
            failures.append(f"{case}: expected {'fresh' if case == 'missing' else 'trust refusal'}, "
                            f"got status {result.returncode} and {result.stdout.strip()!r}")
    require(not failures, "; ".join(failures))


def check_migration(source):
    migration = re.search(
        r"^up_ok=1\n.*?(?=^# ---- the first lead token)", source, re.M | re.S,
    ).group()
    if re.search(r"^migration_observe\(\)", source, re.M):
        migration = function_text(source, "migration_observe").replace("/usr/bin/timeout", "timeout") + "\n" + migration
    fakes = r'''
EX_START=6
rel_dir=.
CORTEX_INSTALL_WAIT=2
CORTEX_INSTALL_POLL=1
wait_max=2
poll=1
PODMAN_BIN=fixture-podman
fixture_events=$PWD/migration-events
: > "$fixture_events"
printf '%s\n' 100 > migration-clock
migration_seconds() { cat migration-clock; }
sleep() { printf '%s\n' "$(( $(cat migration-clock) + $1 ))" > migration-clock; }
timeout() {
  [ "$1" = --kill-after=1s ] && [ "$3" = "$PODMAN_BIN" ] || return 97
  case $2 in 1s|2s) ;; *) return 97 ;; esac
  shift 3
  podman "$@"
}
compose_run() { :; }
podman() {
  if [ "$#" -ne 4 ] || [ "$1" != inspect ] || [ "$2" != --format ] ||
    [ "$3" != '{{.State.Status}} {{.State.ExitCode}}' ] || [ "$4" != cv2-s5-migrate ]; then
    printf '%s\n' unexpected-inspect >> "$fixture_events"
    return 97
  fi
  printf '%s\n' migration-status-inspect >> "$fixture_events"
  case $scenario in
    missing) return 1 ;;
    running) printf '%s\n' 'running 0' ;;
    malformed) printf '%s\n' unknown ;;
    nonzero) printf '%s\n' 'exited 1' ;;
    then_zero)
      if [ -e inspected ]; then : > observed-zero; printf '%s\n' 'exited 0';
      else : > inspected; printf '%s\n' 'running 0'; fi ;;
  esac
}
own_server_cleanup() { printf '%s\n' cleanup >&2; printf '%s\n' removed; }
stop() { printf 'stop %s\n' "$2" >&2; exit "$1"; }
wait_healthy() { :; }
require_release_stack() { :; }
summary_record() { printf '%s\n' "$3"; }
scenario=$1
'''
    failures = []
    for case in ("then_zero", "missing", "running", "malformed", "nonzero"):
        end = "\nprintf '%s\\n' continued\nif [ -e observed-zero ]; then echo observed-zero; fi\n"
        result = run_shell(fakes + migration + end, case, receipt="migration-events")
        observed = result.stdout.splitlines()
        inspections = observed.count("migration-status-inspect")
        require(inspections > 0 and "unexpected-inspect" not in observed,
                f"{case}: installer did not inspect cv2-s5-migrate status and exit code")
        success = "migrate exited 0" in result.stdout and "continued" in result.stdout
        if case == "then_zero":
            expected = (result.returncode == 0 and success and not result.stderr and inspections >= 2
                        and "observed-zero" in observed)
        elif case == "nonzero":
            expected = (result.returncode == 6 and not success
                        and result.stderr.splitlines() == ["cleanup", "stop migrate_failed_removed"])
        else:
            expected = (result.returncode == 6 and "migrate exited 0" not in result.stdout
                        and "continued" not in result.stdout
                        and result.stderr.splitlines() == ["stop migrate_unconfirmed"])
        if not expected:
            failures.append(f"{case} returned {result.returncode}, success={success}, "
                            f"exit_zero_observed={'observed-zero' in observed}")
    require(not failures, "; ".join(failures))


def check_trust_status(source):
    load_step = re.search(r"^\s*run_step .*\brel_load\b.*$", source, re.M).group()
    fakes = r'''
EX_FETCH=5
EX_TRUST=4
SAFE_PATH=$PATH
CORTEX_RELEASE=0.2.3
CORTEX_STAGE_DIR=.
home_dir=.
arm_traps() { :; }
rel_load() {
  if [ "$status" = 4 ]; then printf '%s\n' 'load trust diagnostic' >&2;
  else printf '%s\n' 'load fetch diagnostic' >&2; fi
  return "$status"
}
stop() { printf 'unexpected wrapper diagnostic %s\n' "$2" >&2; exit "$1"; }
status=$1
'''
    failures = []
    for status, label in ((4, "trust"), (5, "fetch")):
        result = run_shell(fakes + function_text(source, "run_step") + "\n" + load_step, str(status))
        if result.returncode != status or result.stderr.splitlines() != [f"load {label} diagnostic"]:
            failures.append(f"loader status {status} exited {result.returncode} or had extra diagnostics")
    require(not failures, "; ".join(failures))


def rocky_fetch(source, transport, case, *, direct=False):
    metadata = source.split("<<'PREREQ_ROCKY_METADATA_PY'\n", 1)[1].split("\nPREREQ_ROCKY_METADATA_PY", 1)[0]
    tree = ast.parse(metadata)
    names = {"require", "fetch_repomd", "pub_404_authorised"}
    definitions = [node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names]
    clock = 100.0
    budgets = []
    contacted = []
    host = "dl.rockylinux.org"
    start = f"https://{host}/pub/rocky/10.2/BaseOS/x86_64/os/repodata/repomd.xml"
    redirected = f"{start}?test=redirect"

    class Response(io.BytesIO):
        status = 200

        def __init__(self, url):
            super().__init__(b"metadata")
            self.url = url

        def geturl(self):
            return self.url

        def read(self, size=-1):
            nonlocal clock
            body = super().read(size)
            if not body and case == "late_eof":
                clock += 45
            return body

    class Opener:
        def __init__(self, handlers):
            self.redirect = next(h for h in handlers if isinstance(h, request.HTTPRedirectHandler))

        def open(self, url, timeout=None):
            nonlocal clock
            url = url.full_url if isinstance(url, request.Request) else url
            contacted.append(url)
            budgets.append(timeout)
            if url == start and case == "redirect":
                clock += 5
                original = request.Request(url)
                original.timeout = timeout
                redirected_request = self.redirect.redirect_request(original, None, 302, "Found", {}, redirected)
                if redirected_request is None:
                    raise error.HTTPError(url, 302, "Found", {"Location": redirected}, None)
                redirect_timeout = getattr(redirected_request, "timeout", None)
                if redirect_timeout is None:
                    redirect_timeout = original.timeout
                return self.open(redirected_request, timeout=redirect_timeout)
            if case == "late_status":
                clock += 46
                raise error.HTTPError(url, 404, "Not found", {}, None)
            if url == start and case == "vault":
                clock += 5
                raise error.HTTPError(url, 404, "Not found", {}, None)
            return Response(url)

    def fake_curl(command, **kwargs):
        nonlocal clock
        require(command[0] == "curl", "unexpected subprocess in metadata fixture")
        contacted.append(command[-1])
        budgets.append(float(command[command.index("--max-time") + 1]))
        if command[-1] == start and case == "redirect":
            clock += 5
            out = f"\n302\n{redirected}".encode()
        elif case == "late_status":
            clock += 46
            out = b"\n404\n"
        elif command[-1] == start and case == "vault":
            clock += 5
            out = b"\n404\n"
        else:
            if case == "late_eof":
                clock += 45
            out = b"metadata\n200\n"
        return SimpleNamespace(returncode=0, stdout=out)

    globals_for_fetch = {
        "ROCKY_HOST": host,
        "os": SimpleNamespace(environ={}),
        "shutil": SimpleNamespace(which=lambda command: "fake-curl" if transport == "curl" else None),
        "signal": SimpleNamespace(signal=lambda *_: None, setitimer=lambda *_: None, SIGALRM=14, ITIMER_REAL=0),
        "subprocess": SimpleNamespace(run=fake_curl, PIPE=-1, DEVNULL=-3),
        "time": SimpleNamespace(monotonic=lambda: clock),
        "urllib": SimpleNamespace(request=SimpleNamespace(
            ProxyHandler=request.ProxyHandler, HTTPRedirectHandler=request.HTTPRedirectHandler,
            Request=request.Request, build_opener=lambda *handlers: Opener(handlers)), error=error),
        "urlsplit": urlsplit,
        "urljoin": urljoin,
        "release": "10.2",
        "channels": {"baseos": "BaseOS"},
        "repo": "baseos",
    }
    exec(compile(ast.Module(body=definitions, type_ignores=[]), "prereq-metadata", "exec"), globals_for_fetch)

    # Keep the real pub/vault decision and stop before any metadata processing.
    repo_loop = next(node for node in ast.walk(tree) if isinstance(node, ast.For)
                     and isinstance(node.iter, ast.Name) and node.iter.id == "repos")
    request_steps = []
    for node in repo_loop.body:
        request_steps.append(node)
        if isinstance(node, ast.Expr) and ast.unparse(node) == "require(status == 200 and repomd is not None)":
            break
    else:
        raise AssertionError("could not identify the repomd request boundary")

    try:
        if direct:
            fetch = globals_for_fetch["fetch_repomd"]
            parameters = next(node.args.args for node in definitions if node.name == "fetch_repomd")
            arguments = (start, 4194304, False, clock + 45) if len(parameters) == 4 else (start, 4194304, False)
            return fetch(*arguments)[:2], budgets, contacted
        exec(compile(ast.Module(body=request_steps, type_ignores=[]), "prereq-metadata-request", "exec"),
             globals_for_fetch)
    except (ValueError, TimeoutError):
        return None, budgets, contacted
    return (globals_for_fetch["status"], globals_for_fetch["repomd"]), budgets, contacted


def check_deadline(source):
    failures = []
    for transport in ("curl", "urllib"):
        for event in ("redirect", "vault"):
            response, budgets, contacted = rocky_fetch(source, transport, event)
            second = "?test=redirect" if event == "redirect" else "/vault/rocky/"
            if response != (200, b"metadata") or len(contacted) != 2 or second not in contacted[1]:
                failures.append(f"{transport} did not complete the expected {event}")
            elif len(budgets) != 2 or any(type(budget) not in (int, float) for budget in budgets):
                failures.append(f"{transport} missing bounded timeout across {event}: {budgets!r}")
            elif not (0 < budgets[1] < budgets[0] <= 45):
                failures.append(f"{transport} did not decrease budget across {event}: {budgets!r}")
        for event in ("late_eof", "late_status"):
            response, budgets, contacted = rocky_fetch(source, transport, event)
            if response is not None or len(budgets) != 1 or len(contacted) != 1:
                failures.append(f"{transport} accepted {event} or did not observe it once")
        response, budgets, contacted = rocky_fetch(source, transport, "late_status", direct=True)
        if response is not None or len(budgets) != 1 or len(contacted) != 1:
            failures.append(f"{transport} returned a late HTTP status to the fallback decision")
    require(not failures, "; ".join(failures))


CELLS = {
    "IT-268": check_export_policy,
    "IT-269": check_publication_policy,
    "IT-270": check_reuse_policy,
    "IT-270b": check_home_lookup,
    "IT-271": check_deadline,
    "IT-272": check_migration,
    "IT-273": check_trust_status,
}


def main():
    if len(sys.argv) == 4 and sys.argv[1] == "runtime-tree":
        path, signed_archive = map(Path, sys.argv[2:])
        try:
            check_runtime_tree(path, signed_archive)
        except (AssertionError, OSError) as problem:
            print(problem)
            return 1
        return 0
    cell, source_path = sys.argv[1:]
    source = Path(source_path).read_text(encoding="utf-8")
    try:
        CELLS[cell](source)
    except AssertionError as problem:
        print(f"FAIL {cell} {problem}")
        return 1
    print(f"ok   {cell} D357 contract")
    return 0


def check_runtime_tree(path, signed_archive):
    for directory in (path.parent, path):
        info = directory.lstat()
        require(stat.S_ISDIR(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o700
                and info.st_uid == os.geteuid(), f"{directory.name}: expected private owned directory")
    with tarfile.open(signed_archive, "r:gz") as archive:
        expected = {member.name: member for member in archive if member.name != "cortex"}
        observed = {entry.relative_to(path).as_posix(): entry for entry in path.rglob("*")}
        require(observed.keys() == expected.keys(), "runtime view has a different signed member set")
        for name, member in expected.items():
            entry = observed[name]
            info = entry.lstat()
            require(stat.S_IMODE(info.st_mode) == member.mode and info.st_uid == os.geteuid(),
                    f"{name}: runtime mode or owner differs")
            if member.isdir():
                require(stat.S_ISDIR(info.st_mode), f"{name}: expected real directory")
            else:
                require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, f"{name}: expected single-link regular file")
                with archive.extractfile(member) as signed:
                    require(entry.read_bytes() == signed.read(), f"{name}: runtime bytes differ from the signed member")


if __name__ == "__main__":
    sys.exit(main())
