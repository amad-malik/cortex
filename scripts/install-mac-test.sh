#!/bin/sh
# Logic test for mac/install-mac.sh (the Mac installer, OPTION C of the maintainer: its OWN file, in mac/ and NOT in deploy/ because scripts/release.sh copies the whole deploy/ tree into the LINUX release (the maintainer (1)); deploy/install.sh and the Linux includes are NOT touched) with a FAKE docker, a FAKE launchd tool, a FAKE
# rendering gate and FAKE GNU and BSD tool directories: no container, no network, no real secret, no Mac. It judges install-mac.sh's OWN logic against fakes: it does NOT prove that Docker Desktop, Homebrew's GNU
# tools, Apple's /bin/sh (bash 3.2.57), ssh-keygen -Y or launchd behave as the fakes say: ASK-A-MAC / NOT RUN until M-6 (a real Mac). THE CELLS ARE THE SPECIFICATION (test first): against the scaffold every BEHAVIOUR cell FAILS; IT-M10e checks the pinned Linux installer and fetch include. IT-M12 checks the shape of the Mac installer.
# Run it through the admission shim like any test: scripts/cv2-admit-shim sh scripts/install-mac-test.sh
# Design: the internal design notes. Conditions: the maintainer, the maintainer,.
set -eu

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$here/..
mac=${INSTALL_MAC_SH:-"$repo/mac/install-mac.sh"}
# the release's own check tests THIS tree's installer: a substituted installer (INSTALL_MAC_SH, which only the mutation run sets) under INSTALL_MAC_REQUIRE_ALL=1 is refused before anything runs
if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ] && [ -n "${INSTALL_MAC_SH:-}" ]; then echo "FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_SH set: the release check tests the installer of this tree, not another one"; exit 1; fi
if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ] && [ "${INSTALL_MAC_NO_SELFRUN:-0}" = 1 ]; then echo "FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_NO_SELFRUN=1: the release check runs every cell"; exit 1; fi
if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ] && [ "${INSTALL_MAC_INNER:-0}" = 1 ]; then echo "FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_INNER=1: the release check runs every cell"; exit 1; fi
# and a narrowed run (INSTALL_MAC_ONLY, which only the mutation run sets) is no release check either
if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ] && [ -n "${INSTALL_MAC_ONLY:-}" ]; then echo "FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_ONLY set: the release check runs every cell"; exit 1; fi
# The pinned tool runs on the Linux verification host. Release checks always
# require it. A native Mac test-kit run still uses the Mac's own sh.
if [ "${INSTALL_MAC_INNER:-0}" != 1 ] && [ -z "${INSTALL_MAC_ONLY:-}" ] &&
   { [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ] || [ "$(uname -s)" = Linux ]; }; then
  python3 -I -B "$here/install-mac-bash32-check.py" || { echo "FAIL IT-M00 the Bash 3.2.57 compatibility gate"; exit 1; }
fi
lin="$repo/deploy/install.sh"   # the LINUX installer: read by the parity cells and the byte-identity cell only
# the test homes live under a FIXED root that Docker Desktop shares on a Mac (/tmp is under /private: both are in the installer's own list), NOT under $TMPDIR: the release run puts TMPDIR inside the git tree (release.sh: <root>/target/release-work.XXXXXXXX),
# where the installer's own home check (correctly) refuses 'not under a folder that Docker Desktop shares' (the maintainer, the 11 Nov IT-55b class ). The check stays real: no seam widens the shared list.
T=$(mktemp -d /tmp/cortex-mac-test.XXXXXXXX)
trap 'rm -rf "$T"' EXIT

# IT-M10e pins the Mac include and the Linux installer and fetch include
# from the reviewed private merge. Linux uses the signed fetch improvements
# from the Mac parent and the installer reconciles changes from both parents.
MAC_FETCH_BLOB=ff6059927beaba030594e27e0c336375dd6b1a9c
LINUX_FETCH_BLOB=64812ef109161441852fbfa90dad05355376c40f
LINUX_BLOB=fb95a2bfdd307a99569e90e1c42b36c401754504
# the file-secret mode: DRAFT 0444 inside a 0700 directory (Compose ignores uid, gid and mode of a FILE secret); THE DECISION IS the maintainer's OR the maintainer's, NOT MINE: change this one line when it is ruled
SECRET_MODE=444
# the Docker Desktop memory floor (the maintainer's M-1b plan: 3.5 GB of limits) and the Compose floor are DRAFTS: ASK-A-MAC
MEM_FLOOR_NOTE="3.5 GB"

mkdir -p "$T/bin" "$T/state" "$T/home"
: > "$T/log"
FAKE_LOG="$T/log"; FAKE_STATE="$T/state"; export FAKE_LOG FAKE_STATE
TOKSUF='-0123456789abcdefghijklmnopqrstuv'; export TOKSUF   # every token the fake server makes is FAKE-TOKEN-<n> and this suffix: 45 bytes, no final newline (a real token is longer than 16 bytes and ends without one)

# ---- the FAKE docker: records its arguments; simulates only what install-mac.sh calls (the Docker Desktop CLI) -----------------------------------------------------------------------------
cat > "$T/bin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >> "$FAKE_LOG"
[ -z "${FAKE_ENV_DUMP:-}" ] || env >> "$FAKE_ENV_DUMP"   # (the maintainer item 04) the cell reads the environment a CHILD of the installer gets: a secret in it is a finding
# ctr_file PATH: the file of the fake container's file system for that path (the bootstrap token's own path keeps the name the cells have always read; any other path is another file)
ctr_file() { case $1 in /run/cortex/bootstrap.token) printf '%s' "$FAKE_STATE/bootstrap.token" ;; *) printf '%s' "$FAKE_STATE/ctr-$(printf '%s' "$1" | tr '/' '_')" ;; esac; }
# FAKE_DOCKER_DOWN: 1 = always down; auto (D176) = down until the fake 'open' has run, then it answers after FAKE_DOCKER_LATE calls
down=${FAKE_DOCKER_DOWN:-0}
if [ "$down" = auto ]; then
  if [ -f "$FAKE_STATE/docker-started" ]; then n=$(cat "$FAKE_STATE/docker-calls" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_STATE/docker-calls"; if [ "$n" -gt "${FAKE_DOCKER_LATE:-0}" ]; then down=0; else down=1; fi; else down=1; fi
fi
case $1 in
  container) [ "${FAKE_DOCKER_HANG:-0}" != 1 ] || { : > "$FAKE_STATE/hang-inspect"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; } ;;   # (D176-MIKE-04) 'container inspect' of the port refusal stalls too
  version|--version) [ "$down" != 1 ] || { echo "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" >&2; exit 1; }; echo "Docker version 27.3.1" ;;
  info) if [ "${FAKE_DOCKER_HANG:-0}" = info2 ]; then ic=$(cat "$FAKE_STATE/info-calls" 2>/dev/null || echo 0); ic=$((ic + 1)); echo "$ic" > "$FAKE_STATE/info-calls"; if [ "$ic" -ge 2 ]; then : > "$FAKE_STATE/hang-info"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; fi; fi   # the SECOND 'docker info' stalls (the machine look's own) (D176-MIKE-06)
        if [ "${FAKE_DOCKER_HANG:-0}" = 1 ] || { [ "${FAKE_DOCKER_HANG:-0}" = after-open ] && [ -f "$FAKE_STATE/docker-started" ]; }; then : > "$FAKE_STATE/hang-info"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; fi   # a daemon that never answers (D176-MIKE-04): the program IS sleep after the exec, so a TERM to its process id ends it
        [ "$down" != 1 ] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }; echo "Operating System: ${FAKE_DOCKER_OS:-Docker Desktop}"; echo "Total Memory: ${FAKE_DOCKER_MEM:-8GiB}"; [ ! -f "$PQ/fake-info-extra" ] || cat "$PQ/fake-info-extra" ;;   # an extra line another field of an engine may carry (D176-MIKE-17)   # (D176-MIKE-07) the engine says who it is: Docker Desktop, or another (FAKE_DOCKER_OS)
  compose)
    shift
    while [ "${1:-}" = -f ]; do shift 2; done
    case ${1:-} in
      version) if [ "${FAKE_DOCKER_HANG:-0}" = compose ]; then : > "$FAKE_STATE/hang-compose"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; fi   # the SECOND call stalls after 'docker info' answered (D176-MIKE-06)
               [ "${FAKE_COMPOSE_MISSING:-0}" != 1 ] || { echo "docker: 'compose' is not a docker command." >&2; exit 125; }; echo "Docker Compose version ${FAKE_COMPOSE_VERSION:-v2.29.1}" ;;
      *) echo "CORTEX_SERVER_IMAGE=${CORTEX_SERVER_IMAGE-unset} CORTEX_DB_IMAGE=${CORTEX_DB_IMAGE-unset} CORTEX_SECRETS_DIR=${CORTEX_SECRETS_DIR-unset}" >> "$FAKE_STATE/compose.env"
         case " $* " in
           *" up "*) [ "${FAKE_COMPOSE_FAIL:-0}" != 1 ] || exit 1; echo 1 > "$FAKE_STATE/generation"; echo "${CORTEX_PORT:-8601}" > "$FAKE_STATE/port" ;;
           *" build "*) exit 1 ;;   # nothing is built on Docker Desktop: a build is a failure the cells see
         esac ;;
    esac ;;
  load) [ "${FAKE_LOAD_FAIL:-0}" != 1 ] || exit 1 ;;
  image) [ "${2:-}" = inspect ] || { echo "docker: 'image $2' is not a docker command (only inspect exists)" >&2; exit 125; } ;;   # Docker has no 'image exists' (that is Podman's)
  secret) echo "SECRETCALL $*" >> "$FAKE_STATE/secret.calls"; exit 99 ;;   # no runtime secret on the Docker path: any such call is a finding
  port) if [ "${FAKE_DOCKER_HANG:-0}" = port ]; then : > "$FAKE_STATE/hang-port"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; fi   # 'docker port' stalls (D176-MIKE-06)
        [ -f "$FAKE_STATE/port" ] || exit 125
        if [ -f "$FAKE_STATE/summary-phase" ]; then   # (the maintainer ) from the summary's first call on, 'docker port' can name ANOTHER port or answer nothing: a server that does not own this port
          [ "${FAKE_PORT_EMPTY_LATE:-0}" != 1 ] || exit 0
          [ -z "${FAKE_PORT_LATE:-}" ] || { echo "127.0.0.1:$FAKE_PORT_LATE"; exit 0; }
        fi
        echo "127.0.0.1:$(cat "$FAKE_STATE/port")" ;;
  inspect) [ "${FAKE_INSPECT_FAIL:-0}" != 1 ] || exit 1
    [ "${FAKE_DOCKER_HANG:-0}" != inspect ] || { { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; }   # every 'docker inspect' stalls (D176-MIKE-16)
    if [ "${FAKE_DOCKER_HANG:-0}" = inspect-migrate ]; then case $3 in *State.ExitCode*) { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25 ;; esac; fi   # only the migrate inspect stalls
    case $3 in
      *State.ExitCode*) echo "exited 0" ;;
      *) if [ "${FAKE_HEALTH_LATE:-0}" = 1 ] && [ -f "$FAKE_STATE/summary-phase" ]; then fk_h=unhealthy
         elif [ "${FAKE_DB_UNHEALTHY_LATE:-0}" = 1 ] && [ "${4:-}" = cv2-s5-db ] && [ -f "$FAKE_STATE/summary-phase" ]; then fk_h=unhealthy   # (the maintainer ) ONLY the database container, once the summary has begun
         else fk_h="${FAKE_HEALTH:-healthy}"; fi
         case $3 in
           *State.Status*) fk_s=running; if [ "${FAKE_EXITED_LATE:-}" = "${4:-}" ] && [ -n "${4:-}" ] && [ -f "$FAKE_STATE/summary-phase" ]; then fk_s=exited; fi; if [ "${FAKE_EXITED:-}" = "${4:-}" ] && [ -n "${4:-}" ]; then fk_s=exited; fi; if [ -f "$FAKE_STATE/peer-server-down" ] && [ "${4:-}" = cv2-s5-server ]; then fk_s=exited; fi; echo "$fk_s $fk_h" ;;   # (ellis 8f149169) a stopped container keeps its last health field
           *) echo "$fk_h" ;;
         esac ;;
    esac ;;
  exec)
    shift
    while [ "${1#-}" != "$1" ]; do if [ "$1" = --user ] || [ "$1" = --env ]; then shift 2; else shift; fi; done   # skip flags such as -i, --user NAME and --env NAME=VALUE
    shift                                        # the container name
    case $1 in
      psql) case " $* " in *"identity.names"*) [ "${FAKE_DOCKER_HANG:-0}" != lookup ] || { : > "$FAKE_STATE/hang-lookup"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; }   # the whole lookup stalls (SPEC r3, LSUM-MIKE-10)
          [ "${FAKE_PROJECT_LOOKUP_FAIL:-0}" != 1 ] || exit 1; printf '%s\n' "${FAKE_PROJECT_ID-11111111-2222-3333-4444-555555555555}"; exit 0 ;; esac   # SPEC r2: the installer's own lookup of the project's id (read only)
            case " $* " in *" -tAc "*) [ "${FAKE_HBA_FAIL:-0}" != 1 ] || exit 1; echo "${FAKE_HBA_RAW:-${FAKE_HBA_TRUST:-0}}"; exit 0 ;; esac; [ "${FAKE_ROLES_FAIL:-0}" != 1 ] || exit 1; cat >> "$FAKE_STATE/roles.sql" ;;
      /usr/local/bin/cortex-server)
        if [ "${2:-}" = install-credential ]; then   # (0.2.3 H4, the Linux fake's twin) the fake core at the contract's surface: install-credential issue --label L --operator O --reason R --token-file F; the value goes ONLY to the file F inside the container (ctr_file)
          shift 2; ic_sub=${1:-}; shift
          ic_label="" ic_op="" ic_reason="" ic_file=""
          while [ $# -gt 0 ]; do case $1 in --label) ic_label=$2; shift 2 ;; --operator) ic_op=$2; shift 2 ;; --reason) ic_reason=$2; shift 2 ;; --token-file) ic_file=$2; shift 2 ;; *) echo "unexpected argument" >&2; exit 2 ;; esac; done
          printf 'install-credential %s label=%s operator=%s reason=%s file=%s\n' "$ic_sub" "$ic_label" "$ic_op" "$ic_reason" "$ic_file" >> "$FAKE_STATE/ic.calls"
          [ "$ic_sub" = issue ] || exit 64
          case ${FAKE_IC_MODE:-ok} in
            exists) [ "${FAKE_IC_LOCK_HOME:-0}" != 1 ] || chmod 500 "${FAKE_IC_HOME:-/nonexistent}"   # (0.2.3 H4 rework 15) the folder of the home is locked while the core refuses: the removal of the host stage then FAILS (a user who is not root cannot remove a file from a folder without write permission); the cell unlocks it after the run
                    echo "installation_credential_exists" >&2; exit 1 ;;
            fail) echo "core failed: ${FAKE_IC_VALUE:-ctx2_decoyvalue}" >&2; echo "${FAKE_IC_VALUE:-ctx2_decoyvalue}"; [ "${FAKE_IC_SIG_AT:-}" != corefail ] || "$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}"; exit 1 ;;
            refuse) echo "lingering_off" >&2; exit 1 ;;   # (0.2.3 H4 rework 13, vera 501d74c) the AGREED record of the contract: exit 1, stderr exactly one closed name, stdout empty
            refusenoisy) echo "lingering_off ${FAKE_IC_VALUE:-ctx2_decoyvalue}" >&2; exit 1 ;;   # the name with a value beside it: NOT the agreed record (the substring match accepted it)
            refusestdout) echo "lingering_off"; exit 1 ;;   # the name on the WRONG channel (stdout), stderr empty
            refuseexit2) echo "lingering_off" >&2; exit 2 ;;   # the name on stderr with ANOTHER exit status
            existsnoisy) echo "unexpected: installation_credential_exists ${FAKE_IC_VALUE:-ctx2_decoyvalue}" >&2; exit 1 ;;   # a longer text that merely CONTAINS the name: an unknown failure, never a skip
            existsstdout) echo "installation_credential_exists"; exit 1 ;;   # the exists name on stdout only
            existsexit2) echo "installation_credential_exists" >&2; exit 2 ;;   # the exists name on stderr with another exit status
          esac
          if [ -f "$FAKE_STATE/ic.active.$ic_label" ]; then echo "installation_credential_exists" >&2; exit 1; fi
          ic_path=$(ctr_file "$ic_file")
          if [ -e "$ic_path" ] || [ -L "$ic_path" ]; then echo "file exists" >&2; exit 1; fi   # O_EXCL and O_NOFOLLOW: a name that exists, a link included, is refused
          ic_n=$(cat "$FAKE_STATE/ic.count" 2>/dev/null || echo 0); ic_n=$((ic_n + 1)); echo "$ic_n" > "$FAKE_STATE/ic.count"
          [ -z "${FAKE_IC_VALUE_FILE:-}" ] || FAKE_IC_VALUE=$(cat "$FAKE_IC_VALUE_FILE")   # a value with a newline in it (a cell cannot pass one through env words)
          ic_val="${FAKE_IC_VALUE:-ctx2_$(printf '%032d' "$ic_n").fakecredential$ic_n}"
          ( umask 077; if [ "${FAKE_IC_FINAL_NL:-0}" = 1 ]; then printf '%s\n' "$ic_val"; else printf '%s' "$ic_val"; fi > "$ic_path" )   # the secret bytes only, no final newline (FAKE_IC_FINAL_NL=1: one final newline, for the whole-file cell)
          printf '%s' "$ic_val" > "$FAKE_STATE/ic.active.$ic_label"
          [ "${FAKE_IC_SERVER_DOWN_AFTER_ISSUE:-0}" != 1 ] || : > "$FAKE_STATE/peer-server-down"
          [ "${FAKE_IC_SIG_AT:-}" != core ] || "$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}"   # the boundary: the core's call has done its work and is about to return
          exit 0
        fi
        # `bootstrap --project P --lead L --token-file F`: the token goes to the file INSIDE the container (its /run/cortex/bootstrap.token: the container's /run, not the Mac's)
        [ "${FAKE_BOOTSTRAP_FAIL:-0}" != 1 ] || exit 1
        [ "${FAKE_DOCKER_HANG:-0}" != bootstrap ] || { : > "$FAKE_STATE/hang-bootstrap"; while [ ! -f "$FAKE_STATE/bootstrap-release" ]; do sleep 0.2; done; }   # the bootstrap waits until released (a contender meets the reservation meanwhile)
        n=$(cat "$FAKE_STATE/count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$FAKE_STATE/count"
        tf=""; while [ "$#" -gt 0 ]; do [ "$1" != --token-file ] || tf=${2:-}; shift; done; [ -n "$tf" ] || exit 1
        if [ "${FAKE_TOKEN_NL:-0}" = 1 ]; then printf 'FAKE-TOKEN-%s%s\n' "$n" "$TOKSUF" > "$(ctr_file "$tf")"; else printf 'FAKE-TOKEN-%s%s' "$n" "$TOKSUF" > "$(ctr_file "$tf")"; fi ;;   # a real token has NO final newline (FAKE_TOKEN_NL=1 is for the RED run against a tree that cannot read one: it makes the old, newline-ended shape, so the OTHER faults show on their own)
      sh)   # (0.2.3 H4) a shell snippet run against the container's files: the path argument is the container's file (ctr_file)
        shift; [ "${1:-}" = -c ] || exit 64
        sh_script=$2; shift 3
        sh_arg=$(ctr_file "${1:-}")
        /bin/sh -c "$sh_script" sh "$sh_arg"; sh_rc=$?
        if [ "${FAKE_IC_SIG_AT:-}" = copy ]; then
          case ${1:-} in /run/cortex/installation.*.token)
            printf '%s\n' "$1" > "$FAKE_STATE/ic.sig.copy.path"
            "$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}" ;;   # the installation credential copy-out, never the earlier lead-token copy
          esac
        fi
        exit "$sh_rc" ;;
      cat) if [ "${FAKE_CAT_FAIL_ONCE:-0}" = 1 ] && [ ! -f "$FAKE_STATE/catfailed" ]; then : > "$FAKE_STATE/catfailed"; exit 1; fi
           [ "${FAKE_CAT_EMPTY:-0}" != 1 ] || exit 0
           cat "$(ctr_file "${2:-}")" || exit $?
           if [ "${FAKE_LEAD_SIG_AT:-}" = copy ] && [ "${2:-}" = /run/cortex/bootstrap.token ]; then
             printf '%s\n' "$2" > "$FAKE_STATE/lead.sig.copy.path"
             "$FAKE_SIG_BIN" "${FAKE_LEAD_SIG:-TERM}" || exit $?
           fi ;;
      rm) case "$*" in "rm -f /run/cortex/installation."*)   # (0.2.3 H4) the installation credential's copy, by its exact name (a link is removed itself)
            printf '%s\n' "$*" >> "$FAKE_STATE/ic.rm.calls"
            [ -z "${FAKE_IC_ORDER_OUT:-}" ] || { if grep -q '^problem: ' "$FAKE_IC_ORDER_OUT" 2>/dev/null; then echo after-problem; else echo before-problem; fi; } >> "$FAKE_STATE/ic.rm.order"   # where the removal falls: before the stop's problem line (at once) or after it (the abort cleanup)
            [ "${FAKE_IC_RM_FAIL:-0}" != 1 ] || exit 1   # (0.2.3 H4 rework 13, vera 501d74c point 2) the removal of the installation credential's copy FAILS and the copy stays (after the call is recorded)
            rm -f "$(ctr_file "${3:-}")"
            if [ "${FAKE_IC_SIG_AT:-}" = published ] && [ -f "${FAKE_IC_HOME:-/nonexistent}/${3#/run/cortex/}" ]; then "$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}"; fi   # the boundary: the file is published and the container copy is gone
            exit 0 ;; esac
          if [ -n "${FAKE_RM_SIG:-}" ]; then rsc=$(cat "$FAKE_STATE/rmsig.count" 2>/dev/null || echo 0); rsc=$((rsc + 1)); echo "$rsc" > "$FAKE_STATE/rmsig.count"; [ "$rsc" != "${FAKE_RM_SIG_ON:-2}" ] || { : > "$FAKE_STATE/rmsig.fired"; kill -"$FAKE_RM_SIG" "$PPID"; }; fi   # (W1-304a) a SECOND signal during the exit handler's removal of the server's copy
          [ -z "${FAKE_RES_PROBE:-}" ] || { if [ -d "$FAKE_RES_PROBE" ]; then echo held; else echo free; fi; } >> "$FAKE_STATE/rm.res"   # the cell names the reservation directory: each removal of the server's copy records whether the reservation was still held
          if [ "${FAKE_DOCKER_HANG:-0}" = rm2once ]; then rmc=$(cat "$FAKE_STATE/rmcount" 2>/dev/null || echo 0); rmc=$((rmc + 1)); echo "$rmc" > "$FAKE_STATE/rmcount"; [ "$rmc" != 2 ] || { : > "$FAKE_STATE/hang-rm"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; }; [ "${FAKE_RM_KEEP:-0}" != 1 ] || [ "$rmc" -lt 3 ] || exit 1; fi   # (the maintainer, IT-M84) ONE-SHOT: only the drop after the publication stalls; with FAKE_RM_KEEP=1 every later removal FAILS (exit 1) and LEAVES the copy (a failed drop: the handler must say so, the maintainer )
          if [ "${FAKE_DOCKER_HANG:-0}" = rm2 ]; then rmc=$(cat "$FAKE_STATE/rmcount" 2>/dev/null || echo 0); rmc=$((rmc + 1)); echo "$rmc" > "$FAKE_STATE/rmcount"; [ "$rmc" -lt 2 ] || { : > "$FAKE_STATE/hang-rm"; { echo $$ >> "$PQ/hang-pids"; } 2>/dev/null; exec sleep 30.25; }; fi   # the drop of the token copy that follows the PUBLICATION of the token file stalls (MACSUM-MIKE-02)
          [ "${FAKE_EXEC_RM_FAIL:-0}" != 1 ] || exit 1
          [ "${FAKE_EXEC_STRICT_PATH:-0}" != 1 ] || [ "$*" = "rm -f /run/cortex/bootstrap.token" ] || exit 1   # with the variable set only the token copy's own path counts as that file (default OFF)
          rm -f "$(ctr_file "${3:-}")" ;;
    esac ;;
esac
FAKE
chmod +x "$T/bin/docker"
# (0.2.3 H4) fake-sig-installer SIGNAL: a SIGNAL to the installer's MAIN shell, once (the marker ic.sig.sent): the top-most ancestor of the calling fake whose command line holds /install.sh (the joined installer) or install-mac.sh (the copy); the shell handles it right after the command that is running returns, so each use is a BOUNDARY. A subshell of the installer has the same command line: the TOP-most one is the main shell.
cat > "$T/bin/fake-sig-installer" <<'FAKE'
#!/bin/sh
[ ! -e "$FAKE_STATE/ic.sig.sent" ] || exit 0
p=$PPID; top=""
while [ "$p" -gt 1 ] 2>/dev/null; do
  case $(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null) in *"/install.sh "*|*"install-mac.sh "*) top=$p ;; esac
  p=$(awk '{ print $4 }' "/proc/$p/stat" 2>/dev/null) || break
  [ -n "$p" ] || break
done
[ -n "$top" ] || exit 0
kill -"${1:-TERM}" "$top" || exit $?
: > "$FAKE_STATE/ic.sig.sent"
FAKE
chmod +x "$T/bin/fake-sig-installer"; FAKE_SIG_BIN="$T/bin/fake-sig-installer"; export FAKE_SIG_BIN
# curl: the server's open health document (GET /v2/health)
mkdir -p "$T/bin-curl"
cat > "$T/bin-curl/curl" <<'FAKE'
#!/bin/sh
echo "curl $*" >> "$FAKE_LOG"
[ -z "${FAKE_ENV_DUMP:-}" ] || env >> "$FAKE_ENV_DUMP"
[ "${FAKE_CURL_FAIL:-0}" != 1 ] || exit 22
published_port=$(cat "$FAKE_STATE/port" 2>/dev/null || echo none)
case "$*" in *":$published_port/"*) ;; *) exit 7 ;; esac
# D181 item C: the summary's two real calls. -o X suppresses the body (as curl does); -w FORMAT with http_code prints the status; -K - reads a curl configuration on STDIN (the installer sends the bearer token that way: the fake keeps it in a state file for the cells, never in the log)
wfmt=""; cfg=0; outf=""; prev=""
for a in "$@"; do [ "$prev" != -w ] || wfmt=$a; [ "$prev" != -K ] || cfg=1; [ "$prev" != -o ] || outf=$a; prev=$a; done
cfgin=""; [ "$cfg" != 1 ] || cfgin=$(cat)
if [ "${1:-}" != -q ] && [ -n "${CURL_HOME:-}" ] && [ -f "$CURL_HOME/.curlrc" ]; then crc_t=$(sed -n 's/^trace *= *//p' "$CURL_HOME/.curlrc"); [ -z "$crc_t" ] || printf '%s\n' "$cfgin" >> "$crc_t"; fi
case "$*" in
  *"/v2/install/interface"*)   # (0.2.3 H4) the audited probe: 200 with the versions for a token the fake core issued (ic.active.<label>), 401 for any other; the bearer arrives on STDIN as a curl configuration, the two headers on the command line
    tok=""; if [ "$cfg" = 1 ]; then tok=$(printf '%s\n' "$cfgin" | sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p'); fi
    code=401; for af in "$FAKE_STATE"/ic.active.*; do [ -f "$af" ] || continue; [ "$(cat "$af")" != "$tok" ] || code=200; done
    [ -z "${FAKE_IC_PROBE_HTTP:-}" ] || code=$FAKE_IC_PROBE_HTTP
    [ "${FAKE_IC_SIG_AT:-}" != probe ] || "$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}"   # the boundary: the probe's request is running
    if [ -z "$outf" ] && [ "$code" = 200 ]; then if [ -n "${FAKE_IC_PROBE_BODY:-}" ]; then printf '%s' "$FAKE_IC_PROBE_BODY"; else printf '{"versions":["1.0","1.1"]}'; fi; fi
    case $wfmt in *http_code*) printf '\n%s' "$code" ;; esac
    exit 0 ;;
  *"/v2/whoami"*)
    tok=""; if [ "$cfg" = 1 ]; then tok=$(printf '%s\n' "$cfgin" | sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p'); printf '%s\n' "$tok" >> "$FAKE_STATE/whoami.tokens"; fi
    pj=${FAKE_WHOAMI_PROJECT-11111111-2222-3333-4444-555555555555}; case $tok in FAKE-TOKEN-OTHER-*) pj=22222222-3333-4444-5555-666666666666 ;; esac   # a token of a same-named lead of ANOTHER project (SUM-16)
    code=200; case $tok in FAKE-TOKEN-*) ;; *) code=401 ;; esac; [ "${FAKE_WHOAMI:-}" != 401 ] || code=401; [ -z "${FAKE_WHOAMI_BADTOKEN:-}" ] || [ "$tok" != "$FAKE_WHOAMI_BADTOKEN" ] || code=401; [ "${FAKE_WHOAMI:-}" != 401json ] || code=401
    if [ -z "$outf" ]; then
      if [ -n "${FAKE_WHOAMI_BODY:-}" ] && [ "$code" = 200 ]; then cat "$FAKE_WHOAMI_BODY"   # (the maintainer item 8) a body the cell wrote: nested, duplicate, mistyped, oversized
      elif [ "$code" = 200 ] || [ "${FAKE_WHOAMI:-}" = 401json ]; then printf '{"installation":"i","project":"%s","worker":"wid","name":"%s","kind":"%s","role":"%s","team":"t","job_roles":[],"token_id":"%s","expires_at":null,"renew_due":null}' "$pj" "${FAKE_LEAD_NAME:-lead}" "${FAKE_WHOAMI_KIND:-worker}" "${FAKE_WHOAMI_ROLE:-project_lead}" "${FAKE_WHOAMI_TID-tid-$(t=${tok#FAKE-TOKEN-}; printf '%s' "${t%"$TOKSUF"}")}"; else printf '{"error":"unauthorized"}'; fi
    fi
    case $wfmt in *http_code*) printf '\n%s' "$code" ;; esac
    exit 0 ;;
  *"/v2/health/ready"*)
    case $wfmt in
      '\n%{http_code}')
        [ "$prev" = "http://127.0.0.1:$published_port/v2/health/ready" ] &&
          [ "$(cat "$FAKE_STATE/generation" 2>/dev/null)" = 1 ] || exit 7
        [ "$cfg" = 0 ] || exit 99
        case " $* " in *' -H '*|*' --header '*) exit 99 ;; esac
        printf '{"ok":true}\n%s' "${FAKE_HEALTH_CODE:-200}"; exit 0 ;;
      *http_code*) : > "$FAKE_STATE/summary-phase"; printf '%s' "${FAKE_HEALTH_CODE:-200}"; exit 0 ;;
    esac ;;
esac
printf '{"state":"ready","version":"%s","ready":true,"pieces":[]}\n' "${FAKE_SERVER_VERSION:-0.2.1-rc.2}"
FAKE
chmod +x "$T/bin-curl/curl"
# the fault wrapper (the Linux suite's idiom): FAKE_FI is a ';' list of "<command>=<text>[@N]": a call of this command whose arguments contain <text> FAILS; @N only the Nth such call
mkdir -p "$T/bin-fi"
cat > "$T/bin-fi/fi" <<'FIEOF'
#!/bin/sh
me=${0##*/}
fi_old=$IFS; IFS=';'
for fi_spec in ${FAKE_FI:-}; do
  IFS=$fi_old
  case $fi_spec in "$me="*)
    pat=${fi_spec#*=}; nth=""; case $pat in *@[0-9]*) nth=${pat##*@}; pat=${pat%@*} ;; esac
    case " $* " in *"$pat"*)
      if [ -n "$nth" ]; then
        n=0; [ -z "${FAKE_FI_COUNT:-}" ] || n=$(cat "$FAKE_FI_COUNT.$me" 2>/dev/null || echo 0); n=$((n + 1)); [ -z "${FAKE_FI_COUNT:-}" ] || echo "$n" > "$FAKE_FI_COUNT.$me"
        [ "$n" = "$nth" ] || { IFS=';'; continue; }
      fi
      echo "fake $me: refused ($pat)" >&2; exit 1 ;;
    esac ;;
  esac
  IFS=';'
done
IFS=$fi_old
case ${FAKE_FI_STALL:-} in "$me="*)   # the first matching call records its process identity before replacing itself with sleep
  case " $* " in *"${FAKE_FI_STALL#*=}"*)
    if [ -n "${FAKE_FI_COUNT:-}" ] && [ ! -e "$FAKE_FI_COUNT.stalled" ]; then
      # After stripping the PID and parenthesized command, stat field 22 (start time) is field 20.
      fi_start=$(awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$$/stat" 2>/dev/null) || fi_start=""
      printf '%s %s\n' "$$" "$fi_start" > "$FAKE_FI_COUNT.stalled"
      exec sleep 30
    fi ;; esac ;;
esac
PATH=/usr/bin:/bin exec "$me" "$@"
FIEOF
chmod +x "$T/bin-fi/fi"; for c in mv cp chmod mkdir rm ln ls; do cp "$T/bin-fi/fi" "$T/bin-fi/$c"; done
# the GNU and BSD tool directories of the seam startup check (the maintainer (B)): the seams point at Homebrew's GNU tools at two FIXED absolute paths; a tool must exist there AND say GNU in its --version text
# gnu_dir <dir> [BSD tool name...]: the six tools; a tool named in the list says it is a BSD tool; a tool missing from the directory is simply not made
GNU_TOOLS="gsha256sum gfind gstat gtar gmv gln"
gnu_dir() {
  gd=$1; shift; rm -rf "$gd"; mkdir -p "$gd"
  for gt in $GNU_TOOLS; do
    case " $* " in *" -$gt "*) continue ;; esac     # '-gfind' in the list: the tool is MISSING
    if case " $* " in *" $gt "*) true ;; *) false ;; esac; then gtxt="$gt (bsdtar 3.5.3 - libarchive 3.5.3)"; else gtxt="$gt (GNU coreutils) 9.5"; fi
    printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "GNUVERSION %s" >> "$FAKE_LOG"; echo "%s"; exit 0; }\necho "GNUTOOL %s $*" >> "$FAKE_LOG"\nexit 0\n' "$gt" "$gtxt" "$gt" > "$gd/$gt"; chmod +x "$gd/$gt"
  done
}
gnu_dir "$T/gnu-ok"
# the Mac's own stat (BSD: stat -f '%u %Lp' -- PATH) on top of this Linux machine's stat, for the tests only; the installer assigns MAC_STAT itself, whole line, before any include, and a test lane include reassigns it.
# FAKE_STAT_UID='PATH=UID' makes ONE path report another owner; FAKE_STAT_FAIL=PATH makes ONE path uninspectable
mkdir -p "$T/bin-stat"
cat > "$T/bin-stat/stat" <<'FAKE'
#!/bin/sh
[ "${1:-}" = -f ] && [ "${2:-}" = '%u %Lp' ] && [ "${3:-}" = -- ] && [ "$#" -eq 4 ] || { echo "fake stat: unexpected arguments: $*" >&2; exit 2; }
p=$4
[ "${FAKE_STAT_FAIL:-}" != "$p" ] || exit 1
if /usr/bin/stat -c %u / >/dev/null 2>&1; then   # portable: ok the GNU branch of the fake; a Mac takes the BSD branch below
  u=$(/usr/bin/stat -c %u -- "$p") || exit 1
  m=$(/usr/bin/stat -c %a -- "$p") || exit 1
else
  u=$(/usr/bin/stat -f %u -- "$p") || exit 1
  m=$(/usr/bin/stat -f %Lp -- "$p") || exit 1
fi
case ${FAKE_STAT_UID:-} in "$p="*) u=${FAKE_STAT_UID#*=} ;; esac
echo "$u $m"
FAKE
chmod +x "$T/bin-stat/stat"
T_STAT="$T/bin-stat/stat"; export T_STAT
mkdir -p "$T/apps/Docker.app"; T_DAPP="$T/apps/Docker.app"; export T_DAPP   # Docker Desktop is the APP (-MIKE-05): the cells that run the real prerequisite include on this machine give it one (a test lane reassigns MAC_DOCKER_APP like the other fixed places)

PATH="$T/bin:$T/bin-curl:$PATH"; export PATH
# is_again [FILE]: the summary of a SECOND run on a finished install (addendum 2 rule 5: no line before the summary says so): its header says installed and running and its release step says 'ok (already done)'
is_again() { grep -q ' is installed and running' "${1:-$T/out}" && grep -q '^   3\. .* ok (already done)' "${1:-$T/out}" && ! grep -qE '^(compose|RENDER) ' "$T/log"; }   # and nothing was composed or rendered: the FINISHED check answered, the sequence did not run again
HOME=$T/home; export HOME
CORTEX_INSTALL_WAIT=2; CORTEX_INSTALL_POLL=1; export CORTEX_INSTALL_WAIT CORTEX_INSTALL_POLL

pass=0 fail=0 skip=0
# blob_of FILE: the git blob id of a file ('blob <size>' NUL, then the bytes, hashed with SHA-1) WITHOUT git: a stock Mac has no git (its stub opens the Command Line Tools dialog)
blob_of() { { printf 'blob %s\0' "$(wc -c < "$1" | tr -d ' ')"; cat "$1"; } | { sha1sum 2>/dev/null || shasum -a 1; } | cut -d' ' -f1; }   # portable: ok the GNU sha1sum first, shasum -a 1 (a Mac's) is the fallback
skip_ids=""
# INSTALL_MAC_REQUIRE_ALL=1 (the RELEASE's own check, scripts/install-mac-release-check.sh): a cell that cannot run is a FAILURE, never a skip: the release proves ALL of it (the maintainer, re-read of: an absent mandatory cell must not let the release gate go on)
skipped() {
  if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ]; then bad "${1%% NOT RUN*}" "INSTALL_MAC_REQUIRE_ALL=1 and the cell could not run: ${1#* NOT RUN: }"; return 0; fi
  echo "skip $1"; skip=$((skip + 1)); skip_ids="$skip_ids ${1%% NOT RUN*}"
}
# not_run_29 REASON: IT-M29 could not run. With INSTALL_MAC_REQUIRE_SET=1 (the RELEASE run: the cell must run against the SIGNED set with the CTO's public key) that is a FAILURE; without it, a skip (the maintainer MAC-MIKE-03: a skip is never a pass).
not_run_29() { if [ "${INSTALL_MAC_REQUIRE_SET:-0}" = 1 ]; then bad "IT-M29 the set made by the release recipe" "INSTALL_MAC_REQUIRE_SET=1 and the cell could not run: $1"; else skipped "IT-M29 NOT RUN: $1"; fi; }
# finish_suite: the suite's verdict and its exit. A failure is exit 1. A suite in which any cell was NOT RUN (a mandatory end-to-end cell skipped for a missing python3, ssh-keygen, GNU tool or set) is NOT a pass: it prints the last line 'NOT_RUN: <reason>' and exits 77, which scripts/ci.sh gate() reads as NOT_RUN (a failure under --strict). Only a suite with no failure and no skip exits 0.
finish_suite() {
  # THE REQUIRED CELLS (the maintainer MAC-MIKE-04): scripts/install-mac-required-cells.txt lists EVERY cell the suite can pass. Called with 'final' (the end of the suite) the suite checks both ways: a cell that printed ok and is NOT listed is a FAILURE (the list must stay complete), and under INSTALL_MAC_REQUIRE_ALL=1 a LISTED cell that did not print ok is a FAILURE (a cell silently omitted by a switch or a filter cannot pass the release check)
  if [ "${1:-}" = final ]; then
    fs_req="$here/install-mac-required-cells.txt"
    if [ -f "$fs_req" ]; then
      for fs_o in $ok_ids; do grep -qxF -- "$fs_o" "$fs_req" || bad "$fs_o" "the cell is not in scripts/install-mac-required-cells.txt: add it (the release check requires every listed cell to run)"; done
      if [ "${INSTALL_MAC_REQUIRE_ALL:-0}" = 1 ]; then
        while IFS= read -r fs_r; do
          case $fs_r in ""|"#"*) continue ;; esac
          case " $ok_ids " in *" $fs_r "*) ;; *) bad "$fs_r" "INSTALL_MAC_REQUIRE_ALL=1: the required cell $fs_r did not print ok (omitted, filtered or failed)" ;; esac
        done < "$fs_req"
      fi
    else bad "IT-M00" "scripts/install-mac-required-cells.txt is missing"; fi
  fi
  echo "install-mac-test: $pass passed, $fail failed, $skip not run"
  [ "$fail" -eq 0 ] || exit 1
  if [ "$skip" -gt 0 ]; then echo "NOT_RUN: $skip mandatory cell(s) not run (${skip_ids# }): the suite proved less than all of it; the release run must run them (IT-M29 with INSTALL_MAC_REQUIRE_SET=1 and the signed set)"; exit 77; fi
  exit 0
}
py_t=$(command -v python3 2>/dev/null || :)   # the same rule as the installer's py_usable: on a Mac without the Command Line Tools /usr/bin/python3 is a stub that opens an install dialog
if [ "$py_t" = /usr/bin/python3 ] && [ "$(uname -s)" = Darwin ] && ! xcode-select -p >/dev/null 2>&1; then py_t=""; fi   # portable: ok Darwin only: the stub would open a dialog
ok_ids=""
ok() { echo "ok   $1"; pass=$((pass + 1)); ok_ids="$ok_ids ${1%% *}"; }
bad() { echo "FAIL $1"; [ -z "${2:-}" ] || echo "        $2"; fail=$((fail + 1)); }
fresh() { : > "$T/log"; rm -rf "$T/h" "$T/state" "$T/acct"; mkdir -p "$T/state" "$T/acct"; }   # $T/acct is the ACCOUNT's home for the mint reservation (the acct_dirsvc seam line, replaced in every test build of the installer): the real account's home is never touched

# ---- a COPY of the Mac installer the cells run (mac/ is the repository's directory of the Mac installer, OUTSIDE deploy/: the maintainer (1)); the real Linux includes are NOT in it -------------------------------------
# mkdeploy [lane text]: $T/m/mac (the Mac installer and its own include, side by side as the release artifact will lay them out) and $T/m/scripts (the fake rendering gate and the fake M-1c tool, where '$here/../scripts' finds them);
# with a lane text, install-prereq.sh IS the lane text (the fake machine look, prerequisites and release functions); WITHOUT one the REAL check-only include is used (IT-M10e reads the pinned Linux files directly from the repository)
mkdeploy() {
  rm -rf "$T/m"; mkdir -p "$T/m/mac" "$T/m/scripts"
  [ ! -f "$mac" ] || { sed -e "s#MAC_DOCKER_APP='/Applications/Docker.app'#MAC_DOCKER_APP='$T_DAPP'#" -e "s#^acct_dirsvc() {.*#acct_dirsvc() { printf '%s' '$T/acct'; }#" "$mac" > "$T/m/mac/install-mac.sh.new" && mv "$T/m/mac/install-mac.sh.new" "$T/m/mac/install-mac.sh"; }   # a Docker Desktop app for the machine look (-MIKE-05: the app is what says Desktop is there)
  [ ! -f "$(dirname "$mac")/install-prereq.sh" ] || cp "$(dirname "$mac")/install-prereq.sh" "$T/m/mac/install-prereq.sh"
  printf '#!/bin/sh\necho "RENDER $*" >> "$FAKE_LOG"\nexit "${FAKE_RENDER_RC:-0}"\n' > "$T/m/scripts/docker-compose-render"
  printf '#!/bin/sh\necho "LAUNCHD $*" >> "$FAKE_LOG"\nexit "${FAKE_LAUNCHD_RC:-0}"\n' > "$T/m/scripts/launchd-backup"
  printf '#!/bin/sh\necho "LAUNCHD-RUN $*" >> "$FAKE_LOG"\n' > "$T/m/scripts/launchd-run"
  chmod +x "$T/m/scripts/docker-compose-render" "$T/m/scripts/launchd-backup" "$T/m/scripts/launchd-run"
  if [ "$#" -gt 0 ]; then printf '%s\n' "$1" > "$T/m/mac/install-prereq.sh"; fi
}
LANE_FLOW='machine_look() { echo ML >> "$FAKE_LOG"; return 0; }
prereq_run() { echo PR >> "$FAKE_LOG"; return 0; }'
# mkrel: an INSTALLED release at $T/h/current (the Mac layout: the compose file, the Docker override, the roles script, the config example, the backup scripts, the launchd templates, stack.env)
SRV_IMG="localhost/cortex-server@sha256:$(printf 'a%.0s' $(seq 64))"
DB_IMG="docker.io/pgvector/pgvector@sha256:$(printf 'b%.0s' $(seq 64))"
mkrel() {
  rel="$T/h/current"; rm -rf "$rel"; mkdir -p "$rel/bin" "$rel/launchd" "$rel/initdb" "$rel/docker"
  cp "$repo/deploy/compose.yml" "$rel/"; echo "# fake override of M-1b" > "$rel/docker/compose.docker.yml"
  cp "$repo/deploy/db-roles.sh" "$rel/"; cp "$repo/deploy/cortex.toml.example" "$rel/"
  for f in cortex-dump cortex-dump-status cortex-dump-alert cortex-restore restore-compare; do printf '#!/bin/sh\n# release script %s\n' "$f" > "$rel/bin/$f"; done
  for u in ai.kaidera.cortex-dump.plist.in ai.kaidera.cortex-dump-status.plist.in; do cp "$repo/deploy/launchd/$u" "$rel/launchd/$u"; done
  printf '%s\n' "CORTEX_VERSION=0.2.1-rc.2
CORTEX_SERVER_IMAGE=$SRV_IMG
CORTEX_DB_IMAGE=$DB_IMG" > "$rel/stack.env"
}
# mrun <env VAR=value...> -- <installer arguments>: a run of the COPY with the standard arguments; sets rc, $T/out and $T/log
mrun() {
  mr_env=""; while [ "$#" -gt 0 ] && [ "$1" != -- ]; do mr_env="$mr_env $1"; shift; done; [ "$#" -eq 0 ] || shift
  # shellcheck disable=SC2086
  mr_wb=--with-backups; [ "${MR_NO_WB:-0}" != 1 ] || mr_wb=""   # the installer's default is u2 (no launchd step); most cells exercise the launchd path, so mrun asks for it; MR_NO_WB=1 runs the default
  env $mr_env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" $mr_wb "$@" > "$T/out" 2>&1 && rc=0 || rc=$?
}
problems() { grep -c '^problem: ' "$T/out" || true; }
fixes() { grep -c '^fix: ' "$T/out" || true; }
one_refusal() { # one_refusal <wanted rc>: the run refused with that exit code and ONE problem line and ONE fix line
  [ "$rc" = "$1" ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]
}

# ============================================================================================================================================================================================
# IT-M01..M03 the CHECK-ONLY Mac prerequisites (the maintainer (A)): the real include, --check (the machine look: it changes nothing and returns its status), nothing created, nothing started
# ============================================================================================================================================================================================
b01=""
mkdeploy
fresh; mrun FAKE_DOCKER_DOWN=1 -- --check
one_refusal 3 || b01="$b01 [Docker Desktop not running: rc=$rc problems=$(problems) fixes=$(fixes)]"
grep -q '^problem: Docker Desktop is installed but not running' "$T/out" || b01="$b01 [Docker Desktop not running: the cause is not 'Docker Desktop is installed but not running' (a later stop, the engine that answers is not Docker Desktop, must not stand in for it; IMM-020): $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
! grep -qiE '^(problem|fix): .*(podman|systemd|systemctl|cgroup|sudo|dnf|apt)' "$T/out" || b01="$b01 [a Linux cause or fix on the Mac: $(grep -iE '^(problem|fix): ' "$T/out" | head -1 | cut -c1-100)]"
{ [ ! -e "$T/h" ] && ! grep -qE '^(compose|load|secret|exec) ' "$T/log"; } || b01="$b01 [the check created a home or started something]"
fresh; mrun PATH=/usr/bin:/bin -- --check
one_refusal 3 || b01="$b01 [no docker command at all: rc=$rc problems=$(problems) fixes=$(fixes)]"
grep -q '^problem: Docker Desktop is not installed' "$T/out" || b01="$b01 [no docker command: the cause does not say that Docker Desktop is not installed: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
fresh; mrun FAKE_COMPOSE_MISSING=1 -- --check
one_refusal 3 || b01="$b01 [docker compose missing: rc=$rc problems=$(problems) fixes=$(fixes)]"
grep -q '^problem: docker compose is not available' "$T/out" || b01="$b01 [compose missing: the cause is not 'docker compose is not available' (a GNU-tool refusal also gives exit 3): $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
fresh; mrun FAKE_COMPOSE_VERSION=v1.29.2 -- --check
one_refusal 3 || b01="$b01 [docker compose v1 (the override's YAML tags need v2: the floor is ASK-A-MAC): rc=$rc]"
grep -q '^problem: docker compose is older than version' "$T/out" || b01="$b01 [compose v1: the cause is not 'docker compose is older': $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
fresh; mrun FAKE_DOCKER_MEM=2GiB -- --check
one_refusal 3 || b01="$b01 [Docker Desktop's VM memory below the floor ($MEM_FLOOR_NOTE, a DRAFT): rc=$rc]"
grep -q '^problem: Docker Desktop gives its virtual machine too little memory' "$T/out" || b01="$b01 [low memory: the cause is not the memory floor: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
fresh; mrun FAKE_DOCKER_MEM=lots -- --check
{ one_refusal 3 && grep -q '^problem: the memory of the Docker Desktop virtual machine could not be read' "$T/out"; } || b01="$b01 [an unreadable memory line: rc=$rc: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
# the GOOD case: --check also runs the GNU tool check (IT-M10), and this VM has no Homebrew: the REAL include text plus the test lane's one line that reassigns the directories (the environment cannot) to the fake all-GNU directory
T_GNU="$T/gnu-ok"; export T_GNU
mkdeploy "$(cat "$(dirname "$mac")/install-prereq.sh" 2>/dev/null || :)
MAC_GNU_DIRS=\"\$T_GNU\"
MAC_STAT=\"\$T_STAT\"
MAC_DOCKER_APP=\"\$T_DAPP\""
fresh; mrun -- --check
{ [ "$rc" = 0 ] && ! grep -q '^problem: ' "$T/out"; } || b01="$b01 [a good Docker Desktop is refused by --check: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
if [ -z "$b01" ]; then ok "IT-M01..M02 the check-only prerequisites: Docker Desktop not running, docker compose missing or v1, the VM memory under the floor: exit 3 with ONE problem and ONE fix (Docker Desktop named, no Linux cause), nothing created, nothing started; a good one passes --check"; else bad "IT-M01..M02 check-only prerequisites" "$b01"; fi

# IT-M01c the Compose floor is 2.24.4, PATCH included (the maintainer MAC-MIKE-01: a major.minor floor let 2.24.0 to 2.24.3 through, and the override needs 2.24.4). The include and the GNU directory are as in the good case above, so an accepted version really passes --check.
b01c=""
mkdeploy "$(cat "$(dirname "$mac")/install-prereq.sh" 2>/dev/null || :)
MAC_GNU_DIRS=\"\$T_GNU\"
MAC_STAT=\"\$T_STAT\"
MAC_DOCKER_APP=\"\$T_DAPP\""
for v in v2.24.3 v2.24.0 2.24.3 v2.23.9 v2.9.9 v2.24 v2.24. v1.99.99; do
  fresh; mrun FAKE_COMPOSE_VERSION=$v -- --check
  { one_refusal 3 && grep -q '^problem: docker compose is older than version 2\.24\.4' "$T/out"; } || b01c="$b01c [compose $v is below 2.24.4 and must be refused with exit 3 and the cause 'older than version 2.24.4': rc=$rc $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
done
for v in v2.24.4 2.24.4 v2.24.5-desktop.1 v2.24.4-desktop.2 v2.29.1-desktop.1 v2.25.0 v2.100.0 v3.0.0 v10.0.0; do
  fresh; mrun FAKE_COMPOSE_VERSION=$v -- --check
  { [ "$rc" = 0 ] && ! grep -q '^problem: ' "$T/out"; } || b01c="$b01c [compose $v is at or above 2.24.4 and must pass --check: rc=$rc $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
done
# a form that is not a plain version or Docker Desktop's -desktop.N is refused (a pre-release of 2.24.4 is OLDER than 2.24.4: the maintainer's re-read of ): ONE problem that says the form is not recognised, never 'older'
for v in v2.24.4-rc1 v2.24.4-rc.1 v2.24.4-beta.1 v2.25.0-rc1 v2.24.4+dev v2.24.4-desktop. v2.24.4-desktop.x v2.24.4-desktop.1-foo v2.24.4-; do
  fresh; mrun FAKE_COMPOSE_VERSION=$v -- --check
  { one_refusal 3 && grep -q '^problem: the docker compose version has a form this installer does not recognise' "$T/out"; } || b01c="$b01c [compose $v has a suffix that is not -desktop.N: it must be refused with exit 3 and the cause 'a form this installer does not recognise': rc=$rc $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
done
if [ -z "$b01c" ]; then ok "IT-M01c the Compose floor is 2.24.4 with the PATCH compared: 2.24.3, 2.24.0, 2.23.9, 2.9.9, 2.24 (no patch) and 1.x are refused (exit 3, ONE problem naming 2.24.4); 2.24.4, 2.24.5-desktop.1, 2.24.4-desktop.2, 2.25.0, 2.100.0, 3.0.0 and 10.0.0 pass --check; a pre-release or build suffix (-rc1, -beta.1, +dev, -desktop. with no number or a non-number) is refused as a form not recognised"; else bad "IT-M01c the Compose floor is 2.24.4" "$b01c"; fi
b03=""
mkdeploy
fresh; env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home /opt/not-a-shared-folder/h --check > "$T/out" 2>&1 && rc=0 || rc=$?
one_refusal 2 || b03="$b03 [the home outside Docker Desktop's shared folders: rc=$rc problems=$(problems) fixes=$(fixes)]"
[ ! -e /opt/not-a-shared-folder ] || b03="$b03 [the refusal created the directory]"
if [ -z "$b03" ]; then ok "IT-M03 a home outside Docker Desktop's shared folders (/Users, /Volumes, /private, /tmp, /var/folders) is refused with exit 2 (EX_MACHINE), ONE problem and ONE fix, nothing created"; else bad "IT-M03 home outside a shared folder" "$b03"; fi

b03b=""
mkdeploy "$LANE_FLOW"
fresh; mkdir -p "$T/real"; ln -s "$T/real" "$T/h"; env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" > "$T/out" 2>&1 && rc=0 || rc=$?
one_refusal 2 || b03b="$b03b [the home is a symbolic link: rc=$rc problems=$(problems) fixes=$(fixes)]"
fresh; env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home /tmp > "$T/out" 2>&1 && rc=0 || rc=$?
one_refusal 2 || b03b="$b03b [the home is a directory of someone else (/tmp): rc=$rc problems=$(problems) fixes=$(fixes)]"
if [ -z "$b03b" ]; then ok "IT-M03b a home that is a symbolic link, or a directory that is not yours, is refused with exit 2, ONE problem and ONE fix"; else bad "IT-M03b the home must be a real directory of yours" "$b03b"; fi

# ============================================================================================================================================================================================
# IT-M04 SECRETS are FILES (no runtime secret): three files, 64 hex characters, a 0700 directory, the mode as ruled, NEVER overwritten, never printed, no 'secret' call
# ============================================================================================================================================================================================
b04=""
mkdeploy "$LANE_FLOW"
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b04="$b04 [the full run failed: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
sd="$T/h/secrets"
[ -d "$sd" ] && [ "$(stat -c %a "$sd" 2>/dev/null || stat -f %Lp "$sd")" = 700 ] || b04="$b04 [the secrets directory is not a 0700 directory]"   # portable: ok the GNU form first, BSD stat -f is the fallback on the same line
for s in db-superuser owner-password app-password; do
  f="$sd/$s"
  [ -f "$f" ] || { b04="$b04 [$s is missing]"; continue; }
  v=$(cat "$f"); case $v in *[!0123456789abcdef]*) b04="$b04 [$s is not hex]" ;; esac
  [ "${#v}" = 64 ] || b04="$b04 [$s is ${#v} characters, not 64]"
  [ "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" = "$SECRET_MODE" ] || b04="$b04 [$s has another mode than $SECRET_MODE]"   # portable: ok the GNU form first, BSD stat -f is the fallback on the same line
  ! grep -qF "$v" "$T/out" || b04="$b04 [$s was PRINTED]"
  ! grep -qF "$v" "$T/log" || b04="$b04 [$s reached a command line or the call log]"
done
sum1=$(cat "$sd"/db-superuser "$sd"/owner-password "$sd"/app-password | cksum)
[ ! -s "$T/state/secret.calls" ] || b04="$b04 [a runtime 'secret' call was made: $(head -1 "$T/state/secret.calls")]"
mrun --
sum2=$(cat "$sd"/db-superuser "$sd"/owner-password "$sd"/app-password | cksum)
[ "$sum1" = "$sum2" ] || b04="$b04 [a second run REPLACED a secret]"
g64=$(printf 'g%.0s' $(seq 64)); chmod u+w "$sd/app-password" 2>/dev/null || :; printf '%s' "$g64" > "$sd/app-password" 2>/dev/null || :   # (guarded: a cell must never end the suite)
mrun --
{ [ "$rc" = 6 ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b04="$b04 [an existing secret of 64 characters that are not hex: rc=$rc (want 6) problems=$(problems) fixes=$(fixes)]"
[ "$(cat "$sd/app-password")" = "$g64" ] || b04="$b04 [a bad existing secret was REPLACED (the installer never replaces or deletes one)]"
if [ -z "$b04" ]; then ok "IT-M04 the three secrets are FILES (db-superuser, owner-password, app-password): 64 hex characters, a 0700 directory, mode $SECRET_MODE, never replaced by a second run, never printed or on a command line, and no runtime 'secret' call"; else bad "IT-M04 secret files" "$b04"; fi

# ============================================================================================================================================================================================
# IT-M05 THE COMPOSE VECTORS and the rendering gate; IT-M06 the image is NOT built
# ============================================================================================================================================================================================
b05=""
cf="$T/h/current/compose.yml"; of="$T/h/current/docker/compose.docker.yml"
[ "$(grep -c '^compose ' "$T/log" || true)" -gt 0 ] || b05="$b05 [no compose call at all]"
! grep '^compose ' "$T/log" | grep -qvF "compose -f $cf -f $of " || b05="$b05 [a compose call did not carry '-f compose.yml -f docker/compose.docker.yml', base first: $(grep '^compose ' "$T/log" | grep -vF "compose -f $cf -f $of " | head -1 | cut -c1-110)]"
[ "$(grep -c '^RENDER ' "$T/log" || true)" = 1 ] || b05="$b05 [the rendering gate ran $(grep -c '^RENDER ' "$T/log" || true) times, not ONCE]"
first_up=$(grep -n '^compose .* up ' "$T/log" | head -1 | cut -d: -f1); rend=$(grep -n '^RENDER ' "$T/log" | head -1 | cut -d: -f1)
{ [ -n "$first_up" ] && [ -n "$rend" ] && [ "$rend" -lt "$first_up" ]; } || b05="$b05 [the rendering gate did not run BEFORE the first up]"
if [ -n "$py_t" ]; then grep -q -- '--lint' "$T/log" || b05="$b05 [the rendering gate was not run with --lint although a usable python3 exists]"; else ! grep -q -- '--lint' "$T/log" || b05="$b05 [the rendering gate was run with --lint although no usable python3 exists]"; grep -q 'hardening lint of the rendered configuration was NOT run' "$T/out" || b05="$b05 [no plain line says the lint was not run]"; fi
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_RENDER_RC=1 --
{ [ "$rc" = 6 ] && ! grep -qE '^compose .* up ' "$T/log"; } || b05="$b05 [a FAILING rendering gate: rc=$rc (want 6) and it must start NOTHING (up calls: $(grep -cE '^compose .* up ' "$T/log" || true))]"
[ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ] || b05="$b05 [the failed gate did not give ONE problem and ONE fix]"
if [ -z "$b05" ]; then ok "IT-M05 every compose call carries '-f compose.yml -f docker/compose.docker.yml' (base first); the rendering gate (--lint) runs ONCE before the first up; a failing gate ends in exit 6 and starts nothing"; else bad "IT-M05 compose vectors and the rendering gate" "$b05"; fi
# IT-M05b THE HARDENING LINT RUNS ONLY WHERE python3 IS A REAL ONE: on a machine that looks like a Mac without the Command Line Tools (a fake uname that says Darwin and a fake xcode-select that fails; /usr/bin/python3 stands for the stub) the install still finishes, the rendering gate runs WITHOUT --lint, and ONE plain line says the lint was not run.
if [ -x /usr/bin/python3 ]; then
  b05b=""
  rm -rf "$T/fb05"; mkdir -p "$T/fb05"; printf '#!/bin/sh\necho Darwin\n' > "$T/fb05/uname"; printf '#!/bin/sh\nexit 1\n' > "$T/fb05/xcode-select"; chmod 755 "$T/fb05/uname" "$T/fb05/xcode-select"
  fresh; mkdir -p "$T/h"; mkrel; mrun PATH="$T/fb05:$PATH" --
  [ "$rc" = 0 ] || b05b="$b05b [the install did not finish: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
  [ "$(grep -c '^RENDER ' "$T/log" || true)" = 1 ] || b05b="$b05b [the rendering gate did not run once]"
  ! grep '^RENDER ' "$T/log" | grep -q -- '--lint' || b05b="$b05b [the lint was asked for although python3 is the stub]"
  grep -q 'hardening lint of the rendered configuration was NOT run' "$T/out" || b05b="$b05b [no plain line says the lint was not run]"
  if [ -z "$b05b" ]; then ok "IT-M05b without a usable python3 (the Command Line Tools stub) the install finishes, the rendering gate runs without --lint and ONE plain line says the lint was NOT run"; else bad "IT-M05b the lint without python3" "$b05b"; fi
else skipped "IT-M05b NOT RUN: there is no /usr/bin/python3 on this machine to stand for the stub"; fi
b06=""
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b06="$b06 [rc=$rc]"
! grep -qE '^compose .* build' "$T/log" || b06="$b06 [the release was BUILT: Docker Desktop installs a LOADED image]"
[ "$(grep -o 'CORTEX_SERVER_IMAGE=[^ ]*' "$T/state/compose.env" | sort -u)" = "CORTEX_SERVER_IMAGE=$SRV_IMG" ] || b06="$b06 [stack.env's server image did not reach compose]"
[ "$(grep -o 'CORTEX_SECRETS_DIR=[^ ]*' "$T/state/compose.env" | sort -u)" = "CORTEX_SECRETS_DIR=$T/h/secrets" ] || b06="$b06 [CORTEX_SECRETS_DIR was not exported to compose]"
if [ -z "$b06" ]; then ok "IT-M06 nothing is built: the images of stack.env reach compose and CORTEX_SECRETS_DIR names the secrets directory"; else bad "IT-M06 the image is loaded, not built" "$b06"; fi

# IT-M06b THE ROLES STEP: deploy/db-roles.sh (a LINUX file, unchanged) runs `podman exec... psql` and finds podman by PATH: a private helper named podman that runs the pinned docker is the only podman it reaches, for that one call; it is gone afterwards, also on a failure
b06b=""
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ -s "$T/state/roles.sql" ] || b06b="$b06b [the roles script's SQL did not reach 'docker exec' (no roles.sql)]"
# defect J of the Linux candidate (the maintainer's first real install, 9 Nov): the platform migration grants to cortex_m_platform, which no enabled module is: the roles step makes that role too (the id platform follows the module ids)
grep -qF "'cortex_m_platform'" "$T/state/roles.sql" 2>/dev/null || b06b="$b06b [the platform role (cortex_m_platform, the whole name in quotes) was not made by the roles step]"
for m06 in audit identity tokens policy records search handoffs boot; do grep -qF "'cortex_m_$m06'" "$T/state/roles.sql" 2>/dev/null || b06b="$b06b [the module role cortex_m_$m06 was not made]"; done
grep -qE '^exec -i --user postgres --env PGOPTIONS=.* cv2-s5-db psql ' "$T/log" || b06b="$b06b [the roles call did not arrive as docker exec -i --user postgres --env PGOPTIONS=... cv2-s5-db psql: $(grep ' psql ' "$T/log" | tail -1 | cut -c1-100)]"
[ -z "$(ls -d "$T"/h/.cortex-install-shim.* 2>/dev/null)" ] || b06b="$b06b [the helper directory was left in the home after a good run]"
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_ROLES_FAIL=1 --
{ [ "$rc" = 6 ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b06b="$b06b [a failing roles step: rc=$rc (want 6) problems=$(problems) fixes=$(fixes)]"
[ -z "$(ls -d "$T"/h/.cortex-install-shim.* 2>/dev/null)" ] || b06b="$b06b [the helper directory was left in the home after a FAILED roles step]"
grep -qE '^compose .* up -d $' "$T/log" && b06b="$b06b [the server was started although the roles step failed]" || :
if [ -z "$b06b" ]; then ok "IT-M06b the roles step reaches docker through the private podman helper (no Linux file changed), makes the module roles and the platform role, the helper directory is gone after a good run and after a failed one, and a failed step starts nothing more"; else bad "IT-M06b the roles step" "$b06b"; fi

# ============================================================================================================================================================================================
# IT-M07 mint_token on docker exec: the Linux IT-144/IT-146 matrix mirrored: every failure branch leaves NO token copy in the container, a failing removal is ONE warning that names it
# ============================================================================================================================================================================================
b07=""
fresh; mkdir -p "$T/h"; mkrel; mrun --
pre7=$(grep -n '^exec cv2-s5-server rm -f /run/cortex/bootstrap.token$' "$T/log" | head -1 | cut -d: -f1); boot7=$(grep -n 'cortex-server bootstrap ' "$T/log" | head -1 | cut -d: -f1)
{ [ -n "$pre7" ] && [ -n "$boot7" ] && [ "$pre7" -lt "$boot7" ]; } || b07="$b07 [the PRE-CLEAN of a stale token copy ('rm -f /run/cortex/bootstrap.token' in the container) does not run before the bootstrap call: pre=${pre7:-none} bootstrap=${boot7:-none}]"
mfault() { # mfault <what> <removal in the container fails: 0 or 1> <VAR=value>...: wanted: exit 7, ONE problem line, and (0) no copy left and no warning, (1) exactly ONE warning that names the copy
  f7=$1; r7=$2; shift 2; fresh; mkdir -p "$T/h"; chmod 0700 "$T/h"; mkrel; rm -f "$T/ficount".*
  env PATH="$T/bin-fi:$PATH" FAKE_FI_COUNT="$T/ficount" FAKE_EXEC_RM_FAIL="$r7" FAKE_EXEC_STRICT_PATH=1 "$@" sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" > "$T/out" 2>&1 && rc=0 || rc=$?
  c7=""
  [ "$rc" = 7 ] || c7="$c7 rc=$rc (want 7: $(tail -1 "$T/out" | cut -c1-70))"
  [ "$(problems)" = 1 ] || c7="$c7 problem lines $(problems)"
  n7=$(grep -c '^install: warning: the temporary copy of the token in the server container could not be removed' "$T/out" || true)
  if [ "$r7" = 1 ]; then [ "$n7" = 1 ] || c7="$c7 [the container removal failed and $n7 warning(s) name it (want exactly 1)]"
  else
    [ ! -e "$T/state/bootstrap.token" ] || c7="$c7 [the copy of the token in the container was LEFT]"
    [ "$n7" = 0 ] || c7="$c7 [a warning although the removal worked: $n7]"
  fi
  [ -z "$c7" ] || b07="$b07 [$f7:$c7]"
}
mfault "the token copy fails" 0 FAKE_CAT_FAIL_ONCE=1
mfault "the token copy is empty" 0 FAKE_CAT_EMPTY=1
mfault "the chmod fails" 0 FAKE_FI=chmod=lead.token.part
mfault "the identity of the new file cannot be read (the ls -di of the stage prints nothing)" 0 FAKE_FI=ls=lead.token.part   # (the maintainer (a): the identity branch had no case)
mfault "the move fails" 0 FAKE_FI=ln=lead.token   # (the maintainer ) the publication is a no-replace LINK now: a link that refuses ends with exit 7, no partial and no container copy left
mfault "the chmod fails and the partial file cannot be removed" 0 'FAKE_FI=chmod=lead.token.part;rm=lead.token.part@2'
mfault "the token copy fails, the removal in the container fails" 1 FAKE_CAT_FAIL_ONCE=1
mfault "the chmod fails, the removal in the container fails" 1 FAKE_FI=chmod=lead.token.part
if [ -z "$b07" ]; then ok "IT-M07 mint_token on docker exec: every failure branch (the token copy failing or empty, the chmod, the move, each with the partial file not removable) leaves NO token copy in the container; a failing container removal is ONE warning that names it; exit 7, ONE problem line; the path of every removal is judged"; else bad "IT-M07 the token copy in the container" "$b07"; fi

# ============================================================================================================================================================================================
# IT-M07b THE ORDER (the maintainer (a), the parity read of the Linux IM-491; the maintainer's IT-146 on Linux): the container's copy of the token is dropped BEFORE the step that follows it in every failure branch of mint_token (the maintainer ), because that step may block or fail: the exit handler's mint_cleanup would remove the copy at the END anyway, so the END state cannot tell the two apart (IT-M07 above judges it). Each case STALLS the next step (the removal of the partial file, a one-shot stall in the fake rm) and asks, while it stalls, whether the copy is already gone; then the run and the stalled tool are ended by their exact process ids.
# ============================================================================================================================================================================================
b07b=""
mstall() { # mstall <what> <VAR=value>...: the removal of the partial file stalls; wanted: the container's copy of the token is ALREADY gone at that moment
  f7b=$1; shift; fresh; mkdir -p "$T/h"; chmod 0700 "$T/h"; mkrel; rm -f "$T/ficount".*
  env PATH="$T/bin-fi:$PATH" FAKE_FI_COUNT="$T/ficount" FAKE_FI_STALL='rm=lead.token.part' FAKE_EXEC_RM_FAIL=0 FAKE_EXEC_STRICT_PATH=1 "$@" sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" > "$T/out" 2>&1 &
  ipid7=$!; n7b=0
  while [ ! -s "$T/ficount.stalled" ] && [ "$n7b" -lt 150 ] && kill -0 "$ipid7" 2>/dev/null; do sleep 0.2; n7b=$((n7b + 1)); done
  c7b=""; sp7=""; spstart7=""
  if [ -s "$T/ficount.stalled" ]; then
    IFS=' ' read -r sp7 spstart7 < "$T/ficount.stalled" || :
    [ ! -e "$T/state/bootstrap.token" ] || c7b="$c7b [the copy of the token was still in the container when the removal of the partial file stalled: it must be dropped BEFORE that step]"
  else c7b="$c7b [the run never reached the removal of the partial file (it ended: $(tail -1 "$T/out" | cut -c1-80))]"; fi
  # (0.2.3 Mac r12, the maintainer ) the installer is signalled only while it is still THIS test's child with the exact command line it was started with: a pid that was freed and reused is never killed, and a process that is alive but not that one is reported, not signalled
  if [ "$(ps -o ppid= -p "$ipid7" 2>/dev/null | tr -d ' ')" = "$$" ] && [ "$(ps -o args= -p "$ipid7" 2>/dev/null)" = "sh $T/m/mac/install-mac.sh --project p --lead lead --home $T/h" ]; then kill -9 "$ipid7" 2>/dev/null || :   # s5-never: ok IT-M07b ends its deliberately stalled installer by exact PID after checking its parent PID and full command line
  elif kill -0 "$ipid7" 2>/dev/null; then c7b="$c7b [the process $ipid7 is alive but is not this test's child with the installer's exact command line: it was NOT signalled]"; fi
  case $sp7 in ""|*[!0123456789]*) ;; *)
    if [ -n "$spstart7" ] && [ "$(tr '\0' ' ' 2>/dev/null < "/proc/$sp7/cmdline")" = 'sleep 30 ' ] &&   # portable: ok early cleanup is Linux-only and requires the fake's recorded procfs start time
       [ "$(awk '{ sub(/^.*\) /, ""); print $20 }' "/proc/$sp7/stat" 2>/dev/null)" = "$spstart7" ]; then   # portable: ok start identity must match before signalling; elsewhere the sleep expires on its own
      kill -9 "$sp7" 2>/dev/null || :   # s5-never: ok IT-M07b ends its fake's sleep only when the marker's PID and pre-exec start time still match that sleep
    fi ;; esac
  wait "$ipid7" 2>/dev/null || :
  rm -f "$T/ficount".*
  [ -z "$c7b" ] || b07b="$b07b [$f7b:$c7b]"
}
mstall "the token copy is empty" FAKE_CAT_EMPTY=1
mstall "the chmod fails" FAKE_FI=chmod=lead.token.part
mstall "the identity of the new file cannot be read" FAKE_FI=ls=lead.token.part
mstall "the link finds the name taken" FAKE_FI=ln=lead.token
if [ -z "$b07b" ]; then ok "IT-M07b the order: in every failure branch of mint_token (the copy empty, the chmod, the identity read, the link) the container's copy of the token is dropped BEFORE the removal of the partial file, observed while that removal stalls"; else bad "IT-M07b the order of the drop and the removal in mint_token" "$b07b"; fi
fresh

# ============================================================================================================================================================================================
# IT-M08 THE UNITS STEP: the M-1c tool (scripts/launchd-backup) installs the two launch agents; its refusal ends the install (u1, the DEFAULT while the maintainer has not ruled u1 or u2: row )
# ============================================================================================================================================================================================
b08=""
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b08="$b08 [rc=$rc]"
[ "$(grep -c '^LAUNCHD install ' "$T/log" || true)" = 1 ] || b08="$b08 [the launchd tool was called $(grep -c '^LAUNCHD install ' "$T/log" || true) times, not once]"
{ [ -f "$T/h/bin/launchd-run" ] && [ "$(ls -ld "$T/h/bin/launchd-run" | cut -c1-10)" = "-rwxr-xr-x" ] && cmp -s "$T/m/scripts/launchd-run" "$T/h/bin/launchd-run"; } || b08="$b08 [launchd-run (the agents run it from <home>/bin) is not installed there, mode 755, as the copy of scripts/launchd-run]"
grep -qF "LAUNCHD install --home $T/h --db-container cv2-s5-db" "$T/log" || b08="$b08 [the tool did not get '--home <home> --db-container cv2-s5-db': $(grep '^LAUNCHD ' "$T/log" | head -1 | cut -c1-100)]"
! grep -qiE 'systemctl|enable-linger|loginctl' "$T/log" "$T/out" || b08="$b08 [a systemd or lingering word on the Mac]"
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_LAUNCHD_RC=2 --
{ [ "$rc" = 8 ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b08="$b08 [the launchd tool REFUSES (exit 2: THE FLOOR, the backup tools are not portable yet): rc=$rc (want 8, u1), problems=$(problems) fixes=$(fixes)]"
if [ -z "$b08" ]; then ok "IT-M08 the units step calls scripts/launchd-backup once with '--home <home> --db-container cv2-s5-db' (no systemd or lingering word); a refusal of the tool ends the install with exit 8, ONE problem and ONE fix (u1)"; else bad "IT-M08 the launchd units step" "$b08"; fi

# IT-M08b THE u2 SHAPE IS THE DEFAULT (the maintainer, the CTO's: no working Mac backup tools in the 0.2.2 release): with no flag the install FINISHES (exit 0) although the launchd tool would refuse, the tool is never called, ONE warning says the backups are NOT scheduled and that no automatic backup exists on the Mac in this release, and the LAST line says so;
# --without-backups is still accepted; the launchd step is turned on ONLY by --with-backups on argv (not by the environment, not by a config line) and then a refusing tool ends the install with exit 8 (u1); a release that carries NO backup scripts installs by default and is refused (release_incomplete, exit 5) when --with-backups asks for them.
b08b=""
MR_NO_WB=1
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_LAUNCHD_RC=2 --
[ "$rc" = 0 ] || b08b="$b08b [the default (u2) with a refusing tool: rc=$rc (want 0)]"
! grep -q '^LAUNCHD ' "$T/log" || b08b="$b08b [the launchd tool was called although u2 is the default]"
[ ! -e "$T/h/bin/launchd-run" ] || b08b="$b08b [launchd-run was installed although the backups are not scheduled]"
n8=$(grep -c '^install: warning: .*backups are NOT scheduled' "$T/out" || true)
[ "$n8" = 1 ] || b08b="$b08b [$n8 warning(s) that the backups are not scheduled (want exactly 1)]"
grep -q 'no automatic backup exists on the Mac in this release' "$T/out" || b08b="$b08b [the output does not say that no automatic backup exists on the Mac in this release]"
grep -q ' is installed and running' "$T/out" || b08b="$b08b [no summary that says the install is installed and running]"
# the summary says it ( and SPEC r4 addendum 2 rule 5: ONE summary, nothing before it repeats its facts: its step 8 says 'not scheduled (no automatic backup on the Mac in 0.2.2; back your data up yourself)')
s8=$(awk '/^   8\. Backups/ { p = 1; print; next } p && /^   [0-9]+\. / { p = 0 } p && /^    / { print; next } { p = 0 }' "$T/out" | tr '\n' ' ' | sed 's/  */ /g')   # the step 8 BLOCK: its line and its continuation lines (the summary wraps a value at 78 columns, between words); the warning above the summary says the same words and does not count
case $s8 in *'back your data up yourself'*) ;; *) b08b="$b08b [step 8 of the summary does not carry the advice to back the data up yourself (the warning above it says the same words: only the step 8 block counts): ${s8:-no step 8 line}]" ;; esac
grep -q '^   8\. Backups \.* not scheduled   (no automatic backup on the Mac in 0.2.2' "$T/out" || b08b="$b08b [the install summary's step 8 does not say 'not scheduled (no automatic backup on the Mac in 0.2.2: D172)': $(grep 'Backups' "$T/out" | head -1 | cut -c1-100)]"
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_LAUNCHD_RC=2 -- --without-backups
{ [ "$rc" = 0 ] && ! grep -q '^LAUNCHD ' "$T/log"; } || b08b="$b08b [--without-backups is no longer accepted or calls the tool: rc=$rc]"
# argv only: nothing but --with-backups on argv turns the launchd step on
fresh; mkdir -p "$T/h"; mkrel; cp "$T/h/current/cortex.toml.example" "$T/h/cortex.toml"; echo 'with_backups = true' >> "$T/h/cortex.toml"
mrun FAKE_LAUNCHD_RC=2 without_backups=0 with_backups=1 WITH_BACKUPS=1 CORTEX_WITH_BACKUPS=1 CORTEX_BACKUPS=1 --
{ [ "$rc" = 0 ] && ! grep -q '^LAUNCHD ' "$T/log"; } || b08b="$b08b [the environment or a config file turned the launchd step on: rc=$rc, launchd calls=$(grep -c '^LAUNCHD ' "$T/log" || true)]"
MR_NO_WB=0
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_LAUNCHD_RC=2 --
[ "$rc" = 8 ] || b08b="$b08b [with --with-backups a refusing tool must end the install with exit 8 (u1): rc=$rc]"
# a release that does not carry the backup scripts
fresh; mkdir -p "$T/h"; mkrel; rm -f "$T/h/current/bin/"cortex-dump* "$T/h/current/bin/cortex-restore" "$T/h/current/bin/restore-compare"
MR_NO_WB=1; mrun --; MR_NO_WB=0
{ [ "$rc" = 0 ] && grep -q ' is installed and running' "$T/out"; } || b08b="$b08b [a release without backup scripts did not install by default: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
fresh; mkdir -p "$T/h"; mkrel; rm -f "$T/h/current/bin/"cortex-dump* "$T/h/current/bin/cortex-restore" "$T/h/current/bin/restore-compare"
mrun --
{ [ "$rc" = 5 ] && grep -q 'backup script' "$T/out"; } || b08b="$b08b [--with-backups on a release without backup scripts: rc=$rc (want 5, release_incomplete): $(tail -1 "$T/out" | cut -c1-80)]"
if [ -z "$b08b" ]; then ok "IT-M08b u2 is the DEFAULT (the 0.2.2 Mac installer): the install finishes although the launchd tool would refuse, no launchd call, ONE warning and the last line say that no automatic backup exists on the Mac in this release; --without-backups still works; only --with-backups on argv turns the launchd step on (not the environment, not a config line; then a refusing tool gives exit 8); a release without backup scripts installs by default and is refused with --with-backups"; else bad "IT-M08b the u2 default" "$b08b"; fi

# ============================================================================================================================================================================================
# IT-M09 the exit table and the catalogue (the same codes as the Linux installer; the causes name Docker Desktop and launchd, never podman, systemd or cgroup v2)
# ============================================================================================================================================================================================
b09=""
mkdeploy "$LANE_FLOW"
fresh; env sh "$T/m/mac/install-mac.sh" > "$T/out" 2>&1 && rc=0 || rc=$?
[ "$rc" = 1 ] || b09="$b09 [no arguments: rc=$rc (want 1, EX_USAGE)]"
fresh; env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --frobnicate > "$T/out" 2>&1 && rc=0 || rc=$?
[ "$rc" = 1 ] || b09="$b09 [an unknown option: rc=$rc (want 1)]"
grep -q 'unknown argument' "$T/out" || b09="$b09 [the unknown option is not named]"
if [ -z "$b09" ]; then ok "IT-M09 the exit table: no arguments and an unknown option are EX_USAGE (1)"; else bad "IT-M09 exit table" "$b09"; fi

# ============================================================================================================================================================================================
# IT-M10 THE SEAMS (the maintainer (B) (c1)): Homebrew's GNU tools at TWO FIXED absolute paths, a fail-closed STARTUP CHECK before anything is fetched, and the fetch include BYTE-IDENTICAL
# ============================================================================================================================================================================================
b10=""
GNU_LANE='MAC_GNU_DIRS="$T_GNU"
MAC_STAT="$T_STAT"
MAC_DOCKER_APP="$T_DAPP"'   # a test lane include reassigns the directories the installer assigned first (the environment cannot: the installer assigns them before it sources any include)
SEAM_PATH="" SEAM_ENV=""
seam_run() { # seam_run <what> <directory of the tools> <wanted tool named in the problem line or ''> <wanted words in the fix line or ''>
  mkdeploy "$LANE_FLOW
$GNU_LANE"; fresh; T_GNU=$2; export T_GNU
  env ${SEAM_ENV:-} ${SEAM_PATH:+PATH="$SEAM_PATH:$PATH"} sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --check > "$T/out" 2>&1 && rc=0 || rc=$?
  if [ -z "$3" ]; then
    { [ "$rc" = 0 ] && ! grep -q '^problem: ' "$T/out"; } || b10="$b10 [$1: all six GNU tools were refused: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
  else
    one_refusal 3 || b10="$b10 [$1: rc=$rc (want 3) problems=$(problems) fixes=$(fixes)]"
    grep -q "^problem: .*$3" "$T/out" || b10="$b10 [$1: the problem line does not name $3: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-100)]"
    grep -q "^fix: .*$4" "$T/out" || b10="$b10 [$1: the fix line does not say '$4': $(grep '^fix: ' "$T/out" | head -1 | cut -c1-100)]"
    ! grep -qE '^(curl|FETCH|TRUST) ' "$T/log" || b10="$b10 [$1: something was FETCHED before the check refused]"
  fi
}
seam_run "all six GNU tools present" "$T/gnu-ok" "" ""
gnu_dir "$T/gnu-nofind" -gfind;  seam_run "gfind missing" "$T/gnu-nofind" gfind "brew install findutils"
SEAM_PATH="$T/gnu-ok"; seam_run "gfind on PATH only, not in the two fixed directories (never PATH)" "$T/gnu-nofind" gfind "brew install findutils"; SEAM_PATH=""
gnu_dir "$T/gnu-bsdtar" gtar;    seam_run "a BSD tar behind the GNU-flag seam" "$T/gnu-bsdtar" gtar "brew install gnu-tar"
gnu_dir "$T/gnu-nosha" -gsha256sum; seam_run "gsha256sum missing" "$T/gnu-nosha" gsha256sum "brew install coreutils"
mkdir -p "$T/gnu-empty"; seam_run "the directory holds no tool (a wrong path)" "$T/gnu-empty" "g[a-z0-9]*" "brew install"
# the startup check runs BEFORE the first step of a release run: nothing is fetched when a tool is missing
mkdeploy "$LANE_FLOW
rel_fetch() { echo \"FETCH \$1 \$2\" >> \"\$FAKE_LOG\"; return 0; }
$GNU_LANE"; fresh; T_GNU="$T/gnu-nofind"; export T_GNU
env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --release 0.2.1-rc.2 --from "$T/from" > "$T/out" 2>&1 && rc=0 || rc=$?
{ [ "$rc" = 3 ] && ! grep -q '^FETCH ' "$T/log"; } || b10="$b10 [a release run with gfind missing: rc=$rc (want 3) and nothing may be fetched (FETCH lines: $(grep -c '^FETCH ' "$T/log" || true))]"
# the installer assigns the directories ITSELF, whole line, before any include, to the two fixed absolute paths; the environment cannot name them
[ "$(grep -c -x "MAC_GNU_DIRS='/opt/homebrew/bin /usr/local/bin'" "$mac" || true)" = 1 ] || b10="$b10 [MAC_GNU_DIRS is not assigned once, whole line, to '/opt/homebrew/bin /usr/local/bin']"
l1=$(grep -n -x "MAC_GNU_DIRS='/opt/homebrew/bin /usr/local/bin'" "$mac" | head -1 | cut -d: -f1); l2=$(grep -n 'install-prereq.sh' "$mac" | head -1 | cut -d: -f1)
{ [ -n "$l1" ] && [ -n "$l2" ] && [ "$l1" -lt "$l2" ]; } || b10="$b10 [MAC_GNU_DIRS is not assigned BEFORE the first include is sourced]"
mkdeploy "$LANE_FLOW"; fresh
env MAC_GNU_DIRS="$T/gnu-nofind" sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --check > "$T/out" 2>&1 && rc=0 || rc=$?
! grep -q "gnu-nofind" "$T/out" || b10="$b10 [the ENVIRONMENT named the tools directory and the installer obeyed]"
if [ -z "$b10" ]; then ok "IT-M10a..d the seam startup check: six GNU tools at the two fixed absolute paths pass; a missing tool, a BSD tool behind a GNU-flag seam and a wrong path are refused with exit 3, ONE problem naming the tool and ONE fix saying how to install it, BEFORE anything is fetched; the environment cannot name the directories"; else bad "IT-M10 the seams and the startup check" "$b10"; fi
b10e=""
[ "$(blob_of "$repo/mac/install-fetch.sh")" = "$MAC_FETCH_BLOB" ] || b10e="$b10e [mac/install-fetch.sh is not the reviewed blob $MAC_FETCH_BLOB: this is the include the Mac installer sources]"
[ "$(blob_of "$repo/deploy/install-fetch.sh")" = "$LINUX_FETCH_BLOB" ] || b10e="$b10e [deploy/install-fetch.sh is not the reviewed blob $LINUX_FETCH_BLOB: this is the include the Linux release ships]"
[ "$(blob_of "$repo/deploy/install.sh")" = "$LINUX_BLOB" ] || b10e="$b10e [deploy/install.sh is not the reviewed blob $LINUX_BLOB]"
if [ -z "$b10e" ]; then ok "IT-M10e the Mac include and Linux fetch/install bytes match the reviewed pins"; else bad "IT-M10e the Mac and Linux fetch/install bytes" "$b10e"; fi

# IT-M10f the seams, once armed, reach the RIGHT tool: a lane whose machine_look calls every rel_tool_* the fetch file uses for a GNU option (it runs AFTER the startup check armed them in a run that has the fetch functions)
b10f=""
mkdeploy "rel_fetch() { return 0; }
verify_release_dir() { return 0; }
machine_look() { rel_tool_find /x; rel_tool_stat /x; rel_tool_sha256sum /x; rel_tool_tar /x; rel_tool_mv /x; rel_tool_ln /x; TAR_OPTIONS=-x rel_tool_tar /y || echo TAR_REFUSED >> \"\$FAKE_LOG\"; }
$GNU_LANE"
fresh; mkdir -p "$T/h/releases"; mkrel; mv "$T/h/current" "$T/h/releases/0.2.1-rc.2"; ln -s releases/0.2.1-rc.2 "$T/h/current"; T_GNU="$T/gnu-ok"; export T_GNU
mrun -- --no-start
[ "$rc" = 0 ] || b10f="$b10f [the run with the seams armed: rc=$rc: $(tail -1 "$T/out" | cut -c1-90)]"
for s in "gfind /x" "gstat /x" "gsha256sum /x" "gtar /x" "gmv /x" "gln /x"; do grep -qx "GNUTOOL $s" "$T/log" || b10f="$b10f [the seam did not reach 'GNUTOOL $s']"; done
grep -qx 'TAR_REFUSED' "$T/log" || b10f="$b10f [the tar seam ran with TAR_OPTIONS set (GNU tar reads it as initial options: it must refuse)]"
! grep -qx 'GNUTOOL gtar /y' "$T/log" || b10f="$b10f [the refused tar call ran the tool]"
if [ -z "$b10f" ]; then ok "IT-M10f the redefined seams reach the right GNU tool (find, stat, sha256sum, tar, mv, ln) once the startup check armed them, and the tar seam refuses a TAR_OPTIONS in the environment"; else bad "IT-M10f the seams reach the right tool" "$b10f"; fi

# IT-M10g THE TOOLS THE SEAMS RUN MUST NOT BE REPLACEABLE BY OTHERS (the maintainer, the maintainer ): the RESOLVED real file and its physical directory (Homebrew's bin entries are symlinks into the Cellar) and the directory named in MAC_GNU_DIRS
# are refused when WORLD-WRITABLE or owned by a user who is neither root nor the invoker; GROUP-writable (Homebrew's normal state for the admin group) is NOT refused; the Mac's own stat (MAC_STAT) does the looking, never the GNU seam;
# a tool is not even RUN (--version) before it has passed; a path that cannot be inspected is a refusal (fail closed)
b10g=""; b10=""   # (seam_run appends its findings to b10, which IT-M10 has already reported: they are collected here)
ran_g() { grep -q "^GNUVERSION $1\$" "$T/log"; }   # the tool was run for its --version text
gnu_dir "$T/gnu-ww"; chmod o+w "$T/gnu-ww/gfind"
seam_run "a world-writable tool file" "$T/gnu-ww" gfind "chmod"
! ran_g gfind || b10g="$b10g [a world-writable gfind was RUN (--version) before it was judged]"
gnu_dir "$T/gnu-wwd"; chmod o+w "$T/gnu-wwd"
seam_run "a world-writable tool directory" "$T/gnu-wwd" "g[a-z0-9]*" "chmod"
rm -rf "$T/gnu-real" "$T/gnu-lnk"; gnu_dir "$T/gnu-real"; mkdir -p "$T/gnu-lnk"; for gt in $GNU_TOOLS; do ln -s "../gnu-real/$gt" "$T/gnu-lnk/$gt"; done
seam_run "tools that are symbolic links to good real files (Homebrew's bin entries) pass" "$T/gnu-lnk" "" ""
chmod o+w "$T/gnu-lnk"
seam_run "a world-writable directory that holds the links (the real files are fine)" "$T/gnu-lnk" "g[a-z0-9]*" "chmod"
chmod o-w "$T/gnu-lnk"
chmod o+w "$T/gnu-real/gtar"
seam_run "a link whose REAL file is world-writable (the link's directory is fine)" "$T/gnu-lnk" gtar "chmod"
chmod o-w "$T/gnu-real/gtar"; chmod o+w "$T/gnu-real"
seam_run "a link whose real file's DIRECTORY is world-writable" "$T/gnu-lnk" "g[a-z0-9]*" "chmod"
chmod o-w "$T/gnu-real"
SEAM_ENV="FAKE_STAT_UID=$T/gnu-ok/gtar=12345"; seam_run "a tool owned by a user who is neither root nor you" "$T/gnu-ok" gtar "chmod"
SEAM_ENV="FAKE_STAT_UID=$T/gnu-ok/gtar=0"; seam_run "a tool owned by root passes" "$T/gnu-ok" "" ""
SEAM_ENV="FAKE_STAT_FAIL=$T/gnu-ok/gfind"; seam_run "a tool that cannot be inspected is refused (fail closed)" "$T/gnu-ok" gfind "chmod"
SEAM_ENV=""
gnu_dir "$T/gnu-gw"; chmod g+w "$T/gnu-gw" "$T/gnu-gw"/*
seam_run "group-writable tools and directory (Homebrew's normal state for the admin group) are NOT refused" "$T/gnu-gw" "" ""
b10g="$b10g$b10"
# the Mac's own stat is assigned by the installer, whole line, before the first include, and the environment cannot name it
[ "$(grep -c -x "MAC_STAT='/usr/bin/stat'" "$mac" || true)" = 1 ] || b10g="$b10g [MAC_STAT is not assigned once, whole line, to '/usr/bin/stat']"
l3=$(grep -n -x "MAC_STAT='/usr/bin/stat'" "$mac" | head -1 | cut -d: -f1); l4=$(grep -n 'install-prereq.sh' "$mac" | head -1 | cut -d: -f1)
{ [ -n "$l3" ] && [ -n "$l4" ] && [ "$l3" -lt "$l4" ]; } || b10g="$b10g [MAC_STAT is not assigned BEFORE the first include is sourced]"
printf '#!/bin/sh\necho used > "%s/envstat.marker"\nexit 1\n' "$T" > "$T/evil-stat"; chmod +x "$T/evil-stat"
mkdeploy "$LANE_FLOW
MAC_GNU_DIRS=\"\$T_GNU\""; fresh; T_GNU="$T/gnu-ok"; export T_GNU
env MAC_STAT="$T/evil-stat" sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --check > "$T/out" 2>&1 && rc=0 || rc=$?
[ ! -e "$T/envstat.marker" ] || b10g="$b10g [the ENVIRONMENT named the stat tool and the installer ran it]"
if [ -z "$b10g" ]; then ok "IT-M10g the GNU tools are refused when world-writable or owned by a user who is neither root nor you (the resolved real file, its directory and the configured directory; a tool is not run before it passed; an uninspectable path is a refusal); group-writable is not refused; the environment cannot name the stat tool"; else bad "IT-M10g tools that others could replace" "$b10g"; fi

# ============================================================================================================================================================================================
# IT-M11 PARITY CELLS (the maintainer (2)): the SHARED behaviours run against BOTH installers: the same exit codes for the same refusals (the duplicated logic: argument parsing, the home check)
# ============================================================================================================================================================================================
b11=""
mkdeploy "$LANE_FLOW"
parity() { # parity <what> <arguments...>: the Mac installer and the Linux installer give the SAME exit code
  pw=$1; shift
  fresh; env sh "$T/m/mac/install-mac.sh" "$@" > "$T/out" 2>&1 && rm1=0 || rm1=$?
  fresh; env sh "$lin" "$@" > "$T/out.lin" 2>&1 && rl=0 || rl=$?
  [ "$rm1" = "$rl" ] || b11="$b11 [$pw: the Mac installer gave $rm1, the Linux installer $rl]"
}
parity "no arguments"
parity "no --lead" --project p
parity "a relative --home" --project p --lead lead --home relative/dir
parity "an unknown option" --project p --lead lead --home "$T/h" --frobnicate
if [ -z "$b11" ]; then ok "IT-M11 parity: the same refusals of the argument stage (no arguments, no --lead, a relative --home, an unknown option) give the same exit code in both installers (the Linux installer checks a port only AFTER its machine look: not an argument-stage behaviour: no parity cell for it)"; else bad "IT-M11 parity with deploy/install.sh" "$b11"; fi

# ============================================================================================================================================================================================
# IT-M13 a FINISHED install is recognised first and a second run changes nothing; IT-M14 a database that trusts is refused (parity with Linux); IT-M15 --reissue-token mints a NEW 0600 file with --require-existing and starts nothing
# ============================================================================================================================================================================================
b13=""
mkdeploy "$LANE_FLOW"
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b13="$b13 [the first run: rc=$rc]"
: > "$T/log"; mrun --
{ [ "$rc" = 0 ] && is_again; } || b13="$b13 [the second run did not recognise the finished install: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
! grep -E '^(compose|RENDER|LAUNCHD install|LAUNCHD-RUN|ML|PR|exec) ' "$T/log" | grep -v '^exec -i --user postgres cv2-s5-db psql -U postgres -d cortex -tAc select entity_id from identity.names ' | grep -q . || b13="$b13 [the second run changed or started something: $(grep -E '^(compose|RENDER|LAUNCHD install|LAUNCHD-RUN|ML|PR|exec) ' "$T/log" | grep -v '^exec -i --user postgres cv2-s5-db psql -U postgres -d cortex -tAc select entity_id from identity.names ' | head -1 | cut -c1-80)]"
grep -q '^LAUNCHD status' "$T/log" || b13="$b13 [the finished check did not ask the launchd tool for its status]"
# a finished install whose backup agents are not loaded (the tool's status refuses) is NOT finished: the whole sequence runs again
: > "$T/log"; mrun FAKE_LAUNCHD_RC=2 --
! is_again || b13="$b13 [an install whose launchd status refuses was called finished]"
fresh; mkdir -p "$T/h"; mkrel; mrun --; : > "$T/log"; chmod 600 "$T/h/secrets/app-password" 2>/dev/null || :; mrun --   # (guarded: a cell must never end the suite; the log is cleared after the first run like in every other case, so that is_again is not masked by the first run's compose lines: IMM-086)
! is_again || b13="$b13 [a secret file with another mode than $SECRET_MODE was called finished]"
if [ -z "$b13" ]; then ok "IT-M13 a finished install is recognised before anything runs and a second run changes nothing; a refusing launchd status makes it not finished"; else bad "IT-M13 the finished check" "$b13"; fi
b14=""
fresh; mkdir -p "$T/h"; mkrel; mrun FAKE_HBA_TRUST=2 --
{ [ "$rc" = 6 ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b14="$b14 [a database with trust rules: rc=$rc (want 6) problems=$(problems) fixes=$(fixes)]"
[ ! -s "$T/state/roles.sql" ] || b14="$b14 [the roles step ran although the database trusts]"
if [ -z "$b14" ]; then ok "IT-M14 a database whose effective rules trust is refused (exit 6, ONE problem and ONE fix) before the roles step"; else bad "IT-M14 the database trust refusal" "$b14"; fi
b15=""
fresh; mkdir -p "$T/h"; mkrel; mrun --
: > "$T/log"; sleep 1; mrun -- --reissue-token
[ "$rc" = 0 ] || b15="$b15 [--reissue-token: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
grep -q -- 'bootstrap --project p --lead lead --token-file /run/cortex/bootstrap.token --require-existing$' "$T/log" || b15="$b15 [the reissue did not pass --require-existing (a reissue must never create)]"
! grep -qE '^(compose|RENDER|LAUNCHD) ' "$T/log" || b15="$b15 [a reissue started or changed something]"
n15=$(ls "$T/h"/lead.token.2* 2>/dev/null | wc -l | tr -d ' '); [ "$n15" = 1 ] || b15="$b15 [$n15 new token file(s), want exactly 1]"
for f in "$T/h"/lead.token.2*; do [ "$(ls -ld "$f" | cut -c1-10)" = "-rw-------" ] || b15="$b15 [the new token file is not mode 600]"; done
if [ -z "$b15" ]; then ok "IT-M15 --reissue-token mints ONE new 0600 file with --require-existing and starts or changes nothing"; else bad "IT-M15 reissue" "$b15"; fi
# IT-M17 THE COMPLETION SUMMARY (defect N of the Linux candidate, the maintainer's full pass 9 Nov): the prerequisite include's say_done takes a FOURTH value, the install log, and REFUSES an empty one, so a good install ended with its usage problem line and no endpoint. Both
# places that call it (the end of an install, and a second run that finds the install finished) pass FOUR values; the fourth is the word none when CORTEX_LOG is not set and the file when it is. The Mac check-only include has no say_done today; a build whose include has one
# (the joined Mac artifact of the maintainer's ruling C) must not end a good install on the usage line: the lane text here defines a say_done that records what it was given.
b17=""
SAYDONE_FLOW='machine_look() { echo ML >> "$FAKE_LOG"; return 0; }
prereq_run() { echo PR >> "$FAKE_LOG"; return 0; }
say_done() { echo "SAYDONE $#|$1|$2|$3|${4-}" >> "$FAKE_LOG"; }'
mkdeploy "$SAYDONE_FLOW"
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b17="$b17 [the first run: rc=$rc]"
want17="SAYDONE 4|0.2.1-rc.2|http://127.0.0.1:8601/v2/health/ready|see-the-summary|none"   # (SPEC r4 addendum 1: no token path in any other message: the third value is a word)
[ "$(grep -c '^SAYDONE ' "$T/log")" = 1 ] && grep -qxF "$want17" "$T/log" || b17="$b17 [the end of an install did not call say_done once with four values ending in none: $(grep '^SAYDONE ' "$T/log" | tail -2 | cut -c1-150 | tr '\n' '|')]"
: > "$T/log"; mrun --
{ [ "$rc" = 0 ] && is_again; } || b17="$b17 [the second run did not recognise the finished install: rc=$rc]"
[ "$(grep -c '^SAYDONE ' "$T/log")" = 1 ] && grep -qxF "$want17" "$T/log" || b17="$b17 [a finished install did not call say_done once with four values ending in none: $(grep '^SAYDONE ' "$T/log" | tail -2 | cut -c1-150 | tr '\n' '|')]"
fresh; mkdir -p "$T/h"; mkrel; : > "$T/log"; mrun CORTEX_LOG="$T/inst.log" --
grep -qxF "SAYDONE 4|0.2.1-rc.2|http://127.0.0.1:8601/v2/health/ready|see-the-summary|$T/inst.log" "$T/log" || b17="$b17 [with CORTEX_LOG set the fourth value of an install was not that file: $(grep '^SAYDONE ' "$T/log" | tail -1 | cut -c1-150)]"
: > "$T/log"; mrun CORTEX_LOG="$T/inst.log" --
grep -qxF "SAYDONE 4|0.2.1-rc.2|http://127.0.0.1:8601/v2/health/ready|see-the-summary|$T/inst.log" "$T/log" || b17="$b17 [with CORTEX_LOG set the fourth value of a finished install was not that file: $(grep '^SAYDONE ' "$T/log" | tail -1 | cut -c1-150)]"
mkdeploy "$LANE_FLOW"
if [ -z "$b17" ]; then ok "IT-M17 the completion summary is given FOUR values at both call sites (an install and a finished one): the fourth is none without CORTEX_LOG and the file with it"; else bad "IT-M17 the completion summary" "$b17"; fi
# IT-M18 WHY THE MAC DOES NOT PORT DEFECT M (the maintainer's full pass, 9 Nov): the Linux installer removes the server container that podman-compose had started after a FAILED migration (podman-compose does not wait for migrate: its depends_on conditions have no effect). The Mac
# starts the same compose file with Docker Compose, which waits for a dependency's successful completion (compose-spec depends_on condition service_completed_successfully: 'a dependency is expected to run to successful completion before starting a dependent service', the services
# page of docs.docker.com, read on 12 Nov; what Docker Compose does after a NON-ZERO exit is not stated there: ASK-A-MAC). So the server of this stack must wait for migrate with that condition; this cell is the guard that the reason stays true. If the condition is ever dropped from
# deploy/compose.yml the cell fails and the Linux cleanup (own_server_cleanup in deploy/install.sh) must be ported to docker.
b18=""
awk '/^  [a-z0-9-]+:[ ]*$/ { svc = $1 } svc == "server:" && /^      migrate:/ { m = 1; next } svc == "server:" && m && /condition: service_completed_successfully/ { f = 1 } svc == "server:" && m && /^      [a-z]/ { m = 0 } END { exit !f }' "$repo/deploy/compose.yml" || b18="$b18 [in deploy/compose.yml the server does not depend on migrate with condition: service_completed_successfully]"
if [ -z "$b18" ]; then ok "IT-M18 the compose file the Mac starts makes the server wait for the migration's successful completion (the reason the Linux cleanup of a half-started server, defect M, is not ported)"; else bad "IT-M18 the server waits for migrate" "$b18"; fi

# ============================================================================================================================================================================================
# IT-M16 THE SHARED FETCH FILE IS NOT PART OF THIS BUILD (a checkout: no install-fetch.sh beside mac/; the maintainer (C), checklist item 3): a RELEASE install (--release, --from or --base-url) REFUSES BEFORE anything is looked at, fetched or
# unpacked: exit 4 (EX_TRUST), ONE problem and ONE fix (this installer has no way to verify a release), no machine look, no docker call, no home. It never falls through to an unverified path. (Linux mirror: IT-108 refuses a fetch
# WITHOUT rel_trust, exit 4, nothing unpacked; the Linux installer has no cell for an absent fetch file because a Linux checkout installs from the checkout, which the Mac installer does not do.)
# ============================================================================================================================================================================================
b16=""
mkdeploy "$LANE_FLOW"
for a16 in "--release 0.2.1-rc.2 --from $T/from" "--release 0.2.1-rc.2 --base-url https://example.invalid/r" "--from $T/from" "--base-url https://example.invalid/r"; do
  fresh; env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" $a16 > "$T/out" 2>&1 && rc=0 || rc=$?
  one_refusal 4 || b16="$b16 [no fetch file, '$a16': rc=$rc (want 4) problems=$(problems) fixes=$(fixes)]"
  grep -q '^problem: this installer has no way to verify a release' "$T/out" || b16="$b16 ['$a16': the cause is not 'no way to verify a release': $(grep '^problem: ' "$T/out" | head -1 | cut -c1-80)]"
  { [ ! -s "$T/log" ] && [ ! -e "$T/h" ]; } || b16="$b16 ['$a16': something was looked at, fetched or made before the refusal: log=[$(tr '\n' ' ' < "$T/log" | cut -c1-80)]]"
done
fresh; mkdir -p "$T/h"; mkrel; mrun --
[ "$rc" = 0 ] || b16="$b16 [a plain install of an installed release without --release must still work with no fetch file: rc=$rc]"
if [ -z "$b16" ]; then ok "IT-M16 with no fetch file in the build, a release install (--release, --from or --base-url) is refused BEFORE anything is looked at, fetched or unpacked: exit 4, ONE problem and ONE fix, no docker call, no home; an install without --release is not affected"; else bad "IT-M16 no fetch file: a release install refuses" "$b16"; fi

# ============================================================================================================================================================================================
# ============================================================================================================================================================================================
# THE SECOND RE-SYNC (the maintainer row, 14 Nov): the Linux hunks of -> that apply to a Mac (the table is in the pin note). Cells IT-M19 to IT-M24; the Linux cells they mirror are IT-156, IT-157, IT-164,
# IT-165, IT-158/159, IT-161, IT-162, IT-163 and IT-166/167 of scripts/install-test.sh. NOT mirrored (no end-to-end fetch route in this build: the fetch include is not joined here, the maintainer's ruling C): the full-run cells IT-166/167
# of the download's curl; the Mac covers that text by IT-M24 (the names, the function run on its own, the call site) and the Linux cells cover the same bytes in deploy/install.sh.
# ============================================================================================================================================================================================
mkdeploy "$LANE_FLOW"
# IT-M19 THE TWO NAME CHECKS SAY THE RULE IN WORDS (Linux IT-156): a refused --project or --lead name gets a cause, a fix and a last sentence that each say it; exit 1, nothing touched.
b19=""
for o19 in project lead; do
  for v19 in 'A' 'a_b' '1a' 'abcdefghijklmnopqrstuvwxyz0123456789'; do
    fresh
    if [ "$o19" = project ]; then sh "$T/m/mac/install-mac.sh" --project "$v19" --lead lead --home "$T/h" > "$T/out" 2>&1 && rc=0 || rc=$?; else sh "$T/m/mac/install-mac.sh" --project p --lead "$v19" --home "$T/h" > "$T/out" 2>&1 && rc=0 || rc=$?; fi
    w19="--$o19 '$v19'"
    [ "$rc" = 1 ] || b19="$b19 [$w19: rc=$rc, want 1]"
    { [ "$(grep -c '^problem: ' "$T/out")" = 1 ] && [ "$(grep -c '^fix: ' "$T/out")" = 1 ]; } || b19="$b19 [$w19: not ONE problem: line and ONE fix: line]"
    grep -q "^problem: the $o19 name is not allowed: .*small letter" "$T/out" || b19="$b19 [$w19: the cause does not name the option and say the rule in words]"
    grep -q "^fix: give --$o19 a name .*small letter.*run this installer again" "$T/out" || b19="$b19 [$w19: the fix does not name the option, say the rule in words and say what to do]"
    tail -1 "$T/out" | grep -q "^install: --$o19 .*small letter, then only small letters, digits and hyphens, 32 characters at most" || b19="$b19 [$w19: the last line is not the rule in words: $(tail -1 "$T/out" | cut -c1-90)]"
    { [ ! -e "$T/h" ] && [ ! -s "$T/log" ]; } || b19="$b19 [$w19: something was touched]"
  done
done
if [ -z "$b19" ]; then ok "IT-M19 a refused --project or --lead name says the rule in words (small letter first, then small letters, digits and hyphens, 32 characters at most) in its cause, its fix and its last line, exit 1, nothing touched"; else bad "IT-M19 the name messages" "$b19"; fi
# IT-M20 THE THREE DATABASE-RULES LINES SAY WHAT THEY DID NOT TOUCH, AND NO BLANKET NO-CHANGE CLAIM STANDS AFTER THE FIRST WRITE (Linux IT-157, IT-164, IT-165): the unreadable query (exit 6), a count that is not a number (exit 6) and a
# database that trusts (exit 6) end in the words of the Linux installer with docker for podman; the home, the configuration and the three secrets exist, the roles step did not run, no volume was touched; and every 'nothing was changed',
# 'nothing was written' or 'never changes or deletes' of mac/install-mac.sh is a comment or lies BEFORE the first write (the first stage_make or home_make), none in a catalogue text.
b20=""
for c20 in 'FAKE_HBA_FAIL=1|could not read the database.s access rules: check docker logs cv2-s5-db, then run this installer again \(that is safe\)|cv2-s5-db' 'FAKE_HBA_RAW=abc|could not read a count of trust rules from the database|check docker logs cv2-s5-db, then run this installer again \(that is safe\)' 'FAKE_HBA_TRUST=2|trust or broken pg_hba rule|see S5-PEER-AUTH-MAP.md'; do
  e20=${c20%%|*}; r20=${c20#*|}; w20=${r20%%|*}; x20=${r20#*|}
  fresh; mkdir -p "$T/h"; mkrel; mrun "$e20" --
  [ "$rc" = 6 ] || b20="$b20 [$e20: rc=$rc, want 6]"
  { [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b20="$b20 [$e20: not ONE problem: line and ONE fix: line]"
  grep -qE "$w20" "$T/out" || b20="$b20 [$e20: the line does not say '$w20']"
  grep -qiE "$x20" "$T/out" || b20="$b20 [$e20: no '$x20']"
  grep -q "this refusal did not touch the database's rules, data or volume, and what the installer has made so far stays in place" "$T/out" || b20="$b20 [$e20: the words are not there]"
  ! grep -qiE 'nothing was changed|never changes or deletes' "$T/out" || b20="$b20 [$e20: a blanket no-change claim is still there: $(grep -iE 'nothing was changed|never changes or deletes' "$T/out" | head -1 | cut -c1-90)]"
  { [ -s "$T/h/cortex.toml" ] || [ -d "$T/h/secrets" ]; } && [ "$(ls "$T/h/secrets" 2>/dev/null | wc -l | tr -d ' ')" -ge 3 ] && [ ! -s "$T/state/roles.sql" ] && ! grep -qE 'volume (rm|prune)|rm .*--volumes|compose .* down' "$T/log" || b20="$b20 [$e20: the state after the run is not the one the words describe]"
done
fw20=$(grep -n -E '^( +)?(stage_make|home_make)$' "$mac" | head -1 | cut -d: -f1)
case $fw20 in ""|*[!0123456789]*) b20="$b20 [the first write of the sequence was not found]" ;; esac
n20=0
for ln20 in $(grep -n -E 'nothing was changed|nothing was written|never changes or deletes' "$mac" | grep -v -E '^[0123456789]+:[[:space:]]*#' | cut -d: -f1); do
  n20=$((n20 + 1)); l20=$(sed -n "${ln20}p" "$mac")
  case $l20 in
    *'m_cause='*|*'m_fix='*) b20="$b20 [line $ln20: a catalogue text claims it]" ;;
    *) [ "$ln20" -lt "${fw20:-0}" ] || b20="$b20 [line $ln20: the claim is after the first write (line ${fw20:-?})]" ;;
  esac
done
[ "$n20" -ge 1 ] || b20="$b20 [no claim found at all: the cell is blind (the finished-install line is one)]"
if [ -z "$b20" ]; then ok "IT-M20 the unreadable rules, a count that is not a number and a database that trusts: the last line says what the refusal did not touch and what stays in place (exit 6, one problem, one fix); the home, secrets exist, no roles step, no volume touched; no blanket no-change claim after the first write"; else bad "IT-M20 the database-rules lines" "$b20"; fi
# IT-M21 EVERY MESSAGE ID HAS ONE TEXT IN THE JOINED INSTALLER (Linux IT-158, IT-159): the tables of mac/install-mac.sh (inst_msg), of its prerequisite include (prereq_msg) and of the REAL fetch include (fetch_msg) share no id (msg()
# asks the prerequisite table first, then the fetch table, then inst_msg: an id in two tables is answered by the wrong one: home_unsafe and trust_key were, in the Linux file, before E-01); and with the REAL fetch_msg as lane text a
# symbolic-link home gets the installer's own cause.
b21=""
ids_of() { sed -n "/^$2() {/,/^}/p" "$1" | grep -oE '^ +[a-z_0-9]+\)' | tr -d ' )'; }
ids_of "$mac" inst_msg | sort > "$T/ids.inst"; ids_of "$repo/deploy/install-fetch.sh" fetch_msg | sort > "$T/ids.fetch"; ids_of "$(dirname "$mac")/install-prereq.sh" prereq_msg | sort > "$T/ids.prereq"
[ "$(wc -l < "$T/ids.inst" | tr -d ' ')" -ge 30 ] || b21="$b21 [inst_msg of the Mac installer: only $(wc -l < "$T/ids.inst" | tr -d ' ') ids found: the cell would be blind]"
[ "$(wc -l < "$T/ids.fetch" | tr -d ' ')" -ge 10 ] || b21="$b21 [the real fetch_msg: only $(wc -l < "$T/ids.fetch" | tr -d ' ') ids found: the cell would be blind]"
dup21=$(sort "$T/ids.inst" "$T/ids.fetch" "$T/ids.prereq" | uniq -d | tr '\n' ' ')
[ -z "$dup21" ] || b21="$b21 [ids in more than one table: $dup21]"
for id21 in home_not_real anchor_unusable bad_name; do grep -qx "$id21" "$T/ids.inst" || b21="$b21 [inst_msg has no id $id21]"; done
for id21 in home_unsafe trust_key; do ! grep -qx "$id21" "$T/ids.inst" || b21="$b21 [inst_msg still has the colliding id $id21]"; done
sed -n '/^fetch_msg() {/,/^}/p' "$repo/deploy/install-fetch.sh" > "$T/fetch_msg.txt"
mkdeploy "$LANE_FLOW
$(cat "$T/fetch_msg.txt")"
fresh; rm -rf "$T/real" "$T/lnk"; mkdir -p "$T/real" "$T/lnk"; ln -s "$T/real" "$T/lnk/h"
sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/lnk/h" > "$T/out" 2>&1 && rc=0 || rc=$?
{ [ "$rc" = 2 ] && grep -q '^problem: the install home is not a real directory of yours' "$T/out"; } || b21="$b21 [a symbolic-link home with the real fetch_msg joined: rc=$rc (want 2): $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
mkdeploy "$LANE_FLOW"
if [ -z "$b21" ]; then ok "IT-M21 the Mac message table, the prerequisite table and the real fetch table share no id (home_not_real, anchor_unusable and bad_name are the Mac's; home_unsafe and trust_key are gone), and with the real fetch_msg joined a symbolic-link home gets the installer's own cause"; else bad "IT-M21 one text per message id" "$b21"; fi
# IT-M22 THE INSTALLER LEARNS ITS OWN DIRECTORY WITH THE SHELL ALONE (Linux IT-161, Q17d step 1b): the statements from 'case $0 in' to 'here=$(' give, for each path form, the same result and the same failure as the dirname, cd and pwd
# they replace (a name without a slash is '.', /script is '/', 14 forms). Apple's /bin/sh is bash 3.2: ${0%/*} and the loop are POSIX; NOT RUN on a Mac.
b22=""
hs22=$(sed -n '/^case \$0 in$/,/^here=\$(/p' "$mac")
[ "$(printf '%s\n' "$hs22" | wc -l)" -ge 4 ] || b22="$b22 [the own-directory statements (from 'case \$0 in' to 'here=\$(') were not found in install-mac.sh]"
rm -rf "$T/own"; mkdir -p "$T/own/x/y" "$T/own/-d" "$T/own/a b"
own_new() { o22=$( ( cd "$1" && sh -c "set -eu
$hs22
printf '%s\\n' \"\$here\"" "$2" ) 2>&1 ) && r22=0 || r22=$?; printf '%s\n' "$o22" | sed 's/line [0-9]*: //'; echo "rc=$r22"; }
own_ref() { o22=$( ( cd "$1" && sh -c 'set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
printf "%s\n" "$here"' "$2" ) 2>&1 ) && r22=0 || r22=$?; printf '%s\n' "$o22" | sed 's/line [0-9]*: //'; echo "rc=$r22"; }
for c22 in "$T/own|install-mac.sh" "$T/own|./install-mac.sh" "$T/own|x/install-mac.sh" "$T/own|x//install-mac.sh" "$T/own|./x/../x/y/install-mac.sh" "$T/own|$T/own/x/install-mac.sh" "$T/own|-d/install-mac.sh" "$T/own|a b/install-mac.sh" \
           "$T/own/x|../x/install-mac.sh" "$T/own|/install-mac.sh" "$T/own|//install-mac.sh" "$T/own|///install-mac.sh" "$T/own|nodir/install-mac.sh" "$T/own|x/nodir/install-mac.sh"; do
  d22=${c22%%|*}; p22=${c22#*|}
  a22=$(own_new "$d22" "$p22"); r22=$(own_ref "$d22" "$p22")
  [ "$a22" = "$r22" ] || b22="$b22 [\$0=$p22: got '$(printf '%s' "$a22" | tr '\n' '|' | cut -c1-70)' want '$(printf '%s' "$r22" | tr '\n' '|' | cut -c1-70)']"
done
[ "$(own_new "$T/own" install-mac.sh | sed -n 1p)" = "$(cd "$T/own" && pwd)" ] || b22="$b22 [a name without a slash is not the current directory]"
[ "$(own_new "$T/own" /install-mac.sh | sed -n 1p)" = / ] || b22="$b22 [/install-mac.sh is not /]"
case $(own_new "$T/own" nodir/install-mac.sh) in *"rc=1") ;; *) b22="$b22 [a missing directory did not fail with status 1]" ;; esac
if [ -z "$b22" ]; then ok "IT-M22 the installer's own directory by the shell alone: a name without a slash is '.', /script is '/', and 14 path forms give the result and the failure of dirname, cd and pwd"; else bad "IT-M22 the own directory" "$b22"; fi
# IT-M23 NO OUTSIDE PROGRAM BEFORE THE INCLUDED PARTS, AND THE CERTIFICATE VARIABLES ARE GONE BEFORE ANY OUTSIDE PROGRAM (Linux IT-162, IT-163): (a) started with a PATH that holds no program at all, the installer reaches its first refusal (no
# arguments) and says 'not found' nowhere; (b) a fake dirname first on PATH is never started; (c) with SSL_CERT_FILE and SSL_CERT_DIR exported, EVERY recorded start of the usual tools sees both unset, in a whole good install.
b23=""
rm -rf "$T/nobin" "$T/bin-dn" "$T/bin-ssl"; mkdir -p "$T/nobin" "$T/bin-dn" "$T/bin-ssl"
env PATH="$T/nobin" /bin/sh "$T/m/mac/install-mac.sh" > "$T/out" 2>&1 && rc=0 || rc=$?
[ "$rc" = 1 ] || b23="$b23 [a PATH with no program: rc=$rc, want the usage refusal 1]"
! grep -q 'not found' "$T/out" || b23="$b23 [a program was started before the included parts: $(grep 'not found' "$T/out" | head -1 | cut -c1-90)]"
printf '#!/bin/sh\necho CANARY >> "%s/dirname.canary"\necho /nonexistent-dir\n' "$T" > "$T/bin-dn/dirname"; chmod +x "$T/bin-dn/dirname"; rm -f "$T/dirname.canary"
env PATH="$T/bin-dn:$PATH" sh "$T/m/mac/install-mac.sh" > "$T/out" 2>&1 && rc=0 || rc=$?
[ ! -e "$T/dirname.canary" ] || b23="$b23 [a fake dirname first on PATH was started before the first refusal]"
[ "$rc" = 1 ] || b23="$b23 [with a fake dirname on PATH the first refusal was not reached: rc=$rc]"
for t23 in id stat date mktemp sed cat tr head od awk grep cp mv rm mkdir chmod wc sort uniq cut find ls ln touch sleep; do
  printf '#!/bin/sh\nprintf "%%s|%%s\\n" "${SSL_CERT_FILE-unset}" "${SSL_CERT_DIR-unset}" >> "$FAKE_STATE/ssl.seen"\nPATH=/usr/bin:/bin exec %s "$@"\n' "$t23" > "$T/bin-ssl/$t23"; chmod +x "$T/bin-ssl/$t23"
done
fresh; mkdir -p "$T/h"; mkrel; mrun SSL_CERT_FILE=/nonexistent/f SSL_CERT_DIR=/nonexistent/d PATH="$T/bin-ssl:$PATH" --
[ "$rc" = 0 ] || b23="$b23 [(c) the install failed: rc=$rc: $(tail -1 "$T/out" | cut -c1-80)]"
[ "$(wc -l < "$T/state/ssl.seen" 2>/dev/null || echo 0)" -ge 5 ] || b23="$b23 [(c) the recording tools were hardly started: the cell would prove nothing]"
! grep -qv '^unset|unset$' "$T/state/ssl.seen" 2>/dev/null || b23="$b23 [(c) a program inherited a certificate variable: $(grep -v '^unset|unset$' "$T/state/ssl.seen" | head -1 | cut -c1-60)]"
if [ -z "$b23" ]; then ok "IT-M23 no outside program runs before the included parts (a PATH with no program reaches the first refusal, a fake dirname is never started) and SSL_CERT_FILE and SSL_CERT_DIR are unset before any recorded program starts in a whole install"; else bad "IT-M23 no outside program before the includes; certificate variables" "$b23"; fi
# IT-M24 WHAT THE DOWNLOAD'S CURL INHERITS (Linux IT-166, IT-167; the maintainer O-2): (a) the one statement that unsets the variables of the whole run names SSL_CERT_FILE, SSL_CERT_DIR, CURL_CA_BUNDLE, SSLKEYLOGFILE, CURL_SSL_BACKEND and QLOGDIR and
# keeps the Docker and DYLD names, and it comes BEFORE the first include; (b) the proxy names are NOT in it (only the release download runs without them); (c) rel_fetch_noproxy, run on its own over a recording rel_fetch, hands rel_fetch all
# eight proxy names unset and gives the caller's names back exactly as they were (unset stays unset, empty stays empty, a value stays); (d) the release download is called through it and nowhere bare.
b24=""
un24=$(grep -n -m1 '^unset LD_PRELOAD' "$mac" | cut -d: -f1); in24=$(grep -n -m1 '@include' "$mac" | cut -d: -f1)
case $un24 in ""|*[!0123456789]*) b24="$b24 [the unset statement was not found]" ;; *)
  us24=$(sed -n "${un24}p" "$mac")
  for n24 in SSL_CERT_FILE SSL_CERT_DIR CURL_CA_BUNDLE SSLKEYLOGFILE CURL_SSL_BACKEND QLOGDIR DYLD_INSERT_LIBRARIES DOCKER_HOST COMPOSE_FILE; do
    case " $us24 " in *" $n24 "*) ;; *) b24="$b24 [the unset statement does not name $n24]" ;; esac
  done
  for n24 in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do
    case " $us24 " in *" $n24 "*) b24="$b24 [the unset statement of the whole run names the proxy name $n24: only the release download may run without it]" ;; esac
  done
  { [ -n "$in24" ] && [ "$un24" -lt "$in24" ]; } || b24="$b24 [the unset statement (line $un24) does not come before the first include (line ${in24:-none})]" ;;
esac
rf24=$(sed -n '/^rel_fetch_noproxy() {/,/^}/p' "$mac")
[ "$(printf '%s\n' "$rf24" | wc -l)" -ge 6 ] || b24="$b24 [rel_fetch_noproxy was not found in install-mac.sh]"
rm -f "$T/rf.out"
env -u http_proxy -u HTTP_PROXY -u all_proxy -u NO_PROXY https_proxy=http://127.0.0.1:9/https_proxy HTTPS_PROXY= ALL_PROXY=http://127.0.0.1:9/ALL_PROXY no_proxy= sh -c "set -eu
$rf24
rel_fetch() { for pn in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do eval \"pv=\\\${\$pn-unset}\"; echo \"IN \$pn=\$pv\"; done; return 7; }
rc=0; rel_fetch_noproxy 0.2.1 /stage || rc=\$?
echo \"RC \$rc\"
for pn in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do eval \"pv=\\\${\$pn-unset}\"; echo \"OUT \$pn=\$pv\"; done" > "$T/rf.out" 2>&1 || :
for pn24 in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do grep -qxF "IN $pn24=unset" "$T/rf.out" || b24="$b24 [rel_fetch still saw $pn24]"; done
grep -qxF "RC 7" "$T/rf.out" || b24="$b24 [the status of rel_fetch was not passed on: $(grep '^RC' "$T/rf.out" | head -1)]"
for pw24 in http_proxy=unset HTTP_PROXY=unset all_proxy=unset NO_PROXY=unset https_proxy=http://127.0.0.1:9/https_proxy HTTPS_PROXY= ALL_PROXY=http://127.0.0.1:9/ALL_PROXY no_proxy=; do
  grep -qxF "OUT $pw24" "$T/rf.out" || b24="$b24 [after the download the name ${pw24%%=*} is '$(grep "^OUT ${pw24%%=*}=" "$T/rf.out" | head -1 | cut -c1-70)', wanted '$pw24']"
done
grep -q 'run_step "\$EX_FETCH" "\$EX_FETCH" rel_fetch_noproxy "\$CORTEX_RELEASE" "\$CORTEX_STAGE_DIR"' "$mac" || b24="$b24 [the release download is not called through rel_fetch_noproxy]"
! grep -nE 'run_step .* rel_fetch "' "$mac" | grep -v '^[0123456789]*:[[:space:]]*#' | grep -q . || b24="$b24 [a bare rel_fetch call through run_step is left]"
if [ -z "$b24" ]; then ok "IT-M24 the variables of the whole run include the certificate, key-log, TLS-backend and QLOG names (and no proxy name) before the first include; rel_fetch_noproxy gives rel_fetch all eight proxy names unset and the caller's names back exactly; the download is called through it"; else bad "IT-M24 what the download's curl inherits" "$b24"; fi
# ============================================================================================================================================================================================
# THE JOIN STEP (the maintainer, the maintainer ): IT-M25 the JOINED Mac installer, END TO END: the real joiner (scripts/release_manifest.py join-installer), the Mac COPY of the fetch include (mac/install-fetch.sh), a REAL signed Mac
# fixture (scripts/install-mac-fixture.py: a real ssh-keygen -Y sign) and NO fake rel_* function; IT-M26 python3 is judged usable only when it is a real one; IT-M27 the join and its binding record. What is NOT real here: docker (the suite's fake),
# the Homebrew GNU tools (wrappers over this machine's GNU tools, in a directory the test names: MAC_GNU_DIRS), the BSD stat (the suite's fake). The cells need python3 and GNU tools: without them they print 'skip' with the reason (a stock Mac).
# ============================================================================================================================================================================================
fxm="$repo/scripts/install-mac-fixture.py"; incm="$(dirname "$mac")/install-fetch.sh"; jnm="$repo/scripts/release_manifest.py"; prm="$(dirname "$mac")/install-prereq.sh"
gnu_real() { # gnu_real DIR: wrappers named gsha256sum gfind gstat gtar gmv gln that say GNU and run this machine's GNU tool (the plain name, or Homebrew's g-name where there is one)
  gr=$1; rm -rf "$gr"; mkdir -p "$gr"
  for gp in gsha256sum:sha256sum gfind:find gstat:stat gtar:tar gmv:mv gln:ln; do
    gg=${gp%%:*}; gb=${gp#*:}; gx=""
    for gc in "$gb" "$gg"; do gx=$(command -v "$gc" 2>/dev/null || :); [ -n "$gx" ] && case $("$gx" --version 2>/dev/null | sed -n 1p) in *GNU*) break ;; *) gx="" ;; esac; done
    [ -n "$gx" ] || return 1
    printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "%s (GNU coreutils) 9.5"; exit 0; }\nexec %s "$@"\n' "$gg" "$gx" > "$gr/$gg"; chmod 755 "$gr/$gg"
  done
}
if [ -z "$py_t" ] || ! [ -f "$fxm" ] || ! [ -f "$incm" ] || ! [ -f "$jnm" ] || ! [ -x /usr/bin/ssh-keygen ]; then
  skipped "IT-M25 / IT-M27 NOT RUN: the joined end-to-end cells need a usable python3, /usr/bin/ssh-keygen, scripts/release_manifest.py, scripts/install-mac-fixture.py and mac/install-fetch.sh"
elif ! gnu_real "$T/gnu-real"; then
  skipped "IT-M25 / IT-M27 NOT RUN: GNU sha256sum, find, stat, tar, mv and ln are not all on PATH here (a stock Mac has the BSD ones; Homebrew's coreutils, findutils and gnu-tar give them)"
else
  b25=""; b27=""
  e25="$T/e25"
  # IT-M104 (the maintainer C5, the joint contract r4 section 1b item 2): the file KOS reads on a Mac is <home>/current/stack.env: current is a link to releases/V; the file is a regular file (not a link), mode 0644, at most 8192 bytes, KEY=VALUE lines only,
  # exactly the keys CORTEX_VERSION (once), CORTEX_SERVER_IMAGE and CORTEX_DB_IMAGE, and nothing credential-like. c5_problems FILE prints the problems of one file (nothing = none); the cell runs it on the FINISHED install of IT-M25 (a) and on seven broken stand-ins that it must see.
  b104=""; c5_installed=0
  c5_problems() {
    c5=""
    if [ -f "$1" ] && [ ! -L "$1" ]; then
      [ "$(ls -ld "$1" | cut -c1-10)" = "-rw-r--r--" ] || c5="$c5 [the mode is not 0644]"
      [ "$(wc -c < "$1" | tr -d ' ')" -le 8192 ] || c5="$c5 [over 8192 bytes]"
      [ "$(grep -c -v -E '^[A-Za-z_][A-Za-z0-9_]*=' "$1" || true)" = 0 ] || c5="$c5 [a line that is not KEY=VALUE (a blank line counts)]"
      [ "$(sed -n 's/=.*//p' "$1" | sort | tr '\n' ' ')" = "CORTEX_DB_IMAGE CORTEX_SERVER_IMAGE CORTEX_VERSION " ] || c5="$c5 [the keys are not exactly the version and the two image references]"
      [ "$(grep -c '^CORTEX_VERSION=' "$1" || true)" = 1 ] || c5="$c5 [CORTEX_VERSION is not on exactly one line]"
      ! grep -q -i -E 'token|secret|password|credential|bearer' "$1" || c5="$c5 [a credential-like word]"
    else c5="$c5 [not a regular file]"; fi
    printf '%s' "$c5"
  }
  mkfxm() { rm -rf "$e25/$1"; mkdir -p "$e25/$1"; FIXTURE_MAC_MODULES="${2:-0}" "$py_t" -I "$fxm" "$e25/$1" 0.2.2 > "$e25/$1.out" 2>&1 || return 1; [ -f "$e25/$1/anchor/trust.keyfile" ]; }
  # joinm NAME KEYFILE [record args...]: the layout (the Mac installer as install.sh, its include, the Mac fetch copy) joined by the REAL joiner with that trust key file; then the TWO test-host lines (the GNU tool directory and the BSD stat) are changed
  joinm() {
    jm=$1; jk=$2; shift 2
    rm -rf "$e25/lay-$jm" "$e25/j-$jm"; mkdir -p "$e25/lay-$jm" "$e25/j-$jm"
    cp "$mac" "$e25/lay-$jm/install.sh"; cp "$prm" "$e25/lay-$jm/install-prereq.sh"; cp "$incm" "$e25/lay-$jm/install-fetch.sh"
    "$py_t" -I "$jnm" join-installer --deploy "$e25/lay-$jm" --output "$e25/j-$jm/install.joined.sh" --trust-key-file "$jk" "$@" > "$e25/join-$jm.out" 2>&1 || return 1
    sed -e "s#^MAC_GNU_DIRS=.*#MAC_GNU_DIRS='$T/gnu-real'#" -e "s#^MAC_STAT=.*#MAC_STAT='$T_STAT'#" -e "s#MAC_TTY='/dev/tty'#MAC_TTY='/nonexistent-tty'#" -e "s#MAC_DOCKER_APP='/Applications/Docker.app'#MAC_DOCKER_APP='$T_DAPP'#" -e "s#^acct_dirsvc() {.*#acct_dirsvc() { printf '%s' '$T/acct'; }#" "$e25/j-$jm/install.joined.sh" > "$e25/j-$jm/install.sh" || return 1
    [ "$(diff "$e25/j-$jm/install.joined.sh" "$e25/j-$jm/install.sh" | grep -c '^<')" = "$((3 + $(grep -c '^acct_dirsvc() {' "$e25/j-$jm/install.joined.sh" || true)))" ]   # exactly THREE lines of the joined file differ (the GNU directory, the BSD stat, the terminal and the Docker app line) and one for the acct_dirsvc seam line the installer has
  }
  runm() { # runm NAME RELEASE_DIR: a real install of release 0.2.2 from that directory into a fresh home; sets rc, $T/out, $T/log
    fresh; FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" sh "$e25/j-$1/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$2" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
  }
  if ! { mkfxm fx1 && mkfxm fx2; }; then b25="$b25 [the fixture script failed: $(head -c 200 "$e25/fx1.out" 2>/dev/null | tr '\n' '|')]"; else
    fp1=$(sed -n 's/^FPR=//p' "$e25/fx1/anchor/anchor.env"); pr1=$(sed -n 's/^PRINCIPAL=//p' "$e25/fx1/anchor/anchor.env"); ky1=$(sed -n 's/^KEY=//p' "$e25/fx1/anchor/anchor.env")
    ky2=$(sed -n 's/^KEY=//p' "$e25/fx2/anchor/anchor.env")
    # IT-M27: the join, with its binding record (schema 2: the three anchor values from the key file, the two includes by name and hash, the joined file's own hash)
    cm27=0123456789abcdef0123456789abcdef01234567; tr27=fedcba9876543210fedcba9876543210fedcba98
    if joinm a "$e25/fx1/anchor/trust.keyfile" --record "$e25/rec-a.json" --commit "$cm27" --tree "$tr27" --object-format sha1; then
      [ "$(grep -c '@include' "$e25/j-a/install.joined.sh" || true)" = 0 ] || b27="$b27 [the joined file still holds an @include marker]"
      sh -n "$e25/j-a/install.joined.sh" || b27="$b27 [the joined file is not valid shell]"
      grep -qx "CORTEX_ANCHOR_PRINCIPAL='$pr1'" "$e25/j-a/install.joined.sh" && grep -qx "CORTEX_ANCHOR_KEY='$ky1'" "$e25/j-a/install.joined.sh" && grep -qx "CORTEX_ANCHOR_FPR='$fp1'" "$e25/j-a/install.joined.sh" || b27="$b27 [the three anchor statements do not hold the key file's principal, key and recomputed fingerprint]"
      "$py_t" -I - "$e25/rec-a.json" "$e25/j-a/install.joined.sh" "$mac" "$prm" "$incm" "$cm27" "$tr27" "$fp1" > "$e25/rec27.out" 2>&1 <<'PYR' || b27="$b27 [the binding record is not as it must be: $(head -c 300 "$e25/rec27.out" | tr '\n' '|')]"
import json, hashlib, sys
rec = json.load(open(sys.argv[1])); joined = open(sys.argv[2], "rb").read()
sh = lambda p: hashlib.sha256(open(p, "rb").read()).hexdigest()
assert rec["schema"] == 2, rec["schema"]
assert rec["object_format"] == "sha1" and rec["commit"] == sys.argv[6] and rec["tree"] == sys.argv[7]
assert rec["joined_sha256"] == hashlib.sha256(joined).hexdigest()
inc = {i["name"]: i["sha256"] for i in rec["includes"]}
assert inc == {"install-prereq.sh": sh(sys.argv[4]), "install-fetch.sh": sh(sys.argv[5])}, inc
assert rec["anchor"]["fpr"] == sys.argv[8]
PYR
    else b27="$b27 [the real joiner could not join the Mac layout: $(head -c 200 "$e25/join-a.out" | tr '\n' '|')]"; fi
    if [ -z "$b27" ]; then ok "IT-M27 the REAL joiner joins the Mac layout (install.sh, install-prereq.sh, install-fetch.sh): no marker is left, the three anchor statements hold the key file's values, the file is valid shell, and the binding record (schema 2) names the two includes by hash and the joined file's own hash"; else bad "IT-M27 the join and its binding record" "$b27"; fi
    # IT-M25 (a) the right anchor and a release signed by that key: trusted, unpacked, loaded; the install stops at the module list as designed (the fixture's config example has none); the person adds one; run 2 resumes and finishes; run 3 changes nothing
    if joinm b "$e25/fx1/anchor/trust.keyfile"; then
      runm b "$e25/fx1/release"
      { [ "$rc" = 6 ] && grep -q 'no \[modules\] enabled list' "$T/out" && [ -L "$T/h/current" ] && [ "$(readlink "$T/h/current")" = "releases/0.2.2" ] && [ -f "$T/h/releases/0.2.2/stack.env" ] && [ -f "$T/h/releases/0.2.2/docker/compose.docker.yml" ]; } || b25="$b25 [run 1 (the real fetch, trust, unpack): rc=$rc (want 6 at the module list): $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-200)]"
      grep -q '^load --input .*cortex-server-0.2.2-aarch64.oci.tar' "$T/log" || b25="$b25 [the image file was not loaded with docker load --input: $(grep -c '^load ' "$T/log" || true) load call(s)]"
      grep -q '^image inspect ' "$T/log" || b25="$b25 [the loaded image was not read back with docker image inspect (Docker has no 'image exists')]"
      if [ -f "$T/h/cortex.toml" ]; then printf '[modules]\nenabled = ["records"]\n' >> "$T/h/cortex.toml"; else b25="$b25 [run 1 left no cortex.toml to edit: the rest of the cell cannot go on]"; fi
      : > "$T/log"; FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" sh "$e25/j-b/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
      { [ "$rc" = 0 ] && [ -s "$T/h/lead.token" ] && ! grep -q '^load ' "$T/log"; } || b25="$b25 [run 2 (resume): rc=$rc token=$([ -s "$T/h/lead.token" ] && echo yes || echo no) loads=$(grep -c '^load ' "$T/log" || true): $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-200)]"
      grep -q '^RENDER-OF-THE-RELEASE --base .*/current/compose.yml --override .*/current/docker/compose.docker.yml' "$T/log" || b25="$b25 [the render tool of the RELEASE (bin/docker-compose-render in the unpacked set) did not run with the release's two compose files]"
      grep -q 'no automatic backup exists on the Mac in this release' "$T/out" || b25="$b25 [the closing lines do not say that no automatic backup exists]"
      ! grep -q '^LAUNCHD ' "$T/log" || b25="$b25 [a launchd tool was called in u2]"
      : > "$T/log"; FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" sh "$e25/j-b/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
      { [ "$rc" = 0 ] && ! grep -q '^load ' "$T/log" && is_again; } || b25="$b25 [run 3 on the finished install: rc=$rc loads=$(grep -c '^load ' "$T/log" || true): $(head -3 "$T/out" | tr '\n' '|' | cut -c1-200)]"
      # IT-M104 (the maintainer C5): the FINISHED install above (run 3 changed nothing): the files KOS reads on a Mac
      c5_installed=1
      { [ -L "$T/h/current" ] && [ "$(readlink "$T/h/current")" = "releases/0.2.2" ]; } || b104="$b104 [<home>/current is not the link to releases/0.2.2]"
      c5p=$(c5_problems "$T/h/current/stack.env"); [ -z "$c5p" ] || b104="$b104 [the installed stack.env:$c5p]"
      [ "$(sed -n 's/^CORTEX_VERSION=//p' "$T/h/current/stack.env" 2>/dev/null)" = 0.2.2 ] || b104="$b104 [CORTEX_VERSION is not the release asked for (0.2.2)]"
    else b25="$b25 [the joined subject could not be built: $(head -c 200 "$e25/join-b.out" | tr '\n' '|')]"; fi
    refused25() { # refused25 WHAT TEXT: rc 4, ONE problem line with that text, ONE fix line, nothing unpacked or loaded, no home
      r25=""
      [ "$rc" = 4 ] || r25="$r25 rc=$rc (want 4)"
      grep -qxF "problem: $2" "$T/out" || r25="$r25 [the problem line is not '$2': $(grep '^problem: ' "$T/out" | head -1 | cut -c1-90)]"
      { [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ]; } || r25="$r25 [not exactly one problem: and one fix: line]"
      { [ ! -e "$T/h/releases" ] && ! grep -q '^load ' "$T/log"; } || r25="$r25 [something was unpacked or loaded]"
      [ -z "$r25" ] || b25="$b25 [$1:$r25]"
    }
    # (c) ONE character of the fingerprint literal changed: the key cannot be confirmed although the release is signed by the right key
    if joinm c "$e25/fx1/anchor/trust.keyfile"; then
      sed "s#^CORTEX_ANCHOR_FPR='\\(.*\\).'\$#CORTEX_ANCHOR_FPR='\\1Z'#" "$e25/j-c/install.sh" > "$e25/j-c/install.x" && mv "$e25/j-c/install.x" "$e25/j-c/install.sh"
      [ "$(grep -c "^CORTEX_ANCHOR_FPR='$fp1'" "$e25/j-c/install.sh" || true)" = 0 ] || b25="$b25 [the fingerprint literal was not changed]"
      runm c "$e25/fx1/release"; refused25 "one character of the fingerprint changed" "the release signing key could not be confirmed"
    else b25="$b25 [(c) the joined subject could not be built]"; fi
    # (d) another pair's KEY with the first pair's fingerprint
    if joinm d "$e25/fx1/anchor/trust.keyfile"; then
      sed "s#^CORTEX_ANCHOR_KEY='.*'\$#CORTEX_ANCHOR_KEY='$ky2'#" "$e25/j-d/install.sh" > "$e25/j-d/install.x" && mv "$e25/j-d/install.x" "$e25/j-d/install.sh"
      runm d "$e25/fx1/release"; refused25 "another pair's key" "the release signing key could not be confirmed"
    else b25="$b25 [(d) the joined subject could not be built]"; fi
    # (e) a complete anchor of ANOTHER pair against a release signed by the first: the key is confirmed, the signature is not
    if joinm e "$e25/fx2/anchor/trust.keyfile"; then runm e "$e25/fx1/release"; refused25 "a release signed by ANOTHER key" "the release checksum signature could not be verified"; else b25="$b25 [(e) the joined subject could not be built]"; fi
    # (f) the release's archive is changed after signing (one byte appended): refused before anything is unpacked
    if joinm f "$e25/fx1/anchor/trust.keyfile"; then
      rm -rf "$e25/rel-f"; cp -R "$e25/fx1/release" "$e25/rel-f"; printf 'x' >> "$e25/rel-f/cortex-0.2.2-macos.tar.gz"
      runm f "$e25/rel-f"; { [ "$rc" != 0 ] && [ ! -e "$T/h/releases" ] && ! grep -q '^load ' "$T/log"; } || b25="$b25 [(f) a changed archive was not refused before unpacking: rc=$rc]"
    else b25="$b25 [(f) the joined subject could not be built]"; fi
  fi
    # (g) and (h) a release whose archive LACKS a member of the Mac list (still correctly signed): refused by the closed member list (exit 5), nothing loaded
    for om25 in docker/compose.docker.yml bin/docker-compose-render; do
      rm -rf "$e25/fxo"; mkdir -p "$e25/fxo"
      if FIXTURE_OMIT=$om25 "$py_t" -I "$fxm" "$e25/fxo" 0.2.2 > "$e25/fxo.out" 2>&1 && joinm o "$e25/fxo/anchor/trust.keyfile"; then
        runm o "$e25/fxo/release"; { [ "$rc" = 5 ] && [ ! -e "$T/h/current" ] && ! grep -q '^load ' "$T/log"; } || b25="$b25 [a release without $om25 was not refused by the member list (exit 5): rc=$rc: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-160)]"
      else b25="$b25 [the fixture without $om25 could not be built]"; fi
    done
  if [ -z "$b25" ]; then ok "IT-M25 (JOINED, END TO END) the REAL joiner, the Mac fetch copy and a REAL signed Mac fixture, no fake rel_*: the right anchor installs (trusted, unpacked, loaded with docker load --input and read back with docker image inspect, the release's own render tool runs, current is the link; the module-list stop, the resume, the finished run; u2 closing lines); one character of the fingerprint, another key, a release signed by another key and a changed archive are refused with exit 4 or before unpacking, nothing unpacked or loaded"; else bad "IT-M25 the joined Mac installer end to end" "$b25"; fi
  # IT-M104: the stand-ins (the check must see every broken file and accept the good one) and the verdict
  d104="$T/c5"; rm -rf "$d104"; mkdir -p "$d104"
  printf 'CORTEX_VERSION=0.2.2\nCORTEX_SERVER_IMAGE=localhost/s:1\nCORTEX_DB_IMAGE=localhost/d:1\n' > "$d104/good"
  cp "$d104/good" "$d104/b-mode"
  { cat "$d104/good"; printf 'CORTEX_PORT=8601\n'; } > "$d104/b-key"
  printf 'CORTEX_VERSION=0.2.2\nCORTEX_SERVER_IMAGE=localhost/s:1\nCORTEX_DB_IMAGE=localhost/bearer-d:1\n' > "$d104/b-word"
  { printf 'CORTEX_VERSION=0.2.2\nCORTEX_SERVER_IMAGE=localhost/s:1\nCORTEX_DB_IMAGE='; head -c 9000 /dev/zero | tr '\0' a; printf '\n'; } > "$d104/b-size"
  { cat "$d104/good"; printf '\n'; } > "$d104/b-blank"
  { cat "$d104/good"; printf 'CORTEX_VERSION=0.2.3\n'; } > "$d104/b-twice"
  ln -s good "$d104/b-link"
  chmod 644 "$d104/good" "$d104/b-key" "$d104/b-word" "$d104/b-size" "$d104/b-blank" "$d104/b-twice"; chmod 600 "$d104/b-mode"
  [ -z "$(c5_problems "$d104/good")" ] || b104="$b104 [the check refuses a correct file:$(c5_problems "$d104/good")]"
  for c5_s in b-mode b-key b-word b-size b-blank b-twice b-link; do [ -n "$(c5_problems "$d104/$c5_s")" ] || b104="$b104 [the check does not see the broken stand-in $c5_s]"; done
  # Contract r5 F1-F4 uses the default home and port. The fixture has an
  # enabled module in its signed archive, so the first command can finish.
  if mkfxm contract 1 && joinm contract "$e25/contract/anchor/trust.keyfile"; then
    fresh
    if [ "$(id -u)" != 0 ] &&
       FAKE_SERVER_VERSION=0.2.2 sh "$e25/j-contract/install.sh" --project p --lead lead --release 0.2.2 --from "$e25/contract/release" > "$T/out" 2>&1; then
      if ! "$py_t" -I - "$HOME" "$d104" "$T/bin-curl/curl" > "$d104/contract.out" 2>&1 <<'PY104'
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys

home, controls, curl = map(Path, sys.argv[1:])
version_pattern = rb"[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?(?:\+[A-Za-z0-9.-]+)?"

def installed_version(user_home):
    root = user_home / "cortex-v2"
    releases = root / "releases"
    current = root / "current"
    if root.is_symlink() or not root.is_dir():
        raise ValueError("F1 home is not a real directory")
    if releases.is_symlink() or not releases.is_dir() or not current.is_symlink():
        raise ValueError("F2 releases must be a real directory and current a link")
    target = current.resolve(strict=True)
    if not target.is_dir() or target.parent != releases.resolve(strict=True):
        raise ValueError("F2 current is not a direct child of releases")
    stack = current / "stack.env"
    meta = stack.lstat()
    if (not stat.S_ISREG(meta.st_mode) or meta.st_uid not in (0, os.getuid())
            or meta.st_mode & 0o022 or meta.st_size > 8192):
        raise ValueError("F3 stack.env type, owner, mode or size")
    data = stack.read_bytes()
    if b"\r" in data or not data.endswith(b"\n"):
        raise ValueError("F3 stack.env has non-LF line ends")
    lines = [line[len(b"CORTEX_VERSION="):] for line in data.split(b"\n") if line.startswith(b"CORTEX_VERSION=")]
    if len(lines) != 1 or len(lines[0]) > 64 or not re.fullmatch(version_pattern, lines[0]):
        raise ValueError("F3 stack.env needs exactly one valid CORTEX_VERSION")
    return lines[0]

if installed_version(home) != b"0.2.2":
    raise ValueError("F3 installed version differs from the requested version")

def request_ready(state):
    return subprocess.run(
        [str(curl), "-q", "--silent", "--show-error", "--noproxy", "*",
         "--max-time", "1.5", "--max-filesize", "8192", "-w", r"\n%{http_code}",
         "http://127.0.0.1:8601/v2/health/ready"],
        env={**os.environ, "FAKE_STATE": str(state)},
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, timeout=1.5,
    )

compose_state = Path(os.environ["FAKE_STATE"])
reply = request_ready(compose_state)
reply.check_returncode()
body, _, status = reply.stdout.rpartition(b"\n")
if status != b"200" or len(body) > 8192:
    raise ValueError("F4 ready did not return HTTP 200 with the expected JSON")
ready = json.loads(body)
if not isinstance(ready, dict) or ready.get("ok") is not True:
    raise ValueError("F4 ready ok must be a JSON boolean")

for name in ("other-port", "missing-port", "missing-generation"):
    state = controls / name
    state.mkdir()
    for record in ("port", "generation"):
        if name != "missing-" + record:
            shutil.copyfile(compose_state / record, state / record)
    if name == "other-port":
        (state / "port").write_text("8602\n")
    reply = request_ready(state)
    if reply.returncode != 7 or reply.stdout:
        raise ValueError(f"F4 {name} must refuse the connection without a response")

for name, expected in (("home-link", "F1"), ("nested-current", "F2"),
                       ("duplicate-version", "F3"), ("cr-line-end", "F3")):
    control = controls / name
    root = control / "cortex-v2"
    if name == "home-link":
        control.mkdir()
        root.symlink_to(home / "cortex-v2")
    else:
        release = root / "releases" / ("nested/0.2.2" if name == "nested-current" else "0.2.2")
        release.mkdir(parents=True)
        (root / "current").symlink_to(release.relative_to(root))
        stack = release / "stack.env"
        shutil.copyfile(home / "cortex-v2/current/stack.env", stack)
        if name == "duplicate-version":
            with stack.open("ab") as file:
                file.write(b"CORTEX_VERSION=0.2.2\n")
        if name == "cr-line-end":
            stack.write_bytes(stack.read_bytes().replace(b"\n", b"\r\n", 1))
    try:
        installed_version(control)
    except ValueError as error:
        if not str(error).startswith(expected + " "):
            raise ValueError(f"{name} failed the wrong check: {error}") from error
    else:
        raise ValueError(f"{name} was accepted")
PY104
      then b104="$b104 [r5 F1-F4: $(tail -3 "$d104/contract.out" | tr '\n' '|' | cut -c1-300)]"; fi
    else b104="$b104 [r5 fixture must install once as a non-root user: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-200)]"; fi
  else b104="$b104 [the signed r5 fixture could not be built]"; fi
  if [ "$c5_installed" = 1 ] && [ -z "$b104" ]; then ok "IT-M104 Mac contract r5 F1-F4: one fake install into the default home, four file controls, and anonymous readiness only after Compose publishes port 8601"; else bad "IT-M104 the contract's Mac files and readiness" "${b104:- [the finished install of IT-M25 (a) was not reached: nothing was checked]}"; fi
fi
# IT-M26 python3 IS USED ONLY WHEN IT IS A REAL ONE (the installer's py_usable): with /usr/bin/python3 on a Mac whose Command Line Tools are missing (a stub that opens an install dialog) it says no; with the tools present, or on another system, yes.
b26=""
pu26=$(sed -n '/^py_usable() {/,/^}/p;/^py_runs() {/,/^}/p' "$mac")   # py_usable and py_runs (the version command's own status)
if [ -z "$pu26" ]; then b26="$b26 [py_usable was not found in install-mac.sh]"
elif [ ! -x /usr/bin/python3 ]; then skipped "IT-M26 NOT RUN: there is no /usr/bin/python3 on this machine to stand for the stub"
else
  rm -rf "$T/fb26"; mkdir -p "$T/fb26"
  printf '#!/bin/sh\necho "%s"\n' Darwin > "$T/fb26/uname-darwin"; printf '#!/bin/sh\necho Linux\n' > "$T/fb26/uname-linux"
  p26() { # p26 UNAME XCODE(0|1): the exit status of py_usable with a fake uname and a fake xcode-select, system directories only
    rm -f "$T/fb26/uname" "$T/fb26/xcode-select"; cp "$T/fb26/uname-$1" "$T/fb26/uname"; printf '#!/bin/sh\nexit %s\n' "$2" > "$T/fb26/xcode-select"; chmod 755 "$T/fb26/uname" "$T/fb26/xcode-select"
    PATH="$T/fb26:/usr/bin:/bin" sh -c "$pu26
py_usable"; }
  p26 darwin 1 && b26="$b26 [the Command Line Tools stub (Darwin, no tools) was judged usable]"
  p26 darwin 0 || b26="$b26 [a Mac WITH the tools was judged unusable]"
  p26 linux 1 || b26="$b26 [a non-Darwin system was judged unusable]"
fi
if [ -z "$b26" ]; then ok "IT-M26 python3 is used only when it is a real one: the /usr/bin/python3 stub of a Mac without the Command Line Tools is refused; with the tools, or off a Mac, it is used"; else bad "IT-M26 py_usable" "$b26"; fi
# IT-M28 THE RELEASE CHECK NEEDS A REAL python3 (: the installer now PLANS to install it): the joined installer on a machine that looks like a Mac without the Command Line Tools (a fake uname that says Darwin and arm64, a fake xcode-select that fails, /usr/bin/python3 as the stand-in for the stub, an administrator) PRINTS A PLAN that names python and Homebrew, and with no terminal and no --yes refuses with exit 3, ONE problem and ONE fix, BEFORE anything is changed, read, fetched, unpacked or loaded.
if [ -z "$py_t" ] || ! [ -d "${e25:-/nonexistent}" ] || [ ! -x /usr/bin/python3 ] || ! [ -f "${e25:-/nonexistent}/j-b/install.sh" ]; then skipped "IT-M28 NOT RUN: it needs the joined subject of IT-M25 and /usr/bin/python3"
else
  b28=""
  mkdir -p "$T/fb28"; printf '#!/bin/sh\ncase "$1" in -m) echo arm64 ;; *) echo Darwin ;; esac\n' > "$T/fb28/uname"; printf '#!/bin/sh\nexit 1\n' > "$T/fb28/xcode-select"
  printf '#!/bin/sh\ncase "${1:-}" in -Gn) echo "staff admin" ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$T/fb28/id"; chmod 755 "$T/fb28/uname" "$T/fb28/xcode-select" "$T/fb28/id"
  fresh; env PATH="$T/fb28:$PATH" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" sh "$e25/j-b/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
  { [ "$rc" = 3 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && grep -q '^problem: a terminal is required to confirm the plan' "$T/out"; } || b28="$b28 [rc=$rc (want 3) and ONE problem 'a terminal is required': $(grep '^problem: ' "$T/out" | head -1 | cut -c1-100)]"
  grep -qF 'install with Homebrew: python' "$T/out" || b28="$b28 [the plan does not name python: $(grep -c 'THE PLAN' "$T/out" || true) plan heading(s)]"
  { [ ! -e "$T/h" ] && [ ! -e "$T/h/releases" ] && ! grep -q '^load ' "$T/log"; } || b28="$b28 [something was made, unpacked or loaded before the plan was confirmed]"
  if [ -z "$b28" ]; then ok "IT-M28 the joined installer on a Mac without the Command Line Tools (a python3 stub) prints a plan that names python, and with no terminal and no --yes refuses with exit 3, ONE problem and ONE fix, before anything is changed, read, fetched, unpacked or loaded"; else bad "IT-M28 python3 before the release check" "$b28"; fi
fi
# IT-M29 A SET MADE BY THE RELEASE RECIPE (the maintainer's mac-release, the maintainer point 5: "its output set passes IT-M25 in place of the fixture"): MAC_SET_DIR (the seven files of the set), MAC_SET_KEYFILE (the public key file it is signed with: one line 'principal ssh- key') and MAC_SET_VERSION (default 0.2.2). The JOINED installer (the real joiner, the anchor from that key file) fetches, trusts, unpacks and loads THAT set with the real fetch copy; with a changed archive it refuses before unpacking. The module-list stop or the render check that follows
# (the suite's docker is a fake that cannot render) is accepted as the end of the route; what is proved is the route up to a laid-down release. Without a set the cell is not run.
# MAC-MIKE-05 (the maintainer, re-read of ): THE TESTED INSTALLER MUST BE THE SIGNED ONE. The cell regenerates the installer from this tree with the joiner (the set's own key file), edits the test seams and runs THAT: a differently packaged but validly signed installer in the set would be ignored while the cell passed. So the set's install.sh must be BYTE-IDENTICAL to the generated installer BEFORE any seam edit (cmp); a difference is a FAILURE that names both checksums.
# it29_check SETDIR KEYFILE VERSION: sets b29x (empty = passed) and leaves rc, $T/out and $T/log of the last run
it29_check() {
  i29_set=$1; i29_key=$2; i29_ver=$3; b29x=""; i29_e="$T/e29"
  rm -rf "${i29_e:?}/lay" "${i29_e:?}/j" "${i29_e:?}/chg"; mkdir -p "$i29_e/lay" "$i29_e/j"
  cp "$mac" "$i29_e/lay/install.sh"; cp "$prm" "$i29_e/lay/install-prereq.sh"; cp "$incm" "$i29_e/lay/install-fetch.sh"
  if "$py_t" -I "$jnm" join-installer --deploy "$i29_e/lay" --output "$i29_e/j/install.joined.sh" --trust-key-file "$i29_key" > "$i29_e/join.out" 2>&1 \
     && sed -e "s#^MAC_GNU_DIRS=.*#MAC_GNU_DIRS='$T/gnu-real29'#" -e "s#^MAC_STAT=.*#MAC_STAT='$T_STAT'#" -e "s#MAC_DOCKER_APP='/Applications/Docker.app'#MAC_DOCKER_APP='$T_DAPP'#" -e "s#^acct_dirsvc() {.*#acct_dirsvc() { printf '%s' '$T/acct'; }#" "$i29_e/j/install.joined.sh" > "$i29_e/j/install.sh"; then
    cmp -s "$i29_e/j/install.joined.sh" "$i29_set/install.sh" || b29x="$b29x [the set's install.sh is NOT the installer under test: the joined installer of this tree with the set's key file has cksum $(cksum < "$i29_e/j/install.joined.sh" | cut -d' ' -f1), the set's install.sh $(cksum < "$i29_set/install.sh" 2>/dev/null | cut -d' ' -f1): the signed installer was not the one executed]"
    fresh; FAKE_SERVER_VERSION=$i29_ver FAKE_LOG="$T/log" sh "$i29_e/j/install.sh" --project p --lead lead --home "$T/h" --release "$i29_ver" --from "$i29_set" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
    case $rc in
      0) ;;
      6) grep -qE 'no \[modules\] enabled list|Docker Desktop configuration failed its own check' "$T/out" || b29x="$b29x [rc 6 but not at the module list or the render check: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-100)]" ;;
      *) b29x="$b29x [the route ended before a release was laid down: rc=$rc: $(grep '^problem: ' "$T/out" | head -1 | cut -c1-120)]" ;;
    esac
    { [ -L "$T/h/current" ] && [ "$(readlink "$T/h/current")" = "releases/$i29_ver" ] && [ -f "$T/h/releases/$i29_ver/stack.env" ] && [ -f "$T/h/releases/$i29_ver/docker/compose.docker.yml" ] && [ -f "$T/h/releases/$i29_ver/bin/docker-compose-render" ]; } || b29x="$b29x [no release was laid down at releases/$i29_ver (current link, stack.env, docker/compose.docker.yml, bin/docker-compose-render)]"
    grep -q "^CORTEX_VERSION=$i29_ver\$" "$T/h/releases/$i29_ver/stack.env" 2>/dev/null || b29x="$b29x [stack.env does not say CORTEX_VERSION=$i29_ver]"
    grep -q "^load --input .*cortex-server-$i29_ver-aarch64.oci.tar" "$T/log" || b29x="$b29x [the image file was not loaded with docker load --input]"
    grep -q '^image inspect ' "$T/log" || b29x="$b29x [the loaded image was not read back with docker image inspect]"
    # a changed archive is refused before anything is unpacked
    cp -R "$i29_set" "$i29_e/chg"; chmod -R u+w "$i29_e/chg"; printf 'x' >> "$i29_e/chg/cortex-$i29_ver-macos.tar.gz"   # (the release check hands the suite a READ-ONLY snapshot: the copy is made writable to be changed)
    fresh; FAKE_SERVER_VERSION=$i29_ver FAKE_LOG="$T/log" sh "$i29_e/j/install.sh" --project p --lead lead --home "$T/h" --release "$i29_ver" --from "$i29_e/chg" --port 8777 > "$T/out" 2>&1 && rc=0 || rc=$?
    { [ "$rc" != 0 ] && [ ! -e "$T/h/releases" ] && ! grep -q '^load ' "$T/log"; } || b29x="$b29x [a changed archive was not refused before unpacking: rc=$rc]"
  else b29x="$b29x [the set could not be joined with its key file: $(head -c 200 "$i29_e/join.out" | tr '\n' '|')]"; fi
}
if [ -z "${MAC_SET_DIR:-}" ] || [ -z "${MAC_SET_KEYFILE:-}" ]; then
  not_run_29 "no set was given (MAC_SET_DIR, MAC_SET_KEYFILE, MAC_SET_VERSION): it takes a set made by the release recipe in place of the fixture"
elif [ -z "$py_t" ] || ! [ -f "$jnm" ] || ! [ -f "$incm" ] || ! gnu_real "$T/gnu-real29"; then
  not_run_29 "it needs a usable python3, scripts/release_manifest.py, mac/install-fetch.sh and the GNU tools (see IT-M25)"
else
  mv29=${MAC_SET_VERSION:-0.2.2}
  it29_check "$MAC_SET_DIR" "$MAC_SET_KEYFILE" "$mv29"; b29=$b29x
  if [ -z "$b29" ]; then ok "IT-M29 the set made by the release recipe ($MAC_SET_DIR, version $mv29): its install.sh is BYTE-IDENTICAL to the joined installer of this tree (the signed installer is the one executed); it is fetched, trusted with its own key file, unpacked and loaded by the joined Mac installer (a release is laid down, the image loaded and read back); a changed archive is refused before unpacking"; else bad "IT-M29 a set made by the release recipe" "$b29"; fi
fi
# IT-M39 THE BINDING HAS A NEGATIVE (the maintainer MAC-MIKE-05): a validly SIGNED set whose install.sh is not the joined installer of this tree (the suite's own signed fixture: its install.sh member is a fixture text) is REFUSED by the same check, for that reason and no other.
if [ -z "$py_t" ] || [ -z "${e25:-}" ] || [ ! -f "${e25:-/nonexistent}/fx1/anchor/trust.keyfile" ] || ! gnu_real "$T/gnu-real29"; then
  skipped "IT-M39 NOT RUN: the signed-wrong-installer negative needs the join set-up of IT-M25 (python3, GNU tools, the fixture)"
else
  b39=""
  it29_check "$e25/fx1/release" "$e25/fx1/anchor/trust.keyfile" 0.2.2
  case $b29x in *"is NOT the installer under test"*) ;; *) b39="$b39 [a signed set whose install.sh is not the installer under test was NOT refused for that reason: [$(printf '%s' "$b29x" | cut -c1-160)]]" ;; esac
  [ "$(printf '%s' "$b29x" | grep -o '\[' | wc -l | tr -d ' ')" = 1 ] || b39="$b39 [it must fail for THAT reason only (the rest of the route is the same as a good set's): $(printf '%s' "$b29x" | cut -c1-200)]"
  if [ -z "$b39" ]; then ok "IT-M39 a validly SIGNED set whose install.sh is not the joined installer of this tree is refused by the IT-M29 check, for that reason only"; else bad "IT-M39 a signed wrong installer" "$b39"; fi
fi
# IT-M12 THE MAC PORT: the maintainer's mac-port-scan finds NO unannotated error in mac/install-mac.sh; 'set -eu' within the first 20 lines (the rule of the gate s5-deploy, S5-10, which does NOT see mac/: this cell stands in for it)
# ============================================================================================================================================================================================
b12=""
py12=$py_t
if [ -z "$py12" ]; then
  skipped "IT-M12 mac-port-scan NOT RUN: python3 is not usable here (on a Mac without the Command Line Tools /usr/bin/python3 is a stub that opens an install dialog); the 'set -eu' and first-statements checks of this cell still run"
elif [ -f "$repo/scripts/mac-port-scan" ]; then
  "$py12" -I "$repo/scripts/mac-port-scan" "$mac" > "$T/scan.out" 2>&1 || :
  errs=$(sed -n 's/.*(\([0-9]*\) error.*/\1/p' "$T/scan.out" | tail -1)
  [ "${errs:-x}" = 0 ] || b12="$b12 [mac-port-scan: ${errs:-no summary line} error finding(s) in mac/install-mac.sh (want 0): $(tail -1 "$T/scan.out" | cut -c1-120)]"
else b12="$b12 [scripts/mac-port-scan is not in this tree]"; fi
[ "$(sed -n 1,20p "$mac" | grep -c '^set -eu')" = 1 ] || b12="$b12 [set -eu is not within the first 20 lines of mac/install-mac.sh]"
f3=$(grep -v '^[[:space:]]*$' "$mac" | grep -v '^[[:space:]]*#' | sed -n 1,3p | tr '\n' '|')
[ "$f3" = "CORTEX_ANCHOR_PRINCIPAL=''|CORTEX_ANCHOR_KEY=''|CORTEX_ANCHOR_FPR=''|" ] || b12="$b12 [the three CORTEX_ANCHOR statements are not the first three statements]"
if [ -z "$b12" ]; then if [ -z "$py12" ]; then ok "IT-M12 (mac-port-scan NOT RUN here: no usable python3) set -eu is within its first 20 lines; the three anchor statements are its first three"; else ok "IT-M12 mac-port-scan finds no unannotated error in mac/install-mac.sh; set -eu is within its first 20 lines; the three anchor statements are its first three"; fi; else bad "IT-M12 the Mac port" "$b12"; fi

# CELLS BEGIN
# ============================================================================================================================================================================================
# (the CTO; the maintainer, the maintainer ): THE PREREQUISITE STEP: the installer LOOKS (read only), PRINTS A PLAN, asks ONE consent, INSTALLS what is missing (Homebrew by its official script, the formulae coreutils findutils gnu-tar
# python, Docker Desktop by Docker's three documented commands and never --accept-license, then starts it), and LOOKS AGAIN, BEFORE the GNU seams, the python check and the fetch. The cells run the REAL joiner's joined installer on a BARE
# fake Mac: fakes for sudo, hdiutil, codesign, spctl, open, curl (the two downloads), shasum, brew, the Homebrew script, id and uname, a fake terminal (a file of answers) and the suite's fake docker (down until 'opened'). NOT RUN ON A MAC:
# what these cells prove is the installer's own logic and order against the fakes; what a real sudo, hdiutil, codesign, spctl, Homebrew script or Docker Desktop do is ASK-A-MAC.
# ============================================================================================================================================================================================
# IT-M37 THE INCLUDE HOLDS FUNCTIONS ONLY (the rule of S5-10, which the gate s5-deploy does not apply to mac/): sourcing mac/install-prereq.sh runs nothing, and a statement at the top level of it is a defect (the installer assigns every constant before it)
b37=""
top37=$(awk '/^[[:space:]]*#/ || /^[[:space:]]*$/ { next } /^[a-z_0-9]+\(\) *\{/ { next } /^\}/ { next } /^[[:space:]]/ { next } /^'"'"'/ { next } { print NR ": " substr($0, 1, 80) }' "$prm")
[ -z "$top37" ] || b37="$b37 [a top-level statement in install-prereq.sh: $(printf '%s' "$top37" | head -2 | tr '\n' '|')]"
# by the SHELL, not by indentation (the maintainer: an indented top-level command would pass the awk above): sourcing the file under a trace prints one line for every command that runs at its top level, and a file of functions only prints none (the '. file' of the trace itself aside)
x37=$(sh -x -c '. "$1"' sh "$prm" 2>&1 >/dev/null | grep -v '^+* \. ' | head -2 | tr '\n' '|')
[ -z "$x37" ] || b37="$b37 [sourcing install-prereq.sh runs something at its top level: $x37]"
if [ -z "$b37" ]; then ok "IT-M37 mac/install-prereq.sh holds functions only: no statement at its top level (sourcing it runs nothing; the installer assigns every constant it uses)"; else bad "IT-M37 the include holds functions only" "$b37"; fi
PQ="$T/pq"
# INSTALL_MAC_ONLY (set ONLY by scripts/install_mac_mutants.py): the cells named in it run and the other cells do not (a mutant is judged by the cells it names); unset, every cell runs
only=${INSTALL_MAC_ONLY:-}
pq_want() { [ -z "$only" ] && return 0; case " $only " in *" $1 "*) return 0 ;; esac; return 1; }
pq_ready=0
if [ -n "${e25:-}" ] && [ -f "$e25/fx1/anchor/trust.keyfile" ]; then pq_ready=1; fi
if [ "$pq_ready" != 1 ]; then
  skipped "IT-M31..M38 NOT RUN: the D176 cells need the joined end-to-end set-up of IT-M25 (python3, ssh-keygen, GNU tools, the fixture)"
else
  rm -rf "$PQ"; mkdir -p "$PQ/fk" "$PQ/hb/bin" "$PQ/pathbin" "$PQ/apps" "$PQ/Volumes" "$PQ/fb"
  PQ_VOL="$PQ/Volumes/Docker"; PQ_APPS="$PQ/apps"; PQ_PATHBIN="$PQ/pathbin"; PQ_HB="$PQ/hb"; PQ_GNU_SRC="$T/gnu-real"; PQ_PY="$py_t"
  export PQ_VOL PQ_APPS PQ_PATHBIN PQ_HB PQ_GNU_SRC PQ_PY PQ
  cp "$T/bin/docker" "$PQ/docker-fake"; chmod 755 "$PQ/docker-fake"
  # the Homebrew script that the fake curl serves: records the environment it was started in (it runs under env -i, so its paths are baked in), makes the fake brew
  cat > "$PQ/brew-install.sh" <<EOF
#!/bin/bash
echo "BREWSCRIPT NONINTERACTIVE=\${NONINTERACTIVE-unset} HOME=\${HOME-unset}" >> "$T/log"
env | sort > "$PQ/brew-script.env"
[ ! -e "$PQ/flag-brewscript-fail" ] || exit 1
[ ! -e "$PQ/flag-brewscript-nobrew" ] || exit 0
mkdir -p "$PQ_HB/bin"; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; chmod 755 "$PQ_HB/bin/brew"
EOF
  cat > "$PQ/fk/sudo" <<'FAKE'
#!/bin/sh
echo "SUDO $*" >> "$FAKE_LOG"
if [ "${1:-}" = -v ]; then
  if [ "${FAKE_SUDO_V_HANG:-0}" = 1 ]; then : > "$PQ/hang-started"; while [ ! -f "$PQ/hang-release" ]; do sleep 0.2; done; fi   # sudo validates slowly (D176-MIKE-13: a TERM that arrives meanwhile is handled after it returns, with the credential cached)
  [ "${FAKE_SUDO_RC:-0}" != 0 ] || : > "$PQ/sudo-cached"
  exit "${FAKE_SUDO_RC:-0}"
fi
if [ "${1:-}" = -k ]; then rm -f "$PQ/sudo-cached"; exit 0; fi
exec "$@"
FAKE
  cat > "$PQ/fk/hdiutil" <<'FAKE'
#!/bin/sh
echo "HDIUTIL $*" >> "$FAKE_LOG"
case ${1:-} in
  attach) shift; mp=""; while [ "$#" -gt 0 ]; do case $1 in -mountpoint) mp=${2:-}; shift 2 ;; *) shift ;; esac; done   # the installer must name a mount point of its own (D176-MIKE-12)
    if [ "${FAKE_ATTACH_HANG:-0}" = 2 ]; then : > "$PQ/attach-started"; while [ ! -f "$PQ/attach-release" ]; do sleep 0.2; done; fi   # an attach held on its OWN files (a cell that also holds the download)
    if [ "${FAKE_ATTACH_HANG:-0}" = 1 ]; then : > "$PQ/hang-started"; while [ ! -f "$PQ/hang-release" ]; do sleep 0.2; done; fi   # the attach takes its time (D176-MIKE-09: a TERM that arrives meanwhile is handled after it returns)
    [ "${FAKE_HDIUTIL_FAIL:-0}" != 1 ] || exit 1
    [ -n "$mp" ] || [ "${FAKE_HDIUTIL_OLD:-0}" = 1 ] || { echo "hdiutil: fake: no -mountpoint" >&2; exit 2; }
    [ -n "$mp" ] || mp=$PQ_VOL   # THE RED RUN of a87a0f9's code only (FAKE_HDIUTIL_OLD=1): that code mounts at the shared name
    if [ "${FAKE_MOUNT_OTHER:-0}" = 1 ]; then mkdir -p "$mp"; echo "not Docker" > "$mp/readme.txt"; printf '%s\n' "$mp" > "$PQ/attached"; exit 0; fi   # an image that holds something else
    mkdir -p "$mp/Docker.app/Contents/MacOS"; printf '%s\n' "$mp" > "$PQ/attached"
    { echo '#!/bin/sh'; echo 'echo "DOCKERINSTALL $*" >> "$FAKE_LOG"'; echo '[ "${FAKE_DOCKER_INSTALL_FAIL:-0}" != 1 ] || exit 1'; echo "[ \"\${FAKE_INSTALL_HANG:-0}\" != 1 ] || { : > \"$PQ/hang-started\"; while [ ! -f \"$PQ/hang-release\" ]; do sleep 0.2; done; }"
      echo "mkdir -p \"$PQ_APPS/Docker.app\"; cp \"$PQ/docker-fake\" \"$PQ_PATHBIN/docker\"; chmod 755 \"$PQ_PATHBIN/docker\""; } > "$mp/Docker.app/Contents/MacOS/install"
    chmod 755 "$mp/Docker.app/Contents/MacOS/install" ;;
  detach) [ "${FAKE_DETACH_FAIL:-0}" != 1 ] || exit 1   # an eject that fails: the image stays mounted
          if [ "${2:-}" = "$(cat "$PQ/attached" 2>/dev/null)" ]; then rm -rf "${2:?}/Docker.app"; rm -f "$PQ/attached"   # what THIS fake attached
          elif [ "${2:-}" = "$PQ_VOL" ]; then rm -rf "${PQ_VOL:?}"   # a volume of another process (named Docker): a real detach ejects it
          else exit 1; fi ;;
esac
exit 0
FAKE
  cat > "$PQ/fk/codesign" <<'FAKE'
#!/bin/sh
echo "CODESIGN $*" >> "$FAKE_LOG"
case ${1:-} in
  --verify) exit "${FAKE_CODESIGN_RC:-0}" ;;
  -dv) echo "Executable=$3/Contents/MacOS/Docker Desktop" >&2; echo "Identifier=com.docker.docker" >&2; echo "TeamIdentifier=${FAKE_TEAM:-9BNSXJN65R}" >&2 ;;
esac
exit 0
FAKE
  printf '#!/bin/sh\necho "SPCTL $*" >> "$FAKE_LOG"\nexit "${FAKE_SPCTL_RC:-0}"\n' > "$PQ/fk/spctl"
  cat > "$PQ/fk/open" <<'FAKE'
#!/bin/sh
echo "OPEN $*" >> "$FAKE_LOG"
[ "${FAKE_OPEN_FAIL:-0}" != 1 ] || exit 1
[ "${FAKE_DOCKER_NEVER:-0}" = 1 ] || : > "$FAKE_STATE/docker-started"
exit 0
FAKE
  cat > "$PQ/fk/curl" <<'FAKE'
#!/bin/sh
echo "MACCURL $*" >> "$FAKE_LOG"
out=""; url=""; proto=0; tls=0; prev=""
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift 2 ;; --proto) [ "${2:-}" != "=https" ] || proto=1; shift 2 ;; --tlsv1.2) tls=1; shift ;; -*) shift ;; *) url=$1; shift ;; esac; done
# transport (mike: the fake took any address ending Docker.dmg and no flags): ONLY the two official https addresses, and only with --proto =https and --tlsv1.2; anything else is a failure the cells see
[ "$proto" = 1 ] && [ "$tls" = 1 ] || exit 35
case $url in
  https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh) [ "${FAKE_BREW_DL_FAIL:-0}" != 1 ] || exit 22; cp "$PQ/brew-install.sh" "$out" ;;
  https://desktop.docker.com/mac/main/arm64/Docker.dmg)
    if [ "${FAKE_DMG_HANG:-0}" = 1 ]; then : > "$PQ/hang-started"; while [ ! -f "$PQ/hang-release" ]; do sleep 0.2; done; fi
    [ "${FAKE_DMG_DL_FAIL:-0}" != 1 ] || exit 22; printf 'FAKE-DMG\n' > "$out" ;;
  *) exit 7 ;;
esac
FAKE
  printf '#!/bin/sh\nexec sha256sum "$3"\n' > "$PQ/fk/shasum"
  cat > "$PQ/fk/brew" <<'FAKE'
#!/bin/sh
echo "BREW $* (HOMEBREW_NO_ANALYTICS=${HOMEBREW_NO_ANALYTICS-unset})" >> "$FAKE_LOG"
[ "${1:-}" = install ] || exit 0
[ "${FAKE_BREW_FAIL:-0}" != 1 ] || exit 1
shift
for f in "$@"; do
  case $f in
    coreutils) for t in gsha256sum gstat gmv gln; do cp "$PQ_GNU_SRC/$t" "$PQ_HB/bin/$t"; done ;;
    findutils) cp "$PQ_GNU_SRC/gfind" "$PQ_HB/bin/gfind" ;;
    gnu-tar) [ "${FAKE_BREW_PARTIAL:-0}" = 1 ] || cp "$PQ_GNU_SRC/gtar" "$PQ_HB/bin/gtar" ;;
    python) [ "${FAKE_BREW_NOPY:-0}" = 1 ] || { printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.13.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$PQ_HB/bin/python3"; chmod 755 "$PQ_HB/bin/python3"; } ;;
  esac
done
exit 0
FAKE
  # the machine: a Mac (uname), without the Command Line Tools (xcode-select fails: Apple's python3 stub is no python), an administrator or not (id), as asked by FAKE_ADMIN and FAKE_ARCH
  printf '#!/bin/sh\ncase "${1:-}" in -m) echo "${FAKE_ARCH:-arm64}" ;; *) echo Darwin ;; esac\n' > "$PQ/fb/uname"
  printf '#!/bin/sh\n[ "${1:-}" = -productVersion ] || exit 0\nif [ -f "$PQ/fake-sw-vers" ]; then cat "$PQ/fake-sw-vers"; else echo "${FAKE_SW_VERS:-15.1}"; fi\n' > "$PQ/fb/sw_vers"; printf '#!/bin/sh\nif [ -f "$PQ/fake-dd-version" ]; then cat "$PQ/fake-dd-version"; else echo "${FAKE_DD_VERSION:-4.99.0}"; fi\n' > "$PQ/fb/defaults"; chmod 755 "$PQ/fb/sw_vers" "$PQ/fb/defaults"   # the header's system (SPEC r4 addendum 2 rule 4): macOS version, architecture, Docker Desktop version
  printf '#!/bin/sh\nexit 1\n' > "$PQ/fb/xcode-select"
  printf '#!/bin/sh\ncase "${1:-}" in -Gn) if [ "${FAKE_ADMIN:-1}" = 1 ]; then echo "staff everyone admin"; else echo "staff everyone"; fi ;; -un) echo tester ;; *) exec /usr/bin/id "$@" ;; esac\n' > "$PQ/fb/id"
  chmod 755 "$PQ"/fk/* "$PQ"/fb/* "$PQ/brew-install.sh"
  # pq_reset [tty answers...]: a bare Mac again (nothing of Homebrew, no GNU tool, no python3 at the fixed place, no Docker.app, no docker command, no volume), the fake terminal holds the answers given (one line each)
  pq_reset() {
    rm -rf "$PQ/hb/bin" "$PQ/pathbin" "$PQ/apps" "$PQ/Volumes" "$PQ/attached" "$PQ/sudo-cached" "$PQ/flag-brewscript-fail" "$PQ/flag-brewscript-nobrew" "$PQ/brew-script.env" "$PQ/tty"; mkdir -p "$PQ/hb/bin" "$PQ/pathbin" "$PQ/apps" "$PQ/Volumes"
    printf '#!/bin/sh\n[ ! -f "%s/pair-hook.cmd" ] || exec sh "%s/pair-hook.cmd"\n' "$PQ" "$PQ" > "$PQ/pair-hook"; chmod 755 "$PQ/pair-hook"; rm -f "$PQ/pair-hook.cmd"; printf '#!/bin/sh\n[ -f "%s/eh-hook.pos" ] && [ "$(cat "%s/eh-hook.pos")" = "$1" ] || exit 0\nexec sh "%s/eh-hook.cmd"\n' "$PQ" "$PQ" "$PQ" > "$PQ/eh-hook"; chmod 755 "$PQ/eh-hook"; rm -f "$PQ/eh-hook.cmd" "$PQ/eh-hook.pos"   # the pair hook: does nothing unless a cell writes pair-hook.cmd (the installer runs it between the pair's bytes and its done-state)
    if [ "$#" -gt 0 ]; then : > "$PQ/tty"; for pa in "$@"; do printf '%s\n' "$pa" >> "$PQ/tty"; done; fi   # no argument: NO terminal (no file); with arguments: one answer per line
  }
  # joinpq NAME: the layout joined by the REAL joiner, then the test-host lines changed (whole lines, as the installer assigns them): the GNU directory, the BSD stat and the prerequisite step's tools and places
  joinpq() {
    jp=$1
    rm -rf "$e25/lay-$jp" "$e25/j-$jp"; mkdir -p "$e25/lay-$jp" "$e25/j-$jp"
    cp "$mac" "$e25/lay-$jp/install.sh"; cp "$prm" "$e25/lay-$jp/install-prereq.sh"; cp "$incm" "$e25/lay-$jp/install-fetch.sh"
    "$py_t" -I "$jnm" join-installer --deploy "$e25/lay-$jp" --output "$e25/j-$jp/install.joined.sh" --trust-key-file "$e25/fx1/anchor/trust.keyfile" > "$e25/join-$jp.out" 2>&1 || return 1
    sed -e "s#^MAC_GNU_DIRS=.*#MAC_GNU_DIRS='$PQ_HB/bin'#" -e "s#^MAC_STAT=.*#MAC_STAT='$T_STAT'#" \
      -e "s#^MAC_SUDO=.*#MAC_SUDO='$PQ/fk/sudo' MAC_HDIUTIL='$PQ/fk/hdiutil' MAC_CODESIGN='$PQ/fk/codesign' MAC_SPCTL='$PQ/fk/spctl' MAC_OPEN='$PQ/fk/open' MAC_CURL='$PQ/fk/curl' MAC_MKTEMP='/usr/bin/mktemp' MAC_SHASUM='$PQ/fk/shasum' MAC_BASH='/bin/bash'#" \
      -e "s#^MAC_BREW_PREFIX=.*#MAC_BREW_PREFIX='$PQ_HB' MAC_BREW_BIN='$PQ_HB/bin/brew' MAC_PY_BIN='$PQ_HB/bin/python3' MAC_DOCKER_APP='$PQ_APPS/Docker.app' MAC_TTY=\"\${PQ_TTY_FILE:-$PQ/no-tty}\"#" \
      -e "s#^acct_dirsvc() {.*#acct_dirsvc() { printf '%s' '$T/acct'; }#" -e "s#^sum_pair_hook() {.*#sum_pair_hook() { '$PQ/pair-hook' || :; }#" -e "s#^eh_hook() {.*#eh_hook() { '$PQ/eh-hook' \$1 || :; }#" \
      "$e25/j-$jp/install.joined.sh" > "$e25/j-$jp/install.sh" || return 1
    if [ "${PQ_OLD_PIN:-0}" = 1 ]; then sed "s#^MAC_BREW_PREFIX=#MAC_DOCKER_VOL='$PQ_VOL'; MAC_BREW_PREFIX=#" "$e25/j-$jp/install.sh" > "$e25/j-$jp/install.sh.old" && mv "$e25/j-$jp/install.sh.old" "$e25/j-$jp/install.sh"; fi   # THE RED RUN ONLY: 's code has the MAC_DOCKER_VOL seam (unbound under set -u without it: the earlier red run failed for THAT reason, not for the defect)
    [ "$(diff "$e25/j-$jp/install.joined.sh" "$e25/j-$jp/install.sh" | grep -c '^<')" = "$((4 + $(grep -c '^acct_dirsvc() {\|^sum_pair_hook() {\|^eh_hook() {' "$e25/j-$jp/install.joined.sh" || true)))" ]   # exactly FOUR lines of the joined file differ (the GNU directory, the BSD stat, the sudo line, the Homebrew/app/terminal line) and one for each test seam line the installer has (acct_dirsvc, sum_pair_hook, eh_hook)
  }
  pq_fresh=1
  # pqrun NAME [VAR=value...] -- ARGS: a run of that joined installer on the fake Mac, into a fresh home (unless pq_fresh=0) that already holds a module list; sets rc, $T/out and $T/log
  pqrun() {
    pn=$1; shift; pe=""; while [ "$#" -gt 0 ] && [ "$1" != -- ]; do pe="$pe $1"; shift; done; [ "$#" -eq 0 ] || shift
    if [ "$pq_fresh" = 1 ]; then fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; else : > "$T/log"; fi
    # shellcheck disable=SC2086
    rm -rf "$PQ/tmp"; mkdir -p "$PQ/tmp"
    pq_go() { env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 FAKE_KILL_ONLY="sh $e25/j-$pn/install.sh" $pe sh "$e25/j-$pn/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 "$@"; }
    if [ -n "${PQ_ERR:-}" ]; then pq_go "$@" > "$T/out" 2> "$PQ_ERR" && rc=0 || rc=$?; else pq_go "$@" > "$T/out" 2>&1 && rc=0 || rc=$?; fi   # PQ_ERR: standard error kept apart (SUM-20 judges standard output alone)
    [ -z "${PQ_SHOW:-}" ] || { echo "=== pqrun $pn $pe -- $* : rc=$rc at $(date +%s)"; cat "$T/out"; echo "--- log"; cat "$T/log"; echo "--- state: $(ls "$T/state" | tr "\n" " ")"; }
  }
  # in_order TEXT...: every text is in the log, each on a line AFTER the line of the one before it (a text may come twice: the next occurrence after the previous line counts)
  in_order() { io_prev=0; for io_t in "$@"; do io_n=$(awk -v t="$io_t" -v a="$io_prev" 'NR > a && index($0, t) { print NR; exit }' "$T/log"); { [ -n "$io_n" ] && [ "$io_n" -gt "$io_prev" ]; } || { io_why="$io_t (after line $io_prev)"; return 1; }; io_prev=$io_n; done; return 0; }

  # ---- IT-M31 THE PLAN: --check on a bare Mac prints it and changes NOTHING; --check on a Mac with nothing missing prints none ---------------------------------------------------------------------------------------------------------
  if pq_want IT-M31; then
  b31=""
  if joinpq a; then
    pq_reset; : > "$T/log"; fresh
    env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/tty" sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?
    [ "$rc" = 3 ] || b31="$b31 [--check on a bare Mac: rc=$rc (want 3, the first refusal as before)]"
    grep -q 'would change this Mac as follows' "$T/out" || b31="$b31 [no plan printed by --check]"
    for pt in 'install Homebrew' 'coreutils findutils gnu-tar python' 'install Docker Desktop' 'NEVER passes --accept-license' 'start Docker Desktop' 'NOT SIGNED BY US' 'Command Line Tools'; do
      grep -qF -- "$pt" "$T/out" || b31="$b31 [the plan does not say: $pt]"
    done
    ! grep -qE '^(SUDO|MACCURL|BREW|HDIUTIL|OPEN|BREWSCRIPT|DOCKERINSTALL) ' "$T/log" || b31="$b31 [--check ran something: $(grep -E '^(SUDO|MACCURL|BREW|HDIUTIL|OPEN) ' "$T/log" | head -1)]"
    [ ! -e "$T/h" ] && [ ! -e "$PQ/hb/bin/brew" ] && [ ! -e "$PQ_APPS/Docker.app" ] || b31="$b31 [--check changed the machine]"
    # nothing missing: the GNU tools and python at the fixed places, Docker.app present and answering
    pq_reset; cp "$PQ_GNU_SRC"/g* "$PQ_HB/bin/"; printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.13.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$PQ_HB/bin/python3"; chmod 755 "$PQ_HB/bin/python3"; mkdir -p "$PQ_APPS/Docker.app"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"
    fresh
    env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?
    { [ "$rc" = 0 ] && ! grep -qE 'would change this Mac|THE PLAN' "$T/out"; } || b31="$b31 [--check on a Mac with nothing missing: rc=$rc or a plan was printed: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-160)]"
  else b31="$b31 [the joined subject could not be built: $(head -c 200 "$e25/join-a.out" | tr '\n' '|')]"; fi
  if [ -z "$b31" ]; then ok "IT-M31 --check on a bare Mac prints the PLAN (Homebrew with its unsigned script and the Command Line Tools, the formulae, Docker Desktop with 'never --accept-license', starting it) and changes nothing (no sudo, curl, brew, hdiutil or open call, no home); on a Mac with nothing missing it prints none and exits 0"; else bad "IT-M31 the plan of --check" "$b31"; fi
  fi

  # ---- IT-M33 THE WHOLE BARE MAC, END TO END, IN ORDER: look, plan, (--yes) consent, Homebrew, the formulae, Docker Desktop, start, look again, THEN the seams, python and the fetch; the closing lines list every change --------------------------------
  if pq_want IT-M33; then
  b33=""
  if joinpq a; then
    pq_reset y     # the one yes this installer always asks for itself: Homebrew's script
    pqrun a -- --yes
    [ -z "${PQ_SHOW:-}" ] || { echo "--- IT-M33 run 1: rc=$rc"; cat "$T/out"; echo "--- log"; cat "$T/log"; echo "--- brew script env"; cat "$PQ/brew-script.env"; echo "---"; }
    [ "$rc" = 0 ] || b33="$b33 [rc=$rc (want 0): $(tail -4 "$T/out" | tr '\n' '|' | cut -c1-300)]"
    in_order 'SUDO -v' 'MACCURL' 'BREWSCRIPT NONINTERACTIVE=1' 'BREW install coreutils findutils gnu-tar python (HOMEBREW_NO_ANALYTICS=1)' 'SUDO -v' 'HDIUTIL attach' 'CODESIGN --verify --deep --strict' 'CODESIGN -dv' 'SPCTL --assess' 'DOCKERINSTALL --user=tester' 'HDIUTIL detach' 'OPEN -a' 'load --input' || b33="$b33 [the order of the steps is wrong at: $io_why]"
    ! grep -qF -- '--accept-license' "$T/log" || b33="$b33 [--accept-license was passed to something]"
    [ "$(tail -1 "$T/log" | cut -c1-8)" = "SUDO -k" ] || b33="$b33 [sudo's cached administrator credential was not dropped at the end of the run (the last call must be sudo -k): $(tail -1 "$T/log" | cut -c1-60)]"
    grep -q "^MACCURL .*--proto =https --tlsv1.2 .*raw.githubusercontent.com/Homebrew/install/HEAD/install.sh" "$T/log" || b33="$b33 [Homebrew's script was not fetched over https only (--proto =https --tlsv1.2) from its official address]"
    grep -q '^MACCURL -q --proto =https --tlsv1.2 -fsSL -o [^ ]*/brew-install.sh https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh$' "$T/log" || b33="$b33 [Homebrew's script download is not exactly: curl -q --proto =https --tlsv1.2 -fsSL -o FILE https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh: $(grep 'brew-install.sh' "$T/log" | grep '^MACCURL' | head -1 | cut -c1-200)]"
    grep -q '^MACCURL -q --proto =https --tlsv1.2 -fL -# -o [^ ]*/Docker.dmg https://desktop.docker.com/mac/main/arm64/Docker.dmg$' "$T/log" || b33="$b33 [Docker's disk image download is not exactly: curl -q --proto =https --tlsv1.2 -fL -# -o FILE https://desktop.docker.com/mac/main/arm64/Docker.dmg (mike: the fake took any address and no transport flags): $(grep 'Docker.dmg' "$T/log" | grep '^MACCURL' | head -1 | cut -c1-200)]"
    grep -q "^RENDER-OF-THE-RELEASE .* --lint\$" "$T/log" || b33="$b33 [the hardening lint did not run (no --lint) although the installs gave a python3]"
    grep -q "^RENDER-PYTHON .*/\.cortex-install-lint\.[A-Za-z0-9]*/python3 -> $PQ_HB/bin/python3\$" "$T/log" || b33="$b33 [the lint's python3 is not a link to Homebrew's python3 at its fixed place: $(grep '^RENDER-PYTHON ' "$T/log" | head -1 | cut -c1-160)]"
    ls "$T/h"/.cortex-install-lint.* >/dev/null 2>&1 && b33="$b33 [the private lint directory was not removed]"
    grep -q '^NONINTERACTIVE=1$' "$PQ/brew-script.env" 2>/dev/null || b33="$b33 [Homebrew's script did not run with NONINTERACTIVE=1]"
    ! grep -qE '^(FAKE_|PQ_|T_|CORTEX_)' "$PQ/brew-script.env" 2>/dev/null || b33="$b33 [Homebrew's script inherited the caller's environment: $(grep -E '^(FAKE_|PQ_|T_|CORTEX_)' "$PQ/brew-script.env" | head -1 | cut -c1-60)]"
    for pt in 'THE PLAN (nothing has been changed yet)' '--yes: the plan printed above is accepted'; do grep -qF -- "$pt" "$T/out" || b33="$b33 [the output does not say: $pt]"; done
    ! grep -q 'Proceed with these changes' "$T/out" || b33="$b33 [--yes still asked the consent question]"
    grep -qF "Homebrew's installer is a script from" "$T/out" || b33="$b33 [the plain yes for Homebrew's script was not asked even with --yes]"
    grep -q 'THIS RUN CHANGED YOUR MAC OUTSIDE THE CORTEX HOME' "$T/out" || b33="$b33 [the closing lines do not list the changes]"
    for pt in 'Homebrew was installed at' 'installed with Homebrew: coreutils findutils gnu-tar python' 'Docker Desktop was installed at' 'Docker Desktop was started'; do grep -qF -- "$pt" "$T/out" || b33="$b33 [the closing lines do not say: $pt]"; done
    [ -x "$PQ_HB/bin/gsha256sum" ] && [ -x "$PQ_HB/bin/python3" ] && [ -d "$PQ_APPS/Docker.app" ] || b33="$b33 [the installs did not leave the tools or the app]"
    [ "$(grep -c '^SUDO -v' "$T/log" || true)" = 2 ] || b33="$b33 [sudo -v should be asked once for Homebrew and once for Docker Desktop: $(grep -c '^SUDO -v' "$T/log" || true)]"
    # a second run on the finished machine: nothing to install, no plan, no question, no sudo, nothing downloaded
    pq_fresh=0; pqrun a -- --yes; pq_fresh=1
    { [ "$rc" = 0 ] && is_again && ! grep -qE 'THE PLAN|THIS RUN CHANGED' "$T/out" && ! grep -qE '^(SUDO|MACCURL|BREW|HDIUTIL|OPEN|BREWSCRIPT|DOCKERINSTALL) ' "$T/log"; } || b33="$b33 [the second run on the finished machine changed or asked something: rc=$rc $(grep -E '^(SUDO|MACCURL|BREW|HDIUTIL|OPEN) ' "$T/log" | head -1)]"
  else b33="$b33 [the joined subject could not be built: $(head -c 200 "$e25/join-a.out" | tr '\n' '|')]"; fi
  if [ -z "$b33" ]; then ok "IT-M33 a BARE Mac, end to end and in order: plan, sudo -v, Homebrew's script (https only, NONINTERACTIVE=1, clean environment, a plain yes asked even with --yes), brew install coreutils findutils gnu-tar python, Docker's disk image with codesign and spctl BEFORE its install command, --user and NEVER --accept-license, detach, open -a, THEN the seams, python and the fetch (load --input); the closing lines list every change; a second run changes and asks nothing"; else bad "IT-M33 the whole bare Mac" "$b33"; fi
  fi

  # helpers of the refusal cells
  pq_tools_ok() { cp "$PQ_GNU_SRC"/g* "$PQ_HB/bin/"; printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.13.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$PQ_HB/bin/python3"; chmod 755 "$PQ_HB/bin/python3"; }
  pq_docker_installed() { mkdir -p "$PQ_APPS/Docker.app"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"; }
  pq_calls() { grep -cE "^($1) " "$T/log" || true; }   # how many log lines start with one of these words
  # pq_refused CODE TEXT: the run refused with that exit code, ONE problem line that holds the text and ONE fix line
  pq_refused() {
    pq_why=""
    [ "$rc" = "$1" ] || pq_why="${pq_why:-} rc=$rc (want $1)"
    { [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || pq_why="${pq_why:-} [problems=$(problems) fixes=$(fixes)]"
    grep -q "^problem: .*$2" "$T/out" || pq_why="${pq_why:-} [the problem is not '$2': $(grep '^problem: ' "$T/out" | head -1 | cut -c1-110)]"
    [ -z "${pq_why:-}" ]
  }
  pq_nothing_changed() { [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && ! grep -q '^load ' "$T/log" && [ ! -e "$PQ_HB/bin/brew" ] && [ ! -e "$PQ_APPS/Docker.app" ]; }

  # ---- IT-M32 CONSENT: the plan is printed BEFORE the question; no terminal and no --yes, or an answer that is not yes, changes NOTHING (exit 3, ONE problem, ONE fix); a yes goes on; --yes skips only the question -------------------------------
  if pq_want IT-M32; then
  b32=""
  if joinpq a; then
    pq_reset; pqrun a --
    { pq_refused 3 'a terminal is required to confirm the plan' && grep -q 'THE PLAN' "$T/out" && pq_nothing_changed; } || b32="$b32 [no terminal, no --yes:${pq_why:-} or a change was made / no plan printed]"
    pq_reset n; pqrun a --
    { pq_refused 3 'was not approved; nothing was changed' && grep -q 'Proceed with these changes' "$T/out" && pq_nothing_changed; } || b32="$b32 [the answer n:${pq_why:-} or a change was made]"
    pq_reset ''; pqrun a --
    { pq_refused 3 'was not approved; nothing was changed' && pq_nothing_changed; } || b32="$b32 [an empty answer is not a yes:${pq_why:-}]"
    pq_reset yes y; pqrun a --
    { [ "$rc" = 0 ] && grep -q 'Proceed with these changes' "$T/out" && grep -qF "Homebrew's installer is a script from" "$T/out"; } || b32="$b32 [yes, then yes for the script: rc=$rc: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-200)]"
    pq_reset y n; pqrun a --
    { pq_refused 3 "did not agree to run Homebrew's installer script" && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN')" = 0 ]; } || b32="$b32 [yes to the plan, n to Homebrew's script:${pq_why:-} or something ran]"
    pq_reset; pqrun a -- --yes
    { pq_refused 3 "needs your own yes at a terminal, even with --yes" && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN')" = 0 ]; } || b32="$b32 [--yes without a terminal must still stop at Homebrew's script:${pq_why:-} or something ran]"
  else b32="$b32 [the joined subject could not be built]"; fi
  if [ -z "$b32" ]; then ok "IT-M32 consent: the plan is printed before the question; no terminal and no --yes, an n or an empty answer change nothing (exit 3, ONE problem, ONE fix); a yes goes on; --yes skips the plan question but NOT the yes for Homebrew's script (no terminal: stop, nothing run; n: stop, nothing run)"; else bad "IT-M32 consent" "$b32"; fi
  fi

  # ---- IT-M34 HOMEBREW AND THE FORMULAE: every failure is ONE problem and ONE fix and stops there; what already changed is told ---------------------------------------------------------------------------------------------------------------
  if pq_want IT-M34; then
  b34=""
  if joinpq a; then
    pq_reset y; pqrun a FAKE_SUDO_RC=1 -- --yes
    { pq_refused 3 'sudo did not give this installer administrator rights' && [ "$(pq_calls 'MACCURL|BREW|BREWSCRIPT')" = 0 ] && grep -q '^SUDO -k' "$T/log"; } || b34="$b34 [sudo refuses:${pq_why:-} or a download/brew ran after it, or the credential was not dropped (armed BEFORE sudo -v, D176-MIKE-13: sudo -k is harmless when nothing was cached)]"
    pq_reset y; pqrun a FAKE_BREW_DL_FAIL=1 -- --yes
    { pq_refused 3 "Homebrew's installer script could not be downloaded" && [ "$(pq_calls 'BREW|BREWSCRIPT')" = 0 ] && ! ls "$PQ"/tmp/cortex-prereq.* >/dev/null 2>&1; } || b34="$b34 [the script download fails:${pq_why:-} or its temporary directory stayed]"
    pq_reset y; : > "$PQ/flag-brewscript-fail"; pqrun a -- --yes
    { pq_refused 3 "Homebrew's installer ended with an error" && grep -q 'THIS RUN CHANGED' "$T/out" && grep -q "POSSIBLY, it was started and did not finish cleanly: Homebrew's installer script was started" "$T/out" && ! grep -q 'Homebrew was installed at' "$T/out" && ! ls "$PQ"/tmp/cortex-prereq.* >/dev/null 2>&1; } || b34="$b34 [Homebrew's script fails: it ran and may have changed the Mac, so the exit report must list it as POSSIBLE (never as installed, never left out):${pq_why:-}]"
    pq_reset y; : > "$PQ/flag-brewscript-nobrew"; pqrun a -- --yes
    { pq_refused 3 "Homebrew's installer finished but .* is not there" && [ "$(pq_calls 'BREW')" = 0 ] && [ "$(pq_calls 'HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && grep -q "POSSIBLY, it was started and did not finish cleanly: Homebrew's installer script was started" "$T/out"; } || b34="$b34 [Homebrew's script ends 0 but leaves no brew:${pq_why:-} or something ran after it, or the possible change is not reported]"
    pq_reset y; pqrun a FAKE_BREW_FAIL=1 -- --yes
    { pq_refused 3 'brew could not install coreutils findutils gnu-tar python' && grep -q 'Homebrew was installed at' "$T/out" && [ "$(pq_calls 'HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ]; } || b34="$b34 [brew install fails:${pq_why:-} or the change already made (Homebrew installed) is not told, or Docker went on]"
    pq_reset y; pqrun a FAKE_BREW_PARTIAL=1 -- --yes
    { pq_refused 3 'gtar is still missing' && [ "$(pq_calls 'HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && ! grep -q '^load ' "$T/log"; } || b34="$b34 [a tool still missing after brew:${pq_why:-}]"
    pq_reset y; pqrun a FAKE_BREW_NOPY=1 -- --yes
    { pq_refused 3 'python3 is still missing' && ! grep -q '^load ' "$T/log"; } || b34="$b34 [python still missing after brew:${pq_why:-}]"
    # Homebrew already there: no script, no sudo for it; only the missing formulae (python only)
    pq_reset; pq_tools_ok; rm -f "$PQ_HB/bin/python3"; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; pqrun a -- --yes
    { [ "$rc" = 0 ] && grep -q '^BREW install python (' "$T/log" && [ "$(pq_calls 'SUDO|MACCURL|BREWSCRIPT|HDIUTIL')" = 0 ] && ! grep -qF "Homebrew's installer is a script" "$T/out"; } || b34="$b34 [Homebrew present, python missing: rc=$rc, want ONLY brew install python, no sudo, no script: $(grep -E '^(SUDO|MACCURL|BREW|BREWSCRIPT) ' "$T/log" | tr '\n' '|' | cut -c1-200)]"
  else b34="$b34 [the joined subject could not be built]"; fi
  if [ -z "$b34" ]; then ok "IT-M34 Homebrew and the formulae: a refused sudo, a failed script download, a failing script, a failing brew install, a tool or python still missing afterwards are each ONE problem and ONE fix that stops there (nothing after it runs, no temporary directory stays, what already changed is listed); with Homebrew present only the missing formulae are installed, with no sudo and no script"; else bad "IT-M34 Homebrew and the formulae" "$b34"; fi
  fi

  # ---- IT-M35 DOCKER DESKTOP: the signature is checked BEFORE the install command runs as root; every failure is ONE problem and ONE fix; --accept-license is never passed; the licence screen is the person's ------------------------------------------------
  if pq_want IT-M35; then
  b35=""
  if joinpq a; then
    dk() { pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; }   # Homebrew and its tools present: the plan holds Docker Desktop only
    dk; pqrun a -- --yes
    { [ "$rc" = 0 ] && grep -q 'DOCKERINSTALL --user=tester$' "$T/log" && ! grep -qF -- '--accept-license' "$T/log" && [ "$(pq_calls 'BREWSCRIPT|BREW')" = 0 ] && grep -q 'Docker Desktop was installed at' "$T/out"; } || b35="$b35 [Docker Desktop only: rc=$rc: $(tail -3 "$T/out" | tr '\n' '|' | cut -c1-220)]"
    dk; pqrun a FAKE_TEAM=ZZZZZZZZZZ -- --yes
    { pq_refused 3 'the team of the signature is ZZZZZZZZZZ, not 9BNSXJN65R' && [ "$(pq_calls 'DOCKERINSTALL')" = 0 ] && grep -q '^HDIUTIL detach' "$T/log" && [ ! -e "$PQ/attached" ] && [ ! -e "$PQ_APPS/Docker.app" ] && [ "$(tail -1 "$T/log" | cut -c1-8)" = "SUDO -k" ]; } || b35="$b35 [another team's signature:${pq_why:-} or its install command ran or the image stayed mounted]"
    dk; pqrun a FAKE_CODESIGN_RC=1 -- --yes
    { pq_refused 3 'codesign --verify did not accept the app' && [ "$(pq_calls 'DOCKERINSTALL')" = 0 ] && grep -q '^HDIUTIL detach' "$T/log"; } || b35="$b35 [codesign --verify fails:${pq_why:-} or its install command ran]"
    dk; pqrun a FAKE_SPCTL_RC=3 -- --yes
    { pq_refused 3 'spctl (Gatekeeper) did not accept the app' && [ "$(pq_calls 'DOCKERINSTALL')" = 0 ] && grep -q '^HDIUTIL detach' "$T/log"; } || b35="$b35 [spctl fails:${pq_why:-} or its install command ran]"
    # (-MIKE-12) a volume named Docker that ANOTHER process holds is not this run's: the run mounts the image at ITS OWN directory (-mountpoint, inside its private download directory), installs, ejects only that directory and leaves the other volume alone
    dk; mkdir -p "$PQ_VOL"; : > "$PQ_VOL/foreign"; pqrun a -- --yes
    { [ "$rc" = 0 ] && grep -q "^HDIUTIL attach -mountpoint $PQ/tmp/cortex-prereq\\.[A-Za-z0-9]*/volume " "$T/log" && [ "$(grep -c '^HDIUTIL detach' "$T/log" || true)" = 1 ] && ! grep -qF "detach $PQ_VOL" "$T/log" && [ -e "$PQ_VOL/foreign" ] && [ ! -e "$PQ/attached" ] && grep -q 'Docker Desktop was installed at' "$T/out"; } || b35="$b35 [a volume named Docker held by another process: the run must mount at its own directory, eject only that and leave the other volume (rc=$rc foreign=$([ -e "$PQ_VOL/foreign" ] && echo kept || echo GONE)): $(grep -E '^HDIUTIL' "$T/log" | tr '\n' '|' | cut -c1-260)]"
    dk; pqrun a FAKE_DMG_DL_FAIL=1 -- --yes
    { pq_refused 3 'the Docker Desktop disk image could not be downloaded' && [ "$(pq_calls 'HDIUTIL|DOCKERINSTALL')" = 0 ] && ! ls "$PQ"/tmp/cortex-prereq.* >/dev/null 2>&1; } || b35="$b35 [the image download fails:${pq_why:-} or its temporary directory stayed]"
    dk; pqrun a FAKE_HDIUTIL_FAIL=1 -- --yes
    { pq_refused 3 'the Docker Desktop disk image could not be opened' && [ "$(pq_calls 'DOCKERINSTALL')" = 0 ] && ! ls "$PQ"/tmp/cortex-prereq.* >/dev/null 2>&1; } || b35="$b35 [the image cannot be attached:${pq_why:-}]"
    dk; pqrun a FAKE_DOCKER_INSTALL_FAIL=1 -- --yes
    { pq_refused 3 "Docker's own install command failed" && grep -q '^HDIUTIL detach' "$T/log" && [ ! -e "$PQ/attached" ]; } || b35="$b35 [Docker's install command fails:${pq_why:-} or the image stayed mounted]"
    dk; pqrun a FAKE_DOCKER_NEVER=1 CORTEX_DOCKER_WAIT=2 CORTEX_INSTALL_POLL=1 -- --yes
    { pq_refused 3 'Docker Desktop did not answer within 2 seconds' && grep -q 'terms of service' "$T/out" && grep -q '^OPEN -a ' "$T/log" && grep -q 'Docker Desktop was installed at' "$T/out" && ! grep -q 'Docker Desktop was started' "$T/out" && ! grep -q '^load ' "$T/log"; } || b35="$b35 [Docker Desktop never answers (the licence screen):${pq_why:-} or the changes list is wrong]"
    dk; pqrun a FAKE_OPEN_FAIL=1 -- --yes
    { pq_refused 3 'could not be started with the open command' && ! grep -q '^load ' "$T/log"; } || b35="$b35 [open fails:${pq_why:-}]"
    dk; pqrun a FAKE_DOCKER_LATE=3 CORTEX_DOCKER_WAIT=20 CORTEX_INSTALL_POLL=1 -- --yes
    { [ "$rc" = 0 ] && grep -q 'Docker Desktop was started' "$T/out"; } || b35="$b35 [Docker Desktop answers late (3 polls) within the wait: rc=$rc: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-200)]"
    # Docker Desktop installed but not running: ONLY the start (no download, no sudo, no hdiutil)
    dk; pq_docker_installed; pqrun a -- --yes
    { [ "$rc" = 0 ] && grep -q '^OPEN -a ' "$T/log" && [ "$(pq_calls 'SUDO|MACCURL|HDIUTIL|DOCKERINSTALL')" = 0 ] && grep -q 'Docker Desktop was started' "$T/out" && ! grep -q 'Docker Desktop was installed' "$T/out"; } || b35="$b35 [Docker Desktop installed but not running: rc=$rc, want only open -a: $(grep -E '^(SUDO|MACCURL|HDIUTIL|OPEN) ' "$T/log" | tr '\n' '|' | cut -c1-200)]"
    # the memory of Docker Desktop below the floor: ONE problem, ONE fix, no setting edited (nothing but the existing refusal)
    dk; pq_docker_installed; pqrun a FAKE_DOCKER_MEM=2GiB FAKE_DOCKER_DOWN=0 -- --yes
    { pq_refused 3 'Docker Desktop gives its virtual machine too little memory' && grep -q 'Settings > Resources' "$T/out" && [ "$(pq_calls 'SUDO|MACCURL|HDIUTIL|OPEN')" = 0 ]; } || b35="$b35 [the memory below the floor:${pq_why:-}]"
  else b35="$b35 [the joined subject could not be built]"; fi
  if [ -z "$b35" ]; then ok "IT-M35 Docker Desktop: Apple's check (codesign --verify, the team id, spctl) runs on the mounted app BEFORE Docker's install command; another team, a failed verify or a failed spctl detaches the image and installs nothing; a volume named Docker held by another process is left alone (the image is mounted at the run's own directory), a failed download, attach or install command, a Docker that never answers (the licence screen) or an open that fails are each ONE problem and ONE fix; --accept-license is never passed; an installed-but-stopped Docker is only started; a late start within the wait goes on; memory below the floor is one fix"; else bad "IT-M35 Docker Desktop" "$b35"; fi
  fi

  # ---- IT-M36 PYTHON AND THE ARCHITECTURE AND THE ADMINISTRATOR ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
  if pq_want IT-M36; then
  b36=""
  if joinpq a; then
    # python: Homebrew's at the fixed place is used even when another python3 is on PATH; one that is not Python 3, or a world-writable one, is refused (ONE problem) before the fetch
    pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; mkdir -p "$T/otherpy"; printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.99.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$T/otherpy/python3"; chmod 755 "$T/otherpy/python3"
    pqrun a PATH="$T/otherpy:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_DOCKER_DOWN=0 -- --yes
    { [ "$rc" = 0 ] && grep -q "^RENDER-PYTHON .* -> $PQ_HB/bin/python3\$" "$T/log"; } || b36="$b36 [Homebrew's python3 at the fixed place must win over another one on PATH: rc=$rc $(grep '^RENDER-PYTHON ' "$T/log" | head -1 | cut -c1-140)]"
    pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 2.7.18"; exit 0; }\nexit 1\n' > "$PQ_HB/bin/python3"
    pqrun a FAKE_DOCKER_DOWN=0 FAKE_BREW_NOPY=1 -- --yes   # (-MIKE-08: a python3 that does not say Python 3 is not PRESENT: the plan installs python; the fake brew then installs none)
    { pq_refused 3 'is still missing at its fixed place' && ! grep -q '^load ' "$T/log"; } || b36="$b36 [a python3 that says Python 2 at the fixed place, none on PATH: it is not present, and still missing after the install:${pq_why:-}]"
    pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; chmod 777 "$PQ_HB/bin/python3"
    pqrun a FAKE_DOCKER_DOWN=0 -- --yes
    { pq_refused 3 'is writable by everyone' && ! grep -q '^load ' "$T/log"; } || b36="$b36 [a world-writable python3 at the fixed place:${pq_why:-}]"
    # the maintainer: a python3 ON PATH counts only when it RUNS and says Python 3 (no Homebrew python here): a broken one, a Python 2 and a program that is no python at all leave python MISSING (the plan names it; no terminal and no --yes: exit 3, nothing changed); a real Python 3 on PATH is enough (no python in the plan) and is the one the lint uses
    mkdir -p "$T/pypath"
    for pyc in broken python2 notpython; do
      case $pyc in
        broken) printf '#!/bin/sh\nexit 1\n' > "$T/pypath/python3" ;;
        python2) printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 2.7.18" >&2; exit 0; }\nexit 1\n' > "$T/pypath/python3" ;;
        notpython) printf '#!/bin/sh\necho hello\nexit 0\n' > "$T/pypath/python3" ;;
      esac
      chmod 755 "$T/pypath/python3"
      pq_reset; pq_tools_ok; rm -f "$PQ_HB/bin/python3"; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a PATH="$T/pypath:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_DOCKER_DOWN=0 --
      { [ "$rc" = 3 ] && grep -q '^problem: a terminal is required to confirm the plan' "$T/out" && grep -qF 'install with Homebrew: python' "$T/out" && ! grep -q '^load ' "$T/log" && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ]; } || b36="$b36 [a $pyc python3 on PATH (no Homebrew python) must leave python MISSING: the plan names it and, with no terminal and no --yes, exit 3 and nothing changed: rc=$rc]"
    done
    printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.99.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$T/pypath/python3"; chmod 755 "$T/pypath/python3"
    pq_reset; pq_tools_ok; rm -f "$PQ_HB/bin/python3"; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
    pqrun a PATH="$T/pypath:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_DOCKER_DOWN=0 -- --yes
    { [ "$rc" = 0 ] && ! grep -qF 'install with Homebrew: python' "$T/out" && grep -q "^RENDER-PYTHON .* -> $T/pypath/python3\$" "$T/log"; } || b36="$b36 [a real Python 3 on PATH is enough (no python in the plan) and is the one the lint uses: rc=$rc $(grep '^RENDER-PYTHON ' "$T/log" | head -1 | cut -c1-140)]"
    # the processor: an Intel Mac (or a shell under Rosetta) is refused with ONE problem before anything is planned or changed
    pq_reset; pqrun a FAKE_ARCH=x86_64 -- --yes
    { pq_refused 3 'Apple-silicon Macs (arm64) and this Mac reports x86_64' && ! grep -q 'THE PLAN' "$T/out" && pq_nothing_changed; } || b36="$b36 [x86_64:${pq_why:-}]"
    # not an administrator: refused before the plan when the plan needs sudo; allowed when it does not (only the start of Docker Desktop)
    pq_reset y; pqrun a FAKE_ADMIN=0 -- --yes
    { pq_refused 3 'installing Homebrew needs an administrator' && ! grep -q 'THE PLAN' "$T/out" && pq_nothing_changed; } || b36="$b36 [not an administrator, Homebrew missing:${pq_why:-}]"
    pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pqrun a FAKE_ADMIN=0 -- --yes
    { pq_refused 3 'installing Docker Desktop needs an administrator' && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && ! grep -q '^load ' "$T/log"; } || b36="$b36 [not an administrator, Docker Desktop missing:${pq_why:-}]"
    pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; pqrun a FAKE_ADMIN=0 -- --yes
    { [ "$rc" = 0 ] && grep -q '^OPEN -a ' "$T/log" && [ "$(pq_calls 'SUDO')" = 0 ]; } || b36="$b36 [not an administrator but only the start of Docker Desktop is planned (no sudo needed): rc=$rc]"
    # a home that would be refused is refused BEFORE anything is installed (exit 2: the machine), with no plan
    pq_reset y; pqrun a -- --yes --home /opt/not-a-shared-folder/h
    { pq_refused 2 'not under a folder that Docker Desktop shares' && ! grep -q 'THE PLAN' "$T/out" && [ ! -e /opt/not-a-shared-folder ] && pq_nothing_changed; } || b36="$b36 [a home outside Docker Desktop's shared folders on a bare Mac:${pq_why:-} or a plan was printed or something was installed]"
    # the wait for Docker Desktop is a plain whole number of seconds: anything else is refused (exit 1) BEFORE the plan
    pq_reset y; pqrun a CORTEX_DOCKER_WAIT=abc -- --yes
    { pq_refused 1 'CORTEX_DOCKER_WAIT is not a plain whole number of seconds' && ! grep -q 'THE PLAN' "$T/out" && pq_nothing_changed; } || b36="$b36 [CORTEX_DOCKER_WAIT=abc:${pq_why:-} or a plan was printed]"
    # a reissue needs none of it: no plan, no sudo, nothing installed
    pq_reset y; pqrun a -- --reissue-token
    { ! grep -q 'THE PLAN' "$T/out" && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN')" = 0 ]; } || b36="$b36 [--reissue-token ran the prerequisite step]"
  else b36="$b36 [the joined subject could not be built]"; fi
  if [ -z "$b36" ]; then ok "IT-M36 python: Homebrew's python3 at the fixed place wins over one on PATH, one that is not Python 3 or is writable by everyone is refused (ONE problem) before the fetch; an Intel Mac is refused before any plan; not being an administrator is refused only when the plan needs sudo; --reissue-token never runs the prerequisite step"; else bad "IT-M36 python, processor, administrator" "$b36"; fi
  fi

  # ============================================================================================================================================================================================
  # ITEM C: THE INSTALL SUMMARY (the maintainer INSTALL-SUMMARY-SPEC-0.2.2-cox-r0.md SUM-1 to SUM-9): what was done, a test result of real calls, the credential SHOWN ONCE to the terminal device only. $PQ_TTY_FILE stands for /dev/tty here (the joined installer's MAC_TTY);
  # one cell runs the REAL /dev/tty under a pseudo-terminal (python's pty). Built against the suite's fakes (the fake curl answers /v2/health/ready and /v2/whoami and keeps the bearer token it was given on STDIN in a state file): NOT RUN ON A MAC.
  # ============================================================================================================================================================================================
  sum_machine() { pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; }
  sum_run() { # sum_run NAME TTYFILE [VAR=value...] -- ARGS: the prepared machine, the terminal file given, FAKE_DOCKER_DOWN=0
    sr_n=$1; sr_t=$2; shift 2
    pqrun "$sr_n" FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$sr_t" "$@"
  }
  sum_block() { sed -n '/^==============================================================================$/,$p' "$T/out"; }
  # sum_repeat_precedence (IMM-219, the maintainer, the maintainer ): with a VALID marker a repeat run says the credential was shown once, WHATEVER else is true: a repeat run with --no-show-credentials must not use the flag's words, a repeat run with no terminal must not use the terminal's words (a normal repeat with a terminal cannot tell them apart: the no-replace marker write returns 3 and says the same). Sets srp_bad
  sum_repeat_precedence() {
    srp_bad=""
    : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes --no-show-credentials; pq_fresh=1
    { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && grep -q 'Credential: not shown (it was shown once when it was made)' "$T/out" && ! grep -q 'NOT SHOWN (--no-show-credentials)' "$T/out"; } || srp_bad="$srp_bad [a repeat run with --no-show-credentials on a VALID marker must say the credential was shown once, not the flag's words: rc=$rc $(grep 'Credential' "$T/out" | head -1 | cut -c1-90)]"
    pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/no-such-terminal" -- --yes; pq_fresh=1
    { [ "$rc" = 0 ] && grep -q 'Credential: not shown (it was shown once when it was made)' "$T/out" && ! grep -q 'no terminal to show it on' "$T/out"; } || srp_bad="$srp_bad [a repeat run with no terminal on a VALID marker must say the credential was shown once, not the terminal's words: rc=$rc $(grep 'Credential' "$T/out" | head -1 | cut -c1-90)]"
  }
  if pq_want IT-M40; then
    b40=""
    if joinpq a; then
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      [ "$rc" = 0 ] || b40="$b40 [a good install on the prepared machine: rc=$rc: $(tail -3 "$T/out" | tr '\n' '|' | cut -c1-200)]"
      blk=$(sum_block)
      printf '%s\n' "$blk" | grep -q '^ Cortex 0.2.2 is installed and running' || b40="$b40 [no header 'Cortex 0.2.2 is installed and running': $(printf '%s\n' "$blk" | sed -n 2p | cut -c1-80)]"
      printf '%s\n' "$blk" | grep -q 'macOS\|Linux\|Darwin' || b40="$b40 [the header names no system]"
      for pt in ' What was done' '1\. Checked this machine \.* ok' '2\. Prerequisites \.* ok   (nothing to install)' '3\. Release fetched and verified \.* ok   (signed by ' '4\. Images loaded \.* ok   (server sha256:aaaaaaaaaaaa\.\.\.,' 'sha256:bbbbbbbbbbbb\.\.\.)' '5\. Containers started \.* ok   (2 of 2 healthy)' '6\. Project and lead created \.* ok   (project "p", lead "lead")' "7\\. Lead's credential written \\.* ok" '8\. Backups \.* not scheduled   (no automatic backup on the Mac in 0.2.2' ' Test result' 'Health (/v2/health/ready) \.* 200 ok' 'Containers \.* 2 of 2 running, healthy' 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' ' Credential: SHOWN ONCE, on your terminal' ' Next'; do
        printf '%s\n' "$blk" | grep -q -- "$pt" || b40="$b40 [the summary lacks: $pt]"
      done
      # SUM-8 the layout: no line longer than 78 columns, ASCII only
      [ "$(printf '%s\n' "$blk" | awk 'length($0) > 78 { n++ } END { print n + 0 }')" = 0 ] || b40="$b40 [a summary line is longer than 78 columns: $(printf '%s\n' "$blk" | awk 'length($0) > 78' | head -1 | cut -c1-90)]"
      ! printf '%s\n' "$blk" | LC_ALL=C grep -q '[^ -~]' || b40="$b40 [a non-ASCII character in the summary]"
      # SUM-2 a step that did not run is never 'ok': the same installer in the plain layout (no prerequisite step in the lane text) says 'skipped'
      mkdeploy "$LANE_FLOW"; fresh; mkrel; mrun FAKE_SERVER_VERSION=0.2.2 -- --without-backups
      grep -q '^   2\. Prerequisites \.* skipped   (not part of this build)' "$T/out" || b40="$b40 [SUM-2: a build without the prerequisite step must say 'skipped (...)' for step 2, not ok: $(grep 'Prerequisites' "$T/out" | head -1 | cut -c1-100)]"
    else b40="$b40 [the joined subject could not be built]"; fi
    if [ -z "$b40" ]; then ok "IT-M40 the install summary after a good install (SUM-1, SUM-2, SUM-8): the header, the eight steps with results and facts, the three test results, the credential section and Next; every line at most 78 columns and ASCII; a step that did not run says 'skipped (why)', never ok"; else bad "IT-M40 the install summary" "$b40"; fi
  fi
  if pq_want IT-M41; then
    b41=""
    if joinpq a; then
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_WHOAMI=401 -- --yes
      { [ "$rc" = 6 ] && grep -q '^ Cortex .* is installed but NOT working' "$T/out" && ! grep -q '^ Cortex .* is installed and running' "$T/out" && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED' "$T/out" && pq_refused 6 'Cortex is installed but NOT working'; } || b41="$b41 [SUM-3 the sign-in answers 401: want exit 6, the header 'installed but NOT working', the FAILED line and ONE problem: rc=$rc $(grep -c FAILED "$T/out" || true) FAILED line(s) ${pq_why:-}]"
      ! grep -q ' Next' "$T/out" || b41="$b41 [a failing install still says Next]"
      # the sign-in must be judged on the STATUS and on the KIND and ROLE, each alone (a 401 with a good-looking body; a human; a member)
      for wm in "FAKE_WHOAMI=401json" "FAKE_WHOAMI_KIND=human" "FAKE_WHOAMI_ROLE=member"; do
        sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" "$wm" -- --yes
        { [ "$rc" = 6 ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED' "$T/out" && [ ! -s "$PQ/ttyout" ]; } || b41="$b41 [the sign-in with $wm must FAIL the install (exit 6, a FAILED line, no credential): rc=$rc]"
      done
      # a container that turns unhealthy after the install (FAKE_HEALTH_LATE: after the summary's first call) is counted, not assumed
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_HEALTH_LATE=1 -- --yes
      { [ "$rc" = 6 ] && grep -q 'Containers \.* FAILED' "$T/out" && ! grep -q 'Containers \.* 2 of 2' "$T/out" && [ ! -s "$PQ/ttyout" ]; } || b41="$b41 [containers that are not healthy at the summary must FAIL the install (exit 6, a FAILED Containers line): rc=$rc]"
      ! grep -q '^install: done\.' "$T/out" || b41="$b41 [a failing check FOLLOWS a success line: 'install: done.' is printed although the sign-in failed (SPEC r1: the tests are measured first)]"
      [ ! -s "$PQ/ttyout" ] || b41="$b41 [a failing install showed the credential on the terminal]"
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_HEALTH_CODE=503 -- --yes
      { [ "$rc" = 6 ] && grep -q 'Health (/v2/health/ready) \.* FAILED' "$T/out" && [ ! -s "$PQ/ttyout" ]; } || b41="$b41 [the health route answers 503: want exit 6, a FAILED health line and no credential: rc=$rc]"
      # SUM-9 a stop before the end: the steps reached, then the one problem and one fix, no test result, no credential section
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_COMPOSE_FAIL=1 -- --yes
      { [ "$rc" != 0 ] && grep -q '^ What was done (reached before the stop)' "$T/out" && grep -q '^   1\. Checked this machine' "$T/out" && ! grep -q ' Test result' "$T/out" && ! grep -q 'Credential' "$T/out" && [ ! -s "$PQ/ttyout" ] && [ "$(problems)" = 1 ]; } || b41="$b41 [SUM-9 a stop before the end (compose up fails): want the steps reached, then ONE problem, no test result, no credential: rc=$rc problems=$(problems)]"
      ln1=$(grep -n '^ What was done (reached before the stop)' "$T/out" | head -1 | cut -d: -f1); ln2=$(grep -n '^problem: ' "$T/out" | head -1 | cut -d: -f1)
      { [ -n "$ln1" ] && [ -n "$ln2" ] && [ "$ln1" -lt "$ln2" ]; } || b41="$b41 [the steps reached must come BEFORE the problem line]"
    else b41="$b41 [the joined subject could not be built]"; fi
    if [ -z "$b41" ]; then ok "IT-M41 a failing test fails the install (SUM-3: a sign-in answering 401 or a health route answering 503 is exit 6, 'installed but NOT working', the FAILED line, ONE problem, no credential, no Next) and a stop before the end prints the steps reached BEFORE its problem (SUM-9)"; else bad "IT-M41 failing tests and stops" "$b41"; fi
  fi
  if pq_want IT-M42; then
    b42=""
    if joinpq a; then
      # SUM-4 with a terminal (the file standing for /dev/tty): the token is in it ONCE, in no stdout, stderr, log or command line; the sign-in sent it on STDIN
      sum_machine; : > "$PQ/ttyout"; : > "$PQ/install.log"; sum_run a "$PQ/ttyout" CORTEX_LOG="$PQ/install.log" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ -s "$PQ/install.log" ] && ! grep -qF -- "$tk" "$PQ/install.log"; } || b42="$b42 [SUM-4 the install LOG (CORTEX_LOG) must hold the summary and never the token: $(wc -c < "$PQ/install.log" | tr -d ' ') bytes, token in it: $(grep -cF -- "$tk" "$PQ/install.log" || true)]"
      { [ -n "$tk" ] && [ "$(grep -cF -- "$tk" "$PQ/ttyout" || true)" = 1 ]; } || b42="$b42 [SUM-4 the token must be in the terminal ONCE: found $(grep -cF -- "$tk" "$PQ/ttyout" || true) time(s)]"
      { [ "$(grep -cxF -- "$tk" "$PQ/ttyout" || true)" = 1 ] && [ "$(grep -B1 -xF -- "$tk" "$PQ/ttyout" | head -1)" = "   Copy the WHOLE next line (one line, no spaces):" ]; } || b42="$b42 [SUM-10 the token must be ONE whole line from column 1, right after 'Copy the WHOLE next line (one line, no spaces):']"
      { grep -q 'It is a secret. Store it now' "$PQ/ttyout" && grep -q 'it will not be shown again' "$PQ/ttyout"; } || b42="$b42 [the credential block is not marked plainly (a secret, store it now, not shown again)]"
      ! grep -qF -- "$tk" "$T/out" || b42="$b42 [the token is in the captured output (stdout or stderr)]"
      ! grep -qF -- "$tk" "$T/log" || b42="$b42 [the token is on a command line or in the call log]"
      grep -qF -- "$tk" "$FAKE_STATE/whoami.tokens" 2>/dev/null || b42="$b42 [the sign-in did not send the new token]"
      ! grep -q '^curl .*Bearer' "$T/log" || b42="$b42 [a curl call carries the bearer on its command line]"
      # the REAL /dev/tty under a pseudo-terminal: the transcript holds the token once, the redirected stdout and stderr and the log never
      if [ -n "$py_t" ] && "$py_t" -I -c 'import pty, os' 2>/dev/null; then
        sum_machine; fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"
        rm -rf "${e25:?}/lay-t" "${e25:?}/j-t"; mkdir -p "$e25/lay-t" "$e25/j-t"
        cp "$mac" "$e25/lay-t/install.sh"; cp "$prm" "$e25/lay-t/install-prereq.sh"; cp "$incm" "$e25/lay-t/install-fetch.sh"
        if "$py_t" -I "$jnm" join-installer --deploy "$e25/lay-t" --output "$e25/j-t/install.joined.sh" --trust-key-file "$e25/fx1/anchor/trust.keyfile" > "$e25/join-t.out" 2>&1; then
          # the same test-host lines, but the terminal stays /dev/tty
          sed -e "s#^MAC_GNU_DIRS=.*#MAC_GNU_DIRS='$PQ_HB/bin'#" -e "s#^MAC_STAT=.*#MAC_STAT='$T_STAT'#" \
            -e "s#^MAC_SUDO=.*#MAC_SUDO='$PQ/fk/sudo' MAC_HDIUTIL='$PQ/fk/hdiutil' MAC_CODESIGN='$PQ/fk/codesign' MAC_SPCTL='$PQ/fk/spctl' MAC_OPEN='$PQ/fk/open' MAC_CURL='$PQ/fk/curl' MAC_MKTEMP='/usr/bin/mktemp' MAC_SHASUM='$PQ/fk/shasum' MAC_BASH='/bin/bash'#" \
            -e "s#^MAC_BREW_PREFIX=.*#MAC_BREW_PREFIX='$PQ_HB' MAC_BREW_BIN='$PQ_HB/bin/brew' MAC_PY_BIN='$PQ_HB/bin/python3' MAC_DOCKER_APP='$PQ_APPS/Docker.app' MAC_TTY='/dev/tty'#" \
            -e "s#^acct_dirsvc() {.*#acct_dirsvc() { printf '%s' '$T/acct'; }#" \
            "$e25/j-t/install.joined.sh" > "$e25/j-t/install.sh"
          rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"; : > "$T/log"
          cat > "$PQ/pty-run.py" <<'PYT'
import os, pty, sys
cmd = sys.argv[1]
pid, fd = pty.fork()
if pid == 0:
    os.execvp("sh", ["sh", "-c", cmd])
buf = b""
while True:
    try:
        d = os.read(fd, 65536)
    except OSError:
        break
    if not d:
        break
    buf += d
os.waitpid(pid, 0)
open(sys.argv[2], "wb").write(buf)
PYT
          PATH_T="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}"
          env PATH="$PATH_T" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_DOCKER_DOWN=0 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 "$py_t" -I "$PQ/pty-run.py" "sh '$e25/j-t/install.sh' --project p --lead lead --home '$T/h' --release 0.2.2 --from '$e25/fx1/release' --port 8777 --yes > '$PQ/pty.out' 2> '$PQ/pty.err'" "$PQ/pty.transcript" || :
          tk2=$(cat "$T/h/lead.token" 2>/dev/null || :)
          { [ -n "$tk2" ] && [ "$(grep -cF -- "$tk2" "$PQ/pty.transcript" || true)" = 1 ]; } || b42="$b42 [under a pseudo-terminal the token must be in the TERMINAL transcript once: $(grep -cF -- "$tk2" "$PQ/pty.transcript" 2>/dev/null || echo none) time(s)]"
          { ! grep -qF -- "$tk2" "$PQ/pty.out" && ! grep -qF -- "$tk2" "$PQ/pty.err" && ! grep -qF -- "$tk2" "$T/log"; } || b42="$b42 [under a pseudo-terminal the token reached the redirected stdout, stderr or the call log]"
        else b42="$b42 [the pseudo-terminal subject could not be joined]"; fi
      fi
    else b42="$b42 [the joined subject could not be built]"; fi
    if [ -z "$b42" ]; then ok "IT-M42 the credential (SUM-4): with a terminal the token is on it ONCE, plainly marked (a secret, store it now, not shown again), and in no stdout, stderr, log or command line (the sign-in sends it on STDIN); under a real pseudo-terminal the transcript holds it once and the redirected output never"; else bad "IT-M42 the credential with a terminal" "$b42"; fi
  fi
  if pq_want IT-M43; then
    b43=""
    if joinpq a; then
      # SUM-5 no terminal: the token is nowhere, the section names the file
      sum_machine; sum_run a "$PQ/no-such-terminal" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -q 'Credential: NOT SHOWN (no terminal to show it on)' "$T/out" && grep -qxF "$T/h/lead.token" "$T/out"; } || b43="$b43 [SUM-5 no terminal: rc=$rc; the token must be nowhere and the section must name the file: $(grep 'Credential' "$T/out" | head -1)]"
      [ ! -e "$T/h/lead.token.shown" ] || b43="$b43 [SUM-5/c with no terminal NO marker may be written: $T/h/lead.token.shown exists]"
      # SUM-6 --no-show-credentials: the terminal is there, the token is not shown, the path is printed
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes --no-show-credentials
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -q 'Credential: NOT SHOWN (--no-show-credentials)' "$T/out" && grep -qxF "$T/h/lead.token" "$T/out"; } || b43="$b43 [SUM-6 --no-show-credentials: rc=$rc; the terminal must stay empty, the token be nowhere and the path be printed: $(grep 'Credential' "$T/out" | head -1)]"
      [ ! -e "$T/h/lead.token.shown" ] || b43="$b43 [SUM-6/c with --no-show-credentials NO marker may be written: $T/h/lead.token.shown exists]"
      # SUM-7 a second run on the finished install: no credential section, no token anywhere, each step 'ok (already done)'
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && grep -q 'Credential: not shown (it was shown once when it was made)' "$T/out" && ! grep -q 'SHOWN ONCE' "$T/out"; } || b43="$b43 [SUM-7 a second run: rc=$rc; no credential may be shown: $(grep 'Credential' "$T/out" | head -1)]"
      grep -q '^   2\. Prerequisites \.* ok (already done)' "$T/out" || b43="$b43 [SUM-7 (addendum 2, W1-298) step 2 of a repeat run is 'ok (already done)': $(grep -m1 '^   2\. ' "$T/out" | cut -c1-80)]"
      for n in 1 3 4 5 6 7; do grep -q "^   $n\\. .* ok (already done)" "$T/out" || b43="$b43 [SUM-7 step $n is not 'ok (already done)': $(grep "^   $n\\. " "$T/out" | head -1 | cut -c1-80)]"; done
      grep -q '^   8\. Backups \.* not scheduled' "$T/out" || b43="$b43 [SUM-7 step 8 (no backups on the Mac in 0.2.2) must say 'not scheduled' again: $(grep '^   8\. ' "$T/out" | head -1 | cut -c1-80)]"
      grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' "$T/out" || b43="$b43 [SUM-7 the second run does not make the three tests]"
      grep -qF -- "--reissue-token" "$T/out" || b43="$b43 [SUM-11 f: a run that finds a valid marker must name the file and --reissue-token]"
      sum_repeat_precedence; b43="$b43$srp_bad"   # (IMM-219) the marker's precedence over the flag and over a missing terminal
    else b43="$b43 [the joined subject could not be built]"; fi
    if [ -z "$b43" ]; then ok "IT-M43 no terminal (SUM-5), --no-show-credentials (SUM-6) and a second run (SUM-7): the token appears nowhere, the section names the file, and a second run shows no credential, says 'ok (already done)' for every step and still makes the three tests"; else bad "IT-M43 credential not shown" "$b43"; fi
  fi
  if pq_want IT-M44; then
    b44=""
    if joinpq a; then
      # SUM-11 a run that FAILS after the token was minted shows nothing and names the file; the next run that ends well shows it ONCE and writes the marker; a third shows nothing
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_HEALTH_CODE=503 -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 6 ] && [ -n "$tk" ] && [ ! -s "$PQ/ttyout" ] && [ ! -e "$T/h/lead.token.shown" ] && grep -qxF "$T/h/lead.token" "$T/out" && ! grep -qF -- "$tk" "$T/out"; } || b44="$b44 [SUM-11 run 1 (the health route answers 503 after the token was minted): rc=$rc; it must show nothing, write no marker and name the file]"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ "$(grep -cxF -- "$tk" "$PQ/ttyout" || true)" = 1 ] && [ -f "$T/h/lead.token.shown" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/h/lead.token.shown"; } || b44="$b44 [SUM-11 run 2 (ends well): rc=$rc; it must show the token ONCE on the terminal and write the marker (which holds no secret)]"
      [ "$(stat -c %a "$T/h/lead.token.shown" 2>/dev/null || stat -f %Lp "$T/h/lead.token.shown" 2>/dev/null)" = 600 ] || b44="$b44 [the marker is not 0600]"   # portable: ok the GNU form first, BSD stat -f is the fallback
      grep -q '^token_id=' "$T/h/lead.token.shown" || b44="$b44 [the marker holds no token id]"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && grep -q 'Credential: not shown (it was shown once' "$T/out"; } || b44="$b44 [SUM-11 run 3: rc=$rc; it must show nothing]"
      sum_repeat_precedence; b44="$b44$srp_bad"   # (IMM-219) the same two repeats on the marker run 2 wrote
      # SUM-10 the token is printed ONCE, on one line, and no 16-character fragment of it is anywhere else (stdout, stderr, the call log)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :); fr=$(printf '%s' "$tk" | cut -c1-16)
      { [ "$(grep -cF -- "$fr" "$PQ/ttyout" || true)" = 1 ] && ! grep -qF -- "$fr" "$T/out" && ! grep -qF -- "$fr" "$T/log"; } || b44="$b44 [SUM-10 a 16-character fragment of the token ($fr) must be on the terminal on ONE line and nowhere else]"
      # a --reissue-token shows the NEW credential once (its own marker) and the next run signs in with the NEWEST token file, never the superseded one
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --reissue-token; pq_fresh=1
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1); nt=$(cat "$nf" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$nt" ] && [ "$nt" != "$tk" ] && [ "$(grep -cxF -- "$nt" "$PQ/ttyout" || true)" = 1 ] && [ -f "$nf.shown" ] && ! grep -qF -- "$nt" "$T/out"; } || b44="$b44 [a --reissue-token must show the NEW credential once, with its own marker, and never in the output: rc=$rc]"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = "$nt" ] && [ ! -s "$PQ/ttyout" ]; } || b44="$b44 [after a reissue the next run must sign in with the NEWEST token file ($nf), not the superseded lead.token: the last token the fake server saw was $(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-20), rc=$rc]"
    else b44="$b44 [the joined subject could not be built]"; fi
    if [ -z "$b44" ]; then ok "IT-M44 SPEC r1: a run that fails after the token was minted shows nothing and names the file, the next run that ends well shows it once and writes a 0600 marker with no secret, a third shows nothing (SUM-11); the token is on ONE line from column 1, once, with no fragment elsewhere (SUM-10); a --reissue-token shows the new credential once and the next run signs in with the newest token file"; else bad "IT-M44 the credential across runs" "$b44"; fi
  fi
  # ---- SPEC r2 (the maintainer, ): the marker is written BEFORE the token is shown (SUM-12 to SUM-16) ---------------------------------------------------------------------------------------------------------------------------
  # sum_fake_mv: the fake 'ln' of the marker's publication (SPEC r3: the marker is published by a HARD LINK that fails when the name exists), ahead of the real one on the installer's PATH; it acts only on a '*.shown' argument.
  # FAKE_MV_FAIL=1 refuses the publication; FAKE_MV_KILL=1 publishes and then KILLS the installer shell (the parent, and only when its command line is exactly FAKE_KILL_ONLY: 'sh' and the installer path the harness started): an interruption right after the marker;
  # FAKE_LN_APPEAR=1 creates a (valid) marker just BEFORE the publication (SUM-18: it appears after step b); FAKE_LN_RACE=1 runs a WHOLE OTHER run (its arguments are read from $PQ/race-args) of the installer, to its end, on its own terminal file, just before this one publishes (SUM-17: both passed step b).
  # sum_fake_ls (IMM-247): macOS can give a symbolic link its OWN permission bits (chmod -h 600), and then 'ls -ld' of the link reads lrw-------: mode_of (which reads ls -ld, never following a link) says 600 and ONLY the test '[ ! -L ]' refuses it. On Linux a link always reads lrwxrwxrwx, so the cell needs this stand-in; it is inert unless FAKE_LS_LINK600=1, and then the 'ls -ld' of a symbolic link (the last argument) reads lrw-------
  sum_fake_ls() {
    sfl_real=$(PATH=/usr/bin:/bin command -v ls)
    cat > "$PQ_PATHBIN/ls" <<FLS
#!/bin/sh
if [ "\${FAKE_LS_LINK600:-0}" = 1 ]; then
  for a in "\$@"; do last=\$a; done
  if [ -L "\$last" ]; then o=\$($sfl_real "\$@") || exit \$?; printf 'lrw-------%s\n' "\${o#??????????}"; exit 0; fi
fi
exec $sfl_real "\$@"
FLS
    chmod 755 "$PQ_PATHBIN/ls"
  }
  sum_fake_mv() {
    cat > "$PQ_PATHBIN/ln" <<'FLN'
#!/bin/sh
if [ "${FAKE_PUB_DECOY:-0}" = 1 ]; then   # (the maintainer ) another run's file appears at the destination of the NEW TOKEN FILE just before the no-replace link: the real link then fails and the decoy must stay
  case " $* " in *".part."*) for a in "$@"; do case $a in *.part.*) ;; *) d=$a ;; esac; done; printf 'DECOY\n' > "$d" 2>/dev/null || : ;; esac
fi
case " $* " in *".shown"*)
  [ "${FAKE_MV_FAIL:-0}" != 1 ] || { echo "fake ln: refused" >&2; exit 1; }
  if [ "${FAKE_MV_KILL:-0}" = 1 ]; then
    /bin/ln "$@" || exit 1
    # (0.2.3 Mac r12, the maintainer ) only the EXACT parent: its command line is "sh <the installer path the harness started>" (FAKE_KILL_ONLY, set by pq_go), alone or followed by arguments; any other process, whatever its arguments, is left alone; unset, nothing is killed
    if [ -n "${FAKE_KILL_ONLY:-}" ] && fk_args=$(ps -o args= -p "$PPID" 2>/dev/null); then
      case $fk_args in
        "$FAKE_KILL_ONLY"|"$FAKE_KILL_ONLY "*)
          kill -KILL "$PPID" && exit 0   # s5-never: ok the fake ln simulates interruption after publishing the marker by signalling its own installer parent after verifying the configured installer command
          echo "fake ln: failed to signal the installer parent $PPID" >&2
          exit 1 ;;
      esac
    fi
    echo "fake ln: refusing to signal unverified installer parent $PPID" >&2
    exit 1
  fi
  if [ "${FAKE_LN_HANG:-0}" = 1 ]; then   # publishes, then WAITS until the cell releases it (a TERM sent meanwhile is handled when this returns)
    /bin/ln "$@" || exit 1
    : > "$PQ/hang-started"; while [ ! -f "$PQ/hang-release" ]; do sleep 0.2; done
    exit 0
  fi
  if [ "${FAKE_LN_APPEAR:-0}" = 1 ]; then
    for a in "$@"; do case $a in *.shown) m=$a ;; esac; done
    printf 'token_id=%s shown_at=2026-11-15T00:00:00Z\n' "${FAKE_LN_APPEAR_ID:-tid-1}" > "$m"; chmod 600 "$m"
  fi
  if [ "${FAKE_LN_RACE:-0}" = 1 ] && [ ! -f "$PQ/race-done" ]; then
    : > "$PQ/race-done"
    PQ_TTY_FILE="$PQ/ttyout-b" FAKE_LN_RACE=0 sh "$FAKE_RACE_INSTALLER" $(cat "$PQ/race-args") > "$PQ/race-out" 2>&1 || :
    for a in "$@"; do case $a in *.shown) m=$a ;; esac; done
    ls -i "$m" 2>/dev/null | awk '{ print $1 }' > "$PQ/race-inode"
  fi ;;
esac
exec /bin/ln "$@"
FLN
    chmod 755 "$PQ_PATHBIN/ln"
  }
  sum_kill_refusal_controls() {
    # Source the emitted fake with stand-ins. Any attempted signal is logged
    # by the shell function, which cannot send a real signal.
    mkdir -p "$T/kill-guard"
    for sk_case in wrong-parent unreadable-parent failed-kill; do
      sk_dir="$T/kill-guard/$sk_case"
      mkdir -p "$sk_dir"
      : > "$sk_dir/source"
      sk_rc=0
      env -i PATH=/usr/bin:/bin FAKE_MV_KILL=1 FAKE_KILL_ONLY="sh $T/expected/install.sh" \
        SK_CASE="$sk_case" SK_SIGNAL="$sk_dir/signal" sh -c '
          ps() {
            case $SK_CASE in
              wrong-parent) printf "%s\n" "sh /elsewhere/install.sh --help" ;;
              unreadable-parent) return 1 ;;
              failed-kill) printf "%s\n" "$FAKE_KILL_ONLY --project p" ;;
            esac
          }
          kill() { printf "%s\n" "$*" > "$SK_SIGNAL"; return 1; }
          fake=$1; shift
          . "$fake"
        ' control "$PQ_PATHBIN/ln" "$sk_dir/source" "$sk_dir/marker.shown" > "$sk_dir/out" 2>&1 || sk_rc=$?
      [ "$sk_rc" = 1 ] || b48="$b48 [$sk_case must fail: rc=$sk_rc]"
      if [ "$sk_case" = failed-kill ]; then
        { grep -Eq '^-KILL [0-9]+$' "$sk_dir/signal" && grep -qF 'failed to signal the installer parent' "$sk_dir/out"; } ||
          b48="$b48 [an attempted signal failure was not reported]"
      else
        { [ ! -e "$sk_dir/signal" ] && grep -qF 'refusing to signal unverified installer parent' "$sk_dir/out"; } ||
          b48="$b48 [$sk_case must refuse without attempting a signal]"
      fi
    done
  }
  sum_nosuccess() { ! grep -qE 'installed and running|^install: done' "$T/out"; }
  sum_nosuccess_not() { sum_nosuccess; }   # no line that says success
  if pq_want IT-M47; then
    b47=""
    if joinpq a; then
      # SUM-12 the marker cannot be written: non-zero, NO success line, the token nowhere, the token file named
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_MV_FAIL=1 -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 7 ] && [ -n "$tk" ] && sum_nosuccess && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -qF "$T/h/lead.token" "$T/out" && [ ! -e "$T/h/lead.token.shown" ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ]; } || b47="$b47 [SUM-12 the marker cannot be written: want exit 7, ONE problem and ONE fix naming the token file, no success line, nothing on the terminal, no marker: rc=$rc problems=$(problems) terminal bytes=$(wc -c < "$PQ/ttyout" | tr -d ' ')]"
      ls "$T/h"/lead.token.shown.* > /dev/null 2>&1 && b47="$b47 [a temporary marker file was left behind]"
      # SUM-12 (r4 addendum 1) the STOP ends with the token file's ONE pair on STANDARD OUTPUT (the problem line on stderr names the file too, which the merged check above cannot tell apart)
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; sum_run a "$PQ/ttyout" FAKE_MV_FAIL=1 -- --yes; unset PQ_ERR
      { [ "$rc" = 7 ] && [ "$(grep -cxF -- "$T/h/lead.token" "$T/out" || true)" = 1 ] && [ "$(tail -2 "$T/out" | sed -n 1p)" = "The lead's token file (0600):" ] && [ "$(tail -1 "$T/out")" = "$T/h/lead.token" ]; } || b47="$b47 [SUM-12 the stop after the mint must END standard output with the token file's pair (label, then the path alone), exactly once: rc=$rc path lines=$(grep -cxF -- "$T/h/lead.token" "$T/out" || true) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-100)]"
      # SUM-13 an existing marker that is wrong: the run FAILS before any success line, the token is not shown, the marker is byte-for-byte as it was
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :); mk="$T/h/lead.token.shown"; good=$(cat "$mk" 2>/dev/null || :)
      [ "$rc" = 0 ] && [ -n "$good" ] || b47="$b47 [SUM-13 set-up: the first good run must write a marker: rc=$rc]"
      tid=${good%% shown_at=*}
      sum_fake_ls
      for bad_case in garbage wrongmode otherid twolines badtime symlink symlink600; do
        rm -f "$mk"; rm -f "$T/h/marker.target"
        case $bad_case in
          garbage) printf 'this is not a marker\n' > "$mk"; chmod 600 "$mk" ;;
          wrongmode) printf '%s\n' "$good" > "$mk"; chmod 644 "$mk" ;;
          otherid) printf 'token_id=some-other-token shown_at=2026-11-15T00:00:00Z\n' > "$mk"; chmod 600 "$mk" ;;
          twolines) printf '%s\n%s\n' "$good" "$good" > "$mk"; chmod 600 "$mk" ;;
          badtime) printf '%s shown_at=yesterday\n' "$tid" > "$mk"; chmod 600 "$mk" ;;
          symlink) printf '%s\n' "$good" > "$T/h/marker.target"; chmod 600 "$T/h/marker.target"; ln -s "$T/h/marker.target" "$mk" ;;
          symlink600) printf '%s\n' "$good" > "$T/h/marker.target"; chmod 600 "$T/h/marker.target"; ln -s "$T/h/marker.target" "$mk" ;;   # (IMM-247, the maintainer ) the same link, but its OWN mode reads 0600 (macOS chmod -h): only '[ ! -L ]' refuses it
        esac
        before=$(ls -ldn "$mk" | awk '{ print $1 }')"$(cat "$mk" 2>/dev/null | cksum)"
        lsenv=""; [ "$bad_case" != symlink600 ] || lsenv="FAKE_LS_LINK600=1"
        : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" $lsenv -- --yes; pq_fresh=1
        after=$(ls -ldn "$mk" | awk '{ print $1 }')"$(cat "$mk" 2>/dev/null | cksum)"
        { [ "$rc" = 7 ] && sum_nosuccess && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && [ "$before" = "$after" ] && [ "$(problems)" = 1 ] && [ "$(fixes)" = 1 ] && grep -qF -- "problem: the record that the lead's sign-in token was shown" "$T/out" && grep -qF -- "fix: do not edit it; if the token is lost, run this installer again with --reissue-token" "$T/out"; } || b47="$b47 [SUM-13 a marker that is $bad_case: want exit 7 with ITS OWN cause (the record of the shown token is not as it must be) and ONE fix (--reissue-token), no success line, the token not shown, the marker unchanged: rc=$rc problems=$(problems) fixes=$(fixes) unchanged=$([ "$before" = "$after" ] && echo yes || echo NO)]"
      done
      rm -f "$mk" "$T/h/marker.target"
    else b47="$b47 [the joined subject could not be built]"; fi
    if [ -z "$b47" ]; then ok "IT-M47 SPEC r2 (SUM-12, SUM-13): a marker that cannot be written fails the run (exit 7, ONE problem and ONE fix, no success line, nothing shown, the token file named, no leftover); an existing marker that is malformed, of the wrong mode, naming another token, of two lines or a symbolic link fails the run before any success line, the token is not shown and the marker is untouched"; else bad "IT-M47 the marker" "$b47"; fi
  fi
  if pq_want IT-M48; then
    b48=""
    if joinpq a; then
      # SUM-14 an interruption right after the marker and before the showing, then a run that ends well: the token is in neither transcript; the second run names the file and --reissue-token
      sum_machine; sum_fake_mv; sum_kill_refusal_controls
      : > "$PQ/ttyout"; { sum_run a "$PQ/ttyout" FAKE_MV_KILL=1 -- --yes; } 2> /dev/null   # the shell's own 'Killed' notice is not suite output
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 137 ] && [ -n "$tk" ] && [ -f "$T/h/lead.token.shown" ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && sum_nosuccess; } || b48="$b48 [SUM-14 the run killed right after the marker: want SIGKILL exit 137, got $rc; marker written, nothing on the terminal, token nowhere, no success line]"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -qF "$T/h/lead.token" "$T/out" && grep -qF -- "--reissue-token" "$T/out" && ! grep -q 'SHOWN ONCE' "$T/out"; } || b48="$b48 [SUM-14 the next run that ends well: want exit 0, the token NOT shown, the file and --reissue-token named: rc=$rc]"
      # SUM-16 a token of a same-named lead of ANOTHER project: FAILED, 'installed but NOT working', non-zero, 'project lead of' never printed for it, nothing shown
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_WHOAMI_PROJECT=22222222-3333-4444-5555-666666666666 -- --yes
      { [ "$rc" = 6 ] && grep -q '^ Cortex .* is installed but NOT working' "$T/out" && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED' "$T/out" && ! grep -q 'project lead of' "$T/out" && [ ! -s "$PQ/ttyout" ] && [ ! -e "$T/h/lead.token.shown" ] && sum_nosuccess; } || b48="$b48 [SUM-16 a lead of another project (whoami answers another project id): want exit 6, the header 'installed but NOT working', a FAILED sign-in line, no 'project lead of', nothing shown, no marker: rc=$rc]"
      # with several tokens, the one bound to this project's id is chosen (a newer file that belongs to another project is passed over)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      printf 'FAKE-TOKEN-OTHER-1\n' > "$T/h/lead.token.20261115T235959Z"; chmod 600 "$T/h/lead.token.20261115T235959Z"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = "$tk" ] && grep -qF 'FAKE-TOKEN-OTHER-1' "$FAKE_STATE/whoami.tokens" && grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' "$T/out" && [ ! -s "$PQ/ttyout" ] && [ ! -e "$T/h/lead.token.20261115T235959Z.shown" ] && ! grep -qF 'FAKE-TOKEN-OTHER-1' "$T/out"; } || b48="$b48 [SUM-16 several tokens: the newest file belongs to another project and must be tried and passed over, the token bound to this project's id signs in and is the active one: rc=$rc last token seen=$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-20)]"
      # of several token files bound to this project the NEWEST is the active one: a newer file has no marker yet, so it is the one shown (once), and the sign-in is made with it
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      printf 'FAKE-TOKEN-7\n' > "$T/h/lead.token.20261115T100000Z"; chmod 600 "$T/h/lead.token.20261115T100000Z"
      printf 'FAKE-TOKEN-8\n' > "$T/h/lead.token.20261115T110000Z"; chmod 600 "$T/h/lead.token.20261115T110000Z"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = FAKE-TOKEN-8 ] && [ "$(grep -cxF FAKE-TOKEN-8 "$PQ/ttyout" || true)" = 1 ] && ! grep -qF FAKE-TOKEN-7 "$PQ/ttyout" && [ -f "$T/h/lead.token.20261115T110000Z.shown" ] && [ ! -e "$T/h/lead.token.20261115T100000Z.shown" ] && grep -qF "$T/h/lead.token.20261115T110000Z" "$T/out"; } || b48="$b48 [several token files: the NEWEST (...110000Z) must be the active one: signed in with it, shown once, its own marker: rc=$rc last token seen=$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-20)]"
      # (the maintainer ) the project's id is not known (the lookup fails, answers nothing or answers a word that is not an id): the install FAILS CLOSED (exit 6, 'installed but NOT working', 'project id not read'), nothing is shown, no marker is written, and 'project lead of' is NEVER printed
      for lk in FAKE_PROJECT_LOOKUP_FAIL=1 FAKE_PROJECT_ID= FAKE_PROJECT_ID=not-an-id; do
        sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" "$lk" -- --yes
        { [ "$rc" = 6 ] && ! grep -q 'project lead of' "$T/out" && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED   (project id not read)' "$T/out" && grep -q 'is installed but NOT working' "$T/out" && ! grep -q 'installed and running' "$T/out" && [ ! -s "$PQ/ttyout" ] && [ ! -e "$T/h/lead.token.shown" ]; } || b48="$b48 [the project id is not known ($lk): the install must FAIL (exit 6, NOT working, 'project id not read'), show nothing and write no marker: rc=$rc]"
      done
    else b48="$b48 [the joined subject could not be built]"; fi
    if [ -z "$b48" ]; then ok "IT-M48 SPEC r2 (SUM-14, SUM-16): an interruption right after the marker leaves the token unseen and the next run names the file and --reissue-token; a same-named lead of ANOTHER project is FAILED (exit 6, 'installed but NOT working', no 'project lead of'); of several tokens the one bound to the project's id is chosen; a project id that cannot be read FAILS the install closed (exit 6, nothing shown, no marker)"; else bad "IT-M48 interruption and project binding" "$b48"; fi
  fi
  if pq_want IT-M49; then
    b49=""
    if [ -w /dev/full ] && joinpq a; then
      # SUM-15 the terminal opens but the write of the credential fails (/dev/full: every write is refused): exit 0, ONE stdout line names the file, the token nowhere, a following run shows nothing
      sum_machine; sum_run a /dev/full -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && [ "$(grep -c '^Credential could not be shown\. It is in this file (0600):$' "$T/out" || true)" = 1 ] && [ "$(grep -A1 '^Credential could not be shown\. It is in this file (0600):$' "$T/out" | sed -n 2p)" = "$T/h/lead.token" ] && [ "$(grep -cF -- "$T/h/lead.token" "$T/out" || true)" = 1 ] && [ -f "$T/h/lead.token.shown" ]; } || b49="$b49 [SUM-15 (addendum 1) the write to the terminal fails: want exit 0, the label 'Credential could not be shown. It is in this file (0600):' and the token file path alone on the next line, the path nowhere else, the token nowhere, the marker written: rc=$rc lines=$(grep -c 'Credential could not be shown' "$T/out" || true)]"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -q 'SHOWN ONCE' "$T/out"; } || b49="$b49 [SUM-15 the run after a failed write must show nothing: rc=$rc]"
      if [ -z "$b49" ]; then ok "IT-M49 SPEC r2 (SUM-15): the terminal opens and the write of the credential fails: exit 0, the could-not-be-shown label and the token file path (once, as a pair) on stdout, the token appears nowhere, the next run shows nothing"; else bad "IT-M49 a failed credential write" "$b49"; fi
    elif [ ! -w /dev/full ]; then skipped "IT-M49 NOT RUN: there is no writable /dev/full on this machine to stand for a terminal that refuses writes (a stock Mac has none)"
    else bad "IT-M49 a failed credential write" "the joined subject could not be built"; fi
  fi
  if pq_want IT-M55; then
    b55=""
    if joinpq a; then
      rm_race() { rm -f "$PQ/race-done" "$PQ/race-inode" "$PQ/race-out" "$PQ/ttyout-b"; : > "$PQ/ttyout-b"; }
      # SUM-17 two runs at once on the same token: a deterministic fake lets BOTH pass step b, runs the other one to its end just before this one publishes; exactly ONE shows the token, the other shows nothing and names the file; the marker is the publishing run's (its inode is unchanged), never overwritten
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; rm_race
      printf '%s\n' "--project p --lead lead --home $T/h --release 0.2.2 --from $e25/fx1/release --port 8777 --yes" > "$PQ/race-args"
      sum_run a "$PQ/ttyout" FAKE_LN_RACE=1 FAKE_RACE_INSTALLER="$e25/j-a/install.sh" -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && [ -f "$PQ/race-inode" ] && [ "$(grep -cxF -- "$tk" "$PQ/ttyout-b" || true)" = 1 ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -q 'Credential: not shown (it was shown once' "$T/out" && grep -qF "$T/h/lead.token" "$T/out"; } || b55="$b55 [SUM-17 two runs at once: exactly one run (the other, publishing first) shows the token and this one shows nothing, names the file and exits 0: rc=$rc other-run shows=$(grep -cxF -- "$tk" "$PQ/ttyout-b" 2>/dev/null || echo none) this-run terminal bytes=$(wc -c < "$PQ/ttyout" | tr -d ' ')]"
      [ "$(ls -i "$T/h/lead.token.shown" 2>/dev/null | awk '{ print $1 }')" = "$(cat "$PQ/race-inode" 2>/dev/null || echo none)" ] || b55="$b55 [SUM-17 the marker of the run that published first was REPLACED by the other run (its inode changed): a rename or mv -f publication]"
      grep -q '^token_id=' "$T/h/lead.token.shown" 2>/dev/null || b55="$b55 [SUM-17 the marker is not a marker]"
      ls "$T/h"/lead.token.shown.* > /dev/null 2>&1 && b55="$b55 [SUM-17 a temporary marker file was left behind after a published marker]"
      # SUM-18 a marker that APPEARS after step b and before the publication (the fake creates it there): the token appears nowhere in this run, the marker is byte for byte what appeared, exit 0 as for f
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; rm_race
      sum_run a "$PQ/ttyout" FAKE_LN_APPEAR=1 -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && [ ! -s "$PQ/ttyout" ] && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/log" && grep -q 'Credential: not shown (it was shown once' "$T/out" && [ "$(cat "$T/h/lead.token.shown" 2>/dev/null)" = "token_id=tid-1 shown_at=2026-11-15T00:00:00Z" ]; } || b55="$b55 [SUM-18 a marker that appears between step b and the publication: this run shows nothing, leaves the marker byte for byte as it is and exits 0: rc=$rc marker=$(cat "$T/h/lead.token.shown" 2>/dev/null | cut -c1-60)]"
      ls "$T/h"/lead.token.shown.* > /dev/null 2>&1 && b55="$b55 [a temporary marker file was left behind after the lost publication]"
    else b55="$b55 [the joined subject could not be built]"; fi
    if [ -z "$b55" ]; then ok "IT-M55 SPEC r3 (SUM-17, SUM-18): the marker is published by a hard link that fails when the name exists: of two runs that both passed step b exactly one shows the token and the marker is the publishing run's, never replaced (a rename or mv -f publication is caught by the inode); a marker that appears between step b and the publication leaves this run showing nothing, the marker untouched and the exit 0"; else bad "IT-M55 the marker is published without replacing" "$b55"; fi
  fi
  if pq_want IT-M56; then
    b56=""; rm -f "$PQ/hang-pids"
    if joinpq a; then
      # LSUM-MIKE-10: the WHOLE project lookup (the docker exec) is bounded (CORTEX_DOCKER_PROBE); a stall fails closed: exit 6, ONE problem and ONE fix, no success line, nothing on the terminal, no marker; the stalled program is ended by its own process id
      sum_machine; : > "$PQ/ttyout"; t0=$(date +%s); sum_run a "$PQ/ttyout" FAKE_DOCKER_HANG=lookup CORTEX_DOCKER_PROBE=2 -- --yes; t1=$(date +%s)
      { pq_refused 6 'the project lookup in the database did not answer within 2 seconds' && [ ! -s "$PQ/ttyout" ] && [ ! -e "$T/h/lead.token.shown" ] && sum_nosuccess_not && [ $((t1 - t0)) -lt 25 ]; } || b56="$b56 [a stalled project lookup: bounded by CORTEX_DOCKER_PROBE=2, exit 6, ONE problem and ONE fix, nothing shown, no marker, no success line (took $((t1 - t0)) s):${pq_why:-}]"
      ls "$T/h"/.cortex-lookup.* > /dev/null 2>&1 && b56="$b56 [the lookup's temporary file was left behind]"
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done   # the stalled fake recorded its own process id
      [ "$stray" = 0 ] || b56="$b56 [a stalled lookup program was left running ($stray)]"
    else b56="$b56 [the joined subject could not be built]"; fi
    if [ -z "$b56" ]; then ok "IT-M56 SPEC r3 (LSUM-MIKE-10): the whole project lookup is bounded by CORTEX_DOCKER_PROBE and ended by its own process id; a stall fails closed (exit 6, ONE problem and ONE fix, nothing shown, no marker, no success line)"; else bad "IT-M56 the project lookup is bounded" "$b56"; fi
  fi
  if pq_want IT-M57; then
    b57=""
    if joinpq a; then
      # SPEC r4 (SUM-19, the maintainer RPLACE-MIKE-02): a HOME so long that the token file path is over 78 characters: every PATH the reader must use is printed ALONE on its own line from column 1 (after a label line that ends with a colon), ONE physical line, byte for byte the real path; no other line of the summary is over 78 columns
      lh="$T/long-home-long-home-long-home-long-home-long-home-long-home-long-home-long-home-h"; tp="$lh/lead.token"
      [ "${#tp}" -gt 100 ] || b57="$b57 [set-up: the token file path is not long enough (${#tp})]"
      sum_machine; fresh; rm -rf "${lh:?}"; mkdir -p "$lh"; chmod 700 "$lh"; printf '[modules]\nenabled = ["records"]\n' > "$lh/cortex.toml"; : > "$PQ/ttyout"
      pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes --home "$lh"; pq_fresh=1
      blk=$(sum_block)
      { [ "$rc" = 0 ] && [ "$(printf '%s\n' "$blk" | grep -cxF -- "$tp" || true)" = 1 ]; } || b57="$b57 [the long token file path must stand ALONE on its own line, in full, EXACTLY ONCE (addendum 1): rc=$rc lines=$(printf '%s\n' "$blk" | grep -cxF -- "$tp" || true)]"
      [ -z "$(printf '%s\n' "$blk" | grep -F -- "$tp" | grep -vxF -- "$tp" || true)" ] || b57="$b57 [a line holds the path AND other text or only a piece of it (folded, indented or inline): $(printf '%s\n' "$blk" | grep -F -- "$tp" | grep -vxF -- "$tp" | head -1 | cut -c1-90)]"
      [ -z "$(printf '%s\n' "$blk" | awk -v p="$tp" 'length($0) > 78 && $0 != p { print }')" ] || b57="$b57 [a line of the summary other than a path line is over 78 columns: $(printf '%s\n' "$blk" | awk -v p="$tp" 'length($0) > 78 && $0 != p' | head -1 | cut -c1-90)]"
      # the label line before each path line ends with a colon and is within 78 columns
      [ -z "$(printf '%s\n' "$blk" | awk -v p="$tp" '$0 == p { if (prev !~ /:$/ || length(prev) > 78) print prev } { prev = $0 }')" ] || b57="$b57 [the line before a path line must be a label within 78 columns that ends with a colon]"
      # the credential on the terminal: the token once, and NO path (it is named once, on standard output, below the summary: 'in the file named below')
      tk=$(cat "$lh/lead.token" 2>/dev/null || :)
      { [ -n "$tk" ] && [ "$(grep -cxF -- "$tk" "$PQ/ttyout" || true)" = 1 ] && ! grep -qF -- "$tp" "$PQ/ttyout" && grep -qF 'It is also in the file named below (0600).' "$PQ/ttyout"; } || b57="$b57 [the terminal block must hold the token once, no path, and say 'It is also in the file named below (0600).']"
      # the no-terminal and no-show sections, and a second run (the marker is valid): the path alone again
      sum_machine; fresh; rm -rf "${lh:?}"; mkdir -p "$lh"; chmod 700 "$lh"; printf '[modules]\nenabled = ["records"]\n' > "$lh/cortex.toml"
      pq_fresh=0; sum_run a "$PQ/no-such-terminal" -- --yes --home "$lh"; pq_fresh=1
      blk=$(sum_block)
      { [ "$rc" = 0 ] && [ "$(printf '%s\n' "$blk" | grep -cxF -- "$tp" || true)" = 1 ] && [ -z "$(printf '%s\n' "$blk" | grep -F -- "$tp" | grep -vxF -- "$tp" || true)" ]; } || b57="$b57 [no terminal, long home: the path must stand alone on its own line: rc=$rc]"
      # SUM-15 with the long home: the could-not-be-shown sentence, then the path alone on the next line
      if [ -w /dev/full ]; then
        sum_machine; fresh; rm -rf "${lh:?}"; mkdir -p "$lh"; chmod 700 "$lh"; printf '[modules]\nenabled = ["records"]\n' > "$lh/cortex.toml"
        pq_fresh=0; sum_run a /dev/full -- --yes --home "$lh"; pq_fresh=1
        { [ "$rc" = 0 ] && [ "$(grep -A1 '^Credential could not be shown\. It is in this file (0600):$' "$T/out" | sed -n 2p)" = "$tp" ]; } || b57="$b57 [SUM-15 with a long home: the line after the could-not-be-shown label must be the path alone: rc=$rc]"
      fi
      # a failing test (the health route answers 503) with the long home: the credential section of the failure names the file by the same rule
      sum_machine; fresh; rm -rf "${lh:?}"; mkdir -p "$lh"; chmod 700 "$lh"; printf '[modules]\nenabled = ["records"]\n' > "$lh/cortex.toml"
      pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_HEALTH_CODE=503 -- --yes --home "$lh"; pq_fresh=1
      blk=$(sum_block)
      { [ "$rc" = 6 ] && [ "$(printf '%s\n' "$blk" | grep -cxF -- "$tp" || true)" = 1 ] && [ -z "$(printf '%s\n' "$blk" | grep -F -- "$tp" | grep -vxF -- "$tp" || true)" ]; } || b57="$b57 [a failing test, long home: the path must stand alone on its own line: rc=$rc]"
      # a --reissue-token with no terminal: the sentence, then the new file's path alone
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/no-such-terminal" -- --reissue-token --home "$lh"; pq_fresh=1
      nf=$(ls "$lh"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      { [ "$rc" = 0 ] && [ -n "$nf" ] && [ "$(grep -A1 "^   The lead's sign-in token is in this file (0600):\$" "$T/out" | sed -n 2p)" = "$nf" ] && [ "$(grep -cxF -- "$nf" "$T/out")" = 1 ] && [ "$(grep -cF -- "$nf" "$T/out")" = 1 ]; } || b57="$b57 [a --reissue-token with a long home: the sentence, then the new token file's path alone on the next line: rc=$rc]"
    else b57="$b57 [the joined subject could not be built]"; fi
    if [ -z "$b57" ]; then ok "IT-M57 SPEC r4 (SUM-19): with a home so long that the token file path is over 100 characters every path the reader must use (step 7, the credential section whatever its form, the terminal block, the could-not-be-shown line, a reissue) is printed ALONE on its own line from column 1 after a label line that ends with a colon, byte for byte the real path, never folded, indented or inline; no other line of the summary is over 78 columns"; else bad "IT-M57 long paths stand alone" "$b57"; fi
  fi


  # ---- IT-M62 SPEC r4 ADDENDUM 1 (the maintainer, ), SUM-20, strengthened for the maintainer: the token file's path is on STANDARD OUTPUT exactly once, as ONE r4 pair with the EXPECTED label, in every case; no other line holds a 16-byte fragment of it; the token VALUE (every token given, the current and the old ones) is on no stream, raw or UNFOLDED ------
  # frag16 STRING FILE: prints the first 16-byte window of STRING that is found in FILE (nothing when none)
  frag16() { LC_ALL=C awk -v s="$1" '{ L[NR] = $0 } END { n = length(s); for (i = 1; i + 15 <= n; i++) { w = substr(s, i, 16); for (j = 1; j <= NR; j++) if (index(L[j], w)) { print w; exit } } }' "$2"; }
  # sum20 PATH LABEL TOKENFILE...: judges the run just made; its streams are S20_OUT (default $T/out = standard output ALONE), S20_ERR, S20_LOG (the fakes' call log) and S20_INST (the install log). Prints what is wrong (nothing when all is right). The path: a WHOLE LINE exactly once and in no other line, the line before it EXACTLY the expected label (within 78 columns, ending with a colon);
  # then, the exact path lines removed, no 16-byte fragment of the path in the rest of standard output, raw or unfolded (CR and LF removed); every token file given must be NON-EMPTY (a check that cannot run is a failure), and its value and every 16-byte fragment must be on no stream, raw or unfolded
  sum20() {
    s20_tp=$1; s20_label=$2; shift 2; s20_w=""
    s20_o=${S20_OUT:-$T/out}; s20_e=${S20_ERR:-$T/err}; s20_g=${S20_LOG:-$T/log}; s20_i=${S20_INST:-$T/install.log}
    s20_x=$(grep -cxF -- "$s20_tp" "$s20_o" || true); s20_a=$(grep -cF -- "$s20_tp" "$s20_o" || true)
    { [ "$s20_x" = 1 ] && [ "$s20_a" = 1 ]; } || s20_w="$s20_w [the path must be on stdout as a whole line EXACTLY once and in no other line: whole lines=$s20_x lines holding it=$s20_a]"
    case $s20_label in *:) ;; *) s20_w="$s20_w [the expected label does not end with a colon]" ;; esac
    [ "${#s20_label}" -le 78 ] || s20_w="$s20_w [the expected label is over 78 columns]"
    s20_prev=$(grep -xF -B1 -- "$s20_tp" "$s20_o" | sed -n 1p)
    [ "$s20_prev" = "$s20_label" ] || s20_w="$s20_w [the line before the path is not the expected label '$s20_label': '$(printf '%.60s' "$s20_prev")']"
    grep -vxF -- "$s20_tp" "$s20_o" > "$s20_o.rest" || :
    tr -d '\r\n' < "$s20_o.rest" > "$s20_o.rest1"; printf '\n' >> "$s20_o.rest1"
    s20_f=$(frag16 "$s20_tp" "$s20_o.rest"); [ -z "$s20_f" ] || s20_w="$s20_w [a 16-byte fragment of the path is in another line of stdout: '$s20_f']"
    s20_f=$(frag16 "$s20_tp" "$s20_o.rest1"); [ -z "$s20_f" ] || s20_w="$s20_w [a 16-byte fragment of the path is in stdout once unfolded: '$s20_f']"
    [ "$#" -ge 1 ] || s20_w="$s20_w [no token file was given: the secret scan cannot run]"
    for s20_tf in "$@"; do
      s20_k=$(cat "$s20_tf" 2>/dev/null || :)
      [ -n "$s20_k" ] || { s20_w="$s20_w [the token file $s20_tf is empty or missing: the secret scan cannot run]"; continue; }
      for s20_s in "$s20_o" "$s20_e" "$s20_g" "$s20_i"; do
        [ -f "$s20_s" ] || continue
        tr -d '\r\n' < "$s20_s" > "$s20_s.unf"; printf '\n' >> "$s20_s.unf"
        grep -qF -- "$s20_k" "$s20_s" && s20_w="$s20_w [a token value is in ${s20_s##*/}]"
        grep -qF -- "$s20_k" "$s20_s.unf" && s20_w="$s20_w [a token value is in ${s20_s##*/} once unfolded]"
        s20_f=$(frag16 "$s20_k" "$s20_s"); [ -z "$s20_f" ] || s20_w="$s20_w [a 16-byte fragment of a token is in ${s20_s##*/}]"
        s20_f=$(frag16 "$s20_k" "$s20_s.unf"); [ -z "$s20_f" ] || s20_w="$s20_w [a 16-byte fragment of a token is in ${s20_s##*/} once unfolded]"
      done
    done
    printf '%s' "$s20_w"
  }
  sum20_last2() { [ "$(tail -2 "$T/out" | sed -n 1p)" = "$1" ] && [ "$(tail -1 "$T/out")" = "$2" ]; }   # the LAST two lines of stdout are the pair
  # sum_launch [VAR=value ...] -- ARGS: the joined installer in the BACKGROUND (stdout in $T/out, stderr in $T/err, the terminal file $PQ/ttyout); ipid = its process id. sum_prep_home: a fresh home
  sum_launch() {
    sl_e=""; while [ "$#" -gt 0 ] && [ "$1" != -- ]; do sl_e="$sl_e $1"; shift; done; [ "$#" -eq 0 ] || shift
    rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
    env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/ttyout" FAKE_DOCKER_DOWN=0 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 $sl_e ${SL_PRE:-} sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 "$@" > "${SL_OUT:-$T/out}" 2> "${SL_ERR:-$T/err}" &
    ipid=$!
  }
  sum_prep_home() { fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; }
  sum_wait_for() { sw_n=0; while [ ! -e "$1" ] && [ "$sw_n" -lt 150 ]; do sleep 0.2; sw_n=$((sw_n + 1)); done; [ -e "$1" ]; }   # wait (at most 30 s) for a file
  if pq_want IT-M62; then
    b62=""
    if joinpq a; then
      # (0) NEGATIVE CONTROLS: the check must be able to FAIL: a clean fabricated run passes, and each fabricated leak or slip is reported
      c=$T/s20c; rm -rf "${c:?}"; mkdir -p "$c"; ctp=/s20/home/lead.token; ctk=TOKENTOKEN0123456789abcdefghijklmnopqr; ctk2=OLDERTOKEN0123456789abcdefghijklmnopqr
      printf '%s\n' "$ctk" > "$c/tok"; printf '%s\n' "$ctk2" > "$c/old"; : > "$c/empty"
      ctl() { # ctl NAME: the fabricated stdout is in $c/out; the fabricated stderr and call log are $c/err and $c/log
        [ -f "$c/err" ] || : > "$c/err"; [ -f "$c/log" ] || : > "$c/log"
        cw=$(S20_OUT="$c/out" S20_ERR="$c/err" S20_LOG="$c/log" S20_INST="$c/none" sum20 "$ctp" "${ctl_label:-Token file (0600):}" ${ctl_tf:-$c/tok})
        if [ "$ctl_want" = clean ]; then [ -z "$cw" ] || b62="$b62 [control $1: a clean run was reported: $cw]"; else [ -n "$cw" ] || b62="$b62 [control $1: the check accepted a run it must refuse]"; fi
      }
      ctl_want=clean;  printf 'a line\nToken file (0600):\n%s\nlast\n' "$ctp" > "$c/out"; ctl clean-run
      ctl_want=bad; printf 'Token file (0600):\n%s\n%s\n' "$ctp" "$ctp" > "$c/out"; ctl path-twice
      printf 'Token file (0600):\n%s\nsee %s here\n' "$ctp" "$ctp" > "$c/out"; ctl path-inline
      printf 'Some other label:\n%s\n' "$ctp" > "$c/out"; ctl wrong-label
      ctl_label="A label that is far too long to be a short label of a pair, it runs past seventy-eight columns (0600):"; printf '%s\n%s\n' "$ctl_label" "$ctp" > "$c/out"; ctl long-label; ctl_label=""
      printf 'Token file (0600):\n%s\nthe home is /s20/home/lead.tok here\n' "$ctp" > "$c/out"; ctl path-fragment
      printf 'Token file (0600):\n%s\nthe path folded /s20/home/le\nad.token done\n' "$ctp" > "$c/out"; ctl path-folded
      printf 'Token file (0600):\n%s\nleak %s end\n' "$ctp" "$ctk" > "$c/out"; ctl token-in-stdout
      printf 'Token file (0600):\n%s\nleak TOKENTOKEN01234567\n89abcdefghijklmnopqr end\n' "$ctp" > "$c/out"; ctl token-folded-lf
      printf 'Token file (0600):\n%s\nleak TOKENTOKEN01234567\r\n89abcdefghijklmnopqr end\n' "$ctp" > "$c/out"; ctl token-folded-crlf
      printf 'Token file (0600):\n%s\n' "$ctp" > "$c/out"; printf 'oops %s\n' "$ctk" > "$c/err"; ctl token-in-stderr; : > "$c/err"
      printf 'Token file (0600):\n%s\n' "$ctp" > "$c/out"; printf 'oops 0123456789abcdefghijklmnopqr\n' > "$c/log"; ctl token-fragment-in-log; : > "$c/log"
      printf 'Token file (0600):\n%s\nolder %s\n' "$ctp" "$ctk2" > "$c/out"; ctl_tf="$c/tok $c/old" ctl old-token-in-stdout; ctl_tf=""
      printf 'Token file (0600):\n%s\n' "$ctp" > "$c/out"; ctl_tf="$c/empty" ctl empty-token; ctl_tf=""
      ctl_tf="$c/missing" ctl missing-token; ctl_tf=""
      # (a) the credential WILL be shown: step 7 carries no path; the pair 'Token file (0600):' + the path is the LAST thing on stdout, after the ONE write to the terminal; the terminal block names no path and says 'in the file named below'
      tp="$T/h/lead.token"; export PQ_ERR="$T/err"
      sum_machine; : > "$PQ/ttyout"; rm -f "$T/install.log"; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes
      w=$(sum20 "$tp" 'Token file (0600):' "$tp"); [ -z "$w" ] || b62="$b62 [shown:$w]"
      { [ "$rc" = 0 ] && sum20_last2 'Token file (0600):' "$tp" && grep -q '7\. Lead.s credential written \.* ok   (0600, path below)$' "$T/out" && grep -qF 'It is also in the file named below (0600).' "$PQ/ttyout" && ! grep -qF -- "$tp" "$PQ/ttyout"; } || b62="$b62 [shown: want exit 0, step 7 'ok (0600, path below)', the pair 'Token file (0600):' + path as the last two lines of stdout, the terminal block with 'in the file named below' and no path: rc=$rc last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      # (b) a terminal that cannot be written (/dev/full): the could-not-be-shown pair, exit 0, once
      if [ -w /dev/full ]; then
        sum_machine; rm -f "$T/install.log"; sum_run a /dev/full CORTEX_LOG="$T/install.log" -- --yes
        w=$(sum20 "$tp" 'Credential could not be shown. It is in this file (0600):' "$tp"); [ -z "$w" ] || b62="$b62 [failed write:$w]"
        { [ "$rc" = 0 ] && sum20_last2 'Credential could not be shown. It is in this file (0600):' "$tp"; } || b62="$b62 [failed write: want exit 0 and the label 'Credential could not be shown. It is in this file (0600):' + path as the last two lines: rc=$rc last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      fi
      # (c) no terminal, (d) --no-show-credentials: the pair stands in the credential section, step 7 carries none
      sum_machine; rm -f "$T/install.log"; sum_run a "$PQ/no-such-terminal" CORTEX_LOG="$T/install.log" -- --yes
      w=$(sum20 "$tp" "   The lead's sign-in token is in this file (0600):" "$tp"); [ -z "$w" ] || b62="$b62 [no terminal:$w]"
      { [ "$rc" = 0 ] && grep -q 'Credential: NOT SHOWN (no terminal to show it on)' "$T/out" && ! grep -q '^Token file (0600):$' "$T/out"; } || b62="$b62 [no terminal: rc=$rc]"
      : > "$PQ/ttyout"; sum_machine; rm -f "$T/install.log"; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes --no-show-credentials
      w=$(sum20 "$tp" "   The lead's sign-in token is in this file (0600):" "$tp"); [ -z "$w" ] || b62="$b62 [--no-show-credentials:$w]"
      [ "$rc" = 0 ] || b62="$b62 [--no-show-credentials: rc=$rc]"
      # (e) a repeat run on a finished install whose marker is valid: one pair; the 'already installed' line names no home
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      : > "$PQ/ttyout"; pq_fresh=0; rm -f "$T/install.log"; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes; pq_fresh=1
      w=$(sum20 "$tp" "   The lead's sign-in token is in this file (0600):" "$tp"); [ -z "$w" ] || b62="$b62 [a repeat run, marker valid:$w]"
      { [ "$rc" = 0 ] && is_again && [ ! -s "$PQ/ttyout" ]; } || b62="$b62 [a repeat run: rc=$rc]"
      # (g) a stop AFTER the token was minted ends with the pair, once: a failing test (exit 6; the pair is in its credential section), a malformed marker (exit 7: the stop form ends with the pair)
      sum_machine; : > "$PQ/ttyout"; rm -f "$T/install.log"; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" FAKE_HEALTH_CODE=503 -- --yes
      w=$(sum20 "$tp" "   The lead's sign-in token is in this file (0600):" "$tp"); [ -z "$w" ] || b62="$b62 [a failing test:$w]"
      [ "$rc" = 6 ] || b62="$b62 [a failing test: rc=$rc]"
      sum_machine; sum_prep_home; printf 'garbage\n' > "$T/h/lead.token.shown"; chmod 600 "$T/h/lead.token.shown"; : > "$PQ/ttyout"; rm -f "$T/install.log"
      pq_fresh=0; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes; pq_fresh=1
      w=$(sum20 "$tp" "The lead's token file (0600):" "$tp"); [ -z "$w" ] || b62="$b62 [a malformed marker (stop after the mint):$w]"
      { [ "$rc" = 7 ] && sum20_last2 "The lead's token file (0600):" "$tp"; } || b62="$b62 [a stop after the mint must END with the pair: rc=$rc last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      # (h) a run that finds an existing token file (bootstrap already done) and one that finds an EMPTY token file: neither message names the path
      sum_machine; sum_prep_home; printf 'FAKE-TOKEN-PRE-EXISTING-0123456789\n' > "$T/h/lead.token"; chmod 600 "$T/h/lead.token"; : > "$PQ/ttyout"; rm -f "$T/install.log"
      pq_fresh=0; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes; pq_fresh=1
      w=$(sum20 "$tp" 'Token file (0600):' "$tp"); [ -z "$w" ] || b62="$b62 [a run that finds the token file (bootstrap already done):$w]"
      grep -q "^install: the lead's token file already exists; bootstrap is already done" "$T/out" || b62="$b62 [the token file existed but the run did not say so: rc=$rc]"
      sum_machine; sum_prep_home; : > "$T/h/lead.token"; chmod 600 "$T/h/lead.token"; : > "$PQ/ttyout"; rm -f "$T/install.log"
      pq_fresh=0; sum_run a "$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --yes; pq_fresh=1
      w=$(sum20 "$tp" 'Token file (0600):' "$tp"); [ -z "$w" ] || b62="$b62 [an empty token file replaced:$w]"
      grep -q "^install: the lead's token file is empty" "$T/out" || b62="$b62 [an empty token file: the run did not say so: rc=$rc]"
      # (i) --reissue-token: shown on the terminal (the pair 'Token file (0600):' after the write), and with no terminal (the pair in its sentence): the NEW file's path once; the OLD token is scanned for too
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      : > "$PQ/ttyout"; pq_fresh=0; rm -f "$T/install.log"; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" CORTEX_LOG="$T/install.log" -- --reissue-token; pq_fresh=1
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      if [ -n "$nf" ]; then
        w=$(sum20 "$nf" 'Token file (0600):' "$nf" "$tp"); [ -z "$w" ] || b62="$b62 [a reissue shown:$w]"
        { [ "$rc" = 0 ] && sum20_last2 'Token file (0600):' "$nf"; } || b62="$b62 [a reissue shown: want the pair 'Token file (0600):' + the new path as the last two lines: rc=$rc last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      else b62="$b62 [a reissue made no new token file: rc=$rc]"; fi
      : > "$PQ/ttyout"; rm -f "$T/install.log"; mv "$T/h"/lead.token.[0-9]*Z "$T/h/old-token-aside" 2>/dev/null || :
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/no-such-terminal" CORTEX_LOG="$T/install.log" -- --reissue-token; pq_fresh=1
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      if [ -n "$nf" ]; then w=$(sum20 "$nf" "   The lead's sign-in token is in this file (0600):" "$nf" "$tp"); [ -z "$w" ] || b62="$b62 [a reissue, no terminal:$w]"; else b62="$b62 [a reissue (no terminal) made no new token file: rc=$rc]"; fi
      unset PQ_ERR
    else b62="$b62 [the joined subject could not be built]"; fi
    if [ -z "$b62" ]; then ok "IT-M62 SPEC r4 addendum 1 (SUM-20; mike MACSUM-MIKE-09): the check itself is proven first by NEGATIVE CONTROLS (a clean run passes; a path twice or inline, a wrong or over-long label, a fragment of the path, a folded path, a token or a 16-byte fragment of it in stdout, stderr or a log, folded by LF or CRLF, an older token, an empty or missing token file are each reported); then the token file's path is on standard output EXACTLY once, as ONE r4 pair with the EXPECTED label, in every case (shown on the terminal, a failed terminal write, no terminal, --no-show-credentials, a repeat run with a valid marker, a stop after the mint, a run that finds an existing token file, an empty token file, a reissue shown and not shown); no other line of stdout holds a 16-byte fragment of it (the home included), raw or unfolded; the pair follows the ONE write to the terminal; the terminal block names no path; every token (the old one too, on a reissue) is on no stream, raw or unfolded"; else bad "IT-M62 the token file path once" "$b62"; fi
  fi

  # ---- IT-M63 mike MACSUM-MIKE-01, -02, -06: a trapped signal at each PUBLICATION boundary names the token file (the pair ends the output, once) and never shows the credential twice; the lookup runs in the parent shell so a signal during it ends its probe and removes its answer file --------------------------------------------------------------
  if pq_want IT-M63; then
    b63=""
    if joinpq a; then
      tp="$T/h/lead.token"; pidfile="$PQ/hang-pids"
      # (a) TERM right AFTER the marker was published (the fake ln publishes, then waits): exit 143, the marker is there and nothing was shown, and the stop form ends with the token file's pair, ONCE
      sum_machine; sum_fake_mv; sum_prep_home; : > "$PQ/ttyout"; rm -f "$PQ/hang-started" "$PQ/hang-release" "$pidfile"
      sum_launch FAKE_LN_HANG=1 -- --yes
      sum_wait_for "$PQ/hang-started" || b63="$b63 [set-up (a): the publication of the marker did not start]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      w=$(S20_ERR="$T/err" sum20 "$tp" "The lead's token file (0600):" "$tp"); [ -z "$w" ] || b63="$b63 [TERM after the marker:$w]"
      { [ "$rc" = 143 ] && [ -f "$tp.shown" ] && [ ! -s "$PQ/ttyout" ] && sum20_last2 "The lead's token file (0600):" "$tp"; } || b63="$b63 [TERM after the marker was published: want exit 143, the marker written, nothing shown, and the pair as the last two lines of stdout: rc=$rc marker=$([ -f "$tp.shown" ] && echo yes || echo no) shown=$([ -s "$PQ/ttyout" ] && echo YES || echo no) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      # (a2) (IMM-463, ellis/cox) the SAME for a REPEAT run: run 1 ends after the mint (the health route answers 503), so the token file exists and ANOTHER run published it; run 2 publishes only the MARKER and gets a TERM right after: the marker's publication is a publication for the stop pair, so the pair names the file
      sum_machine; sum_fake_mv; sum_prep_home; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_HEALTH_CODE=503 -- --yes
      : > "$PQ/ttyout"; rm -f "$PQ/hang-started" "$PQ/hang-release" "$pidfile"
      sum_launch FAKE_LN_HANG=1 -- --yes
      sum_wait_for "$PQ/hang-started" || b63="$b63 [set-up (a2): the publication of the marker by the repeat run did not start]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ -f "$tp.shown" ] && [ ! -s "$PQ/ttyout" ] && sum20_last2 "The lead's token file (0600):" "$tp"; } || b63="$b63 [(a2) TERM after a REPEAT run published the MARKER (the token file was published by another run): want exit 143, the marker written, nothing shown, and the pair as the last two lines of stdout: rc=$rc marker=$([ -f "$tp.shown" ] && echo yes || echo no) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      # (a3) (IMM-462, ellis/cox) a REPEAT run that LOSES the marker race (another run published the marker first: rc 3) published NOTHING: a TERM right after the temporary marker is removed (the claim is back at 0) names no token file on stdout
      sum_machine; sum_fake_mv; sum_prep_home; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_HEALTH_CODE=503 -- --yes
      cat > "$PQ_PATHBIN/rm" <<'FRM63'
#!/bin/sh
case " $* " in *".shown."*) /bin/rm "$@"; rrc=$?; [ "${FAKE_RM_TERM_TMPMARK:-0}" != 1 ] || kill -TERM "$PPID"; exit "$rrc" ;; esac
exec /bin/rm "$@"
FRM63
      chmod 755 "$PQ_PATHBIN/rm"   # a fake rm that sends a TERM once the temporary marker is removed (inert otherwise)
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" FAKE_LN_APPEAR=1 FAKE_RM_TERM_TMPMARK=1 -- --yes; pq_fresh=1
      { [ "$rc" = 143 ] && [ ! -s "$PQ/ttyout" ] && ! grep -qxF -- "$tp" "$T/out"; } || b63="$b63 [(a3) a repeat run that lost the marker race and gets a TERM right after published NOTHING: want exit 143, nothing shown and NO token path on stdout: rc=$rc path lines=$(grep -cxF -- "$tp" "$T/out" || true) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      # (b) TERM right AFTER the token file was PUBLISHED by the mint (the drop of the container's copy stalls): the destination is known to the exit handler
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/rmcount" "$T/state/hang-rm"
      sum_launch FAKE_DOCKER_HANG=rm2 -- --yes
      sum_wait_for "$T/state/hang-rm" || b63="$b63 [set-up (b): the drop of the token copy did not stall]"
      kill -TERM "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      w=$(S20_ERR="$T/err" sum20 "$tp" "The lead's token file (0600):" "$tp"); [ -z "$w" ] || b63="$b63 [TERM after the token file was published:$w]"
      { [ "$rc" = 143 ] && [ -s "$tp" ] && [ ! -e "$tp.shown" ] && [ ! -s "$PQ/ttyout" ] && sum20_last2 "The lead's token file (0600):" "$tp"; } || b63="$b63 [TERM after the token file was published: want exit 143, the file there, no marker, nothing shown, the pair last: rc=$rc file=$([ -s "$tp" ] && echo yes || echo NO) out=$(wc -c < "$T/out" | tr -d ' ') err=$(tail -c 1800 "$T/err" | tr '\n' '|') log=$(grep -E '^(exec|curl|SUDO)' "$T/log" | tail -4 | tr '\n' '|' | cut -c1-260) state=$(ls "$T/state" | tr '\n' ' ') last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      # (c) the same for a REISSUE: the NEW file is the one named
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/rmcount" "$T/state/hang-rm"
      sum_launch FAKE_DOCKER_HANG=rm2 -- --reissue-token
      sum_wait_for "$T/state/hang-rm" || b63="$b63 [set-up (c): the drop of the reissue's token copy did not stall]"
      kill -TERM "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      if [ -n "$nf" ]; then
        w=$(S20_ERR="$T/err" sum20 "$nf" "The lead's token file (0600):" "$nf"); [ -z "$w" ] || b63="$b63 [TERM after a reissue published its file:$w]"
        { [ "$rc" = 143 ] && sum20_last2 "The lead's token file (0600):" "$nf" && [ ! -s "$PQ/ttyout" ]; } || b63="$b63 [TERM after a reissue published its file: want exit 143 and the NEW file's pair last, nothing shown: rc=$rc last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      else b63="$b63 [a reissue made no new token file]"; fi
      # (d) TERM while the project lookup stalls: the probe is ended by its own process id, its answer file is removed, the exit status is 143 and the file's pair ends the output
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/hang-lookup"
      sum_launch FAKE_DOCKER_HANG=lookup CORTEX_DOCKER_PROBE=40 -- --yes
      sum_wait_for "$T/state/hang-lookup" || b63="$b63 [set-up (d): the lookup did not stall]"
      t0=$(date +%s); kill -TERM "$ipid" 2>/dev/null || :
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?; t1=$(date +%s)   # (IMM-457, the maintainer / the maintainer ) PROMPTLY: the stalled fake sleeps 30.25 s; a lookup in a command substitution (the parent cannot see its probe) makes the parent wait it out before it handles the TERM
      sleep 1
      stray=0; for hp in $(cat "$pidfile" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done   # the stalled fake recorded its own process id
      { [ "$rc" = 143 ] && [ "$stray" = 0 ] && [ $((t1 - t0)) -lt 20 ] && ! ls "$T/h"/.cortex-lookup.* >/dev/null 2>&1 && sum20_last2 "The lead's token file (0600):" "$tp"; } || b63="$b63 [TERM while the project lookup stalls: want exit 143 PROMPTLY (the handler ends the probe by its own process id: under 20 s, the stall is 30 s), no stalled program left, no answer file, the pair last: rc=$rc took=$((t1 - t0)) s strays=$stray files=$(ls "$T/h" | grep -c 'cortex-lookup' || true)]"
      # (e) (the maintainer ) a stop BEFORE this run published anything makes ZERO token-path claims on stdout: a mint that fails (no file was written), and a repeat run that stops on a malformed marker (the token file is an older one, no marker was published by this run)
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_BOOTSTRAP_FAIL=1 -- --yes; pq_fresh=1
      { [ "$rc" = 7 ] && ! grep -qF -- "$tp" "$T/out" && [ ! -e "$tp" ]; } || b63="$b63 [a mint that fails: want exit 7, no token file and NO token path on stdout: rc=$rc]"
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      printf 'garbage\n' > "$tp.shown"; chmod 600 "$tp.shown"; : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 7 ] && ! grep -qF -- "$tp" "$T/out"; } || b63="$b63 [a repeat run that stops on a malformed marker before publishing anything: want exit 7 and NO token path on stdout: rc=$rc]"
      unset PQ_ERR
      # (f) a REPEAT run that publishes the marker of an EXISTING token (the first run had no terminal): a TERM right after that marker names the file (the credential may stay unseen: the reader needs the path), nothing is shown
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/no-such-terminal" -- --yes
      sum_fake_mv; rm -f "$PQ/hang-started" "$PQ/hang-release" "$pidfile"; : > "$PQ/ttyout"
      sum_launch FAKE_LN_HANG=1 -- --yes
      sum_wait_for "$PQ/hang-started" || b63="$b63 [set-up (f): the publication of the marker did not start]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ -f "$tp.shown" ] && [ ! -s "$PQ/ttyout" ] && sum20_last2 "The lead's token file (0600):" "$tp"; } || b63="$b63 [TERM after a repeat run published the marker of an existing token: want exit 143, the marker there, nothing shown, the pair last: rc=$rc marker=$([ -f "$tp.shown" ] && echo yes || echo no) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
    else b63="$b63 [the joined subject could not be built]"; fi
    if [ -z "$b63" ]; then ok "IT-M63  , , ,   (nothing published: no token path): a TERM right after the marker was published, right after the mint published the token file (a fresh run and a reissue) and while the project lookup stalls each end with exit 143 and the token file's pair as the last two lines of stdout, ONCE, nothing shown; the lookup's probe is ended by its own process id and its answer file removed"; else bad "IT-M63 signals at the publication boundaries" "$b63"; fi
  fi

  # ---- IT-M64 the maintainer, -04, -05, -07, -08: a project id that cannot be read fails closed (IT-M48); a reissue is MEASURED like a run's end; no default curl configuration; the mode in a label is measured; --no-start ends with a summary of skipped steps ---------------------------------------------------------------------------------------------------------------------------
  if pq_want IT-M64; then
    b64=""
    if joinpq a; then
      tp="$T/h/lead.token"
      # (a) --reissue-token is measured like a run's end: a new token that signs in 401, as a human, as a member, as a lead of ANOTHER project, a health route that answers 503 or a project id that cannot be read is exit 6, NOTHING is shown, no marker is written, the file's pair ends the output; a good reissue (the control) is exit 0 and shown once
      for rv in FAKE_WHOAMI_BADTOKEN=FAKE-TOKEN-2$TOKSUF FAKE_WHOAMI=401 FAKE_WHOAMI_KIND=human FAKE_WHOAMI_ROLE=member FAKE_WHOAMI_PROJECT=22222222-3333-4444-5555-666666666666 FAKE_HEALTH_CODE=503 FAKE_PROJECT_LOOKUP_FAIL=1 FAKE_PROJECT_ID= none; do
        sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
        : > "$PQ/ttyout"; rm -f "$T/h"/lead.token.[0-9]*Z; pq_fresh=0
        export PQ_ERR="$T/err"
        if [ "$rv" = none ]; then pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --reissue-token; else pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" "$rv" -- --reissue-token; fi
        unset PQ_ERR; pq_fresh=1
        nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
        if [ "$rv" = none ]; then
          { [ "$rc" = 0 ] && [ -n "$nf" ] && [ "$(grep -c . "$PQ/ttyout" || true)" -gt 0 ] && [ -f "$nf.shown" ]; } || b64="$b64 [a good reissue (the control): want exit 0, the credential shown once, its marker: rc=$rc]"
        else
          { [ "$rc" = 6 ] && [ -n "$nf" ] && [ ! -s "$PQ/ttyout" ] && [ ! -e "$nf.shown" ] && ! grep -q 'the new credential is shown once' "$T/out" && [ -z "$(S20_ERR="$T/err" sum20 "$nf" "   The lead's sign-in token is in this file (0600):" "$nf")" ]; } || b64="$b64 [a reissue whose new token is not the lead of this project ($rv): want exit 6, nothing shown, no marker, the new file's pair ONCE on stdout (the credential section of the summary): rc=$rc shown=$([ -s "$PQ/ttyout" ] && echo YES || echo no) $(S20_ERR="$T/err" sum20 "$nf" "   The lead's sign-in token is in this file (0600):" "$nf" | head -c 160)]"
          case $rv in FAKE_WHOAMI_BADTOKEN=*) grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED   (status 401)' "$T/out" || b64="$b64 [a reissue is measured with the NEW token alone: an older token file that still signs in must not make the sign-in line say 200 ok: $(grep -m1 'Sign-in' "$T/out" | cut -c1-90)]" ;; esac
        fi
      done
      # (b) the credential-bearing curl reads no default configuration (curl -q FIRST): a .curlrc with 'trace = FILE' would write the Authorization header to FILE. The fake curl MODELS that; the control proves it (a call without -q does write the trace)
      mkdir -p "$T/curlhome"; printf 'trace = %s\n' "$T/curl-trace" > "$T/curlhome/.curlrc"; rm -f "$T/curl-trace"
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" CURL_HOME="$T/curlhome" -- --yes
      tk=$(cat "$tp" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$tk" ] && { [ ! -e "$T/curl-trace" ] || ! grep -qF -- "$tk" "$T/curl-trace"; }; } || b64="$b64 [a .curlrc with a trace file must not receive the Authorization header (curl -q): rc=$rc trace=$([ -s "$T/curl-trace" ] && echo WRITTEN || echo none)]"
      printf 'header = "Authorization: Bearer %s"\n' CONTROL-TOKEN-0123456789 | CURL_HOME="$T/curlhome" FAKE_STATE="$T/state" FAKE_LOG="$T/log" "$T/bin-curl/curl" --silent -K - "http://127.0.0.1:8777/v2/whoami" > /dev/null 2>&1 || :
      grep -qF CONTROL-TOKEN-0123456789 "$T/curl-trace" 2>/dev/null || b64="$b64 [the control failed: the fake curl does not model a .curlrc trace without -q, so the check above could not fail]"
      # (c) a token file of mode 0400 (the repeat check accepts it): the labels say the MEASURED mode, never 0600
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      chmod 0400 "$tp"; : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && grep -qxF "   The lead's sign-in token is in this file (0400):" "$T/out" && ! grep -q 'this file (0600)' "$T/out"; } || b64="$b64 [a 0400 token file on a repeat run must be labelled (0400), never (0600): rc=$rc label=$(grep -F 'The lead' "$T/out" | grep -F 'token is in this file' | head -1 | cut -c1-90)]"
      # (d) --no-start ends with the steps reached and the four that were NOT run as 'skipped (--no-start)', never ok (SUM-2)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes --no-start
      { [ "$rc" = 0 ] && grep -q '^ What was done' "$T/out" && [ "$(grep -c '^   [5-8]\. .* skipped   (--no-start)$' "$T/out" || true)" = 4 ] && ! grep -qE '^   [5-8]\. .* ok' "$T/out" && grep -q 'nothing started' "$T/out" && [ ! -e "$tp" ]; } || b64="$b64 [--no-start: want the steps reached and steps 5 to 8 'skipped (--no-start)', never ok, no token file: rc=$rc skipped=$(grep -c 'skipped   (--no-start)' "$T/out" || true)]"
    else b64="$b64 [the joined subject could not be built]"; fi
    if [ -z "$b64" ]; then ok "IT-M64 mike MACSUM-MIKE-04, -05, -07, -08: a reissue is MEASURED like a run's end (a new token that signs in 401, as a human, as a member, as a lead of another project, a 503 health route and a project id that cannot be read are each exit 6 with nothing shown, no marker and the new file's pair last; a good reissue is shown once); the credential-bearing curl reads no default configuration (a .curlrc trace gets nothing; the control proves the fake models it); the mode in a label is the measured one (0400, never 0600); --no-start ends with steps 5 to 8 'skipped (--no-start)'"; else bad "IT-M64 reissue, curl -q, modes, --no-start" "$b64"; fi
  fi

  # ---- IT-M65 SPEC r4 ADDENDUM 2 (the maintainer ), SUM-21 and SUM-22: the summary reads on a real machine: wrap only between words with the value's indent, a fingerprint SHORTENED never split, no raw newline inside a value, the header names the system the reader knows ('macOS <version>, arm64, Docker Desktop <version>'), ONE summary (no block before it repeats its facts) ------------------------
  # sum_unwrap_check FILE: the summary block of FILE: every line at most 78 columns (the pair lines excepted: they are paths), ASCII only, and every CONTINUATION line (a line that begins with a blank and is neither a step, a test, a section nor a pair label) starts at the indent of the value it continues (the column after the '(' of the line before it, or of the header's system) and begins a whole word; prints what is wrong
  sum_wrapcheck() {
    LC_ALL=C awk -v tp="$2" '
      /^==============================================================================$/ { insum = 1; nrule++ }
      !insum { next }
      $0 == tp { next }
      /^[A-Za-z]/ && nrule < 3 { print "a line starts at column 1 inside the summary (a continuation line must be at the value indent): " substr($0, 1, 60) }   # (IMM-465) between the first and the closing rule every line is indented or a rule
      { if (length($0) > 78) print "over 78 columns: " substr($0, 1, 60) }
      /[^ -~]/ { print "non-ASCII: " substr($0, 1, 40) }
      /^   [0-9]\. / || /^   (Health|Containers|Sign-in)/ || /^ [A-Z]/ || /^=/ || /^$/ || /^[A-Za-z]/ || /^   (The lead|The next|The file|--reissue)/ { base = index($0, "("); if (base == 0) base = 0; prevbase = base; cont = 0; next }
      /^ +[^ ]/ { match($0, /^ +/); ind = RLENGTH; if (prevbase > 0 && ind != prevbase) print "a continuation line is not at the value indent (" ind " vs " prevbase "): " substr($0, 1, 60) }
    ' "$1"
  }
  if pq_want IT-M65; then
    b65=""
    if joinpq a; then
      fpr=$(sed -n "s/^CORTEX_ANCHOR_FPR='\\(.*\\)'\$/\\1/p" "$e25/j-a/install.sh" | head -1)
      tp="$T/h/lead.token"
      # SUM-22 the header: the system from the machine, exactly the three parts (macOS version, architecture, Docker Desktop version), nothing else on it
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_SW_VERS=14.5 FAKE_ARCH=arm64 FAKE_DD_VERSION=4.31.0 -- --yes
      hdr=$(sed -n '/ is installed and running/,/^==============================================================================$/p' "$T/out" | sed '$d' | sed 's/^ Cortex [^ ]* is installed and running   //; s/^ \{20,\}//' | tr '\n' ' ' | sed 's/ *$//')
      { [ "$rc" = 0 ] && [ "$hdr" = "macOS 14.5, arm64, Docker Desktop 4.31.0" ] && grep -qxF ' Cortex 0.2.2 is installed and running   macOS 14.5, arm64,' "$T/out"; } || b65="$b65 [SUM-22 the header must name the system exactly 'macOS 14.5, arm64, Docker Desktop 4.31.0' (wrapped AFTER a comma at the value's indent, 41 columns): rc=$rc header='$hdr']"
      # SUM-21 long values: a long system and Docker Desktop version (the header and step 1 wrap between words; nothing is cut or lost), the fingerprint shortened to SHA256: + 4 +... + 2 (the full one is nowhere in stdout), no raw newline inside a value
      lv="15.1 alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma tau"; dv="4.99.0 (build one two three four five six seven eight nine ten eleven twelve)"
      sum_machine; : > "$PQ/ttyout"; printf '%s\n' "$lv" > "$PQ/fake-sw-vers"; printf '%s\n' "$dv" > "$PQ/fake-dd-version"; sum_run a "$PQ/ttyout" -- --yes; rm -f "$PQ/fake-sw-vers" "$PQ/fake-dd-version"
      w=$(sum_wrapcheck "$T/out" "$tp"); [ -z "$w" ] || b65="$b65 [SUM-21 a long system: $(printf '%s' "$w" | head -2 | tr '\n' '|')]"
      hdr=$(sed -n '/ is installed and running/,/^==============================================================================$/p' "$T/out" | sed '$d' | sed 's/^ Cortex [^ ]* is installed and running   //; s/^ \{20,\}//' | tr '\n' ' ' | sed 's/ *$//')
      want="macOS $lv, arm64, Docker Desktop $dv"
      [ "$hdr" = "$want" ] || b65="$b65 [SUM-21 the header, unwrapped, must be the whole system string with no word split: got '$(printf '%.100s' "$hdr")']"
      { [ -n "$fpr" ] && ! grep -qF -- "$fpr" "$T/out" && grep -q "signed by SHA256:$(printf '%.4s' "${fpr#SHA256:}")\\.\\.\\.${fpr#"${fpr%??}"}" "$T/out"; } || b65="$b65 [SUM-21 the signer's fingerprint must be shortened to SHA256: + 4 + ... + 2 and the full one must not be printed (fpr=$(printf '%.20s' "$fpr")): $(grep -m1 'Release fetched' "$T/out" | cut -c1-90)]"
      # rule 2: ONE word that cannot fit is shortened (its head, '...', its last 2 characters), never split
      lw=4.99.0-the-very-long-build-name-of-a-docker-desktop-release
      sum_machine; : > "$PQ/ttyout"; printf '%s\n' "$lw" > "$PQ/fake-dd-version"; sum_run a "$PQ/ttyout" -- --yes; rm -f "$PQ/fake-dd-version"
      w=$(sum_wrapcheck "$T/out" "$tp"); [ -z "$w" ] || b65="$b65 [rule 2 a long word: $(printf '%s' "$w" | head -2 | tr '\n' '|')]"
      { ! grep -qF -- "$lw" "$T/out" && grep -q 'Docker Desktop 4\.99\.0-the-very-\.\.\.$' "$T/out"; } || b65="$b65 [rule 2 (W1-300c item 12) a word of the header that cannot fit must be its first 16 characters and '...', never split or printed whole: $(grep -m1 -F '4.99.0-the' "$T/out" | cut -c1-90)]"
      # rule 3: a newline inside a value is joined with ', ' (a Docker Desktop version that answers on two lines)
      sum_machine; : > "$PQ/ttyout"; printf '4.99.0\nbeta\n' > "$PQ/fake-dd-version"; sum_run a "$PQ/ttyout" FAKE_SW_VERS=15.1 -- --yes; rm -f "$PQ/fake-dd-version"
      hdr=$(sed -n '/ is installed and running/,/^==============================================================================$/p' "$T/out" | sed '$d' | sed 's/^ Cortex [^ ]* is installed and running   //; s/^ \{20,\}//' | tr '\n' ' ' | sed 's/ *$//')
      [ "$hdr" = "macOS 15.1, arm64, Docker Desktop 4.99.0, beta" ] || b65="$b65 [rule 3 a newline inside a value must be joined with ', ': got '$hdr']"
      grep -q '^   Health (/v2/health/ready) \.* 200 ok   (http://127.0.0.1:8777)$' "$T/out" || b65="$b65 [the health line must carry the endpoint (the old closing line's fact): $(grep -m1 'Health' "$T/out" | cut -c1-90)]"
      # ONE summary (rule 5): nothing before the summary repeats its facts (no 'install: done', no endpoint line, no 'already installed' line, no token line)
      pre=$(sed '/^==============================================================================$/,$d' "$T/out")
      printf '%s\n' "$pre" | grep -qE '^install: (done|already installed|the lead.s token file \(mode)|Server http' && b65="$b65 [rule 5 one summary: a line before the summary repeats its facts: $(printf '%s\n' "$pre" | grep -E '^install: (done|already installed|the lead.s token file \(mode)' | head -1 | cut -c1-80)]"
      # a bare Mac that installs everything: step 2 lists what was installed ('installed: Homebrew,...') joined with ', ' on ONE logical line, wrapped between words, no raw newline inside
      pq_reset y; pqrun a -- --yes   # (IT-M33's bare Mac: Homebrew, the formulae and Docker Desktop are installed by the REAL prerequisite step against the fakes)
      if [ "$rc" = 0 ]; then
        w=$(sum_wrapcheck "$T/out" "$tp"); [ -z "$w" ] || b65="$b65 [SUM-21 a bare Mac (many installed packages): $(printf '%s' "$w" | head -2 | tr '\n' '|')]"
        grep -q '^   2\. Prerequisites .* ok   (installed: ' "$T/out" || grep -q 'installed: ' "$T/out" || b65="$b65 [the bare Mac's step 2 does not list what was installed]"
      fi
    else b65="$b65 [the joined subject could not be built]"; fi
    if [ -z "$b65" ]; then ok "IT-M65 SPEC r4 addendum 2 (SUM-21, SUM-22): the header is exactly 'macOS <version>, arm64, Docker Desktop <version>' (a fake sw_vers, uname and defaults); a long system and Docker Desktop version wrap between words with the system's indent and nothing is cut, split or lost; every summary line is at most 78 columns and ASCII (the pair lines excepted); the signer's fingerprint is shortened to SHA256: + 4 + ... + 2 and the full one is not printed; nothing before the summary repeats its facts"; else bad "IT-M65 the summary reads well" "$b65"; fi
  fi

  # ---- IT-M66 SPEC r4 ADDENDUM 2 / (SUM-7): a second run on an install whose prerequisite step is REAL and already done: every step 'ok (already done)' (backups 'not scheduled' on the Mac), no FAILED, header 'installed and running', exit 0, nothing before the summary --------------------------------------------------------------------------------------------------------------
  if pq_want IT-M66; then
    b66=""
    if joinpq a; then
      pq_reset y; pqrun a -- --yes
      [ "$rc" = 0 ] || b66="$b66 [set-up: the first run on the bare Mac did not end well: rc=$rc: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && grep -q ' is installed and running' "$T/out" && ! grep -qE 'FAILED|NOT working' "$T/out"; } || b66="$b66 [SUM-7 the second run: want exit 0, 'installed and running', no FAILED: rc=$rc]"
      for sn in 1 2 3 4 5 6 7; do grep -q "^   $sn\\. .* ok (already done)" "$T/out" || b66="$b66 [SUM-7 step $sn of the second run must say 'ok (already done)': $(grep -m1 "^   $sn\\. " "$T/out" | cut -c1-90)]"; done
      grep -qE '^   8\. Backups .* (ok \(already done\)|not scheduled)' "$T/out" || b66="$b66 [SUM-7 step 8 of the second run: $(grep -m1 '^   8\. ' "$T/out" | cut -c1-90)]"
      pre=$(sed '/^==============================================================================$/,$d' "$T/out")
      [ -z "$pre" ] || b66="$b66 [one summary: something is printed before the summary of a second run: $(printf '%s' "$pre" | head -1 | cut -c1-80)]"
    else b66="$b66 [the joined subject could not be built]"; fi
    if [ -z "$b66" ]; then ok "IT-M66 SPEC r4 addendum 2 / W1-298 (SUM-7): a second run on an install made through the REAL prerequisite step of a bare Mac: exit 0, 'installed and running', every step 'ok (already done)' (backups 'not scheduled' on the Mac), no FAILED, nothing before the summary"; else bad "IT-M66 a second run" "$b66"; fi
  fi

  # ---- IT-M67 the maintainer on the Mac: the MINT RESERVATION and the no-replace publication. One mint at a time for a lead (mkdir, 0700, a record of pid, start time and host); a contender stops BEFORE any bootstrap naming no token path; a stale reservation fails closed (never deleted or stolen) naming the DIRECTORY; the reservation is released on every end; the publication never replaces a file; the stop pair names only the file this run published (by its inode) --------------------------------------------------------------------
  if pq_want IT-M67; then
    b67=""
    if joinpq a; then
      tp="$T/h/lead.token"; res="$T/acct/.cortex-mint.reservation"; pidfile="$PQ/hang-pids"
      # (a) the race: run A (a reissue) holds the reservation, stalled in its bootstrap; run B (the same reissue) must STOP before any bootstrap: exit 7, one problem, no token path on stdout or in its message, exactly ONE bootstrap call; then A is released and ends well: its file is intact and the only new file, the reservation is gone
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"; : > "$PQ/ttyout"
      rm -f "$T/mkdir.log"; cat > "$PQ_PATHBIN/mkdir" <<'FMK67'
#!/bin/sh
case " $* " in *".cortex-mint.reservation"*) [ -z "${FAKE_MKDIR_LOG:-}" ] || printf 'mkdir %s\n' "$*" >> "$FAKE_MKDIR_LOG" ;; esac
exec /bin/mkdir "$@"
FMK67
      chmod 755 "$PQ_PATHBIN/mkdir"   # (IMM-481) a fake mkdir that LOGS the reservation's call (inert otherwise)
      SL_OUT="$T/out-a" SL_ERR="$T/err-a" sum_launch FAKE_MKDIR_LOG="$T/mkdir.log" FAKE_DOCKER_HANG=bootstrap -- --reissue-token; ipid_a=$ipid
      sum_wait_for "$T/state/hang-bootstrap" || b67="$b67 [set-up (a): run A did not reach its bootstrap]"
      c0=$(grep -c 'cortex-server bootstrap' "$T/log" || true)   # A's own call is counted: B must add none
      [ -d "$res" ] || b67="$b67 [run A holds no reservation directory ($res)]"
      { [ "$(ls -ld "$res" | cut -c1-10)" = "drwx------" ] && [ -s "$res/owner" ] && grep -q '^pid=[0-9]' "$res/owner" && grep -q '^started=20' "$res/owner" && grep -q '^host=' "$res/owner"; } || b67="$b67 [the reservation must be a 0700 directory holding a record of pid, start time and host: $(ls -ld "$res" | cut -c1-10) $(tr '\n' ' ' < "$res/owner" 2>/dev/null | cut -c1-80)]"
      # STATIC PIN (not a kill of a behavioural fault; the maintainer ): the whole run is under umask 077, so a bare mkdir would also give 0700; the installer's EXPLICIT request for the mode is pinned by the call log of the fake mkdir. The behavioural kill of an open reservation is the mode check above (IMM-481 is the mutant that makes it 0755)
      grep -qE '^mkdir -m 700 .*\.cortex-mint\.reservation$' "$T/mkdir.log" 2>/dev/null || b67="$b67 [the reservation directory must be made with an explicit mode 700 (mkdir -m 700): the fake mkdir saw: $(tr '\n' '|' < "$T/mkdir.log" 2>/dev/null | cut -c1-120)]"
      SL_OUT="$T/out-b" SL_ERR="$T/err-b" sum_launch -- --reissue-token; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      c1=$(grep -c 'cortex-server bootstrap' "$T/log" || true)
      { [ "$rc" = 7 ] && [ "$c1" = "$c0" ] && grep -q 'another install or token reissue of this account is running' "$T/err-b" && ! grep -qF -- "$tp" "$T/out-b" && ! grep -qF -- "$tp" "$T/err-b" && [ ! -s "$T/out-b" ]; } || b67="$b67 [the contender B must stop BEFORE any bootstrap with ONE problem and no token path: rc=$rc bootstraps before=$c0 after=$c1 err=$(head -c 160 "$T/err-b" | tr '\\n' '|')]"
      : > "$T/state/bootstrap-release"; wait "$ipid_a" 2>/dev/null && rc=0 || rc=$?
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      { [ "$rc" = 0 ] && [ -n "$nf" ] && [ -s "$nf" ] && [ "$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | wc -l | tr -d ' ')" = 1 ] && [ ! -d "$res" ]; } || b67="$b67 [the winner A must end well with its file intact and the only new file, and the reservation released: rc=$rc files=$(ls "$T/h" | tr '\\n' ' ')]"
      # (a2) the same-second collision of two reissues (a fake date fixes the time stamp): the second stops with ONE problem that names no token path, and the first file is intact
      printf '#!/bin/sh\ncase "$*" in *%%Y%%m%%dT%%H%%M%%SZ*) echo 20261115T120000Z ;; *) exec /bin/date "$@" ;; esac\n' > "$PQ_PATHBIN/date"; chmod 755 "$PQ_PATHBIN/date"; rm -f "$T/h"/lead.token.[0-9]*Z
      export PQ_ERR="$T/err"; : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --reissue-token; rc1=$rc; first=$(cat "$T/h/lead.token.20261115T120000Z" 2>/dev/null || :)
      sum_run a "$PQ/ttyout" -- --reissue-token; pq_fresh=1; unset PQ_ERR
      { [ "$rc1" = 0 ] && [ -n "$first" ] && [ "$rc" = 7 ] && [ "$(cat "$T/h/lead.token.20261115T120000Z")" = "$first" ] && ! grep -qF -- "$tp" "$T/out" && ! grep -qF -- "$tp" "$T/err" && [ "$(grep -c '^problem: ' "$T/err" || true)" = 1 ]; } || b67="$b67 [two reissues in the same second: the second must stop (exit 7, ONE problem, no token path) and the first file stay intact: rc1=$rc1 rc=$rc]"
      rm -f "$PQ_PATHBIN/date" "$T/h"/lead.token.20261115T120000Z "$T/h"/lead.token.20261115T120000Z.shown
      # (b) a STALE reservation (its owner killed): fail closed, nothing deleted, the record named, the DIRECTORY named (not a token path), no bootstrap
      { mkdir -m 700 "$res" 2>/dev/null || :; }; printf 'pid=1\\nstarted=2026-11-15T00:00:00Z\\nhost=elsewhere\\n' > "$res/owner"; c0=$(grep -c 'cortex-server bootstrap' "$T/log" || true)
      SL_OUT="$T/out-s" SL_ERR="$T/err-s" sum_launch -- --reissue-token; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      c1=$(grep -c 'cortex-server bootstrap' "$T/log" || true)
      { [ "$rc" = 7 ] && [ "$c1" = "$c0" ] && [ -d "$res" ] && [ -f "$res/owner" ] && grep -qF "$res" "$T/err-s" && grep -qF 'host=elsewhere' "$T/err-s" && ! grep -qF -- "$tp" "$T/out-s"; } || b67="$b67 [a stale reservation must fail closed: nothing deleted, the directory and its record named, no bootstrap: rc=$rc dir=$([ -d "$res" ] && echo kept || echo GONE)]"
      rm -f "$res/owner"; rmdir "$res" 2>/dev/null || :
      # (c) the reservation is released on a trapped TERM: A stalls in its bootstrap holding the reservation; a TERM ends it (143) and the directory is gone
      rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"; : > "$PQ/ttyout"
      SL_OUT="$T/out-a" SL_ERR="$T/err-a" sum_launch FAKE_DOCKER_HANG=bootstrap -- --reissue-token
      sum_wait_for "$T/state/hang-bootstrap" || b67="$b67 [set-up (c): run A did not reach its bootstrap]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$T/state/bootstrap-release"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ ! -d "$res" ]; } || b67="$b67 [a TERM during the mint must release the reservation: rc=$rc dir=$([ -d "$res" ] && echo STILL-THERE || echo released)]"
      # (d) no replace: another run's file appears at the destination just before the link: the real link refuses, exit 7, the decoy is untouched, no partial and no container copy left, no token path on stdout
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$T/h"/lead.token.[0-9]*Z; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_PUB_DECOY=1 -- --reissue-token; pq_fresh=1; unset PQ_ERR
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      { [ "$rc" = 7 ] && [ -n "$nf" ] && [ "$(cat "$nf")" = DECOY ] && ! ls "$T/h"/*.part.* >/dev/null 2>&1 && [ ! -e "$T/state/bootstrap.token" ] && ! grep -qF -- "$tp" "$T/out" && [ ! -d "$res" ] && [ ! -s "$PQ/ttyout" ]; } || b67="$b67 [a file that appears at the destination must never be replaced: want exit 7, the decoy intact, no partial, no container copy, no token path on stdout, the reservation released: rc=$rc decoy=$( { [ -n "$nf" ] && cat "$nf" | head -c 20; } || :)]"
      # (e) the stop pair is bound to the inode of the file this run PUBLISHED: after the publication the file is replaced by a decoy (another inode), a TERM then ends the run: the pair must NOT be printed
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$T/h"/lead.token.[0-9]*Z "$pidfile" "$T/state/rmcount" "$T/state/hang-rm"; : > "$PQ/ttyout"
      sum_launch FAKE_DOCKER_HANG=rm2 -- --reissue-token
      sum_wait_for "$T/state/hang-rm" || b67="$b67 [set-up (e): the drop of the reissue's token copy did not stall]"
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      if [ -n "$nf" ]; then
        rm -f "$nf"; printf 'DECOY\\n' > "$nf"; chmod 600 "$nf"
        kill -TERM "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        { [ "$rc" = 143 ] && ! grep -qF -- "$nf" "$T/out"; } || b67="$b67 [a decoy at the published name (another inode) must not be claimed by the stop pair: rc=$rc]"
      else b67="$b67 [set-up (e): the reissue published no file]"; fi
    else b67="$b67 [the joined subject could not be built]"; fi
    if [ -z "$b67" ]; then ok "IT-M67   on the Mac: a mint is serialised per lead by a RESERVATION directory (mkdir, 0700, a record): a contender stops BEFORE any bootstrap with one problem and no token path, exactly one bootstrap runs, the winner's file is intact and the only new one; a stale reservation fails closed (never deleted, the directory and its record named); a TERM releases it; the publication is a no-replace link (a file that appears at the destination is never replaced, no partial or container copy is left); the stop pair names only the file this run published, by its inode"; else bad "IT-M67 the mint reservation" "$b67"; fi
  fi
  # ============================================================================================================================================================================================
  # F3 (the Mac line's last head): the maintainer, on the maintainer's Mac whole sweep (). Summary lane only. NOT RUN ON A MAC.
  # ============================================================================================================================================================================================
  # sum_fake_rm: the fake 'rm' of the cells, ahead of the real one on the installer's PATH: with FAKE_RM_STAGE=1 it refuses the removal of a token STAGE (a name holding '.part.') and nothing else
  sum_fake_rm() {
    cat > "$PQ_PATHBIN/rm" <<'FRM'
#!/bin/sh
if [ "${FAKE_RM_STAGE:-0}" = 1 ]; then case " $* " in *".part."*) echo "fake rm: refused" >&2; exit 1 ;; esac; fi
if [ -n "${FAKE_REL_SIG:-}" ]; then case " $* " in *".released."*"/owner"*) /bin/rm "$@"; rrc=$?; kill -"$FAKE_REL_SIG" "$PPID"; exit "$rrc" ;; esac; fi   # (W1-304a) the reservation's record is removed, THEN a signal arrives (before the rmdir)
exec /bin/rm "$@"
FRM
    chmod 755 "$PQ_PATHBIN/rm"
  }
  # sum_fake_mkdir: the fake 'mkdir' of the cells: it acts only on the mint reservation (a name holding '.cortex-mint.reservation'). FAKE_MKDIR_TERM=after: the directory is made, then the installer (the parent) gets a TERM AT ONCE (the boundary between the mkdir and what records it); FAKE_MKDIR_TERM=refused: a mkdir of a reservation that EXISTS is refused and the installer gets a TERM at once
  sum_fake_mkdir() {
    cat > "$PQ_PATHBIN/mkdir" <<'FMK'
#!/bin/sh
case " $* " in *".cortex-mint.reservation"*)
  case ${FAKE_MKDIR_TERM:-} in
    after) /bin/mkdir "$@" || exit 1; kill -TERM "$PPID"; exit 0 ;;
    refused) /bin/mkdir "$@" 2>/dev/null && exit 0; kill -TERM "$PPID"; exit 1 ;;
  esac ;;
esac
exec /bin/mkdir "$@"
FMK
    chmod 755 "$PQ_PATHBIN/mkdir"
  }
  # sum_fake_awk: the fake 'awk' of the cells: with FAKE_AWK_FAIL=1 the awk that reads the module list of cortex.toml (its program holds 'in_mod') fails, and the installer's own command substitution ends the run by ERREXIT: no statement of the installer runs before its EXIT trap
  sum_fake_awk() {
    sfa_real=$(PATH=/usr/bin:/bin command -v awk)
    cat > "$PQ_PATHBIN/awk" <<FAWK
#!/bin/sh
case " \$* " in *in_mod*) [ "\${FAKE_AWK_FAIL:-0}" != 1 ] || exit 1 ;; esac
exec $sfa_real "\$@"
FAWK
    chmod 755 "$PQ_PATHBIN/awk"
  }
  # ---- IT-M70 the maintainer, (items 2, 4, 5, 9), the mint reservation is per ACCOUNT, at the account's home from the directory service (never $HOME, never the install home); a contender of ANOTHER lead in ANOTHER home refuses before any bootstrap; it is held until AFTER the credential section and the pair, and released LAST on a trapped exit (after the server's copy is removed); a stage that cannot be removed after the publication ends with its own words and exit 9 -------------------------------------------------
  if pq_want IT-M70; then
    b70=""
    if joinpq a; then
      res="$T/acct/.cortex-mint.reservation"; tp="$T/h/lead.token"; pidfile="$PQ/hang-pids"
      # (a) the place: run A stalls in its bootstrap holding the reservation; HOME is somewhere else on purpose
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"; mkdir -p "$T/otherhome"
      SL_OUT="$T/out-a" SL_ERR="$T/err-a" sum_launch HOME="$T/otherhome" FAKE_DOCKER_HANG=bootstrap -- --yes; ipid_a=$ipid
      sum_wait_for "$T/state/hang-bootstrap" || b70="$b70 [set-up (a): run A did not reach its bootstrap]"
      { [ -d "$res" ] && [ "$(ls -ld "$res" | cut -c1-10)" = "drwx------" ] && grep -q '^pid=[0-9]' "$res/owner" && grep -q '^started=20' "$res/owner" && grep -q '^host=' "$res/owner" && grep -qF "home=$T/h" "$res/owner"; } || b70="$b70 [(a) the reservation must be a 0700 directory at the ACCOUNT's home ($res) with a record of pid, start time, host and the install home: $(ls -ld "$res" 2>&1 | cut -c1-60)]"
      { ! ls -d "$T"/h/.cortex-mint* >/dev/null 2>&1 && ! ls -d "$T"/otherhome/.cortex-mint* >/dev/null 2>&1; } || b70="$b70 [(a) a reservation was made in the install home or in \$HOME: the place is the ACCOUNT's home, fixed]"
      # (b) a contender of ANOTHER lead in ANOTHER home (a different install altogether): refused BEFORE any bootstrap, no token path on stdout, the reservation named
      c0=$(grep -c 'cortex-server bootstrap' "$T/log" || true)
      mkdir -p "$T/h2"; chmod 700 "$T/h2"; printf '[modules]\nenabled = ["records"]\n' > "$T/h2/cortex.toml"
      SL_OUT="$T/out-b" SL_ERR="$T/err-b" sum_launch -- --yes --lead other --home "$T/h2"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      c1=$(grep -c 'cortex-server bootstrap' "$T/log" || true)
      { [ "$rc" = 7 ] && [ "$c1" = "$c0" ] && grep -q 'another install or token reissue of this account is running' "$T/err-b" && grep -qF "$res" "$T/err-b" && ! grep -qF -- ".token" "$T/out-b" && ! ls "$T/h2"/other.token* >/dev/null 2>&1; } || b70="$b70 [(b) a contender of ANOTHER lead in ANOTHER home must stop BEFORE any bootstrap (the reservation is per ACCOUNT): rc=$rc bootstraps $c0 -> $c1 problems=$(grep -E '^(problem|fix):' "$T/err-b" | head -2 | tr '\n' '|' | cut -c1-300)]"
      { [ -d "$res" ] && grep -q "^pid=$ipid_a\$" "$res/owner"; } || b70="$b70 [(b) the contender's refusal must leave the reservation of run A (pid $ipid_a) as it was]"
      : > "$T/state/bootstrap-release"; wait "$ipid_a" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 0 ] && [ ! -d "$res" ] && [ -s "$tp" ]; } || b70="$b70 [(a) run A must end well and release the reservation: rc=$rc dir=$([ -d "$res" ] && echo STILL-THERE || echo released)]"
      # (c) held until AFTER the credential section was shown and the pair printed (the hook runs between the pair's bytes and its done-state)
      sum_machine; : > "$PQ/ttyout"; rm -f "$PQ/hook.rec" "$T/state/rm.res"
      printf '%s\n' "{ if [ -d '$res' ]; then echo held; else echo free; fi; if [ -s '$PQ/ttyout' ]; then echo shown; else echo unshown; fi; grep -cF -- '$tp' '$T/out' || :; } > '$PQ/hook.rec'" > "$PQ/pair-hook.cmd"
      sum_run a "$PQ/ttyout" FAKE_RES_PROBE="$res" -- --yes
      rm -f "$PQ/pair-hook.cmd"
      { [ "$rc" = 0 ] && [ "$(sed -n 1p "$PQ/hook.rec" 2>/dev/null)" = held ] && [ "$(sed -n 2p "$PQ/hook.rec" 2>/dev/null)" = shown ] && [ "$(sed -n 3p "$PQ/hook.rec" 2>/dev/null)" = 1 ] && [ ! -d "$res" ]; } || b70="$b70 [(c) at the moment the pair was printed the reservation must be HELD, the credential already on the terminal, the path already on stdout once; then released: rc=$rc hook=$(tr '\n' ' ' < "$PQ/hook.rec" 2>/dev/null || :) dir=$([ -d "$res" ] && echo STILL-THERE || echo released)]"
      { [ -s "$T/state/rm.res" ] && ! grep -qx free "$T/state/rm.res"; } || b70="$b70 [(c) the server's copy of the token must be removed while the reservation is still held: $(tr '\n' ' ' < "$T/state/rm.res" 2>/dev/null || :)]"
      # (d) a trapped TERM during the mint: the owned cleanups (the server's copy) run BEFORE the reservation is released, the exit is 143, the reservation is gone
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release" "$T/state/rm.res"
      SL_OUT="$T/out-a" SL_ERR="$T/err-a" sum_launch FAKE_RES_PROBE="$res" FAKE_DOCKER_HANG=bootstrap -- --yes
      sum_wait_for "$T/state/hang-bootstrap" || b70="$b70 [set-up (d): run A did not reach its bootstrap]"
      n0=$(wc -l < "$T/state/rm.res" | tr -d ' ')   # the pre-clean before the bootstrap is already counted: the cleanup of the TERM must add one
      kill -TERM "$ipid" 2>/dev/null || :; : > "$T/state/bootstrap-release"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      n1=$(wc -l < "$T/state/rm.res" | tr -d ' ')
      { [ "$rc" = 143 ] && [ ! -d "$res" ] && [ "$n1" -gt "$n0" ] && [ "$(tail -1 "$T/state/rm.res")" = held ] && ! ls "$T"/h/*.part.* >/dev/null 2>&1; } || b70="$b70 [(d) a TERM during the mint: exit 143, the stage file gone, and the removal of the server's copy must run while the reservation is still HELD (it is released LAST): rc=$rc dir=$([ -d "$res" ] && echo STILL-THERE || echo released) removals=$n0 -> $n1 $(tr '\n' ' ' < "$T/state/rm.res" 2>/dev/null || :)]"
      # (e) /: the token was PUBLISHED but its stage cannot be removed: exit 9 (not the exit of 'no file was made'), the ONE pair, the stage named in WORDS with the actual pid, nothing retried, the server's copy cleaned, the reservation released
      sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_RM_STAGE=1 -- --yes; pq_fresh=1; unset PQ_ERR
      sp=$(ls "$T/h"/lead.token.part.* 2>/dev/null | sed -n 1p | sed 's/.*\.part\.//')
      { [ "$rc" = 9 ] && [ -s "$tp" ] && [ "$(ls "$T/h"/lead.token.part.* 2>/dev/null | wc -l | tr -d ' ')" = 1 ] && case $sp in ""|*[!0-9]*) false ;; *) true ;; esac; } || b70="$b70 [(e) a stage that cannot be removed after the publication: want exit 9, the published token there and exactly ONE leftover named lead.token.part.<pid>: rc=$rc stage=$(ls "$T/h" | grep -c part || true) pid='$sp']"
      w=$(S20_ERR="$T/err" sum20 "$tp" "The lead's token file (0600):" "$tp"); [ -z "$w" ] || b70="$b70 [(e) the ONE pair for the published token, no second path:$w]"
      { grep -qF "it is the file named below with .part.$sp added to its name" "$T/err" && grep -qF 'remove ONLY that file, by hand, after checking that no installer is running' "$T/err" && ! grep -qF -- "$tp.part" "$T/out" && ! grep -qF -- "$tp.part" "$T/err"; } || b70="$b70 [(e) the stage is described in WORDS with the actual pid ($sp), never as a second path: $(grep -m1 'leftover' "$T/err" | cut -c1-200)]"
      { [ ! -e "$T/state/bootstrap.token" ] && [ ! -d "$res" ] && cmp -s "$tp" "$T/h/lead.token.part.$sp"; } || b70="$b70 [(e) the server's copy is cleaned, the reservation released, and the stage is left as it was (the same bytes as the published token): copy=$([ -e "$T/state/bootstrap.token" ] && echo LEFT || echo gone) dir=$([ -d "$res" ] && echo STILL-THERE || echo released)]"
      # (f) the account's home must be a real directory of yours: a LINK or a missing directory stops the mint BEFORE any bootstrap (exit 7, no token path, the reservation made nowhere)
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -rf "$T/acct" "$T/acct-real"; mkdir -p "$T/acct-real"; ln -s "$T/acct-real" "$T/acct"
      export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && ! grep -q 'cortex-server bootstrap' "$T/log" && grep -q "the account's home directory could not be found or is not yours" "$T/err" && ! ls -d "$T"/acct-real/.cortex-mint* >/dev/null 2>&1 && ! grep -qF -- "$tp" "$T/out"; } || b70="$b70 [(f) an account home that is a link must stop the mint before any bootstrap: rc=$rc]"
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -rf "$T/acct"
      export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && ! grep -q 'cortex-server bootstrap' "$T/log" && grep -q "the account's home directory could not be found or is not yours" "$T/err"; } || b70="$b70 [(f) an account home that does not exist must stop the mint before any bootstrap: rc=$rc]"
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -rf "$T/acct"; : > "$T/acct"
      export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && ! grep -q 'cortex-server bootstrap' "$T/log" && grep -q "the account's home directory could not be found or is not yours" "$T/err"; } || b70="$b70 [(f) an account home that is a regular file must stop the mint before any bootstrap: rc=$rc]"
      # (g) a TERM right after the reservation's mkdir (before anything else of the run records it): the reservation is released all the same (it is CLAIMED before the mkdir), exit 143, no bootstrap
      sum_machine; sum_fake_mkdir; sum_prep_home; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_MKDIR_TERM=after -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 143 ] && [ ! -d "$res" ] && ! grep -q 'cortex-server bootstrap' "$T/log"; } || b70="$b70 [(g) a TERM right after the reservation's mkdir must still release it (exit 143, no bootstrap): rc=$rc dir=$([ -d "$res" ] && echo LEFT-BEHIND || echo released)]"
      # (h) a contender whose mkdir is REFUSED and which then gets a TERM (before it clears its claim) must never remove the reservation of the run that holds it (the release checks the record's pid)
      sum_machine; sum_fake_mkdir; sum_prep_home; : > "$PQ/ttyout"; rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"
      SL_OUT="$T/out-a" SL_ERR="$T/err-a" sum_launch FAKE_DOCKER_HANG=bootstrap -- --yes; ipid_a=$ipid
      sum_wait_for "$T/state/hang-bootstrap" || b70="$b70 [set-up (h): run A did not reach its bootstrap]"
      mkdir -p "$T/h2"; chmod 700 "$T/h2"; printf '[modules]\nenabled = ["records"]\n' > "$T/h2/cortex.toml"
      SL_OUT="$T/out-b" SL_ERR="$T/err-b" sum_launch FAKE_MKDIR_TERM=refused -- --yes --lead other --home "$T/h2"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ -d "$res" ] && grep -q "^pid=$ipid_a\$" "$res/owner"; } || b70="$b70 [(h) a contender that is refused and then gets a TERM must leave the reservation of the run that holds it: rc=$rc dir=$([ -d "$res" ] && echo kept || echo REMOVED)]"
      : > "$T/state/bootstrap-release"; wait "$ipid_a" 2>/dev/null || :
    else b70="$b70 [the joined subject could not be built]"; fi
    if [ -z "$b70" ]; then ok "IT-M70  : the mint reservation is per ACCOUNT at the account's home (not \$HOME, not the install home; a contender of another lead in another home refuses before any bootstrap); it is held until after the credential section and the pair, and a trapped TERM removes the server's copy BEFORE the release (exit 143); a stage that cannot be removed after the publication ends with exit 9, the ONE pair, the stage named in words with its pid, nothing retried; the account's home must be a real directory of yours; a TERM right after the mkdir still releases it and a refused contender that gets a TERM never removes the holder's reservation"; else bad "IT-M70 the mint reservation (per account, held through the pair, released last) and the stage left" "$b70"; fi
  fi
  # ---- IT-M71 the maintainer item 6: the pair and its done-state are ONE transition for a deferred signal: a TERM that arrives exactly between the pair's bytes and its done-state (the seam line sum_pair_hook of a private test copy) is handled AFTER the done-state, so the path is on stdout exactly ONCE and the stop never prints it again
  if pq_want IT-M71; then
    b71=""
    if joinpq a; then
      tp="$T/h/lead.token"
      # (a) a terminal: the pair after the credential was shown (step e)
      sum_machine; : > "$PQ/ttyout"; rm -f "$PQ/ipid"
      printf '%s\n' "kill -TERM \$(cat '$PQ/ipid')" > "$PQ/pair-hook.cmd"
      sum_prep_home; SL_OUT="$T/out" SL_ERR="$T/err" sum_launch -- --yes; echo "$ipid" > "$PQ/ipid"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      rm -f "$PQ/pair-hook.cmd"
      tk=$(cat "$tp" 2>/dev/null || :)
      { [ "$rc" = 143 ] && [ "$(grep -cxF -- "$tp" "$T/out" || true)" = 1 ] && [ "$(grep -cF -- "$tp" "$T/out" || true)" = 1 ] && [ "$(grep -cxF -- "$tk" "$PQ/ttyout" || true)" = 1 ] && sum20_last2 'Token file (0600):' "$tp"; } || b71="$b71 [(a) a TERM exactly between the pair's bytes and its done-state: want exit 143 and the path ONCE on stdout (the pair is the last two lines, never printed again by the stop), the credential once on the terminal: rc=$rc path lines=$(grep -cF -- "$tp" "$T/out" || true) last=$(tail -2 "$T/out" | tr '\n' '|' | cut -c1-120)]"
      w=$(S20_ERR="$T/err" sum20 "$tp" 'Token file (0600):' "$tp"); [ -z "$w" ] || b71="$b71 [(a) the check of the path and the token:$w]"
      [ ! -d "$T/acct/.cortex-mint.reservation" ] || b71="$b71 [(a) the reservation was not released by the deferred TERM's exit]"
      # (b) no terminal: the pair stands in the summary (step 7's credential section): the same
      sum_machine; : > "$PQ/ttyout"; rm -f "$PQ/ipid"
      printf '%s\n' "kill -TERM \$(cat '$PQ/ipid')" > "$PQ/pair-hook.cmd"
      sum_prep_home; SL_OUT="$T/out" SL_ERR="$T/err" sum_launch PQ_TTY_FILE="$PQ/no-such-terminal" -- --yes; echo "$ipid" > "$PQ/ipid"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      rm -f "$PQ/pair-hook.cmd"
      { [ "$rc" = 143 ] && [ "$(grep -cxF -- "$tp" "$T/out" || true)" = 1 ] && [ "$(grep -cF -- "$tp" "$T/out" || true)" = 1 ]; } || b71="$b71 [(b) no terminal: a TERM between the summary's pair and its done-state: want exit 143 and the path ONCE on stdout: rc=$rc path lines=$(grep -cF -- "$tp" "$T/out" || true)]"
    else b71="$b71 [the joined subject could not be built]"; fi
    if [ -z "$b71" ]; then ok "IT-M71   item 6: the pair and its done-state are ONE deferred-signal transition: a TERM that arrives exactly between the pair's bytes and its done-state (with a terminal and without) is handled after it: exit 143, the token file's path on stdout exactly once, never a second stop pair, the reservation released"; else bad "IT-M71 the pair and its done-state" "$b71"; fi
  fi
  # ---- IT-M72 the maintainer items 01, 06, 07 and items 1, 8, 11: the REAL token shape (45 bytes, NO final newline) is read, sent whole and never echoed (a 16-byte fragment scan is not vacuous); the whoami answer is accepted only as ONE bounded top-level JSON object with no duplicate key and typed fields; every other answer is 'invalid response' and no field of it is ever printed
  if pq_want IT-M72; then
    b72=""
    if joinpq a; then
      tp="$T/h/lead.token"
      # (a) the token the fake server makes has the real shape; the fresh run signs in with it and ends well (the missing final newline is no refusal)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      tk=$(cat "$tp" 2>/dev/null || :); sz=$(wc -c < "$tp" 2>/dev/null | tr -d ' '); lb=$(tail -c 1 "$tp" 2>/dev/null | od -An -c | tr -d ' ')
      { [ "$rc" = 0 ] && [ "$sz" = 45 ] && [ "$lb" != '\n' ] && [ "$(tail -1 "$T/state/whoami.tokens" 2>/dev/null)" = "$tk" ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' "$T/out"; } || b72="$b72 [(a) a token of 45 bytes with NO final newline (the real shape) must sign in whole: rc=$rc size=$sz last=$lb sent=$(tail -1 "$T/state/whoami.tokens" 2>/dev/null | cut -c1-20)]"
      fr=$(printf '%s' "$tk" | cut -c1-16)
      { [ "${#fr}" = 16 ] && [ "$(grep -cF -- "$fr" "$PQ/ttyout" || true)" = 1 ] && ! grep -qF -- "$fr" "$T/out" && ! grep -qF -- "$fr" "$T/log"; } || b72="$b72 [(a) a 16-byte fragment of a real-length token must be on the terminal once and nowhere else (the scan is not vacuous): '$fr']"
      # (b) the whoami answer: each answer a real server never sends is REFUSED as 'invalid response' (exit 6), nothing of it printed; the control (nested arrays elsewhere, an extra string field) is accepted
      pj=11111111-2222-3333-4444-555555555555
      pre="\"installation\":\"i\",\"project\":\"$pj\",\"worker\":\"wid\""; post="\"team\":\"t\",\"token_id\":\"tid-1\""
      pad=$(printf 'x%.0s' $(seq 5000))
      v=0
      for variant in control nested-name duplicate-role duplicate-team second-object array-wrapper mistyped-kind escaped-name oversize echo-name; do
        case $variant in
          control)        body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",$post,\"job_roles\":[{\"a\":1}],\"expires_at\":null}" ;;
          nested-name)    body="{$pre,\"name\":{\"x\":\"lead\"},\"kind\":\"worker\",\"role\":\"project_lead\",$post}" ;;
          duplicate-role) body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",\"role\":\"member\",$post}" ;;
          duplicate-team) body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",$post,\"team\":\"u\"}" ;;
          second-object)  body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",$post}{\"a\":1}" ;;
          array-wrapper)  body="[{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",$post}]" ;;
          mistyped-kind)  body="{$pre,\"name\":\"lead\",\"kind\":5,\"role\":\"project_lead\",$post}" ;;
          escaped-name)   body="{$pre,\"name\":\"le\\u0061d\",\"kind\":\"worker\",\"role\":\"project_lead\",$post}" ;;
          oversize)       body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",$post,\"pad\":\"$pad\"}" ;;
          echo-name)      body="{$pre,\"name\":\"$tk\",\"kind\":\"worker\",\"role\":\"project_lead\",$post}" ;;
        esac
        printf '%s' "$body" > "$PQ/body"
        : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_WHOAMI_BODY="$PQ/body" -- --yes; pq_fresh=1; unset PQ_ERR
        if [ "$variant" = control ]; then
          { [ "$rc" = 0 ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' "$T/out"; } || b72="$b72 [(b) the control answer (an extra string field, a nested array under an unwanted key) must be accepted: rc=$rc]"
        else
          { [ "$rc" = 6 ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED   (status 200, invalid response)' "$T/out" && ! grep -qF -- "$tk" "$T/out" && ! grep -qF -- "$tk" "$T/err" && ! grep -q 'project lead of p' "$T/out"; } || b72="$b72 [(b) $variant: a whoami answer that is not ONE bounded top-level object with no duplicate key and typed fields must be 'invalid response' (exit 6), nothing of it printed: rc=$rc line=$(grep -m1 'Sign-in' "$T/out" | cut -c1-90)]"
        fi
        v=$((v + 1))
      done
      # (c) a token id is required: an answer without one is refused (item 07)
      body="{$pre,\"name\":\"lead\",\"kind\":\"worker\",\"role\":\"project_lead\",\"team\":\"t\"}"; printf '%s' "$body" > "$PQ/body"
      : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_WHOAMI_BODY="$PQ/body" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 6 ] && grep -q 'FAILED   (status 200, invalid response)' "$T/out"; } || b72="$b72 [(c) an answer with no token id must be refused (a valid token id is required before a marker is written or accepted): rc=$rc]"
    else b72="$b72 [the joined subject could not be built]"; fi
    if [ -z "$b72" ]; then ok "IT-M72   items 01, 06, 07,  items 1, 8, 11: a real-shaped token (45 bytes, no final newline) is read, sent whole and echoed nowhere (its 16-byte fragment is on the terminal once); the whoami answer is accepted only as ONE bounded top-level object with no duplicate key and typed fields (a nested name, a duplicate role or team, a second object, an array, a mistyped kind, an escaped name, an oversize answer, a token as the name and a missing token id are 'invalid response', exit 6, nothing of the answer printed; the control passes)"; else bad "IT-M72 the token shape and the whoami answer" "$b72"; fi
  fi
  # ---- IT-M73 the maintainer items 9 and 12: a --reissue-token renders the FULL measured summary and signs in with the NEW token alone; step 4 names the two images by their digests ('sha256:' and 12 hex digits, never split, never the whole 64); a word of the header over 16 characters is its first 16 and '...' (a long OS word; the longest valid version: the function itself)
  if pq_want IT-M73; then
    b73=""
    if joinpq a; then
      tp="$T/h/lead.token"
      # (a) step 4: the two digests, fresh and repeat; the whole 64-hex digest is nowhere
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      da=$(printf 'a%.0s' $(seq 64)); db=$(printf 'b%.0s' $(seq 64))
      { [ "$rc" = 0 ] && grep -q '^   4\. Images loaded \.* ok   (server sha256:aaaaaaaaaaaa\.\.\.,' "$T/out" && grep -q 'sha256:bbbbbbbbbbbb\.\.\.)$' "$T/out" && ! grep -qF -- "$da" "$T/out" && ! grep -qF -- "$db" "$T/out"; } || b73="$b73 [(a) step 4 of a fresh run must name the two images by 'sha256:' + 12 hex digits + '...' (server, db), never the whole digest: rc=$rc $(grep -m1 '4\. Images' "$T/out" | cut -c1-90)]"
      : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && grep -q '^   4\. Images loaded .* ok (already done)   (server sha256:aaaaaaaaaaaa\.\.\.,' "$T/out" && grep -q 'sha256:bbbbbbbbbbbb\.\.\.)$' "$T/out"; } || b73="$b73 [(a) step 4 of a repeat run is 'ok (already done)' and carries the same two digests: rc=$rc $(grep -m1 '4\. Images' "$T/out" | cut -c1-90)]"
      # (b) a good --reissue-token: the full measured summary (header, steps, the three tests, the credential section by addendum 1), the sign-in with the NEW token ALONE, the credential shown once and the pair last
      old=$(cat "$tp"); nold=$(grep -cxF -- "$old" "$T/state/whoami.tokens" || true)
      : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --reissue-token; pq_fresh=1; unset PQ_ERR
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1); nt=$(cat "$nf" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$nt" ] && [ "$nt" != "$old" ] && grep -q '^ Cortex 0.2.2 is installed and running   macOS' "$T/out" && grep -q '^ What was done' "$T/out" && grep -q '^   7\. Lead.s credential written' "$T/out" && grep -q 'Health (/v2/health/ready) \.* 200 ok' "$T/out" && grep -q 'Containers \.* 2 of 2 running, healthy' "$T/out" && grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok   (lead, project lead of p)' "$T/out" && grep -q ' Credential: SHOWN ONCE' "$T/out"; } || b73="$b73 [(b) a good --reissue-token must render the full measured summary of an install's end: rc=$rc]"
      { [ "$(tail -1 "$T/state/whoami.tokens")" = "$nt" ] && [ "$(grep -cxF -- "$old" "$T/state/whoami.tokens" || true)" = "$nold" ] && [ "$(grep -cxF -- "$nt" "$PQ/ttyout" || true)" = 1 ] && sum20_last2 'Token file (0600):' "$nf"; } || b73="$b73 [(b) the reissue's sign-in must use the NEW token alone (the old one was sent $nold time(s) before, $(grep -cxF -- "$old" "$T/state/whoami.tokens" || true) after), the new credential is on the terminal once and its pair ends stdout]"
      w=$(S20_ERR="$T/err" sum20 "$nf" 'Token file (0600):' "$nf" "$tp"); [ -z "$w" ] || b73="$b73 [(b) the reissue's path and secrets:$w]"
      grep -q '^   2\. Prerequisites \.* skipped   (not needed for a new token)$' "$T/out" || b73="$b73 [(b) step 2 of a reissue says the prerequisites are not needed for a new token: $(grep -m1 '2\. Prereq' "$T/out" | cut -c1-90)]"
      # (c) the header: a long OS word is its first 16 characters and '...' (never split, never printed whole)
      lw=abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz0123   # 70 characters: too long for step 1's value column too, so step 1 shortens it and only the log line of the header keeps the whole word (a shorter word would be printed whole by step 1 and the log would hold it anyway: the strict runner's SURVIVED on IMM-518)
      sum_machine; : > "$PQ/ttyout"; : > "$PQ/install.log"; printf '%s\n' "$lw" > "$PQ/fake-sw-vers"; sum_run a "$PQ/ttyout" CORTEX_LOG="$PQ/install.log" -- --yes; rm -f "$PQ/fake-sw-vers"
      grep -qF -- "$lw" "$PQ/install.log" || b73="$b73 [(c) the full value of a shortened header word must stay in the install log: $(grep -c 'in full' "$PQ/install.log" || true) line(s)]"
      hb=$(awk '/^====/ { n++; next } n == 1' "$T/out")   # the HEADER block: between the first two rules of the summary
      { [ "$rc" = 0 ] && ! printf '%s\n' "$hb" | grep -qF -- "$lw" && grep -q '^ Cortex 0.2.2 is installed and running   macOS abcdefghijklmnop\.\.\.,' "$T/out"; } || b73="$b73 [(c) a word of the header over 16 characters must be its first 16 and '...' (never whole, never split): rc=$rc header=$(grep -m1 'is installed and running' "$T/out" | cut -c1-90) header block: $(printf '%s' "$hb" | tr '\n' '|' | cut -c1-200)]"
      # (d) the longest valid version (64 bytes) and the rule's edges, on the installer's own function
      eval "$(sed -n '/^sum_cap() {/,/^}/p' "$mac")"
      command -v sum_cap >/dev/null 2>&1 || sum_cap() { printf 'sum_cap is missing'; }   # a tree without the function fails this cell, it does not stop the suite
      v64="0.2.2-rc.$(printf 'a%.0s' $(seq 55))"
      { [ "${#v64}" = 64 ] && [ "$(sum_cap "$v64")" = "0.2.2-rc.aaaaaaa..." ] && [ "$(sum_cap "abcdefghijklmnop")" = abcdefghijklmnop ] && [ "$(sum_cap "abcdefghijklmnopq")" = "abcdefghijklmnop..." ] && [ "$(sum_cap "macOS 15.1")" = "macOS 15.1" ] && [ "$(sum_cap "abcdefghijklmnopqrstuvwxyz, b")" = "abcdefghijklmnop..., b" ] && [ "$(sum_cap "Docker 4.0
beta")" = "Docker 4.0
beta" ]; } || b73="$b73 [(d) sum_cap: the longest valid version (64 bytes) is its first 16 characters and '...'; a 16-character word, short words and the lines of a value are kept: $(sum_cap "$v64")]"
    else b73="$b73 [the joined subject could not be built]"; fi
    if [ -z "$b73" ]; then ok "IT-M73   items 9 and 12: a --reissue-token renders the full measured summary of an install's end and signs in with the NEW token alone; step 4 names the two images 'sha256:' + 12 hex digits + '...' (server, db), fresh and repeat, never the whole digest; a header word over 16 characters is its first 16 and '...' (a long OS word; the 64-byte version on the function)"; else bad "IT-M73 the reissue's summary, the digests and the header words" "$b73"; fi
  fi
  # sum_xrun SHELLFLAGS [VAR=value...] -- ARGS: a run of the joined installer by a shell given SHELLFLAGS (for example -x: a TRACE), into a fresh home, stdout in $T/out, stderr in $T/err; sets rc
  sum_xrun() {
    sx_f=$1; shift; sx_e=""; while [ "$#" -gt 0 ] && [ "$1" != -- ]; do sx_e="$sx_e $1"; shift; done; [ "$#" -eq 0 ] || shift
    sx_sh=${SX_SH:-sh}
    fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"
    rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
    # shellcheck disable=SC2086
    env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/ttyout" FAKE_DOCKER_DOWN=0 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 $sx_e "$sx_sh" $sx_f "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 "$@" > "$T/out" 2> "$T/err" && rc=0 || rc=$?
  }
  # ---- IT-M74 the maintainer item 03 (the maintainer ): tracing is switched OFF before any secret is generated, read, assigned or sent: a run by 'sh -x' (and by 'bash -x', the shell of a Mac) leaves no secret in the trace (stderr), stdout or the call log, and the trace ends at the first line of the installer that switches it off
  if pq_want IT-M74; then
    b74=""
    if joinpq a; then
      for sx in sh bash; do
        command -v "$sx" >/dev/null 2>&1 || continue
        sum_machine; : > "$PQ/ttyout"; SX_SH=$sx sum_xrun -x -- --yes
        tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
        { [ "$rc" = 0 ] && [ -n "$tk" ] && [ "$(grep -cxF -- "$tk" "$PQ/ttyout" || true)" = 1 ]; } || b74="$b74 [$sx -x: the run must end well and show the token once on the terminal: rc=$rc]"
        ns=0
        for sf in "$T/h"/secrets/*; do
          [ -f "$sf" ] || continue; sv=$(cat "$sf"); [ "${#sv}" -ge 16 ] || { b74="$b74 [$sx -x: the secret $sf is too short to scan for]"; continue; }; ns=$((ns + 1))
          for st in "$T/err" "$T/out" "$T/log"; do ! grep -qF -- "$sv" "$st" || b74="$b74 [$sx -x: the secret ${sf##*/} is in ${st##*/}]"; done
        done
        [ "$ns" -ge 3 ] || b74="$b74 [$sx -x: fewer than three secrets were scanned for ($ns)]"
        for st in "$T/err" "$T/out" "$T/log"; do ! grep -qF -- "$tk" "$st" || b74="$b74 [$sx -x: the token is in ${st##*/}]"; done
        fr=$(printf '%s' "$tk" | cut -c1-16); for st in "$T/err" "$T/out" "$T/log"; do ! grep -qF -- "$fr" "$st" || b74="$b74 [$sx -x: a 16-byte fragment of the token is in ${st##*/}]"; done
        [ "$(grep -c '^+' "$T/err" || true)" -le 8 ] || b74="$b74 [$sx -x: the trace must end at the line that switches it off (at most 8 traced lines): $(grep -c '^+' "$T/err" || true)]"
      done
    else b74="$b74 [the joined subject could not be built]"; fi
    if [ -z "$b74" ]; then ok "IT-M74   item 03: tracing is switched off before any secret exists: a run by sh -x and by bash -x leaves none of the three database secrets, the token or a fragment of it in the trace, stdout or the call log, and the trace ends within the first lines"; else bad "IT-M74 tracing off before any secret" "$b74"; fi
  fi
  # ---- IT-M75 the maintainer item 04 (the maintainer ): every name that carries a secret is un-exported before it is assigned: names the caller EXPORTED (val, ms_v, inf_v, sw_t, stc_t, sms_l, sw_wb, sw_json) carry no secret into the environment of a child (the fake docker and curl dump the environment they get)
  if pq_want IT-M75; then
    b75=""
    if joinpq a; then
      sum_machine; : > "$PQ/ttyout"; rm -f "$PQ/env.dump"
      sum_run a "$PQ/ttyout" FAKE_ENV_DUMP="$PQ/env.dump" val=SYNVAL ms_v=SYNMS inf_v=SYNINF sw_t=SYNSWT stc_t=SYNSTC sms_l=SYNSMS sw_wb=SYNWB sw_json=SYNJSON -- --yes
      tk=$(cat "$T/h/lead.token" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -s "$PQ/env.dump" ] && [ "$(grep -c '^PATH=' "$PQ/env.dump" || true)" -ge 10 ]; } || b75="$b75 [the run must end well and the fakes must have dumped the environment of at least ten children: rc=$rc dumps=$(grep -c '^PATH=' "$PQ/env.dump" 2>/dev/null || echo 0)]"
      ! grep -qE '^(val|ms_v|inf_v|sw_t|stc_t|sms_l|sw_wb|sw_json)=' "$PQ/env.dump" || b75="$b75 [a name that carries a secret is in the environment of a child: $(grep -E '^(val|ms_v|inf_v|sw_t|stc_t|sms_l|sw_wb|sw_json)=' "$PQ/env.dump" | sed 's/=.*//' | sort -u | tr '\n' ' ')]"
      ! grep -qF SYN "$PQ/env.dump" || b75="$b75 [a value the caller exported reached a child (the name was not un-exported)]"
      ! grep -qF -- "$tk" "$PQ/env.dump" || b75="$b75 [the token is in the environment of a child]"
      for sf in "$T/h"/secrets/*; do [ -f "$sf" ] || continue; sv=$(cat "$sf"); ! grep -qF -- "$sv" "$PQ/env.dump" || b75="$b75 [the secret ${sf##*/} is in the environment of a child]"; done
    else b75="$b75 [the joined subject could not be built]"; fi
    if [ -z "$b75" ]; then ok "IT-M75   item 04: the names that carry a secret are un-exported before they are assigned: with all eight exported by the caller, no child of the installer (every fake docker and curl dumped its environment) holds one of them, the token or a database secret"; else bad "IT-M75 secrets never in a child's environment" "$b75"; fi
  fi
  # ---- IT-M76 the maintainer item 05 (the maintainer ): every selected credential file is a plain file of yours with mode 0600 (or 0400, reported as 0400) BEFORE it is read, authenticated or shown: an unsafe NEWEST file is skipped (its token is never sent), a link is skipped, and when no file is safe the sign-in says so
  if pq_want IT-M76; then
    b76=""
    if joinpq a; then
      tp="$T/h/lead.token"; ut=FAKE-TOKEN-UNSAFE-0123456789abcdefghijklmnopqrstuv
      # (a) a newest file of mode 0644: the older 0600 token signs in; the unsafe token is never sent, never on stdout, never shown
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      printf '%s' "$ut" > "$T/h/lead.token.20261115T235959Z"; chmod 644 "$T/h/lead.token.20261115T235959Z"
      : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 0 ] && ! grep -qF -- "$ut" "$FAKE_STATE/whoami.tokens" && ! grep -qF -- "$ut" "$T/out" && ! grep -qF -- "$ut" "$T/err" && ! grep -qF -- "$ut" "$PQ/ttyout" && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = "$(cat "$tp")" ]; } || b76="$b76 [(a) a newest token file of mode 0644 must be skipped BEFORE it is read: its token is never sent, printed or shown, the 0600 file signs in: rc=$rc last sent=$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-24)]"
      # (b) a LINK as the newest file is skipped too (a link is never followed)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      printf '%s' "$ut" > "$T/h/elsewhere"; chmod 600 "$T/h/elsewhere"; ln -s "$T/h/elsewhere" "$T/h/lead.token.20261115T235959Z"
      : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 0 ] && ! grep -qF -- "$ut" "$FAKE_STATE/whoami.tokens" && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = "$(cat "$tp")" ]; } || b76="$b76 [(b) a symbolic link as the newest token file must be skipped: rc=$rc last sent=$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-24)]"
      # (b2) (IMM-535, the maintainer; the maintainer: macOS can give a link its OWN mode, chmod -h) the same link where the link's own mode reads 0600: the mode test cannot refuse it, only the link test does
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes; sum_fake_ls
      printf '%s' "$ut" > "$T/h/elsewhere"; chmod 600 "$T/h/elsewhere"; ln -s "$T/h/elsewhere" "$T/h/lead.token.20261115T235959Z"
      : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_LS_LINK600=1 -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 0 ] && ! grep -qF -- "$ut" "$FAKE_STATE/whoami.tokens" && ! grep -qF -- "$ut" "$T/out" && ! grep -qF -- "$ut" "$PQ/ttyout" && [ "$(tail -1 "$FAKE_STATE/whoami.tokens")" = "$(cat "$tp")" ]; } || b76="$b76 [(b2) a symbolic link whose OWN mode reads 0600, as the newest token file, must be skipped (only the link test refuses it): rc=$rc last sent=$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-24)]"
      # (c) a 0400 file is accepted and reported as 0400 (a lead.token of another mode is repaired to 0600 by the install step itself, before the summary: that is the installer's own repair, not this check)
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      chmod 400 "$tp"; : > "$PQ/ttyout"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1
      { [ "$rc" = 0 ] && grep -qxF "   The lead's sign-in token is in this file (0400):" "$T/out"; } || b76="$b76 [(c) a 0400 token file signs in and is reported as 0400: rc=$rc]"
    else b76="$b76 [the joined subject could not be built]"; fi
    if [ -z "$b76" ]; then ok "IT-M76   item 05: a credential file is checked (a plain file of yours, 0600 or 0400) BEFORE it is read, authenticated or shown: a newest file of mode 0644 and a newest link are skipped (their token is never sent, printed or shown), a 0400 file signs in and is reported as 0400"; else bad "IT-M76 unsafe credential files" "$b76"; fi
  fi
  # ---- IT-M77 the maintainer item 09/10 (the exact stop words): a stop owes the reader words about the token: when the server-side mint did NOT run in this run 'No new token was made; your existing token files are unchanged.'; when it DID run but no file was published 'No new token file was published; the server may already have replaced the old token: run --reissue-token again.'; neither once a file was published
  if pq_want IT-M77; then
    b77=""
    if joinpq a; then
      tp="$T/h/lead.token"; w_no='install: No new token was made; your existing token files are unchanged.'; w_ran='install: No new token file was published; the server may already have replaced the old token: run --reissue-token again.'
      # (a) a repeat run whose finished-check selected an existing token, then refuses (a malformed marker) before any mint: the first words, no token path on stdout
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      printf 'garbage\n' > "$tp.shown"; chmod 600 "$tp.shown"; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && grep -qxF "$w_no" "$T/err" && ! grep -qxF "$w_ran" "$T/err" && ! grep -qF -- "$tp" "$T/out"; } || b77="$b77 [(a) a repeat that refuses before any mint: want exit 7, the words '$w_no' and no token path on stdout: rc=$rc err=$(grep -c 'No new token' "$T/err" || true)]"
      # (b) the mint RAN (the bootstrap answered) but no file was published (the copy out of the container is empty): the second words
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_CAT_EMPTY=1 -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && grep -qxF "$w_ran" "$T/err" && ! grep -qxF "$w_no" "$T/err" && ! grep -qF -- "$tp" "$T/out" && [ ! -e "$tp" ]; } || b77="$b77 [(b) the mint ran and no file was published: want exit 7, the words '$w_ran', no token path, no token file: rc=$rc]"
      # (c) a mint that never ran (the bootstrap call itself fails before the server answers) is the first words as well
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; pq_fresh=0; sum_run a "$PQ/ttyout" FAKE_BOOTSTRAP_FAIL=1 -- --yes; pq_fresh=1; unset PQ_ERR
      { [ "$rc" = 7 ] && [ "$(grep -c '^install: No new token' "$T/err" || true)" = 1 ] && ! grep -qF -- "$tp" "$T/out"; } || b77="$b77 [(c) a failed bootstrap: want exit 7 and exactly ONE of the two sentences, no token path on stdout: rc=$rc sentences=$(grep -c '^install: No new token' "$T/err" || true)]"
      # (d) once a file WAS published (the marker cannot be written: exit 7), neither sentence is said
      sum_machine; sum_fake_mv; : > "$PQ/ttyout"; export PQ_ERR="$T/err"; sum_run a "$PQ/ttyout" FAKE_MV_FAIL=1 -- --yes; unset PQ_ERR
      { [ "$rc" = 7 ] && [ -s "$tp" ] && ! grep -q '^install: No new token' "$T/err"; } || b77="$b77 [(d) a stop after the token file was published must not say that no token was made: rc=$rc]"
    else b77="$b77 [the joined subject could not be built]"; fi
    if [ -z "$b77" ]; then ok "IT-M77   item 09: a stop that published nothing says what happened to the token, in the ruled words: 'No new token was made; your existing token files are unchanged.' when the mint did not run (a repeat that refuses before it, a failing bootstrap) and 'No new token file was published; the server may already have replaced the old token: run --reissue-token again.' when it ran and no file was made; neither after a publication"; else bad "IT-M77 the stop words about the token" "$b77"; fi
  fi
  # ---- IT-M78 the maintainer (the test seam must not exist in the shipped bytes): the two seams of the mint and of the pair are ONE LINE each in the shipped file and cannot be reached by a variable, the environment or a file: sum_pair_hook is ':' and acct_dirsvc asks the directory service; no other line names a hook or an account-home variable
  if pq_want IT-M78; then
    b78=""
    want_ad='acct_dirsvc() { eval "printf '"'"'%s'"'"' ~$1"; }'
    [ "$(grep -c -x -F 'sum_pair_hook() { :; }' "$mac" || true)" = 1 ] || b78="$b78 [the shipped sum_pair_hook is not exactly ONE line: sum_pair_hook() { :; }]"
    [ "$(grep -c -x -F "$want_ad" "$mac" || true)" = 1 ] || b78="$b78 [the shipped acct_dirsvc is not exactly ONE line: $want_ad]"
    [ "$(grep -c -x -F 'eh_hook() { :; }' "$mac" || true)" = 1 ] || b78="$b78 [the shipped eh_hook is not exactly ONE line: eh_hook() { :; }]"
    [ "$(grep -c '^sum_pair_hook() {\|^acct_dirsvc() {\|^eh_hook() {' "$mac" || true)" = 3 ] || b78="$b78 [the three seam functions must each be defined once]"
    [ "$(grep -c 'PAIR_HOOK\|ACCT_HOME\|PAIR_CMD\|EH_HOOK' "$mac" || true)" = 0 ] || b78="$b78 [a variable of a seam is named in the shipped file: $(grep -m1 'PAIR_HOOK\|ACCT_HOME\|PAIR_CMD' "$mac" | cut -c1-80)]"
    # the shipped line, run in isolation with every variable a reader might try, runs NOTHING
    rm -f "$T/hook-ran"; printf '#!/bin/sh\n: > "%s/hook-ran"\n' "$T" > "$T/hook-x"; chmod 755 "$T/hook-x"
    ( eval "$(grep -x -F 'sum_pair_hook() { :; }' "$mac")"; eval "$(grep -x -F 'eh_hook() { :; }' "$mac")"; MAC_PAIR_HOOK="$T/hook-x" PAIR_HOOK="$T/hook-x" PAIR_CMD="$T/hook-x" EH_HOOK="$T/hook-x" sum_pair_hook; EH_HOOK="$T/hook-x" eh_hook head ) 2>/dev/null || :
    [ ! -e "$T/hook-ran" ] || b78="$b78 [the shipped sum_pair_hook ran a program named by a variable]"
    # the account home of the shipped line is the directory service's, whatever HOME or a variable says
    ah_real=$( ( eval "$(grep -x -F "$want_ad" "$mac")"; HOME="$T/not-the-home" ACCT_HOME="$T/not-the-home" acct_dirsvc "$(id -un)" ) 2>/dev/null || :)
    { [ -n "$ah_real" ] && [ "$ah_real" != "$T/not-the-home" ]; } || b78="$b78 [the shipped acct_dirsvc followed HOME or a variable: '$ah_real']"
    if [ -z "$b78" ]; then ok "IT-M78  : the cells' three seams are ONE line each in the shipped bytes and cannot be reached by a variable, the environment or a file: sum_pair_hook is ':' (run with every hook variable set it runs nothing), acct_dirsvc is the directory service's ~NAME expansion (HOME and a variable do not move it), and no other line names a seam variable"; else bad "IT-M78 the seams in the shipped bytes" "$b78"; fi
  fi
  # ---- IT-M79 the maintainer (the Linux class on the Mac): the EXIT handler is ONE deferred-signal section: a SECOND HUP, INT or TERM during its cleanups, its pair or the release of the reservation never skips anything: no leftover stage, reservation or released-name, one pair, no new line (the problem and fix counts are the run's own), the entry status stands, a status-0 handler adopts 128+n
  if pq_want IT-M79; then
    b79=""
    if joinpq a; then
      res="$T/acct/.cortex-mint.reservation"; tp="$T/h/lead.token"; pidfile="$PQ/hang-pids"
      printf 'import os, signal, sys\nsignal.signal(signal.SIGINT, signal.SIG_DFL)\nsignal.signal(signal.SIGHUP, signal.SIG_DFL)\nos.execvp(sys.argv[1], sys.argv[1:])\n' > "$PQ/launch-sig.py"
      SL_PRE="$py_t -I $PQ/launch-sig.py"; export SL_PRE
      pf79() { printf '%s/%s' "$(grep -c '^problem: ' "$1" || true)" "$(grep -c '^fix: ' "$1" || true)"; }
      sgn() { case $1 in HUP) echo 129 ;; INT) echo 130 ;; *) echo 143 ;; esac; }
      left79() { # what a skipped step leaves: the reservation, a released-name, a stage
        ls -A "$T/acct" 2>/dev/null | tr '\n' ' '; ls "$T"/h/*.part.* 2>/dev/null | tr '\n' ' '
      }
      # (a) a second signal INSIDE mint_cleanup (the removal of the server's copy): A stalls in its bootstrap, a first TERM, the cleanup runs, a second signal arrives during it
      run_a79() { # run_a79 NAME [VAR=value...]
        ra_n=$1; shift
        sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"; rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release" "$T/state/rmsig.count" "$T/state/rmsig.fired"
        SL_OUT="$T/out-$ra_n" SL_ERR="$T/err-$ra_n" sum_launch FAKE_DOCKER_HANG=bootstrap "$@" -- --yes
        sum_wait_for "$T/state/hang-bootstrap" || b79="$b79 [set-up (a) $ra_n: A did not reach its bootstrap]"
        kill -TERM "$ipid" 2>/dev/null || :; : > "$T/state/bootstrap-release"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      }
      run_a79 ctl
      { [ "$rc" = 143 ] && [ -z "$(left79)" ] && [ "$(pf79 "$T/err-ctl")" = 0/0 ]; } || b79="$b79 [(a) the CONTROL (a first TERM during the mint, no second signal) must end 143 with nothing left and no problem or fix line: rc=$rc left='$(left79)' counts=$(pf79 "$T/err-ctl")]"
      for sg in HUP INT TERM; do
        run_a79 "a-$sg" FAKE_RM_SIG="$sg" FAKE_RM_SIG_ON=2
        { [ -e "$T/state/rmsig.fired" ] && [ "$rc" = 143 ] && [ -z "$(left79)" ] && [ "$(pf79 "$T/err-a-$sg")" = 0/0 ] && cmp -s "$T/err-ctl" "$T/err-a-$sg"; } || b79="$b79 [(a) a second $sg inside mint_cleanup must skip nothing (no reservation, no stage), keep the entry status 143 and add no line: fired=$([ -e "$T/state/rmsig.fired" ] && echo yes || echo NO) rc=$rc left='$(left79)' counts=$(pf79 "$T/err-a-$sg")]"
      done
      # (b) a second signal during the RELEASE after a SUCCESSFUL install (between the removal of the record and the rmdir): the run ends with the signal's status AFTER everything is done: the reservation is gone, no released-name is left, the token is published and its pair printed, no line is added
      run_b79() { # run_b79 NAME [VAR=value...]: a whole good install in the background (a fresh home), waited for
        rb_n=$1; shift
        sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"
        SL_OUT="$T/out-$rb_n" SL_ERR="$T/err-$rb_n" sum_launch "$@" -- --yes
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      }
      run_b79 bctl
      { [ "$rc" = 0 ] && [ -z "$(left79)" ] && [ -s "$tp" ] && [ "$(pf79 "$T/err-bctl")" = 0/0 ]; } || b79="$b79 [(b) the CONTROL (a good install, no signal) must end 0 with nothing left: rc=$rc left='$(left79)']"
      for sg in HUP INT TERM; do
        run_b79 "b-$sg" FAKE_REL_SIG="$sg"
        { [ "$rc" = "$(sgn $sg)" ] && [ -z "$(left79)" ] && [ -s "$tp" ] && [ "$(grep -cxF -- "$tp" "$T/out-b-$sg" || true)" = 1 ] && grep -q 'is installed and running' "$T/out-b-$sg" && [ "$(pf79 "$T/err-b-$sg")" = 0/0 ] && cmp -s "$T/err-bctl" "$T/err-b-$sg"; } || b79="$b79 [(b) a second $sg between the record's removal and the rmdir after a SUCCESSFUL install: the run ends $(sgn $sg) (a status-0 handler adopts the signal) with the reservation gone, no released-name, the file published, its path once, no new line: rc=$rc left='$(left79)' path lines=$(grep -cxF -- "$tp" "$T/out-b-$sg" || true) counts=$(pf79 "$T/err-b-$sg")]"
      done
      # (c) a run that FAILS with its own cause (the bootstrap fails), then a second signal during the release: that ONE cause and fix, its status (7), nothing left
      run_b79 cctl FAKE_BOOTSTRAP_FAIL=1
      c1=$(pf79 "$T/err-cctl")
      run_b79 c-INT FAKE_BOOTSTRAP_FAIL=1 FAKE_REL_SIG=INT
      { [ "$rc" = 7 ] && [ "$c1" = 1/1 ] && [ "$(pf79 "$T/err-c-INT")" = 1/1 ] && [ -z "$(left79)" ] && cmp -s "$T/err-cctl" "$T/err-c-INT"; } || b79="$b79 [(c) a run that fails with its own cause and gets a second INT during the release: exactly that ONE cause and fix, status 7, nothing left, no new line: rc=$rc counts=$(pf79 "$T/err-c-INT") control=$c1 left='$(left79)']"
      # (d) the token was PUBLISHED, a first TERM, the recovery pair, then a second signal during the release: ONE pair (the last two lines of stdout), nothing left, status 143
      d79() { # NAME [VAR=value...]
        d_n=$1; shift
        sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/rmcount" "$T/state/hang-rm"
        SL_OUT="$T/out-$d_n" SL_ERR="$T/err-$d_n" sum_launch FAKE_DOCKER_HANG=rm2 "$@" -- --yes
        sum_wait_for "$T/state/hang-rm" || b79="$b79 [set-up (d) $d_n: the drop of the token copy did not stall]"
        kill -TERM "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      }
      d79 dctl
      { [ "$rc" = 143 ] && [ -z "$(left79)" ] && [ "$(tail -2 "$T/out-dctl" | sed -n 1p)" = "The lead's token file (0600):" ] && [ "$(tail -1 "$T/out-dctl")" = "$tp" ]; } || b79="$b79 [(d) the CONTROL (published, a first TERM): 143, the pair last, nothing left: rc=$rc left='$(left79)']"
      d79 d-HUP FAKE_REL_SIG=HUP
      { [ "$rc" = 143 ] && [ -z "$(left79)" ] && [ "$(grep -cxF -- "$tp" "$T/out-d-HUP" || true)" = 1 ] && [ "$(tail -2 "$T/out-d-HUP" | sed -n 1p)" = "The lead's token file (0600):" ] && [ "$(tail -1 "$T/out-d-HUP")" = "$tp" ] && [ "$(pf79 "$T/err-d-HUP")" = 0/0 ] && cmp -s "$T/err-dctl" "$T/err-d-HUP"; } || b79="$b79 [(d) a second HUP during the release after a recovery pair: ONE pair, nothing left, 143, no new line: rc=$rc left='$(left79)' path lines=$(grep -cxF -- "$tp" "$T/out-d-HUP" || true)]"
      # (e) a second signal INSIDE the pair at stop (the seam line of the private copy: the hook): still ONE pair, the release done, status 143
      sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/rmcount" "$T/state/hang-rm" "$PQ/ipid"
      printf '%s\n' "kill -INT \$(cat '$PQ/ipid')" > "$PQ/pair-hook.cmd"
      SL_OUT="$T/out-e" SL_ERR="$T/err-e" sum_launch FAKE_DOCKER_HANG=rm2 -- --yes; echo "$ipid" > "$PQ/ipid"
      sum_wait_for "$T/state/hang-rm" || b79="$b79 [set-up (e): the drop of the token copy did not stall]"
      kill -TERM "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?; rm -f "$PQ/pair-hook.cmd"
      { [ "$rc" = 143 ] && [ -z "$(left79)" ] && [ "$(grep -cxF -- "$tp" "$T/out-e" || true)" = 1 ] && [ "$(tail -2 "$T/out-e" | sed -n 1p)" = "The lead's token file (0600):" ] && [ "$(pf79 "$T/err-e")" = 0/0 ]; } || b79="$b79 [(e) a second INT inside the pair at stop: ONE pair, the release done, 143: rc=$rc left='$(left79)' path lines=$(grep -cxF -- "$tp" "$T/out-e" || true)]"
      unset SL_PRE
    else b79="$b79 [the joined subject could not be built]"; fi
    if [ -z "$b79" ]; then ok "IT-M79   ( on the Mac): the exit handler is ONE deferred-signal section: a second HUP, INT or TERM inside the cleanup of the mint, during the release after a good install (the run then ends with the signal's status), during the release after the run's own failure, during the release after a recovery pair and inside the pair at stop skips nothing: no reservation, released-name or stage is left, one pair, the entry status stands (143, 7), the problem and fix counts are the run's own and the second signal adds no line"; else bad "IT-M79 a second signal during the exit handler" "$b79"; fi
  fi
  # ---- IT-M80 the maintainer (the Linux on the Mac): there is NO instant from the exit handler's start to the shell's end at which a HUP, INT or TERM skips a cleanup or gives a status other than 's. HEAD: a signal before the handler's first line (the seam eh_hook head) is only recorded: after a first signal, at a normal end, after the run's own failure, at the end of a --reissue-token. TAIL: after the last cleanup the traps are re-armed so that a signal from then on ends the run with its final status (a status-0 handler: 128+n; otherwise its own), then the recorded signal is adopted: a signal between the re-arm and the adoption (mid) and after the adoption (tail) is not lost
  if pq_want IT-M80; then
    b80=""
    if joinpq a; then
      res="$T/acct/.cortex-mint.reservation"; tp="$T/h/lead.token"
      printf 'import os, signal, sys\nsignal.signal(signal.SIGINT, signal.SIG_DFL)\nsignal.signal(signal.SIGHUP, signal.SIG_DFL)\nos.execvp(sys.argv[1], sys.argv[1:])\n' > "$PQ/launch-sig.py"
      SL_PRE="$py_t -I $PQ/launch-sig.py"; export SL_PRE
      pf80() { printf '%s/%s' "$(grep -c '^problem: ' "$1" || true)" "$(grep -c '^fix: ' "$1" || true)"; }
      left80() { ls -A "$T/acct" 2>/dev/null | tr '\n' ' '; ls "$T"/h/*.part.* 2>/dev/null | tr '\n' ' '; }
      # eh80 POS SIG NAME [VAR=value...] -- ARGS: a run in the background; the hook at POS sends SIG to the installer; waited for; rc, $T/out-NAME, $T/err-NAME
      eh80() {
        e_pos=$1; e_sig=$2; e_n=$3; shift 3
        sum_machine; sum_fake_rm; sum_fake_awk; sum_prep_home; : > "$PQ/ttyout"; rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"
        rm -f "$PQ/eh-hook.fired"; printf '%s\n' "$e_pos" > "$PQ/eh-hook.pos"; printf '%s\n' ": > '$PQ/eh-hook.fired'; kill -$e_sig \$PPID" > "$PQ/eh-hook.cmd"
        SL_OUT="$T/out-$e_n" SL_ERR="$T/err-$e_n" sum_launch "$@"
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        rm -f "$PQ/eh-hook.pos" "$PQ/eh-hook.cmd"
      }
      sgn80() { case $1 in HUP) echo 129 ;; INT) echo 130 ;; *) echo 143 ;; esac; }
      # a control: the good install with no signal
      eh80 none TERM ctl -- --yes
      { [ "$rc" = 0 ] && [ -z "$(left80)" ] && [ -s "$tp" ] && [ "$(pf80 "$T/err-ctl")" = 0/0 ]; } || b80="$b80 [the CONTROL (a good install, the hook never fires) must end 0 with nothing left: rc=$rc left='$(left80)']"
      # (H1) the HEAD at a normal end: a signal before the handler's first line is recorded; the handler does everything, then the run ends with the signal's status (a status-0 handler adopts it)
      for sg in HUP INT TERM; do
        eh80 head "$sg" "h1-$sg" -- --yes
        { [ "$rc" = "$(sgn80 $sg)" ] && [ -z "$(left80)" ] && [ -s "$tp" ] && [ "$(grep -cxF -- "$tp" "$T/out-h1-$sg" || true)" = 1 ] && grep -q 'is installed and running' "$T/out-h1-$sg" && [ "$(pf80 "$T/err-h1-$sg")" = 0/0 ] && cmp -s "$T/err-ctl" "$T/err-h1-$sg"; } || b80="$b80 [(H1) a $sg right at the handler's first line after a NORMAL end must skip nothing (no reservation, no stage), end with the signal's status $(sgn80 $sg) and add no line: rc=$rc left='$(left80)']"
      done
      # (H2) the HEAD after a FIRST signal: A stalls in its bootstrap, a first TERM, then a second signal at the handler's first line
      rm -f "$T/state/hang-bootstrap" "$T/state/bootstrap-release"
      sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"
      printf '%s\n' head > "$PQ/eh-hook.pos"; printf '%s\n' 'kill -HUP $PPID' > "$PQ/eh-hook.cmd"
      SL_OUT="$T/out-h2" SL_ERR="$T/err-h2" sum_launch FAKE_DOCKER_HANG=bootstrap -- --yes
      sum_wait_for "$T/state/hang-bootstrap" || b80="$b80 [set-up (H2): A did not reach its bootstrap]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$T/state/bootstrap-release"; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      rm -f "$PQ/eh-hook.pos" "$PQ/eh-hook.cmd"
      { [ "$rc" = 143 ] && [ -z "$(left80)" ] && [ "$(pf80 "$T/err-h2")" = 0/0 ]; } || b80="$b80 [(H2) a second signal (HUP) at the handler's first line after a FIRST TERM must skip nothing and keep the entry status 143: rc=$rc left='$(left80)']"
      # (H3) the HEAD after the run's OWN failure (the bootstrap fails): that one cause and fix, status 7, nothing left, no new line
      eh80 none TERM cctl FAKE_BOOTSTRAP_FAIL=1 -- --yes
      c80=$(pf80 "$T/err-cctl")
      eh80 head INT h3 FAKE_BOOTSTRAP_FAIL=1 -- --yes
      { [ "$rc" = 7 ] && [ "$c80" = 1/1 ] && [ "$(pf80 "$T/err-h3")" = 1/1 ] && [ -z "$(left80)" ] && cmp -s "$T/err-cctl" "$T/err-h3"; } || b80="$b80 [(H3) a INT at the handler's first line after the run's OWN failure: that one cause and fix, status 7, nothing left, no new line: rc=$rc counts=$(pf80 "$T/err-h3") control=$c80 left='$(left80)']"
      # (F) the maintainer (IMM-526): the boundary between fail's mark and its exit (the seam eh_hook fail): a signal there must not replace the run's OWN status (7 with the mark; the signal's 128+n without it): that one cause and fix, status 7, nothing left, no new line
      for sg in HUP INT TERM; do
        eh80 fail "$sg" "f-$sg" FAKE_BOOTSTRAP_FAIL=1 -- --yes
        { [ -e "$PQ/eh-hook.fired" ] && [ "$rc" = 7 ] && [ "$(pf80 "$T/err-f-$sg")" = 1/1 ] && [ -z "$(left80)" ] && cmp -s "$T/err-cctl" "$T/err-f-$sg"; } || b80="$b80 [(F) a $sg between fail's mark and its exit must leave the run's OWN status 7 (the hook fired: $([ -e "$PQ/eh-hook.fired" ] && echo yes || echo NO)), one cause and fix, nothing left, no new line: rc=$rc counts=$(pf80 "$T/err-f-$sg")]"
      done
      # (H4) the HEAD at the end of a --reissue-token (its own exit 0): a TERM there ends it 143 with nothing left
      sum_machine; sum_fake_rm; sum_prep_home; : > "$PQ/ttyout"; SL_OUT="$T/out-r0" SL_ERR="$T/err-r0" sum_launch -- --yes; wait "$ipid" 2>/dev/null || :
      rm -f "$PQ/ttyout"; : > "$PQ/ttyout"
      printf '%s\n' head > "$PQ/eh-hook.pos"; printf '%s\n' 'kill -TERM $PPID' > "$PQ/eh-hook.cmd"
      SL_OUT="$T/out-h4" SL_ERR="$T/err-h4" sum_launch -- --reissue-token; wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      rm -f "$PQ/eh-hook.pos" "$PQ/eh-hook.cmd"
      nf=$(ls "$T/h"/lead.token.[0-9]*Z 2>/dev/null | tail -1)
      { [ "$rc" = 143 ] && [ -z "$(left80)" ] && [ -n "$nf" ] && [ "$(grep -cxF -- "$nf" "$T/out-h4" || true)" = 1 ]; } || b80="$b80 [(H4) a TERM at the handler's first line after a --reissue-token's own exit: 143, nothing left, the new file's path once: rc=$rc left='$(left80)']"
      # (H5) the HEAD after an ERREXIT end (the maintainer ): a command of the run fails with no statement of ours, the EXIT trap's ACTION marks the handler active as its FIRST command, so a signal at the handler's first line is recorded: the run ends with the errexit's OWN status, not the signal's, and adds no line
      eh80 none TERM ectl FAKE_AWK_FAIL=1 -- --yes
      e0=$rc
      { [ "$e0" != 0 ] && [ "$e0" != 143 ]; } || b80="$b80 [(H5) set-up: the failing awk must end the run by errexit with a status of its own: rc=$e0]"
      for sg in HUP INT TERM; do
        eh80 head "$sg" "h5-$sg" FAKE_AWK_FAIL=1 -- --yes
        { [ "$rc" = "$e0" ] && [ -z "$(left80)" ] && [ "$(pf80 "$T/err-h5-$sg")" = "$(pf80 "$T/err-ectl")" ] && cmp -s "$T/err-ectl" "$T/err-h5-$sg"; } || b80="$b80 [(H5) a $sg at the handler's first line after an ERREXIT end must be recorded and leave the errexit's own status $e0, adding no line: rc=$rc]"
      done
      # (T1) MID: after the last cleanup and the re-arm, before the adoption: a signal ends the run with the status it ends with (a status-0 handler: 128+n); (T2) TAIL: after the adoption, before the exit
      for pos in mid tail; do
        for sg in HUP TERM; do
          eh80 "$pos" "$sg" "t-$pos-$sg" -- --yes
          { [ "$rc" = "$(sgn80 $sg)" ] && [ -z "$(left80)" ] && [ -s "$tp" ] && [ "$(pf80 "$T/err-t-$pos-$sg")" = 0/0 ] && cmp -s "$T/err-ctl" "$T/err-t-$pos-$sg"; } || b80="$b80 [(T $pos) a $sg after the last cleanup ($pos of the handler's end) of a good install must end the run $(sgn80 $sg) and add no line: rc=$rc left='$(left80)']"
        done
      done
      # (T3) after the run's OWN failure the status is ITS OWN whatever signal comes at the tail: 7, one cause and fix, no new line
      for pos in mid tail; do
        eh80 "$pos" HUP "t3-$pos" FAKE_BOOTSTRAP_FAIL=1 -- --yes
        { [ "$rc" = 7 ] && [ "$(pf80 "$T/err-t3-$pos")" = 1/1 ] && [ -z "$(left80)" ] && cmp -s "$T/err-cctl" "$T/err-t3-$pos"; } || b80="$b80 [(T3 $pos) a HUP at the tail of a run that failed with its OWN cause must leave its status 7, one cause and fix, no new line: rc=$rc counts=$(pf80 "$T/err-t3-$pos")]"
      done
      unset SL_PRE
    else b80="$b80 [the joined subject could not be built]"; fi
    if [ -z "$b80" ]; then ok "IT-M80   ( on the Mac): there is no instant from the exit handler's start to the shell's end at which a signal skips a cleanup or changes the ruled status: at the handler's first line (after a normal end, after a first signal, after the run's own failure, at the end of a --reissue-token) it is recorded and the handler finishes; after the last cleanup the traps are re-armed to end the run with its final status (128+n for a status-0 handler, its own otherwise) and a signal between the re-arm and the adoption, or after it, is not lost; the second signal adds no line"; else bad "IT-M80 no instant of the exit handler loses a signal" "$b80"; fi
  fi
  # ---- IT-M81 the maintainer and the maintainer's finding (--check): the --check path has its own exit handler (check_exit): a SECOND HUP, INT or TERM while it ends the probe it was waiting for (TERM, a second, KILL) must not skip the rest: the probe is gone, its answer file is removed, the status of the first signal (143) stands
  if pq_want IT-M81; then
    b81=""
    if joinpq a; then
      printf 'import os, signal, sys\nsignal.signal(signal.SIGINT, signal.SIG_DFL)\nsignal.signal(signal.SIGHUP, signal.SIG_DFL)\nos.execvp(sys.argv[1], sys.argv[1:])\n' > "$PQ/launch-sig.py"
      ck_strays() { ck_n=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || ck_n=$((ck_n + 1)); done; printf '%s' "$ck_n"; }
      ck81() { # ck81 SECOND_SIGNAL: --check with a stalled probe; a first TERM, then (0.4 s later, inside pq_probe_kill's wait) a second signal
        rm -f "$PQ/hang-pids"; pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
        fresh; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
        env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=1 CORTEX_DOCKER_PROBE=40 "$py_t" -I "$PQ/launch-sig.py" sh "$e25/j-a/install.sh" --check > "$T/out-ck" 2> "$T/err-ck" &
        ipid=$!
        w=0; while [ ! -s "$PQ/hang-pids" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
        [ -s "$PQ/hang-pids" ] || b81="$b81 [set-up ($1): the stalled probe of --check did not start]"
        kill -TERM "$ipid" 2>/dev/null || :
        if [ "$1" != none ]; then sleep 0.4; kill -"$1" "$ipid" 2>/dev/null || :; fi
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        sleep 1.5
      }
      ck81 none
      { [ "$rc" = 143 ] && [ "$(ck_strays)" = 0 ] && ! ls "$PQ/tmp"/cortex-probe.* >/dev/null 2>&1; } || b81="$b81 [the CONTROL (--check, a first TERM while the probe stalls, no second signal) must end 143 with the probe ended and no answer file: rc=$rc strays=$(ck_strays)]"
      cp "$T/err-ck" "$T/err-ck-ctl"
      for sg in HUP INT TERM; do
        ck81 "$sg"
        { [ "$rc" = 143 ] && [ "$(ck_strays)" = 0 ] && ! ls "$PQ/tmp"/cortex-probe.* >/dev/null 2>&1 && cmp -s "$T/err-ck-ctl" "$T/err-ck"; } || b81="$b81 [a second $sg while --check ends its probe must skip nothing (the probe gone, no answer file), keep the status 143 and add no line: rc=$rc strays=$(ck_strays) files=$(ls "$PQ/tmp" 2>/dev/null | tr '\n' ' ')]"
      done
    else b81="$b81 [the joined subject could not be built]"; fi
    if [ -z "$b81" ]; then ok "IT-M81  ,  : the --check path has the same rule as a run: a second HUP, INT or TERM while it ends the probe it was waiting for (TERM, a second, KILL) skips nothing: the probe is gone, its answer file is removed, the first signal's status 143 stands, no line is added"; else bad "IT-M81 a second signal while --check ends its probe" "$b81"; fi
  fi
  # ---- IT-M82 the maintainer /, the maintainer (IMM-527, IMM-528): a STATIC SOURCE PROBE of the shipped installer: every DELIBERATE end of the run marks the exit handler active (EH_ON=1) IMMEDIATELY before its exit statement (fail, run_step, the main signal dispatcher, the --check end, the finished, reissue and --no-start ends) and the script's LAST statement is the mark of the normal end. A signal in the shell's own step from 'exit' into the EXIT action skips the cleanup when the mark is missing (the maintainer's dash reproduction): no cell can place a signal in that step, so the source is read
  if pq_want IT-M82; then
    b82=""
    cat > "$T/ehprobe.awk" <<'EHAWK'
BEGIN { q = sprintf("%c", 39); marked = 0; exempt = 0; scoped = 0; bad = 0; helpl = 0; trapl = 0; last = ""; infn = ""; in_probe = 0 }
{
  line = $0; t = line; sub(/^[ \t]+/, "", t)
  if (substr(t, 1, 1) == "#") next
  sub(/[ \t]+#[ \t].*$/, "", line); sub(/[ \t]+#$/, "", line)
  if (line ~ /^[ \t]*$/) next
  last = line; sub(/^[ \t]+/, "", last)
  if (trapl == 0 && line ~ /trap .* EXIT/) trapl = NR
  if (line ~ /^[ \t]*(check_exit|exit_handler)\(\) \{/) { infn = line; sub(/^[ \t]+/, "", infn); sub(/\(\).*$/, "", infn) }
  if (line ~ /^[ \t]*inst_cred_probe\(\) \($/) in_probe = 1
  gsub("trap (\"[^\"]*\"|" q "[^" q "]*" q ")", "trap ACTION", line)
  pos0 = 0; rest = line
  while (match(rest, /exit[ ]+("[^"]*"|[0-9]+)/)) {
    at = pos0 + RSTART; len = RLENGTH
    txt = substr(rest, RSTART, RLENGTH); pre = substr(line, 1, at - 1)
    prev = substr(line, at - 1, 1)
    if (at > 1 && prev ~ /[A-Za-z0-9_.-]/) { }
    else if (pre ~ /EH_ON=1; $/ || pre ~ /EH_ON=1; eh_hook fail; $/) marked++
    else if (txt == "exit 0" && pre ~ /usage; $/) { exempt++; helpl = NR }
    else if (infn == "check_exit" && txt == "exit \"$ce_st\"") exempt++
    else if (infn == "exit_handler" && txt == "exit \"$eh_st\"") exempt++
    else if (in_probe) scoped++
    else { bad++; print "UNMARKED line " NR ": " txt "   (before it: " substr(pre, (length(pre) > 40 ? length(pre) - 39 : 1)) ")" }
    pos0 = pos0 + RSTART + RLENGTH - 1; rest = substr(rest, RSTART + RLENGTH)
  }
  if (line ~ /^\}[ \t]*$/ || line ~ /^[ \t]+\}[ \t]*$/) infn = ""
  if (in_probe && line ~ /^\)[ \t]*$/) in_probe = 0
}
END { print "MARKED " marked; print "EXEMPT " exempt; print "SCOPED " scoped; print "BAD " bad; print "HELP " helpl; print "TRAP " trapl; print "LAST " last }
EHAWK
    ehp() { awk -f "$T/ehprobe.awk" "$1"; }   # the probe prints its findings and the counts
    ehv() { ehp "$1" | sed -n "s/^$2 //p"; }
    ehp "$mac" > "$T/ehprobe.out" 2>&1 || b82="$b82 [the probe could not read the shipped installer]"
    [ "$(sed -n 's/^BAD //p' "$T/ehprobe.out")" = 0 ] || b82="$b82 [a deliberate end does not mark the exit handler active immediately before its exit: $(grep '^UNMARKED' "$T/ehprobe.out" | head -3 | tr '\n' '|' | cut -c1-300)]"
    [ "$(sed -n 's/^MARKED //p' "$T/ehprobe.out")" = 7 ] || b82="$b82 [the shipped installer has $(sed -n 's/^MARKED //p' "$T/ehprobe.out") marked deliberate exits (want 7: the signal dispatcher, fail, the --check end, run_step, the finished, reissue and --no-start ends)]"
    [ "$(sed -n 's/^EXEMPT //p' "$T/ehprobe.out")" = 3 ] || b82="$b82 [the shipped installer has $(sed -n 's/^EXEMPT //p' "$T/ehprobe.out") exempt exits (want 3: --help before any trap exists, and the two handlers' own final exits, whose EXIT action marked first)]"
    [ "$(sed -n 's/^SCOPED //p' "$T/ehprobe.out")" = 12 ] || b82="$b82 [the installation credential probe subshell has $(sed -n 's/^SCOPED //p' "$T/ehprobe.out") local returns (want 12; they do not exit the installer parent)]"
    he=$(sed -n 's/^HELP //p' "$T/ehprobe.out"); tr_=$(sed -n 's/^TRAP //p' "$T/ehprobe.out")
    { [ -n "$he" ] && [ "$he" -gt 0 ] && [ -n "$tr_" ] && [ "$tr_" -gt "$he" ]; } || b82="$b82 [the --help exit must come BEFORE the first EXIT trap of the file (no handler exists yet): help line=$he first EXIT trap line=$tr_]"
    [ "$(sed -n 's/^LAST //p' "$T/ehprobe.out")" = 'EH_ON=1' ] || b82="$b82 [the LAST statement of the shipped installer must be the mark of the normal end (EH_ON=1): $(sed -n 's/^LAST //p' "$T/ehprobe.out" | cut -c1-80)]"
    # the probe CAN fail: three controls (an unmarked exit, a missing final mark, a moved help exit) must each be flagged
    sed 's/^  EH_ON=1; exit 0$/  exit 0/' "$mac" > "$T/ehprobe-c1.sh"
    ehp "$T/ehprobe-c1.sh" > "$T/ehprobe-c1.out"
    [ "$(sed -n 's/^BAD //p' "$T/ehprobe-c1.out")" = 4 ] || b82="$b82 [control 1 did not flag exactly the four explicit parent exit 0 marks removed]"
    for ehn in $(grep -n '^  EH_ON=1; exit 0$' "$mac" | cut -d: -f1); do grep -q "^UNMARKED line $ehn: exit 0" "$T/ehprobe-c1.out" || b82="$b82 [control 1 missed parent exit at line $ehn]"; done
    sed '$d' "$mac" > "$T/ehprobe-c2.sh"
    [ "$(ehv "$T/ehprobe-c2.sh" LAST)" != 'EH_ON=1' ] || b82="$b82 [control 2 (the last line taken out) was not flagged]"
    sed 's/EH_ON=1; eh_hook fail; exit /eh_hook fail; exit /' "$mac" > "$T/ehprobe-c3.sh"
    ehp "$T/ehprobe-c3.sh" > "$T/ehprobe-c3.out"
    ehn=$(grep -n 'EH_ON=1; eh_hook fail; exit ' "$mac" | cut -d: -f1)
    [ -n "$ehn" ] && grep -q "^UNMARKED line $ehn: exit " "$T/ehprobe-c3.out" || b82="$b82 [control 3 missed the specific fail exit whose mark was removed]"
    if [ -z "$b82" ]; then ok "IT-M82  ,  : a static probe of the shipped installer: every deliberate end of the run (the signal dispatcher, fail, the --check end, run_step, the finished, reissue and --no-start ends) marks the exit handler active (EH_ON=1) immediately before its exit statement, the only exits without it are --help (before any trap exists) and the two handlers' own final exits (their EXIT action marked first), and the LAST statement is the mark of the normal end; the probe is shown able to fail (three controls)"; else bad "IT-M82 the deliberate ends mark the exit handler active" "$b82"; fi
  fi
  # ---- IT-M83 the maintainer, the maintainer (the Linux finding, on the Mac): the lead's token is sent to 127.0.0.1:$port ONLY when BOTH containers are running healthy AND the server container publishes THIS port, checked right before the call, in every caller (a run's end, a repeat run, a reissue): another local account that binds a free port must never receive a bearer. The fake server's log of the tokens it received (FAKE_STATE/whoami.tokens) stands for the listener
  if pq_want IT-M83; then
    b83=""
    if joinpq a; then
      got83() { if [ -s "$FAKE_STATE/whoami.tokens" ]; then printf 'RECEIVED:%s' "$(tail -1 "$FAKE_STATE/whoami.tokens" | cut -c1-12)"; else printf none; fi; }
      m83() { sum_machine; rm -f "$FAKE_STATE/whoami.tokens" "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; }
      refused83() { # refused83 LABEL: nothing was sent: exit 6, the listener got nothing, the sign-in line says it was not attempted, nothing on the terminal, ONE problem
        { [ "$rc" = 6 ] && [ "$(got83)" = none ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED   (not attempted' "$T/out" && [ ! -s "$PQ/ttyout" ] && [ "$(problems)" = 1 ]; } || b83="$b83 [$1: the credential must NOT be sent (the listener got: $(got83)), exit 6, the sign-in line must say 'not attempted', nothing on the terminal, ONE problem: rc=$rc problems=$(problems) line=$(grep 'Sign-in as the lead' "$T/out" | head -1 | cut -c1-110)]"
      }
      # (0) the CONTROL: a good run sends the lead's token (the cell can pass)
      m83; sum_run a "$PQ/ttyout" -- --yes
      { [ "$rc" = 0 ] && [ "$(got83)" != none ] && grep -q 'Sign-in as the lead (/v2/whoami) \.* 200 ok' "$T/out"; } || b83="$b83 [the CONTROL (a good run) must sign in and the listener must receive the token: rc=$rc got=$(got83)]"
      # (a) the containers are not running healthy at the summary
      m83; sum_run a "$PQ/ttyout" FAKE_HEALTH_LATE=1 -- --yes
      refused83 "(a) the containers are not running healthy"
      # (b) the server container publishes ANOTHER port than this one
      m83; sum_run a "$PQ/ttyout" FAKE_PORT_LATE=57777 -- --yes
      refused83 "(b) the server container publishes another port"
      # (c) docker port answers nothing
      m83; sum_run a "$PQ/ttyout" FAKE_PORT_EMPTY_LATE=1 -- --yes
      refused83 "(c) docker port answers nothing"
      # (f) only the DATABASE container is not healthy (the gate asks for BOTH)
      m83; sum_run a "$PQ/ttyout" FAKE_DB_UNHEALTHY_LATE=1 -- --yes
      refused83 "(f) the database container is not running healthy (the server's is)"
      # (g) the SERVER container has STOPPED but its health field still says healthy, and docker port still answers this port (the maintainer ): not running, no bearer
      m83; sum_run a "$PQ/ttyout" FAKE_EXITED_LATE=cv2-s5-server -- --yes
      refused83 "(g) the server container is exited (its health field still says healthy)"
      # (h) the same for the DATABASE container
      m83; sum_run a "$PQ/ttyout" FAKE_EXITED_LATE=cv2-s5-db -- --yes
      refused83 "(h) the database container is exited (its health field still says healthy)"
      # (d) a REPEAT run on the finished install
      m83; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$FAKE_STATE/whoami.tokens" "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" FAKE_PORT_LATE=57777 -- --yes; pq_fresh=1
      refused83 "(d) a repeat run: the server container publishes another port"
      # (e) a --reissue-token
      m83; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$FAKE_STATE/whoami.tokens" "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" FAKE_PORT_LATE=57777 -- --reissue-token; pq_fresh=1
      refused83 "(e) a reissue: the server container publishes another port"
    else b83="$b83 [the joined subject could not be built]"; fi
    if [ -z "$b83" ]; then ok "IT-M83  ,  : the lead's token is sent only to a server that owns the port: with the containers not healthy, with the server container publishing another port, with docker port answering nothing, on a repeat run and on a reissue, the listener receives NO bearer, the sign-in line says 'not attempted', exit 6, nothing on the terminal; the control signs in"; else bad "IT-M83 the credential is sent only to this server" "$b83"; fi
  fi
  # ---- IT-M84 the maintainer (security read of the Mac M1, ): a signal that ends the run AFTER the token file was published, while stdout is a PIPE whose reader has gone, must not end the exit handler at its first print: a first SIGPIPE inside the EXIT action ends the shell there and '||:' cannot catch a signal, so the reservation would be LEFT (the next install or reissue of the account stops with mint_reserved). The fix is the first statement of exit_handler: trap '' PIPE (a write then fails with EPIPE and every '||:' takes it). It needs a REAL pipe: a closed descriptor (>&-) gives EBADF and no signal.
  if pq_want IT-M84; then
    b84=""
    if joinpq a; then
      tp="$T/h/lead.token"; pidfile="$PQ/hang-pids"
      left84() { ls -A "$T/acct" 2>/dev/null | tr '\n' ' '; ls "$T"/h/*.part.* 2>/dev/null | tr '\n' ' '; }
      # m84_leg READER KEEP: one run. A ONE-SHOT stall (FAKE_DOCKER_HANG=rm2once) of the first drop of the container's token copy, after the token file was PUBLISHED; READER = live|dead (a FIFO whose reader is killed before the HUP); KEEP = 1: every later removal FAILS and leaves the copy (the negative control's fake: a failed drop, which the handler must REPORT, the maintainer ). Sets rc, and copy84 = present|absent (the fake container's token copy).
      m84_leg() {
        sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$pidfile" "$T/state/rmcount" "$T/state/hang-rm" "$T/ofifo84"
        mkfifo "$T/ofifo84"
        cat < "$T/ofifo84" > "$T/out-84-$1-$2" & orp=$!
        if [ "$2" = 1 ]; then SL_OUT="$T/ofifo84" SL_ERR="$T/err-84-$1-$2" sum_launch FAKE_DOCKER_HANG=rm2once FAKE_RM_KEEP=1 -- --yes; else SL_OUT="$T/ofifo84" SL_ERR="$T/err-84-$1-$2" sum_launch FAKE_DOCKER_HANG=rm2once -- --yes; fi
        sum_wait_for "$T/state/hang-rm" || b84="$b84 [set-up ($1, keep=$2): the first drop of the token copy did not stall (the token file is not yet published)]"
        if [ "$1" = dead ]; then kill "$orp" 2>/dev/null || :; wait "$orp" 2>/dev/null || :; fi   # the reader is GONE: the next write to stdout is a SIGPIPE
        kill -HUP "$ipid" 2>/dev/null || :; for hp in $(cat "$pidfile" 2>/dev/null); do kill "$hp" 2>/dev/null || :; done   # the stalled drop is ended: the HUP is handled, and the handler's own removal runs normally
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        kill "$orp" 2>/dev/null || :; wait "$orp" 2>/dev/null || :
        if [ -e "$T/state/bootstrap.token" ]; then copy84=present; else copy84=absent; fi
      }
      # the two legs that must be CLEAN: a live reader (the control) and a dead one (the finding)
      for rd in live dead; do
        m84_leg "$rd" "${M84_KEEP_ALL:-0}"   # M84_KEEP_ALL=1 (the named RED, kept): the two clean legs run with the fake that LEAVES the copy: the absence assertion below must then FAIL
        w84=$(grep -c 'the temporary copy of the token in the server container could not be removed' "$T/err-84-$rd-${M84_KEEP_ALL:-0}" || true)
        [ "${M84_KEEP_ALL:-0}" = 1 ] || [ "$w84" = 0 ] || b84="$b84 [($rd) a working removal of the container's copy must be SILENT: the warning words were printed $w84 time(s)]"
        { [ "$rc" = 129 ] && [ -z "$(left84)" ] && [ "$copy84" = absent ] && [ -s "$tp" ] && [ "$(ls -ld "$tp" | cut -c1-10)" = "-rw-------" ]; } || b84="$b84 [($rd) a HUP after the token file was published, stdout $([ "$rd" = dead ] && echo 'a pipe with NO reader' || echo 'a live pipe'): want exit 129, no reservation, no stage file, the container's token copy ABSENT, the token file valid and 0600: rc=$rc left='$(left84)' container copy=$copy84 token=$([ -s "$tp" ] && echo yes || echo NO)]"
      done
      # the NEGATIVE CONTROL (the maintainer ): the same cell with a fake whose cleanup drop LEAVES the copy: the absence test must see the copy (it can FAIL)
      m84_leg dead 1
      [ "$copy84" = present ] || b84="$b84 [negative control: with a fake that leaves the container's token copy at every drop after the stall, the cell's absence test must see the copy PRESENT: it saw '$copy84', so it could not tell]"
      # (the maintainer, the maintainer ) and the failed drop is REPORTED, never silent: the same words as token_copy_drop's, once, on stderr (no value, no path)
      w84=$(grep -c 'install: warning: the temporary copy of the token in the server container could not be removed (it lives only as long as the container)' "$T/err-84-dead-1" || true)
      { [ "$w84" = 1 ] && ! grep -qF -- "$(cat "$tp" 2>/dev/null)" "$T/err-84-dead-1"; } || b84="$b84 [negative control: a FAILED removal of the container's token copy inside the exit handler must be reported once on stderr in the words of token_copy_drop and carry no token value: warnings=$w84]"
    else b84="$b84 [the joined subject could not be built]"; fi
    if [ -z "$b84" ]; then ok "IT-M84  ,  : a HUP that ends the run after the token file was published, with stdout a pipe whose reader has gone (a SIGPIPE at the first write of the exit handler), still ends exit 129 with no reservation, no stage file and the container's token copy ABSENT (the drop that stalled is one-shot, the handler's own removal runs; a working removal is silent) and the token file valid and 0600; the live-pipe control the same; a negative control: with a fake whose removals FAIL and leave the copy the absence test sees it and the exit handler REPORTS the failed drop once on stderr ()"; else bad "IT-M84 a dead stdout pipe at the exit handler" "$b84"; fi
  fi
  # ---- IT-M85 (the maintainer's parity read of the Linux survivor IM-458: row; the maintainer (b)): the exit handler's print of an UNKNOWN STEP STATUS is guarded ('||:', the maintainer 6E3-2): a closed stderr must not stop the handler under errexit before its cleanup. A step (here a machine look that made a stage directory and then ends with status 99, which the installer does not know) ends the run with the step's DEFAULT code (EX_MACHINE, 2), the stage directory removed, whether stderr is live (the words once) or CLOSED (2>&-: a write fails with EBADF; without the guard the handler ends with status 1 and the stage is left).
  if pq_want IT-M85; then
    b85=""
    m85_lane='machine_look() { stage_made=$(mktemp -d "$home_dir/.cortex-install-stage.XXXXXXXX"); return 99; }
prereq_run() { return 0; }'
    for rd in live closed; do
      fresh; mkdir -p "$T/h"; chmod 0700 "$T/h"; mkrel; mkdeploy "$m85_lane"
      if [ "$rd" = closed ]; then env sh "$T/m/mac/install-mac.sh" --project p --lead lead --home "$T/h" --with-backups > "$T/out" 2>&- && rc=0 || rc=$?
      else mrun -- ; fi
      st85=$(ls -A "$T/h" 2>/dev/null | grep -c '^\.cortex-install-stage\.' || true)
      { [ "$rc" = 2 ] && [ "$st85" = 0 ]; } || b85="$b85 [($rd) a step that ends with status 99 (not known to the installer) must end the run with the step's default code 2 and the stage directory removed, stderr $([ "$rd" = closed ] && echo CLOSED || echo live): rc=$rc stage directories left=$st85]"
      if [ "$rd" = live ]; then w85=$(grep -c '^install: machine_look ended with status 99, which the installer does not know$' "$T/out" || true); [ "$w85" = 1 ] || b85="$b85 [(live) the words 'machine_look ended with status 99, which the installer does not know' must be said once: $w85]"; fi
    done
    fresh; mkdeploy
    if [ -z "$b85" ]; then ok "IT-M85 an unknown step status ends the run with the step's default code and the cleanup done, with stderr live (the words once) and with stderr CLOSED (the handler's print is guarded: hale's parity read of IM-458)"; else bad "IT-M85 the handler's print at an unknown step status" "$b85"; fi
  fi

  # ============================================================================================================================================================================================
  # REWORK (the maintainer's read of, row and his follow-ups, ): IT-M50 the read-only refusals come BEFORE anything is installed (-MIKE-01), IT-M51 a change that may have happened is
  # reported as POSSIBLE (-MIKE-02), IT-M52 a trapped exit cleans up what this run holds (-MIKE-03), IT-M53 every Docker probe and the whole wait are bounded (-MIKE-04), IT-M54 Docker Desktop is the APP, not a docker
  # program on PATH (-MIKE-05). Same fakes, same bare Mac; the installed-release home of the non-prerequisite cells (mkrel) is what the refusals read.
  # ============================================================================================================================================================================================
  pq_no_changes() { [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && ! grep -q '^load ' "$T/log"; }
  pq_installed_home() { fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; mkrel; }
  if pq_want IT-M50; then
    b50=""
    if joinpq a; then
      # (a) another --release than the installed one, with software missing (a bare Mac): refused BEFORE the plan; no sudo, brew, download, open
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; pq_installed_home
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 -- --yes; pq_fresh=1
      { pq_refused 1 'a different release is already installed in this home (0.2.1-rc.2)' && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [an installed release differs from --release, tools missing: the refusal must come BEFORE the plan and any change:${pq_why:-} calls=$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')]"
      # (b) an installed release whose stack.env cannot be read: refused before the plan, nothing changed
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; pq_installed_home; printf 'garbage\n' > "$T/h/current/stack.env"
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 -- --yes; pq_fresh=1
      { [ "$rc" != 0 ] && grep -q 'stack.env that cannot be used' "$T/out" && grep -q 'nothing was changed' "$T/out" && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [an installed release with a bad stack.env: the refusal must come BEFORE the plan and any change: rc=$rc]"
      # (c) another --port while the stack is up, tools missing: refused before the plan
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; echo 9999 > "$FAKE_STATE/port"
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 -- --yes; pq_fresh=1
      { pq_refused 1 'the stack is already installed on another port (9999)' && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [the stack is up on another port, tools missing: the refusal must come BEFORE the plan and any change:${pq_why:-}]"
      # (d) the installed release cannot be proven BEFORE the tools exist (the proof needs them): the installs run, then the proof fails, and the message does NOT claim that nothing was changed; the closing lines list what was installed
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; pq_installed_home; sed -i.bak 's/^CORTEX_VERSION=.*/CORTEX_VERSION=0.2.2/' "$T/h/current/stack.env"; rm -f "$T/h/current/stack.env.bak"
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 -- --yes; pq_fresh=1
      { [ "$rc" != 0 ] && grep -q 'could not be verified' "$T/out" && ! grep -q 'nothing was changed' "$T/out" && grep -q 'this run had already changed the Mac outside the Cortex home' "$T/out" && grep -q 'THIS RUN CHANGED' "$T/out" && grep -q 'installed with Homebrew' "$T/out"; } || b50="$b50 [a release proof that needs tools the run had to install: the failure must not say 'nothing was changed' and must list the installs: rc=$rc $(grep 'could not be verified' "$T/out" | head -1 | cut -c1-160)]"
      # (e) the tools are there: the same unproven release is refused BEFORE the plan (Docker Desktop stopped, so a plan would start it) and nothing runs
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; mkdir -p "$PQ_APPS/Docker.app"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"; pq_installed_home; sed -i.bak 's/^CORTEX_VERSION=.*/CORTEX_VERSION=0.2.2/' "$T/h/current/stack.env"; rm -f "$T/h/current/stack.env.bak"
      pq_fresh=0; pqrun a -- --yes; pq_fresh=1
      { [ "$rc" != 0 ] && grep -q 'could not be verified; nothing was changed' "$T/out" && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [the tools are there and the installed release is unproven: refused BEFORE the plan, nothing changed: rc=$rc $(grep 'problem:' "$T/out" | head -1 | cut -c1-140)]"
      # (f) the home is a file, or lies under one: refused BEFORE anything is installed (exit 2), no plan
      pq_reset; : > "$T/hfile"
      pqrun a -- --yes --home "$T/hfile"
      { pq_refused 2 "the install home is not a real directory of yours: $T/hfile" && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [--home is a regular file: refused before the plan:${pq_why:-}]"
      pq_reset; pqrun a -- --yes --home "$T/hfile/sub/h"
      { pq_refused 2 "the install home is not a real directory of yours: $T/hfile/sub/h" && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b50="$b50 [--home lies under a file: refused before the plan:${pq_why:-}]"
      rm -f "$T/hfile"
    else b50="$b50 [the joined subject could not be built]"; fi
    if [ -z "$b50" ]; then ok "IT-M50 the read-only refusals come BEFORE anything is installed (D176-MIKE-01): another --release than the installed one, a stack.env that cannot be read, another --port while the stack is up, an unproven installed release when its tools are there, a home that is a file or under one: no plan, no sudo, brew, download or open; when the proof needs tools the run installs, its failure does not claim 'nothing was changed' and the closing lines list the installs"; else bad "IT-M50 refusals before changes" "$b50"; fi
  fi
  if pq_want IT-M51; then
    b51=""
    if joinpq a; then
      # a brew that fails may have installed some of the formulae: POSSIBLE, said before the command ran; a brew that ends well is recorded as installed BEFORE the tools are looked for
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 FAKE_BREW_FAIL=1 -- --yes
      { pq_refused 3 'brew could not install' && grep -q 'THIS RUN CHANGED' "$T/out" && grep -q 'POSSIBLY, it was started and did not finish cleanly: brew install coreutils findutils gnu-tar python was started' "$T/out"; } || b51="$b51 [brew install fails (it may have installed some): the exit report must list it as POSSIBLE:${pq_why:-}]"
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 FAKE_BREW_PARTIAL=1 -- --yes
      { pq_refused 3 'gtar is still missing' && grep -q 'installed with Homebrew: coreutils findutils gnu-tar python' "$T/out" && ! grep -q 'POSSIBLY.*brew install' "$T/out"; } || b51="$b51 [brew installed several and a tool is still missing: the exit report must list what brew installed (as done, brew ended 0):${pq_why:-}]"
      # Docker's own install command fails or Docker Desktop never answers: POSSIBLE
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"
      pqrun a FAKE_DOCKER_INSTALL_FAIL=1 -- --yes
      { pq_refused 3 "Docker's own install command failed" && grep -q "POSSIBLY, it was started and did not finish cleanly: Docker's install command was started" "$T/out"; } || b51="$b51 [Docker's install command fails: the exit report must list it as POSSIBLE:${pq_why:-}]"
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=auto FAKE_DOCKER_NEVER=1 CORTEX_DOCKER_WAIT=2 -- --yes
      { pq_refused 3 'did not answer within 2 seconds' && grep -q 'POSSIBLY, it was started and did not finish cleanly: Docker Desktop was launched with open -a' "$T/out"; } || b51="$b51 [Docker Desktop never answers: the exit report must say it may be running now (POSSIBLE):${pq_why:-}]"
      # a good run lists them as DONE, with no POSSIBLY line
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"
      pqrun a FAKE_DOCKER_DOWN=auto -- --yes
      { [ "$rc" = 0 ] && grep -q 'THIS RUN CHANGED' "$T/out" && ! grep -q 'POSSIBLY' "$T/out"; } || b51="$b51 [a good run lists what it did as done and nothing as POSSIBLE: rc=$rc]"
    else b51="$b51 [the joined subject could not be built]"; fi
    if [ -z "$b51" ]; then ok "IT-M51 a change that may have happened is reported (D176-MIKE-02): a brew that fails, Homebrew's script that fails or ends without brew, Docker's install command that fails and a Docker Desktop that never answers are listed as POSSIBLE (said before the command ran); a brew that ended well is recorded as installed before its tools are looked for; a good run lists no POSSIBLY"; else bad "IT-M51 possible changes" "$b51"; fi
  fi
  if pq_want IT-M52; then
    b52=""
    if joinpq a; then
      # a TERM while the Docker disk image downloads (the fake curl waits until released): the private download directory is gone when the run has ended; the process id signalled is the installer's own
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release"
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto FAKE_DMG_HANG=1 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      ls "$PQ/tmp"/cortex-prereq.* >/dev/null 2>&1 || b52="$b52 [set-up: the download did not start (no private directory)]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && ! ls "$PQ/tmp"/cortex-prereq.* >/dev/null 2>&1; } || b52="$b52 [TERM during the download: the private download directory must be removed and the exit status be 143: rc=$rc left: $(ls "$PQ/tmp" 2>/dev/null | head -2 | tr '\n' ' ')]"
      # a TERM after the image is attached (Docker's install command waits): the image is ejected by the exit handler BEFORE sudo's credential is dropped, the directory is removed, the possible change is reported
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release"
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto FAKE_INSTALL_HANG=1 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      [ -e "$PQ/attached" ] || b52="$b52 [set-up: the disk image is not attached]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ ! -e "$PQ/attached" ] && ! ls "$PQ/tmp"/cortex-prereq.* >/dev/null 2>&1; } || b52="$b52 [TERM after the attach: the disk image must be ejected, the download directory removed and the exit status be 143: rc=$rc image left=$([ -e "$PQ/attached" ] && echo yes || echo no)]"
      grep -q "POSSIBLY, it was started and did not finish cleanly: Docker's install command was started" "$T/out" || b52="$b52 [TERM after the attach: the possible change is not reported]"
      # the eject (the cleanup) comes BEFORE sudo's cached credential is dropped
      in_order 'HDIUTIL attach' 'DOCKERINSTALL' 'HDIUTIL detach' 'SUDO -k' || b52="$b52 [the eject must run before sudo -k: ${io_why:-}]"
      # a run that ends well ejects ONCE (the cleanup does not eject again)
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"
      pqrun a FAKE_DOCKER_DOWN=auto -- --yes
      { [ "$rc" = 0 ] && [ "$(grep -c '^HDIUTIL detach' "$T/log" || true)" = 1 ]; } || b52="$b52 [a good run ejects once: rc=$rc ejects=$(grep -c '^HDIUTIL detach' "$T/log" || true)]"
    else b52="$b52 [the joined subject could not be built]"; fi
    if [ -z "$b52" ]; then ok "IT-M52 a trapped exit cleans up what this run holds (D176-MIKE-03): a TERM during the download removes the private download directory; a TERM after the disk image was attached ejects it (before sudo's credential is dropped), removes the directory and reports the possible change; a good run ejects once"; else bad "IT-M52 cleanup on a trapped exit" "$b52"; fi
  fi
  if pq_want IT-M53; then
    b53=""; rm -f "$PQ/hang-pids"
    if joinpq a; then
      # a daemon that never answers 'docker info': the LOOK is bounded by CORTEX_DOCKER_PROBE, the plan says it is not answering, and the run ends (no terminal and no --yes: exit 3) within seconds, not after the 30 s of the stall
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      t0=$(date +%s); pqrun a FAKE_DOCKER_HANG=1 CORTEX_DOCKER_PROBE=2 -- ; t1=$(date +%s)
      { pq_refused 3 'a terminal is required to confirm the plan' && grep -qF 'start Docker Desktop' "$T/out" && [ $((t1 - t0)) -lt 20 ]; } || b53="$b53 [a stalled docker info at the look: bounded by CORTEX_DOCKER_PROBE=2, the plan names the start, the run ends in seconds (took $((t1 - t0)) s):${pq_why:-}]"
      # a daemon that stalls after 'open': the wait ends with its own cause within CORTEX_DOCKER_WAIT (plus one second), each probe bounded by the probe and by what is left
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=auto FAKE_DOCKER_HANG=after-open CORTEX_DOCKER_PROBE=40 CORTEX_DOCKER_WAIT=3 -- --yes; t1=$(date +%s)
      { pq_refused 3 'did not answer within 3 seconds' && [ $((t1 - t0)) -lt 20 ]; } || b53="$b53 [a Docker that stalls in the wait (the probe 40 s is longer than the time left): ends with its own cause within CORTEX_DOCKER_WAIT=3 (took $((t1 - t0)) s):${pq_why:-}]"
      # a poll longer than the time left must not overshoot the wait: CORTEX_INSTALL_POLL=40 with a wait of 3 seconds and a Docker that fails fast
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=auto FAKE_DOCKER_NEVER=1 CORTEX_INSTALL_POLL=40 CORTEX_DOCKER_WAIT=3 -- --yes; t1=$(date +%s)
      { pq_refused 3 'did not answer within 3 seconds' && [ $((t1 - t0)) -lt 20 ]; } || b53="$b53 [a poll of 40 s with a wait of 3 s must end within about 3 s (took $((t1 - t0)) s):${pq_why:-}]"
      # CORTEX_DOCKER_PROBE is a plain whole number of seconds from 1
      for pv in abc 0 -1 007; do
        pq_reset; pqrun a CORTEX_DOCKER_PROBE=$pv -- --yes
        { pq_refused 1 'CORTEX_DOCKER_PROBE is not a plain whole number of seconds' && pq_no_changes; } || b53="$b53 [CORTEX_DOCKER_PROBE=$pv must be refused (exit 1) before anything:${pq_why:-}]"
      done
      # the bounded probe ends ITS OWN child: after the stalled look no 'sleep 30.25' of the fake is left running
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done   # the stalled fakes recorded their own process ids: no look at other runs' processes
      [ "$stray" = 0 ] || b53="$b53 [a stalled docker program was left running after the bounded probe ($stray)]"
    else b53="$b53 [the joined subject could not be built]"; fi
    if [ -z "$b53" ]; then ok "IT-M53 every Docker probe and the whole wait are bounded (D176-MIKE-04): a daemon that never answers does not hold back the look (CORTEX_DOCKER_PROBE), the wait ends with its own cause within CORTEX_DOCKER_WAIT even when a probe stalls or the poll is longer than the time left, the stalled program is stopped by its own process id, a bad CORTEX_DOCKER_PROBE is refused"; else bad "IT-M53 bounded probes" "$b53"; fi
  fi
  if pq_want IT-M54; then
    b54=""
    if joinpq a; then
      # a docker program that ANSWERS while there is no Docker Desktop app (another engine): refused, nothing planned or changed (also under --check)
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"
      pqrun a FAKE_DOCKER_DOWN=0 -- --yes
      { pq_refused 3 'is not Docker Desktop' && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b54="$b54 [an answering docker with no Docker.app: refused, no plan, nothing changed:${pq_why:-}]"
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"; fresh
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?
      { pq_refused 3 'is not Docker Desktop' && pq_no_changes; } || b54="$b54 [--check with an answering docker and no Docker.app:${pq_why:-}]"
      # a STALE docker program that does not answer, no Docker.app: Docker Desktop is planned for install and start
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"
      pqrun a FAKE_DOCKER_DOWN=1 --
      { pq_refused 3 'a terminal is required to confirm the plan' && grep -qF 'install Docker Desktop, from docker.com' "$T/out" && grep -qF 'start Docker Desktop' "$T/out" && pq_no_changes; } || b54="$b54 [a stale docker (down) and no Docker.app: the plan must install AND start Docker Desktop:${pq_why:-}]"
      # and with --yes the install really runs (the app is then there)
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; cp "$PQ/docker-fake" "$PQ_PATHBIN/docker"; chmod 755 "$PQ_PATHBIN/docker"
      pqrun a FAKE_DOCKER_DOWN=auto -- --yes
      { [ "$rc" = 0 ] && grep -q '^DOCKERINSTALL ' "$T/log" && [ -d "$PQ_APPS/Docker.app" ]; } || b54="$b54 [a stale docker (down) and no Docker.app, --yes: Docker Desktop must be installed: rc=$rc]"
      # the app is there and docker does not answer: only the start is planned (as before)
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=auto --
      { pq_refused 3 'a terminal is required to confirm the plan' && ! grep -qF 'install Docker Desktop, from docker.com' "$T/out" && grep -qF 'start Docker Desktop' "$T/out"; } || b54="$b54 [Docker.app there, docker down: only the start is planned:${pq_why:-}]"
    else b54="$b54 [the joined subject could not be built]"; fi
    if [ -z "$b54" ]; then ok "IT-M54 Docker Desktop is the app, not a docker program on PATH (D176-MIKE-05): an answering docker with no Docker.app is refused (also under --check) with nothing planned or changed; a stale docker that does not answer with no Docker.app gets Docker Desktop installed and started; with the app there only the start is planned"; else bad "IT-M54 Docker Desktop is the app" "$b54"; fi
  fi
  # ============================================================================================================================================================================================
  # REWORK, ROUND 2 (the maintainer's REWORK of, row: -MIKE-06 to -11): IT-M58 every docker call that produces output is bounded and an interrupted probe is ended (06), IT-M59 the engine that answers must BE Docker Desktop, in the
  # normal run and under --check, before any plan (07, 11), IT-M60 python is present only when it runs and exits 0 (08), IT-M61 a signal during the attach and a failing removal still clean up and keep sudo -k and the exit status (09, 10).
  # ============================================================================================================================================================================================
  pq_strays() { st=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || st=$((st + 1)); done; printf '%s' "$st"; }
  if pq_want IT-M58; then
    b58=""; rm -f "$PQ/hang-pids"
    if joinpq a; then
      # (a) 'docker info' answers and the SECOND call, 'docker compose version', stalls: bounded by CORTEX_DOCKER_PROBE, the refusal is the compose one, in seconds; the same under --check
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=compose CORTEX_DOCKER_PROBE=2 -- --yes; t1=$(date +%s)
      { pq_refused 3 'docker compose is not available' && [ $((t1 - t0)) -lt 25 ]; } || b58="$b58 [docker info answers and docker compose version stalls: bounded, the compose refusal, in seconds (took $((t1 - t0)) s):${pq_why:-}]"
      # (a2) the look's 'docker info' answers and the machine look's own 'docker info' (the second call) stalls
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; rm -f "$T/state/info-calls"
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=info2 CORTEX_DOCKER_PROBE=2 -- --yes; t1=$(date +%s)
      { pq_refused 3 'Docker Desktop is installed but not running' && [ $((t1 - t0)) -lt 25 ]; } || { pq_refused 3 'Docker Desktop' && [ $((t1 - t0)) -lt 25 ]; } || b58="$b58 [the first docker info answers and the SECOND stalls: bounded, the not-running refusal, in seconds (took $((t1 - t0)) s):${pq_why:-}]"
      fresh; t0=$(date +%s)
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=compose CORTEX_DOCKER_PROBE=2 sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?; t1=$(date +%s)
      { pq_refused 3 'docker compose is not available' && [ $((t1 - t0)) -lt 25 ]; } || b58="$b58 [--check with a docker compose that stalls: bounded (took $((t1 - t0)) s):${pq_why:-}]"
      # (b) 'docker port' stalls: it is bounded, and at the EARLY check a stall is not a refusal (the run goes on); at the credential gate (the maintainer, sum_port_ours) a port that cannot be read is a NO: nothing is sent and the run ends exit 6 with 'not attempted', never a hang and never a bearer
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=port CORTEX_DOCKER_PROBE=2 -- --yes; t1=$(date +%s)
      { [ "$rc" = 6 ] && [ $((t1 - t0)) -lt 30 ] && ! grep -q 'already installed on port' "$T/out" && grep -q 'Sign-in as the lead (/v2/whoami) \.* FAILED   (not attempted' "$T/out" && [ ! -s "$FAKE_STATE/whoami.tokens" ]; } || b58="$b58 [docker port stalls: bounded (took $((t1 - t0)) s), not a refusal at the early check, and at the credential gate a NO (exit 6, 'not attempted', no bearer sent): rc=$rc sent=$([ -s "$FAKE_STATE/whoami.tokens" ] && echo yes || echo none)]"
      [ "$(pq_strays)" = 0 ] || b58="$b58 [a stalled docker program was left running after the bounded probes ($(pq_strays))]"
      # (c) the installer is INTERRUPTED while it waits for a stalled probe: the probe is ended by its own process id (the exit handler), no answer file is left, the exit status is 143
      rm -f "$PQ/hang-pids"; pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=1 CORTEX_DOCKER_PROBE=40 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -s "$PQ/hang-pids" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      [ -s "$PQ/hang-pids" ] || b58="$b58 [set-up: the stalled probe did not start]"
      kill -TERM "$ipid" 2>/dev/null || :
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      sleep 1
      { [ "$rc" = 143 ] && [ "$(pq_strays)" = 0 ] && ! ls "$PQ/tmp"/cortex-probe.* >/dev/null 2>&1; } || b58="$b58 [TERM while waiting for a stalled probe: the probe must be ended by its own process id, no answer file left, exit 143: rc=$rc strays=$(pq_strays) files=$(ls "$PQ/tmp" 2>/dev/null | tr '\n' ' ')]"
      # (d) (-MIKE-06, round 3) the SAME under --check, whose first probe runs before the traps of a normal run are armed: TERM and HUP while the look's probe hangs end the probe by its own id, leave no answer file, exit 143, 129 (INT is not asked: a background job of a script's shell starts with INT ignored, and an ignored signal cannot be trapped)
      for sg in TERM:143 HUP:129; do
        rm -f "$PQ/hang-pids"; pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
        fresh; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
        env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=1 CORTEX_DOCKER_PROBE=40 sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 &
        ipid=$!
        w=0; while [ ! -s "$PQ/hang-pids" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
        [ -s "$PQ/hang-pids" ] || b58="$b58 [set-up: the stalled probe of --check did not start]"
        kill -"${sg%%:*}" "$ipid" 2>/dev/null || :
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        sleep 1
        { [ "$rc" = "${sg##*:}" ] && [ "$(pq_strays)" = 0 ] && ! ls "$PQ/tmp"/cortex-probe.* >/dev/null 2>&1; } || b58="$b58 [${sg%%:*} while --check waits for a stalled probe: the probe must be ended by its own process id, no answer file left, exit ${sg##*:}: rc=$rc strays=$(pq_strays) files=$(ls "$PQ/tmp" 2>/dev/null | tr '\n' ' ')]"
      done
    else b58="$b58 [the joined subject could not be built]"; fi
    if [ -z "$b58" ]; then ok "IT-M58 every docker call that produces output is bounded (D176-MIKE-06): 'docker info' answering and then 'docker compose version' stalling, in the run and under --check, a stalling 'docker port' (not a refusal), and an installer that is interrupted while it waits for a stalled probe (a normal run, and --check under TERM and HUP) ends the probe by its own process id (no answer file left, exit 143, 129)"; else bad "IT-M58 every docker call is bounded" "$b58"; fi
  fi
  if pq_want IT-M59; then
    b59=""
    if joinpq a; then
      # Docker Desktop installed (the app is there) but ANOTHER engine selected by a persistent docker context answers: refused, not used; in the run and under --check; and under --check with software missing NO plan is printed first
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_OS=Colima -- --yes
      { pq_refused 3 'is not Docker Desktop' && ! grep -q 'THE PLAN' "$T/out" && pq_no_changes; } || b59="$b59 [the app is there and another engine answers: refused, no plan, nothing changed:${pq_why:-}]"
      fresh
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_OS=Colima sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?
      { pq_refused 3 'is not Docker Desktop' && pq_no_changes; } || b59="$b59 [--check: the app is there and another engine answers:${pq_why:-}]"
      pq_reset; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; fresh
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=0 FAKE_DOCKER_OS=Colima sh "$e25/j-a/install.sh" --check > "$T/out" 2>&1 && rc=0 || rc=$?
      { pq_refused 3 'is not Docker Desktop' && ! grep -q 'THE PLAN\|would change this Mac' "$T/out"; } || b59="$b59 [--check with software missing and another engine answering: the refusal comes BEFORE any plan is printed:${pq_why:-}]"
      # the control: Docker Desktop itself answers: the run goes on
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 -- --yes
      [ "$rc" = 0 ] || b59="$b59 [the control: Docker Desktop answers and the run must go on: rc=$rc]"
      # Docker Desktop is started by the run and ANOTHER engine is the one that then answers: refused after the wait, the change (the start) reported
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=auto FAKE_DOCKER_OS=Colima -- --yes
      { pq_refused 3 'is not Docker Desktop' && grep -q 'Docker Desktop was started' "$T/out"; } || b59="$b59 [Docker Desktop is started and another engine answers afterwards: refused, with the start reported:${pq_why:-}]"
      # (e) (-MIKE-17) the Operating System FIELD, anchored: another engine whose OTHER field carries the phrase ('Labels:... Operating System: Docker Desktop') is not Docker Desktop: refused, run and --check
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; printf 'Labels: a=Operating System: Docker Desktop\n' > "$PQ/fake-info-extra"
      pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_OS=Colima -- --yes
      { pq_refused 3 'is not Docker Desktop' && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ]; } || b59="$b59 [an engine with the phrase in another field must be refused: $(printf '%s' "${pq_why:-}")]"
      rm -f "$PQ/fake-info-extra"
      # (f) (IMM-353: NOT equivalent, the maintainer) an install that was finished with Docker Desktop, Docker Desktop is now stopped, the run STARTS it and ANOTHER engine answers: the finished-install check must not accept that engine: refused, with the start reported
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 -- --yes
      [ "$rc" = 0 ] || b59="$b59 [set-up (f): the first, good run did not end well: rc=$rc]"
      rm -f "$T/state/docker-started"; pq_fresh=0
      pqrun a FAKE_DOCKER_DOWN=auto FAKE_DOCKER_OS=Colima -- --yes; pq_fresh=1
      { pq_refused 3 'is not Docker Desktop' && grep -q 'Docker Desktop was started' "$T/out" && ! grep -q 'installed and running' "$T/out"; } || b59="$b59 [a finished install, Docker Desktop started by the run, ANOTHER engine answers: want exit 3, the start reported, never 'installed and running': rc=$rc ${pq_why:-}]"
    else b59="$b59 [the joined subject could not be built]"; fi
    if [ -z "$b59" ]; then ok "IT-M59 the engine that answers must BE Docker Desktop (D176-MIKE-07, -11, -17; IMM-353): with the app installed and another engine answering (a persistent docker context) the run and --check refuse, before any plan, nothing changed; also when the start of Docker Desktop is followed by another engine's answer (the start is reported); Docker Desktop itself goes on"; else bad "IT-M59 the engine is Docker Desktop" "$b59"; fi
  fi
  if pq_want IT-M60; then
    b60=""
    if joinpq a; then
      # a python3 that prints 'Python 3' and EXITS NON-ZERO is not present: on PATH (with no Homebrew python) and at the fixed Homebrew place; a fixed-place program that cannot run likewise: the plan names python, exit 3 without a terminal, nothing run beyond the look
      mkdir -p "$T/pypath"; printf '#!/bin/sh\necho "Python 3.99.0"\nexit 1\n' > "$T/pypath/python3"; chmod 755 "$T/pypath/python3"
      pq_reset; pq_tools_ok; rm -f "$PQ_HB/bin/python3"; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a PATH="$T/pypath:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_DOCKER_DOWN=0 --
      { [ "$rc" = 3 ] && grep -qF 'install with Homebrew: python' "$T/out" && pq_no_changes; } || b60="$b60 [a python3 on PATH that says Python 3 and exits 1 must leave python MISSING: rc=$rc]"
      for bad_fixed in 'echo "Python 3.99.0"; exit 1' 'exit 126' 'echo "no python here"; exit 0'; do
        pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; printf '#!/bin/sh\n%s\n' "$bad_fixed" > "$PQ_HB/bin/python3"; chmod 755 "$PQ_HB/bin/python3"
        pqrun a FAKE_DOCKER_DOWN=0 --
        { [ "$rc" = 3 ] && grep -qF 'install with Homebrew: python' "$T/out" && pq_no_changes; } || b60="$b60 [a fixed-place python3 that does not run cleanly and say Python 3 ($bad_fixed) must be reported MISSING (planned for install): rc=$rc]"
      done
      # (e) the fixed-place python does not run cleanly but a real Python 3 is on PATH: the plan has no python, the run goes on, and the python the release check and the lint use is the PATH one (py_pick falls through): the broken fixed-place program is never RUN for anything but its --version
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.99.0"; exit 1; }\n: > "%s/bad-fixed-python-used"\nexit 1\n' "$T" > "$PQ_HB/bin/python3"; chmod 755 "$PQ_HB/bin/python3"; rm -f "$T/bad-fixed-python-used"
      mkdir -p "$T/otherpy"; printf '#!/bin/sh\n[ "${1:-}" = --version ] && { echo "Python 3.99.0"; exit 0; }\nexec %s "$@"\n' "$PQ_PY" > "$T/otherpy/python3"; chmod 755 "$T/otherpy/python3"
      pqrun a PATH="$T/otherpy:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" FAKE_DOCKER_DOWN=0 -- --yes
      { [ "$rc" = 0 ] && ! grep -qF 'install with Homebrew: python' "$T/out" && [ ! -e "$T/bad-fixed-python-used" ]; } || b60="$b60 [a fixed-place python3 that does not run cleanly beside a real Python 3 on PATH: the run must go on with the PATH python and never RUN the fixed one (rc=$rc used=$([ -e "$T/bad-fixed-python-used" ] && echo YES || echo no))]"
    else b60="$b60 [the joined subject could not be built]"; fi
    if [ -z "$b60" ]; then ok "IT-M60 python is present only when it RUNS, exits 0 and says Python 3 (D176-MIKE-08): a python3 on PATH or at the fixed Homebrew place that prints 'Python 3' and exits non-zero, that exits 126, or that prints something else is MISSING (the plan names python), nothing run beyond the look; a fixed-place python that does not run cleanly beside a real Python 3 on PATH is skipped: the run goes on with the PATH one and never runs the broken one"; else bad "IT-M60 python readiness" "$b60"; fi
  fi
  if pq_want IT-M61; then
    b61=""
    if joinpq a; then
      # (a) a TERM while the disk image is being ATTACHED (the fake attach waits until released, then mounts): the exit handler ejects what this run mounted, before sudo -k
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release"
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto FAKE_ATTACH_HANG=1 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      [ -f "$PQ/hang-started" ] || b61="$b61 [set-up: the attach did not start]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && [ ! -e "$PQ/attached" ] && ! ls "$PQ/tmp"/cortex-prereq.* >/dev/null 2>&1; } || b61="$b61 [TERM during the attach: the image the attach then mounted must be ejected, the directory removed, exit 143: rc=$rc image left=$([ -e "$PQ/attached" ] && echo yes || echo no)]"
      in_order 'HDIUTIL attach' 'HDIUTIL detach' 'SUDO -k' || b61="$b61 [the eject must follow the attach and come before sudo -k: ${io_why:-}]"
      # (b) a removal that FAILS (a fake rm refuses the download directory): the exit handler still drops sudo's credential, reports, warns and keeps the exit status
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release"
      printf '#!/bin/sh\ncase "$*" in *cortex-prereq*) echo "rm: fake failure" >&2; exit 1 ;; esac\nexec /bin/rm "$@"\n' > "$PQ_PATHBIN/rm"; chmod 755 "$PQ_PATHBIN/rm"
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto FAKE_DMG_HANG=1 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && grep -q '^SUDO -k' "$T/log" && grep -q 'could not be removed' "$T/out"; } || b61="$b61 [a removal that fails in the exit handler: sudo -k must still run, a warning name the directory, the exit status stay 143: rc=$rc sudo-k=$(grep -c '^SUDO -k' "$T/log" || true)]"
      rm -f "$PQ_PATHBIN/rm"; rm -rf "$PQ"/tmp/cortex-prereq.* 2>/dev/null || :
      # (c) (-MIKE-12, round 3) ANOTHER process mounts a volume named Docker while this run downloads (the fake curl is held): the attach that then fails, and the TERM during an attach, eject ONLY the directory this run mounted at, never the other volume
      for c61 in fail term; do
        pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release" "$PQ/attach-started" "$PQ/attach-release"
        fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
        if [ "$c61" = fail ]; then c61e="FAKE_DMG_HANG=1 FAKE_HDIUTIL_FAIL=1"; else c61e="FAKE_DMG_HANG=1 FAKE_ATTACH_HANG=2"; fi
        env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto $c61e CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
        ipid=$!
        w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
        [ -f "$PQ/hang-started" ] || b61="$b61 [set-up ($c61): the download did not start]"
        mkdir -p "$PQ_VOL"; : > "$PQ_VOL/foreign"          # the other process's volume appears in the interval
        rm -f "$PQ/hang-started"; : > "$PQ/hang-release"
        if [ "$c61" = term ]; then
          w=0; while [ ! -f "$PQ/attach-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done   # now the ATTACH is held
          kill -TERM "$ipid" 2>/dev/null || :
          : > "$PQ/attach-release"
        fi
        wait "$ipid" 2>/dev/null && rc=0 || rc=$?
        { [ -e "$PQ_VOL/foreign" ] && ! grep -qF "detach $PQ_VOL" "$T/log" && [ ! -e "$PQ/attached" ] && grep -q "^HDIUTIL detach $PQ/tmp/cortex-prereq\\.[A-Za-z0-9]*/volume" "$T/log"; } || b61="$b61 [another process's volume named Docker ($c61): it must be left alone and only this run's own directory ejected (rc=$rc foreign=$([ -e "$PQ_VOL/foreign" ] && echo kept || echo GONE) attached=$([ -e "$PQ/attached" ] && echo yes || echo no)): $(grep -E '^HDIUTIL' "$T/log" | tr '\n' '|' | cut -c1-300)]"
        rm -rf "$PQ"/tmp/cortex-prereq.* "$PQ_VOL" 2>/dev/null || :
      done
      # (e) an eject that FAILS while the image is still mounted: the run goes on (exit 0) and says so ('could not be ejected: eject it yourself'), naming this run's directory, never /Volumes/Docker
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"   # Homebrew and its tools present, Docker Desktop missing: its install runs (attach, install command, eject)
      pqrun a FAKE_DETACH_FAIL=1 -- --yes
      { [ "$rc" = 0 ] && grep -q 'the disk image is still mounted at .*/volume and the folder .* that holds it is left in place' "$T/out" && ls "$PQ"/tmp/cortex-prereq.*/volume/Docker.app/Contents/MacOS/install >/dev/null 2>&1; } || b61="$b61 [an eject that fails with the image still mounted must be said and its folder KEPT with the mounted files untouched (rc=$rc): $(grep -c 'still mounted' "$T/out" || true) warning(s), kept=$(ls -d "$PQ"/tmp/cortex-prereq.* 2>/dev/null | wc -l | tr -d ' ')]"
      rm -rf "$PQ"/tmp/cortex-prereq.* 2>/dev/null || :
      # (e2) a mounted image that holds something else (no Docker.app): the signature step refuses it, the eject fails: the folder and what is mounted in it are KEPT and the warning does not depend on Docker.app
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"
      pqrun a FAKE_DETACH_FAIL=1 FAKE_MOUNT_OTHER=1 -- --yes
      { [ "$rc" = 3 ] && grep -q 'the disk image is still mounted at .*/volume and the folder .* that holds it is left in place' "$T/out" && ls "$PQ"/tmp/cortex-prereq.*/volume/readme.txt >/dev/null 2>&1; } || b61="$b61 [a mounted image with other content and a failed eject: want exit 3, the warning, the folder and readme.txt kept: rc=$rc kept=$(ls "$PQ"/tmp/cortex-prereq.*/volume 2>/dev/null | tr '\n' ' ')]"
      rm -rf "$PQ"/tmp/cortex-prereq.* 2>/dev/null || :
      # (d) (-MIKE-13, round 3) a TERM while sudo -v VALIDATES (the fake waits until released, then caches the credential): the exit handler drops the credential (sudo -k) although sudo -v had not yet returned when the signal came
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; rm -f "$PQ/hang-started" "$PQ/hang-release"
      fresh; mkdir -p "$T/h"; chmod 700 "$T/h"; printf '[modules]\nenabled = ["records"]\n' > "$T/h/cortex.toml"; rm -rf "${PQ:?}/tmp"; mkdir -p "$PQ/tmp"
      env PATH="$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" TMPDIR="$PQ/tmp" FAKE_SERVER_VERSION=0.2.2 FAKE_LOG="$T/log" FAKE_STATE="$T/state" PQ_TTY_FILE="$PQ/tty" FAKE_DOCKER_DOWN=auto FAKE_SUDO_V_HANG=1 CORTEX_INSTALL_WAIT=2 CORTEX_INSTALL_POLL=1 CORTEX_DOCKER_WAIT=6 sh "$e25/j-a/install.sh" --project p --lead lead --home "$T/h" --release 0.2.2 --from "$e25/fx1/release" --port 8777 --yes > "$T/out" 2>&1 &
      ipid=$!
      w=0; while [ ! -f "$PQ/hang-started" ] && [ "$w" -lt 100 ]; do sleep 0.2; w=$((w + 1)); done
      [ -f "$PQ/hang-started" ] || b61="$b61 [set-up: sudo -v did not start]"
      kill -TERM "$ipid" 2>/dev/null || :; : > "$PQ/hang-release"
      wait "$ipid" 2>/dev/null && rc=0 || rc=$?
      { [ "$rc" = 143 ] && grep -q '^SUDO -k' "$T/log" && [ ! -e "$PQ/sudo-cached" ] && ! grep -q '^MACCURL' "$T/log"; } || b61="$b61 [TERM while sudo -v validates: the credential it then cached must be dropped (sudo -k) and nothing go on: rc=$rc sudo-k=$(grep -c '^SUDO -k' "$T/log" || true) cached=$([ -e "$PQ/sudo-cached" ] && echo STILL || echo dropped)]"
      rm -rf "$PQ"/tmp/cortex-prereq.* 2>/dev/null || :
    else b61="$b61 [the joined subject could not be built]"; fi
    if [ -z "$b61" ]; then ok "IT-M61 the exit handler cleans up whatever happens (D176-MIKE-09, -10, -12, -13): a TERM while the disk image is being attached ejects what the attach then mounted (before sudo -k) and removes the directory; a removal that fails is a warning and sudo -k still runs, the exit status stays 143; a volume named Docker that another process mounts meanwhile is never ejected (the image is mounted at this run's own directory and only that is ejected: after a failed attach and after a TERM during it); a TERM while sudo -v validates still drops the credential; an eject that fails with the image still mounted is said"; else bad "IT-M61 attach window and failing removal" "$b61"; fi
  fi

  # ---- IT-M68 ROUND 4, the maintainer -MIKE-14: the place of the private download and mount directory must not be replaceable by another user: an unsafe TMPDIR (or an ancestor of it) is refused BEFORE sudo, the plan or any download: exit 3, ONE problem, ONE fix, nothing changed; a safe or sticky place goes on -------------------------------------------------------------------------------------------------------------
  if pq_want IT-M68; then
    b68=""
    if joinpq a; then
      h=$T/tmp68; rm -rf "${h:?}"; mkdir -p "$h"
      mkdir -m 0777 "$h/open"; mkdir -m 0755 "$h/safe"; mkdir -m 1777 "$h/sticky"; mkdir -m 0777 "$h/anc"; mkdir -m 0755 "$h/anc/inner"; ln -s "$h/open" "$h/link-to-open"; ln -s "$h/safe" "$h/link-to-safe"
      # a world-writable place without the sticky bit, a link to it, a safe place under a world-writable ancestor: each is refused
      for bad in "$h/open" "$h/link-to-open" "$h/anc/inner"; do
        pq_reset y; pqrun a TMPDIR="$bad" -- --yes
        { pq_refused 3 'could be replaced by another user' && [ "$(pq_calls 'SUDO|MACCURL|BREW|BREWSCRIPT|HDIUTIL|OPEN|DOCKERINSTALL')" = 0 ] && ! grep -q 'THE PLAN' "$T/out" && [ "$(problems)" = 1 ]; } || b68="$b68 [an unsafe place for the downloads ($bad) must be refused BEFORE sudo and the plan, exit 3, ONE problem: rc=$rc ${pq_why:-}]"
      done
      # a safe place (yours, not writable by others), a link to it, and a sticky world-writable one (as /tmp is) go on
      for ok_t in "$h/safe" "$h/link-to-safe" "$h/sticky"; do
        pq_reset y; mkdir -p "$ok_t/p"; pqrun a TMPDIR="$ok_t" -- --yes
        [ "$rc" = 0 ] || b68="$b68 [a safe place ($ok_t) must go on: rc=$rc: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      done
      # the plan's own backstop: a place that is unsafe by the time the directory is made is refused there too (the unsafe place is named by the problem line, the fix says what to set)
      pq_reset y; pqrun a TMPDIR="$h/open" -- --yes
      grep -q 'set TMPDIR to a directory that only you can write' "$T/out" || b68="$b68 [the fix must say to set TMPDIR to a directory that only you can write: $(grep -m1 '^fix:' "$T/out" | cut -c1-120)]"
    else b68="$b68 [the joined subject could not be built]"; fi
    if [ -z "$b68" ]; then ok "IT-M68 D176-MIKE-14: the place of the downloads and the mounted image must not be replaceable by another user: a world-writable place without the sticky bit, a link to one and a safe place under a world-writable ancestor are refused BEFORE sudo, the plan or any download (exit 3, ONE problem, the fix names TMPDIR); a place that is yours, a link to it and a sticky one go on"; else bad "IT-M68 an unsafe place for the downloads" "$b68"; fi
  fi

  # ---- IT-M69 ROUND 4, the maintainer -MIKE-16: every docker inspect (the wait for the containers, the finished-install check, the migrate state) is BOUNDED and ended by its own process id, and the wait has a WALL-CLOCK deadline: a stalled inspect never hangs the installer ------------------------------------------------------------------------------------------------------------------------
  if pq_want IT-M69; then
    b69=""; rm -f "$PQ/hang-pids"
    if joinpq a; then
      # (a) every inspect stalls during the first install: the wait ends by its deadline (CORTEX_INSTALL_WAIT=3) with 'not healthy' (exit 6), within seconds, no stalled program left
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; rm -f "$PQ/hang-pids"
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=inspect CORTEX_DOCKER_PROBE=2 CORTEX_INSTALL_WAIT=3 CORTEX_INSTALL_POLL=1 -- --yes; t1=$(date +%s)
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done
      { [ "$rc" = 6 ] && grep -q 'not healthy after 3 s' "$T/out" && [ $((t1 - t0)) -lt 20 ] && [ "$stray" = 0 ]; } || b69="$b69 [stalled inspects in the wait: want exit 6 'not healthy after 3 s' within seconds and no program left: rc=$rc took=$((t1 - t0))s strays=$stray: $(tail -2 "$T/out" | tr '\n' '|' | cut -c1-140)]"
      # (b) only the MIGRATE inspect stalls: it is bounded, the state is 'missing' (the same as before for an inspect that fails), the run goes on and ends well in seconds
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed; rm -f "$PQ/hang-pids"
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=inspect-migrate CORTEX_DOCKER_PROBE=2 -- --yes; t1=$(date +%s)
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done
      { [ "$rc" = 0 ] && [ $((t1 - t0)) -lt 35 ] && [ "$stray" = 0 ]; } || b69="$b69 [a stalled migrate inspect: want the run to go on and end well in seconds with no program left: rc=$rc took=$((t1 - t0))s strays=$stray]"
      # (c) the FINISHED-install check: a second run whose inspects stall is not 'finished' (unknown state), so the whole sequence runs and its wait ends by its deadline (exit 6), never a hang
      pq_reset; pq_tools_ok; cp "$PQ/fk/brew" "$PQ_HB/bin/brew"; pq_docker_installed
      pqrun a FAKE_DOCKER_DOWN=0 -- --yes; rm -f "$PQ/hang-pids"; pq_fresh=0
      t0=$(date +%s); pqrun a FAKE_DOCKER_DOWN=0 FAKE_DOCKER_HANG=inspect CORTEX_DOCKER_PROBE=2 CORTEX_INSTALL_WAIT=3 CORTEX_INSTALL_POLL=1 -- --yes; t1=$(date +%s); pq_fresh=1
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done
      { [ "$rc" = 6 ] && [ $((t1 - t0)) -lt 45 ] && [ "$stray" = 0 ]; } || b69="$b69 [a second run whose inspects stall: want exit 6 within seconds (the finished check answers 'unknown', the wait ends by its deadline), no program left: rc=$rc took=$((t1 - t0))s strays=$stray]"
      # (b2) (IMM-384, the maintainer/the maintainer ) a TERM while the MIGRATE inspect stalls ends the run PROMPTLY: the bounded probe is registered, so the exit handler ends it; a 'docker inspect' in a command substitution makes the parent wait the whole stall (the fake sleeps 30.25 s)
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; rm -f "$PQ/hang-pids"
      sum_launch FAKE_DOCKER_HANG=inspect-migrate CORTEX_DOCKER_PROBE=60 -- --yes
      sum_wait_for "$PQ/hang-pids" || b69="$b69 [set-up (b2): the migrate inspect did not stall]"
      t0=$(date +%s); kill -TERM "$ipid" 2>/dev/null || :; wait "$ipid" 2>/dev/null && rc=0 || rc=$?; t1=$(date +%s)
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done
      { [ "$rc" = 143 ] && [ $((t1 - t0)) -lt 15 ] && [ "$stray" = 0 ]; } || b69="$b69 [(b2) a TERM while the migrate inspect stalls: want exit 143 PROMPTLY (under 15 s: the handler ends the registered probe; the stall is 30 s) and no program left: rc=$rc took=$((t1 - t0))s strays=$stray]"
      # (c2) (IMM-383) the same for the FINISHED-install check: a second run whose container inspects stall and gets a TERM ends PROMPTLY
      sum_machine; sum_prep_home; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      : > "$PQ/ttyout"; rm -f "$PQ/hang-pids"
      sum_launch FAKE_DOCKER_HANG=inspect CORTEX_DOCKER_PROBE=60 -- --yes
      sum_wait_for "$PQ/hang-pids" || b69="$b69 [set-up (c2): the finished check's inspect did not stall]"
      t0=$(date +%s); kill -TERM "$ipid" 2>/dev/null || :; wait "$ipid" 2>/dev/null && rc=0 || rc=$?; t1=$(date +%s)
      stray=0; for hp in $(cat "$PQ/hang-pids" 2>/dev/null); do ! kill -0 "$hp" 2>/dev/null || stray=$((stray + 1)); done
      { [ "$rc" = 143 ] && [ $((t1 - t0)) -lt 15 ] && [ "$stray" = 0 ]; } || b69="$b69 [(c2) a TERM while the finished-install check's inspect stalls: want exit 143 PROMPTLY (under 15 s) and no program left: rc=$rc took=$((t1 - t0))s strays=$stray]"
    else b69="$b69 [the joined subject could not be built]"; fi
    if [ -z "$b69" ]; then ok "IT-M69 D176-MIKE-16: every docker inspect (the wait for the containers, the finished-install check, the migrate state) is bounded by CORTEX_DOCKER_PROBE and ended by its own process id, and the wait has a wall-clock deadline: stalled inspects end the first install with 'not healthy' (exit 6) in seconds, a stalled migrate inspect is an unknown state and the run goes on, a second run with stalled inspects is not 'finished' and ends by the same deadline; no stalled program is left"; else bad "IT-M69 a stalled docker inspect" "$b69"; fi
  fi
  # ---- IT-M86 (0.2.3 L7, the maintainer (1)): THE SUMMARY'S CONTAINERS LINE AND THE FINISHED-INSTALL CHECK COUNT A CONTAINER RUNNING AND HEALTHY, NOT HEALTHY ALONE. A stopped container keeps its last health field (the maintainer, the sign-in gate already asks for 'running healthy'), so a Containers line or a finished check that read the health field alone called a stopped container up: the line said '2 of 2 running, healthy' for a server that had exited, and a second run took an install whose server was stopped for the FINISHED one and changed nothing. Both now ask docker for the state and the health together ('{{.State.Status}} {{.State.Health.Status}}' = running healthy), like sum_port_ours. (0) the CONTROL: a good run says '2 of 2 running, healthy' and a good second run is the finished one; (a) the SERVER container has exited at the summary (its health field still says healthy): the Containers line is FAILED, '1 of 2 running, healthy', never '2 of 2'; (b) the DATABASE container the same; (c) a second run on a finished install whose server container has exited (health still healthy) is NOT the finished one: the sequence runs again (docker compose is called). The wait for the containers after 'compose up' (wait_healthy) is not changed: it waits for the health field of containers it has just started, and says so ('2 of 2 healthy' in step 5).
  if pq_want IT-M86; then
    b86=""
    if joinpq a; then
      # (0) the CONTROL
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      grep -q 'Containers \.* 2 of 2 running, healthy' "$T/out" || b86="$b86 [the CONTROL (a good run) must say '2 of 2 running, healthy': rc=$rc $(grep -m1 'Containers' "$T/out" | cut -c1-80)]"
      pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      is_again || b86="$b86 [the CONTROL (a good second run) must be the finished one: rc=$rc]"
      # (a) the server container has exited at the summary, its health field still healthy
      sum_machine; rm -f "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_EXITED_LATE=cv2-s5-server -- --yes
      { grep -q 'Containers \.* FAILED   (1 of 2 running, healthy)' "$T/out" && ! grep -q 'Containers \.* 2 of 2 running, healthy' "$T/out"; } || b86="$b86 [(a) the server container has exited: the Containers line must be FAILED (1 of 2 running, healthy): '$(grep -m1 'Containers' "$T/out" | cut -c1-90)']"
      # (b) the database container has exited at the summary
      sum_machine; rm -f "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" FAKE_EXITED_LATE=cv2-s5-db -- --yes
      { grep -q 'Containers \.* FAILED   (1 of 2 running, healthy)' "$T/out" && ! grep -q 'Containers \.* 2 of 2 running, healthy' "$T/out"; } || b86="$b86 [(b) the database container has exited: the Containers line must be FAILED (1 of 2 running, healthy): '$(grep -m1 'Containers' "$T/out" | cut -c1-90)']"
      # (c) a second run whose server container has exited is not the finished one
      sum_machine; rm -f "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      rm -f "$FAKE_STATE/summary-phase"; : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" FAKE_EXITED=cv2-s5-server -- --yes; pq_fresh=1
      grep -qE '^compose ' "$T/log" || b86="$b86 [(c) a second run whose server container has exited was taken for the finished install: docker compose was not called]"
    else b86="$b86 [the joined subject could not be built]"; fi
    if [ -z "$b86" ]; then ok "IT-M86 (0.2.3 L7) the Containers line and the finished-install check count a container running AND healthy: a server or database container that has exited (its health field still healthy) makes the line FAILED (1 of 2 running, healthy), and a second run on such an install is not the finished one"; else bad "IT-M86 the containers counted by their health field alone" "$b86"; fi
  fi
  # ---- IT-M87 (0.2.3 L8, the Mac half; the maintainer, item 09): a token file of the lead in the home that group or others can READ is never used, sent or shown (: a candidate must be a plain file of yours with mode 0600 or 0400); a stale one is still a credential file that others can read, so the run says so: ONE warning that names the HOME (never the file: a stop names a token path only for a file THIS run published), how many and the fix; the run goes on and the file is left as it was. A private file of the same kind adds nothing, and a home without such a file gets no warning. The same words as the Linux installer's (IT-90d).
  if pq_want IT-M87; then
    b87=""; m87() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }   # portable: ok the GNU form first, BSD stat -f is the fallback
    if joinpq a; then
      sum_machine; : > "$PQ/ttyout"; sum_run a "$PQ/ttyout" -- --yes
      [ "$(grep -c 'token file.* can be read by group or others' "$T/out" || true)" = 0 ] || b87="$b87 [a first run warned about a token file that is private]"
      printf 'stale\n' > "$T/h/lead.token.20261101T000001Z"; chmod 0600 "$T/h/lead.token.20261101T000001Z"
      printf 'stale\n' > "$T/h/lead.token.20261101T000000Z"; chmod 0644 "$T/h/lead.token.20261101T000000Z"
      : > "$PQ/ttyout"; pq_fresh=0; pqrun a FAKE_DOCKER_DOWN=0 PQ_TTY_FILE="$PQ/ttyout" -- --yes; pq_fresh=1
      [ "$(grep -c '^install: warning: .*token file.* can be read by group or others' "$T/out" || true)" = 1 ] || b87="$b87 [the second run did not print exactly one warning about a non-private token file: $(grep -c 'can be read by group or others' "$T/out" || true)]"
      grep -qF "1 token file of lead lead in $T/h can be read by group or others" "$T/out" || b87="$b87 [the warning does not say '1 token file of lead lead in <home> can be read by group or others': '$(grep -m1 'can be read by group or others' "$T/out" | cut -c1-160)']"
      ! grep -F 'can be read by group or others' "$T/out" | grep -qF '20261101T00000' || b87="$b87 [the warning names a token file (it must name the home only)]"
      [ "$(m87 "$T/h/lead.token.20261101T000000Z")" = 644 ] || b87="$b87 [the non-private file was changed (mode $(m87 "$T/h/lead.token.20261101T000000Z"))]"
      [ "$(cat "$T/h/lead.token.20261101T000000Z")" = stale ] || b87="$b87 [the non-private file was changed]"
    else b87="$b87 [the joined subject could not be built]"; fi
    if [ -z "$b87" ]; then ok "IT-M87 (0.2.3 L8, Mac) a token file of the lead that group or others can read is warned about once, by the home's name and the count, never by the file's name; the file is left as it was and a private one adds nothing"; else bad "IT-M87 the warning about a non-private token file" "$b87"; fi
  fi
  # ---- IT-M88 (0.2.3 H4 part 1, the Mac half; the design notes section 2, the maintainer Q2): THE INSTALLATION CREDENTIAL OPTION IS CHECKED BEFORE ANYTHING IS READ, MADE OR STARTED (the Linux IT-246's twin). Every invalid form ends exit 1 with ONE problem line 'the installation credential option is not valid: <why>', ONE fix line and NO docker call; every valid form passes the checks, which the cell sees by appending --port 8501 (the live v1 port, refused by the NEXT check of the argument phase: 'belongs to the live v1 stack'). The label is exactly kos or nuvo; the operator is 1 to 64 of letters, digits, _ and -, by default the login name (id -un) when it is such a name; root is refused; --operator alone, and the option with --reissue-token, --check or --no-start, are refused. Nothing comes from the environment: an exported label, operator or flag changes nothing.
  if pq_want IT-M88; then
    b88=""
    if joinpq a; then
      mkdir -p "$PQ/bin-root88" "$PQ/bin-badname88" "$PQ/bin-carol88"
      printf '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$PQ/bin-root88/id"
      printf '#!/bin/sh\n[ "$1" = -un ] && { echo "bad name!"; exit 0; }\nexec /usr/bin/id "$@"\n' > "$PQ/bin-badname88/id"
      printf '#!/bin/sh\n[ "$1" = -un ] && { echo carol; exit 0; }\nexec /usr/bin/id "$@"\n' > "$PQ/bin-carol88/id"
      chmod +x "$PQ/bin-root88/id" "$PQ/bin-badname88/id" "$PQ/bin-carol88/id"
      op64=$(printf 'a%.0s' $(seq 64)); op65=$(printf 'a%.0s' $(seq 65))
      m88_text() { grep -m1 -E '^(problem|install): ' "$T/out" | cut -c1-110; }
      u88() { # u88 DESCRIPTION usage|ok ARGUMENT...: one run of the joined installer (the argument phase only: --port 8501 ends it). u88_why (set on the line BEFORE the call, cleared here) is the REASON the usage problem must carry (0.2.3 H4 rework 13, IM-807's twin IMM-565): another refusal of the same family must not pass for this one
        u_d=$1; u_w=$2; u_y=${u88_why:-}; u88_why=''; shift 2
        pqrun a -- "$@" --port 8501
        if [ "$u_w" = usage ]; then
          { [ "$rc" = 1 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && grep -q '^problem: the installation credential option is not valid: ' "$T/out" && ! grep -q 'live v1 stack' "$T/out" && [ ! -s "$T/log" ]; } || b88="$b88 [$u_d: want exit 1, ONE usage problem and fix, no docker call: rc=$rc problems=$(grep -c '^problem: ' "$T/out" || true) text='$(m88_text)']"
          [ -z "$u_y" ] || grep -qF "problem: the installation credential option is not valid: $u_y" "$T/out" || b88="$b88 [$u_d: want the usage problem to give the reason '$u_y': text='$(m88_text)']"
        else
          { [ "$rc" = 1 ] && grep -q 'belongs to the live v1 stack' "$T/out" && ! grep -q 'installation credential' "$T/out"; } || b88="$b88 [$u_d: want to pass the checks and reach the live-port refusal: rc=$rc text='$(m88_text)']"
        fi
      }
      u88_why='the label must be kos or nuvo'; u88 "label kos2" usage --installation-credential kos2 --operator alice
      u88_why='the label must be kos or nuvo'; u88 "label KOS (case)" usage --installation-credential KOS --operator alice
      u88_why='the label must be kos or nuvo'; u88 "label empty" usage --installation-credential '' --operator alice
      u88_why='the label must be kos or nuvo'; u88 "label with a space" usage --installation-credential 'kos nuvo' --operator alice
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator empty" usage --installation-credential kos --operator ''
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator with a space" usage --installation-credential kos --operator 'a b'
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator with a semicolon" usage --installation-credential kos --operator 'a;b'
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator with a command substitution" usage --installation-credential kos --operator '$(touch x)'
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator with a slash" usage --installation-credential kos --operator a/b
      u88_why='--operator must be 1 to 64 letters, digits, _ or -'; u88 "operator of 65 characters" usage --installation-credential kos --operator "$op65"
      u88_why='--operator is only for --installation-credential'; u88 "operator without the flag" usage --operator alice
      u88_why='it cannot be combined with --reissue-token or --check'; u88 "with --reissue-token" usage --installation-credential kos --operator alice --reissue-token
      u88_why='it cannot be combined with --reissue-token or --check'; u88 "with --check" usage --installation-credential kos --operator alice --check
      u88_why='it needs the stack to start: not with --no-start'; u88 "with --no-start" usage --installation-credential kos --operator alice --no-start
      pqrun a PATH="$PQ/bin-root88:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" -- --installation-credential kos --operator alice --port 8501
      { [ "$rc" = 1 ] && grep -q '^problem: the installation credential option is not valid: ' "$T/out" && [ ! -s "$T/log" ]; } || b88="$b88 [as root: want a usage refusal before anything: rc=$rc text='$(m88_text)']"
      pqrun a PATH="$PQ/bin-badname88:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" -- --installation-credential kos --port 8501
      { [ "$rc" = 1 ] && grep -q '^problem: the installation credential option is not valid: ' "$T/out" && [ ! -s "$T/log" ]; } || b88="$b88 [no --operator and a login name that is not an operator name: want a usage refusal: rc=$rc text='$(m88_text)']"
      u88 "kos with an operator" ok --installation-credential kos --operator alice
      u88 "nuvo with an operator of letters, digits, _ and -" ok --installation-credential nuvo --operator A_b-9
      u88 "an operator of 64 characters" ok --installation-credential kos --operator "$op64"
      u88 "the option after --operator" ok --operator alice --installation-credential kos
      pqrun a PATH="$PQ/bin-carol88:$PQ_PATHBIN:$T/bin-curl:$PQ/fb:${PATH#"$T/bin:"}" -- --installation-credential kos --port 8501
      { [ "$rc" = 1 ] && grep -q 'belongs to the live v1 stack' "$T/out" && ! grep -q 'installation credential' "$T/out"; } || b88="$b88 [no --operator, login name carol: want the default accepted: rc=$rc text='$(m88_text)']"
      pqrun a CORTEX_INSTALLATION_CREDENTIAL=bogus INSTALLATION_CREDENTIAL=bogus CORTEX_OPERATOR=evil OPERATOR=evil SUDO_USER=evil inst_cred_label=bogus inst_cred_operator=evil inst_cred_given=1 inst_cred_op_given=1 -- --port 8501
      { [ "$rc" = 1 ] && grep -q 'belongs to the live v1 stack' "$T/out" && ! grep -q 'installation credential' "$T/out"; } || b88="$b88 [the caller's environment changed the argument phase: rc=$rc text='$(m88_text)']"
      pqrun a -- --installation-credential
      { [ "$rc" = 1 ] && grep -q 'needs a value' "$T/out"; } || b88="$b88 [--installation-credential as the last argument: want 'needs a value', exit 1: rc=$rc]"
      sh "$e25/j-a/install.sh" --help > "$T/out" 2>&1 || :
      { grep -q -- '--installation-credential kos|nuvo' "$T/out" && grep -q -- '--operator ID' "$T/out"; } || b88="$b88 [the usage does not show --installation-credential kos|nuvo and --operator ID]"
    else b88="$b88 [the joined subject could not be built]"; fi
    if [ -z "$b88" ]; then ok "IT-M88 (0.2.3 H4 part 1, Mac) the installation credential option is checked before anything: the label kos or nuvo, the operator 1 to 64 of [A-Za-z0-9_-] (default the login name), root, --operator alone, --reissue-token, --check and --no-start refused with ONE problem and fix and no docker call; the valid forms pass; the environment changes nothing"; else bad "IT-M88 the installation credential option" "$b88"; fi
  fi
  # ======================================================================================================================================================================================
  # 0.2.3 H4 piece 2, THE MAC HALF (the maintainer and; the Linux IT-247 to IT-253, IT-260 and IT-262 are the twins): THE INSTALLATION CREDENTIAL STEP. After the lead's token the installer asks the server's core ONCE (cortex-server
  # install-credential issue --label L --operator O --reason install.issue_credential --token-file /run/cortex/installation.L.token), copies the value out of the container into a private stage (0600 from the first byte), publishes
  # <home>/installation.L.token by the no-replace link, removes the container copy, and tests it with ONE probe (GET /v2/install/interface, the bearer on stdin, behind the running-healthy and loopback-port gate). NOT RUN ON A MAC: the
  # cells run the joined installer against the suite's fakes; the fake core, its copy-out, its probe and its signals are the suite's (the Linux fake's twins). The real core's behaviour is the maintainer's and is checked against his branch.
  # ======================================================================================================================================================================================
  h4m_mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }   # portable: ok the GNU form first, BSD stat -f is the fallback
  h4m_run() { # h4m_run [VAR=value...] -- ARGS...: one run of the joined installer on the prepared machine (a fresh home and state unless pq_fresh=0), --yes, an empty terminal file; sets rc, $T/out (stdout and stderr), $T/log
    hr_env=""; while [ "$#" -gt 0 ] && [ "$1" != -- ]; do hr_env="$hr_env $1"; shift; done; [ "$#" -eq 0 ] || shift
    : > "$PQ/ttyout"
    # shellcheck disable=SC2086
    sum_run a "$PQ/ttyout" $hr_env -- --yes "$@"
  }
  h4m_pair_once() { # h4m_pair_once FILE LABEL PATH: the LABEL line, then PATH alone on the next line, exactly once; PATH nowhere else in FILE
    [ "$(grep -c -x -F -- "$2" "$1" || true)" = 1 ] || return 1
    [ "$(grep -c -x -F -- "$3" "$1" || true)" = 1 ] || return 1
    [ "$(grep -A1 -x -F -- "$2" "$1" | sed -n 2p)" = "$3" ] || return 1
    [ "$(grep -c -F -- "$3" "$1" || true)" = 1 ]
  }
  h4m_flat() { tr -s ' \n' ' ' < "$T/out"; }   # the summary wraps at 78 columns: a sentence is checked flattened

  # ---- IT-M89 (the Linux IT-247's twin): THE FIRST RUN ISSUES, COPIES OUT, PUBLISHES AND PROBES, for kos and for nuvo: the core ONCE with the label, the operator, the reason install.issue_credential and the in-container file by their exact names; the file published 0600 holding the issued value with NO final newline; the container copy removed BEFORE the first probe; no stage; ONE probe with the two headers, in the order bootstrap, issue, removal, probe; a failed post-publication removal stops with inst_cred_copy_left and no probe; the value in no log and not in the output; the summary says 'Installation credential (<label>)... ok (0600, path below)'
  if pq_want IT-M89; then
    b89=""
    if joinpq a; then
      sum_machine
      for h4l in kos nuvo; do
        h4m_run -- --installation-credential "$h4l" --operator alice
        h4f="$T/h/installation.$h4l.token"; h4v=$(cat "$T/state/ic.active.$h4l" 2>/dev/null || :)
        [ "$rc" = 0 ] || b89="$b89 [$h4l: the first run did not finish: rc=$rc $(tail -1 "$T/out" | cut -c1-80)]"
        { [ -n "$h4v" ] && [ -f "$h4f" ] && [ "$(h4m_mode "$h4f")" = 600 ] && [ "$(cat "$h4f")" = "$h4v" ] && [ "$(wc -c < "$h4f" | tr -d ' ')" = "${#h4v}" ]; } || b89="$b89 [$h4l: the file is not the issued value, 0600, without a final newline]"
        { [ "$(grep -c '^install-credential ' "$T/state/ic.calls" 2>/dev/null || true)" = 1 ] && grep -qxF "install-credential issue label=$h4l operator=alice reason=install.issue_credential file=/run/cortex/installation.$h4l.token" "$T/state/ic.calls"; } || b89="$b89 [$h4l: the core was not called ONCE with the label, the operator, the reason and the file by their exact names: $(head -2 "$T/state/ic.calls" 2>/dev/null | tr '\n' '|' | cut -c1-200)]"
        [ ! -e "$T/state/ctr-_run_cortex_installation.$h4l.token" ] || b89="$b89 [$h4l: the copy in the container was not removed]"
        [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b89="$b89 [$h4l: a stage was left in the home]"
        h4b=$(grep -n 'cortex-server bootstrap' "$T/log" | head -1 | cut -d: -f1); h4i=$(grep -n 'cortex-server install-credential issue' "$T/log" | head -1 | cut -d: -f1); h4p=$(grep -n '/v2/install/interface' "$T/log" | head -1 | cut -d: -f1)
        { [ -n "$h4b" ] && [ -n "$h4i" ] && [ -n "$h4p" ] && [ "$h4b" -lt "$h4i" ] && [ "$h4i" -lt "$h4p" ]; } || b89="$b89 [$h4l: the order bootstrap, issue, probe is not kept: $h4b $h4i $h4p]"
        h4r=$(awk -v issue="$h4i" -v probe="$h4p" -v call="exec cv2-s5-server rm -f /run/cortex/installation.$h4l.token" 'NR > issue && NR < probe && $0 == call { print NR; exit }' "$T/log")
        [ -n "$h4r" ] || b89="$b89 [$h4l: the published container copy was not removed before the first interface probe]"
        [ "$(grep -c '/v2/install/interface' "$T/log" || true)" = 1 ] || b89="$b89 [$h4l: the probe was not made exactly once]"
        { grep '/v2/install/interface' "$T/log" | grep -qF 'X-Reason: install.interface_probe' && grep '/v2/install/interface' "$T/log" | grep -qF 'X-On-Behalf-Of: person:alice'; } || b89="$b89 [$h4l: the probe did not carry the reason key and the operator]"
        ! grep -qF -- "$h4v" "$T/log" "$T/out" || b89="$b89 [$h4l: the issued value is in the log or the output]"
        ! grep -q 'left alone' "$T/out" || b89="$b89 [$h4l: the installation credential file was reported as a stray of the home: $(grep -m1 'left alone' "$T/out" | cut -c1-110)]"
        grep -Eq "Installation credential \\($h4l\\) \\.+ ok   \\(0600, path below\\)" "$T/out" || b89="$b89 [$h4l: the summary does not say 'Installation credential ($h4l) ... ok   (0600, path below)': $(grep -m1 'Installation credential' "$T/out" | cut -c1-90)]"
        [ -f "$T/h/lead.token" ] || b89="$b89 [$h4l: the lead's file is missing]"
      done
      h4m_run FAKE_IC_RM_FAIL=1 -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q '^problem: the installation credential was published, but its temporary copy in the server container could not be removed' "$T/out"; } || b89="$b89 [failed removal after publication did not stop with inst_cred_copy_left: rc=$rc]"
      [ -f "$T/h/installation.kos.token" ] || b89="$b89 [failed removal was not exercised after publication]"
      [ "$(grep -c '/v2/install/interface' "$T/log" || true)" = 0 ] || b89="$b89 [the interface was probed after removal of the container copy failed]"
    else b89="$b89 [the joined subject could not be built]"; fi
    if [ -z "$b89" ]; then ok "IT-M89 (0.2.3 H4, Mac) the first run issues the installation credential once (the label, the operator, the reason and the file by their exact names), copies it out, publishes it 0600 without a final newline, removes the container copy before probing once for kos and nuvo, and stops without a probe on failed removal"; else bad "IT-M89 the installation credential step" "$b89"; fi
  fi

  # ---- IT-M90 (the Linux IT-248's twin, with the order oracle of the maintainer's H4-R5): THE CORE'S OUTPUT IS NEVER PRINTED and a failure says what it cannot know. A core that writes a recognisable value to its stderr AND its stdout and fails (fail), or refuses with a closed name and the value (refuse), or makes a value that is not a credential (badvalue): exit 7, ONE problem and ONE fix, the closed name only (lingering_off) when the core gave one, 'a credential may exist on the server without its file' and the reissue command named, never 'no credential exists'; the value in no output, log or file of the home; the lead's file stays published; no installation file, stage or container copy is left; EVERY removal of the container copy comes BEFORE the stop's problem line (at once, not by the exit handler after it)
  if pq_want IT-M90; then
    b90=""
    if joinpq a; then
      sum_machine
      for h4m in fail refuse refusenoisy refusestdout refuseexit2 existsnoisy existsstdout existsexit2 badvalue; do   # (0.2.3 H4 rework 13, the maintainer point 1) only the AGREED record (exit 1, stderr exactly one closed name) gives a name: 'refuse' does; the six after it are records that are NOT agreed: each is an UNKNOWN failure, the fixed recovery message, never the name and NEVER a skip
        case $h4m in
          badvalue) h4m_run FAKE_IC_ORDER_OUT="$T/out" FAKE_IC_VALUE=notacredentialDECOY -- --installation-credential kos --operator alice ;;
          *) h4m_run FAKE_IC_ORDER_OUT="$T/out" FAKE_IC_MODE=$h4m FAKE_IC_VALUE=ctx2_DECOYVALUE0123456789 -- --installation-credential kos --operator alice ;;
        esac
        [ "$rc" = 7 ] || b90="$b90 [$h4m: want exit 7: rc=$rc]"
        { [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ]; } || b90="$b90 [$h4m: want ONE problem and ONE fix]"
        h4fl=$(h4m_flat)
        printf '%s' "$h4fl" | grep -q 'a credential may exist on the server without its file' || b90="$b90 [$h4m: the problem does not say a credential may exist without its file]"
        printf '%s' "$h4fl" | grep -q 'cortex install-credential reissue --label kos' || b90="$b90 [$h4m: the fix does not name the reissue command]"
        ! grep -qiE 'no credential exists' "$T/out" || b90="$b90 [$h4m: the failure claims no credential exists]"
        ! grep -rqF 'DECOY' "$T/out" "$T/log" "$T/h" "$T/state/ic.calls" || b90="$b90 [$h4m: the core's value is in the output, a log or a file of the home]"
        [ "$h4m" != refuse ] || grep -q 'lingering_off' "$T/out" || b90="$b90 [refuse: the closed name lingering_off is not shown]"
        case $h4m in refuse) ;; *) ! grep -q 'lingering_off' "$T/out" || b90="$b90 [$h4m: a record that is not the agreed one gave the closed name lingering_off: the substring match is back]" ;; esac   # (0.2.3 H4 rework 13)
        ! grep -q 'exists on the server' "$T/out" || b90="$b90 [$h4m: an unknown failure was taken for the exists name and ended as a SKIP ('exists on the server'): $(grep -m1 'exists on the server' "$T/out" | cut -c1-90)]"   # (0.2.3 H4 rework 13) the generic text says 'may exist', the skip says 'exists'
        [ -f "$T/h/lead.token" ] || b90="$b90 [$h4m: the lead's file is missing]"
        [ ! -e "$T/h/installation.kos.token" ] || b90="$b90 [$h4m: an installation file was published]"
        [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b90="$b90 [$h4m: a stage was left]"
        [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b90="$b90 [$h4m: the copy in the container was left]"
        { [ -s "$T/state/ic.rm.order" ] && ! grep -q after-problem "$T/state/ic.rm.order"; } || b90="$b90 [$h4m: the container copy was not removed AT ONCE: every removal must come before the stop's problem line, none from the exit handler after it (the observer must have seen the pre-clean): $(tr '\n' ' ' < "$T/state/ic.rm.order" 2>/dev/null | cut -c1-70)]"
      done
    else b90="$b90 [the joined subject could not be built]"; fi
    if [ -z "$b90" ]; then ok "IT-M90 (0.2.3 H4, Mac) the core's stderr and stdout are never printed (a failing core, a refusing core and a value that is not a credential): exit 7, one problem and fix, a closed name only, 'a credential may exist on the server without its file' and the reissue named, the container copy removed at once, nothing left behind"; else bad "IT-M90 the core's output and a failed step" "$b90"; fi
  fi

  # ---- IT-M91 (the Linux IT-249's twin, with the maintainer's Q8 words of ): THE RE-RUN TABLE, one state after the other. (a) the file present and private and the probe passes: no call to the core, 'ok (already issued)', one probe; (b) the probe says 401 (revoked): STOP, the file unchanged, NO second call to the core (never an automatic reissue); (c) the file present and readable by group: refused BEFORE any request (no probe in the log), the file unchanged; (d) the file ABSENT and the core says a credential exists: a SKIP, exit 0, the step 'skipped (exists on the server; no file here)' and the ONE sentence 'If KOS did not take it into custody, run cortex install-credential reissue --label kos (it revokes the existing credential).', a warning on stderr, the refused call is the only extra call, no file; (e) the probe answers something else (500): stop, the file kept; (f) the server not running healthy: stop before any request (no probe), the file kept
  if pq_want IT-M91; then
    b91=""
    if joinpq a; then
      sum_machine
      h4m_run -- --installation-credential kos --operator alice
      h4f="$T/h/installation.kos.token"; h4v=$(cat "$h4f" 2>/dev/null || :)
      { [ "$rc" = 0 ] && [ -n "$h4v" ]; } || b91="$b91 [the first run did not issue: rc=$rc]"
      pq_fresh=0
      h4m_run -- --installation-credential kos --operator alice
      { [ "$rc" = 0 ] && grep -Eq 'Installation credential \(kos\) \.+ ok   \(already issued\)' "$T/out" && [ "$(grep -c '^install-credential ' "$T/state/ic.calls")" = 1 ] && [ "$(cat "$h4f")" = "$h4v" ] && [ "$(grep -c '/v2/install/interface' "$T/log")" = 1 ]; } || b91="$b91 [(a) present, private, probe passes: want exit 0, 'ok   (already issued)', no new core call, one probe: rc=$rc calls=$(grep -c '^install-credential ' "$T/state/ic.calls") probes=$(grep -c '/v2/install/interface' "$T/log") text='$(grep -m1 'Installation credential' "$T/out" | cut -c1-80)']"
      rm -f "$T/state/ic.active.kos"
      h4m_run -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'refused by the server' "$T/out" && [ "$(grep -c '^install-credential ' "$T/state/ic.calls")" = 1 ] && [ "$(cat "$h4f")" = "$h4v" ]; } || b91="$b91 [(b) the probe says 401: want exit 7, 'refused by the server', NO second core call, the file unchanged: rc=$rc calls=$(grep -c '^install-credential ' "$T/state/ic.calls" || true)]"
      printf '%s' "$h4v" > "$T/state/ic.active.kos"
      if [ -f "$h4f" ]; then chmod 644 "$h4f" || b91="$b91 [(c) the fixture: the installation file could not be made readable by group]"; else b91="$b91 [(c) the fixture: there is no installation file to test]"; fi
      h4m_run -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'not a private regular file of yours' "$T/out" && ! grep -q '/v2/install/interface' "$T/log" && [ "$(h4m_mode "$h4f")" = 644 ]; } || b91="$b91 [(c) readable by group: want exit 7 'not a private regular file of yours' and NO request: rc=$rc probes=$(grep -c '/v2/install/interface' "$T/log") text='$(grep -m1 '^problem' "$T/out" | cut -c1-80)']"
      { [ ! -f "$h4f" ] || chmod 600 "$h4f"; } || b91="$b91 [(d) the fixture: the installation file could not be made private again]"
      rm -f "$h4f" "$h4f.shown"
      h4m_run -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      { [ "$rc" = 0 ] && printf '%s' "$h4fl" | grep -Eq 'Installation credential \(kos\) \.+ skipped \(exists on the server; no file here\)' && printf '%s' "$h4fl" | grep -qF 'If KOS did not take it into custody, run cortex install-credential reissue --label kos (it revokes the existing credential).' && ! printf '%s' "$h4fl" | grep -q 'held by KOS' && [ ! -e "$h4f" ] && [ "$(grep -c '^install-credential ' "$T/state/ic.calls")" = 2 ] && ! grep -v '^install-credential issue ' "$T/state/ic.calls" | grep -q . && grep -q '^install: warning: a credential for kos exists on the server and no file of it is present in ' "$T/out"; } || b91="$b91 [(d) file absent, the core says a credential exists: want a SKIP (exit 0, the step, the ONE sentence, a warning), no file, only the refused issue call extra: rc=$rc calls=$(grep -c '^install-credential ' "$T/state/ic.calls") text='$(grep -m1 'Installation credential' "$T/out" | cut -c1-100)']"
      printf '%s' "$h4v" > "$h4f"; chmod 600 "$h4f"
      h4m_run FAKE_IC_PROBE_HTTP=500 -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'could not be tested' "$T/out" && [ "$(cat "$h4f")" = "$h4v" ]; } || b91="$b91 [(e) the probe answers 500: want exit 7 'could not be tested', the file kept: rc=$rc]"
      h4m_run FAKE_EXITED=cv2-s5-server -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'not running healthy' "$T/out" && ! grep -q '/v2/install/interface' "$T/log" && [ "$(cat "$h4f")" = "$h4v" ]; } || b91="$b91 [(f) the server not running healthy: want exit 7 'not running healthy' and NO request: rc=$rc probes=$(grep -c '/v2/install/interface' "$T/log" || true)]"
      pq_fresh=1
    else b91="$b91 [the joined subject could not be built]"; fi
    if [ -z "$b91" ]; then ok "IT-M91 (0.2.3 H4, Mac) the re-run table: present and valid is 'already issued' with no core call; 401 stops and never reissues; a file readable by group is refused before any request; absent while a credential exists is a skip with the ruled words (the one sentence about KOS's custody and the reissue); another probe answer or an unhealthy server stops before the bearer is sent, the file kept"; else bad "IT-M91 the re-run table" "$b91"; fi
  fi

  # ---- IT-M92 (the Linux IT-250's twin): the gate stands in front of the probe of a NEW credential too: the server stops right after the issue: exit 7 'not running healthy', NO probe request in the log, the new file is in the home (published), no stage, no container copy
  if pq_want IT-M92; then
    b92=""
    if joinpq a; then
      sum_machine
      h4m_run FAKE_IC_SERVER_DOWN_AFTER_ISSUE=1 -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'not running healthy' "$T/out" && ! grep -q '/v2/install/interface' "$T/log" && [ -f "$T/h/installation.kos.token" ] && [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] && [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ]; } || b92="$b92 [the server stopped after the issue: want exit 7 'not running healthy', NO request, the file published, no stage or copy: rc=$rc probes=$(grep -c '/v2/install/interface' "$T/log") text='$(grep -m1 '^problem' "$T/out" | cut -c1-90)']"
    else b92="$b92 [the joined subject could not be built]"; fi
    if [ -z "$b92" ]; then ok "IT-M92 (0.2.3 H4, Mac) the gate stands in front of the probe of a new credential: a server that stopped after the issue ends the run with no request, the file published, no stage or container copy"; else bad "IT-M92 the gate before the probe" "$b92"; fi
  fi

  # ---- IT-M93 (the Linux IT-251 and IT-252's twins): THE PRE-CLEAN REMOVES THE EXACT NAME, A LINK INCLUDED, AND NEVER FOLLOWS IT (a link planted at the in-container name to a decoy: removed; the core's value is published, the decoy is unchanged and never published); and the caller's umask is 000 and the caller's environment names an operator (CORTEX_OPERATOR, OPERATOR, SUDO_USER, USER): the file is 0600 whatever the umask, and the operator of the call is the LOGIN NAME (id -un), never anything from the environment
  if pq_want IT-M93; then
    b93=""
    if joinpq a; then
      sum_machine
      sum_prep_home
      printf 'DECOY-DO-NOT-READ' > "$T/state/decoy"; ln -s "$T/state/decoy" "$T/state/ctr-_run_cortex_installation.kos.token"
      pq_fresh=0; h4m_run -- --installation-credential kos --operator alice; pq_fresh=1
      { [ "$rc" = 0 ] && [ "$(cat "$T/h/installation.kos.token" 2>/dev/null)" = "$(cat "$T/state/ic.active.kos" 2>/dev/null)" ] && [ "$(cat "$T/state/decoy")" = 'DECOY-DO-NOT-READ' ] && ! grep -rqF 'DECOY-DO-NOT-READ' "$T/h" "$T/out"; } || b93="$b93 [a link planted at the in-container name: want exit 0, the core's value published, the decoy unchanged and never published: rc=$rc text='$(grep -m1 '^problem' "$T/out" | cut -c1-100)']"
      ( umask 000; h4m_run CORTEX_OPERATOR=evil OPERATOR=evil SUDO_USER=evil USER=evil -- --installation-credential kos; echo "$rc" > "$T/rc.h4m" )
      rc=$(cat "$T/rc.h4m" 2>/dev/null || echo none)
      { [ "$rc" = 0 ] && [ "$(h4m_mode "$T/h/installation.kos.token")" = 600 ] && grep -qF 'install-credential issue label=kos operator=tester ' "$T/state/ic.calls"; } || b93="$b93 [umask 000 and an operator in the environment: want exit 0, mode 600 and operator=tester (the login name): rc=$rc mode=$(h4m_mode "$T/h/installation.kos.token") call='$(head -1 "$T/state/ic.calls" 2>/dev/null | cut -c1-120)']"
    else b93="$b93 [the joined subject could not be built]"; fi
    if [ -z "$b93" ]; then ok "IT-M93 (0.2.3 H4, Mac) the pre-clean removes the in-container name itself, a planted link included, and never follows it; the credential file is 0600 under a caller umask of 000 and the operator of the call is the login name, never an environment value"; else bad "IT-M93 the pre-clean, the umask and the operator's source" "$b93"; fi
  fi

  # ---- IT-M94 (the Linux IT-253's twin): a FINISHED install does not swallow the option: a first install WITHOUT the option, then a run WITH it on the same home: the step runs (the file is issued, ONE core call) although the install is finished
  if pq_want IT-M94; then
    b94=""
    if joinpq a; then
      sum_machine
      h4m_run --
      [ "$rc" = 0 ] || b94="$b94 [the first install did not finish: rc=$rc]"
      pq_fresh=0; h4m_run -- --installation-credential kos --operator alice; pq_fresh=1
      { [ "$rc" = 0 ] && [ -f "$T/h/installation.kos.token" ] && [ "$(grep -c '^install-credential ' "$T/state/ic.calls" 2>/dev/null || true)" = 1 ]; } || b94="$b94 [a finished install run with the option: want the credential issued once: rc=$rc calls=$(grep -c '^install-credential ' "$T/state/ic.calls" 2>/dev/null || true) text='$(tail -1 "$T/out" | cut -c1-80)']"
    else b94="$b94 [the joined subject could not be built]"; fi
    if [ -z "$b94" ]; then ok "IT-M94 (0.2.3 H4, Mac) a finished install run with the installation credential option still runs the step (the finished-install shortcut does not swallow it)"; else bad "IT-M94 the option on a finished install" "$b94"; fi
  fi

  # ---- IT-M95 (the Linux IT-260's twin, the maintainer and the maintainer ): A CALLER'S EXPORT NEVER FOLLOWS A NAME THAT HOLDS THE CORE'S OUTPUT OR THE CREDENTIAL INTO A CHILD. Each function that assigns inst_cred_out, inst_cred_v, inst_cred_secret or inst_cred_reply unsets it first. The cell exports the four (values that begin with DECOY) and a CONTROL name (a value that does not), records the environment of every call of the fake docker and curl (FAKE_ENV_DUMP) and requires: the control is seen (the dump works); none of the four is seen with a value that is not the caller's decoy (a name the installer assigned and left exported). THREE RUNS: to the end; a TERM at the FAILING core's capture (inst_cred_out holds the core's credential-like output); a TERM at the copy-out boundary
  if pq_want IT-M95; then
    b95=""
    if joinpq a; then
      sum_machine
      export h4_ctrl_260=CTRL95
      for h4s in END CAPTURE COPYOUT; do
        rm -f "$T/envdump95"
        export inst_cred_out=DECOYOUT95 inst_cred_v=DECOYV95 inst_cred_secret=DECOYSEC95 inst_cred_reply=DECOYREP95
        case $h4s in
          END) h4r=0; h4m_run FAKE_ENV_DUMP="$T/envdump95" -- --installation-credential kos --operator alice ;;
          CAPTURE) h4r=143; h4m_run FAKE_ENV_DUMP="$T/envdump95" FAKE_IC_MODE=fail FAKE_IC_VALUE=ctx2_CAPTURESECRET95abcdef FAKE_IC_SIG_AT=corefail FAKE_IC_SIG=TERM -- --installation-credential kos --operator alice ;;
          COPYOUT) h4r=143; h4m_run FAKE_ENV_DUMP="$T/envdump95" FAKE_IC_SIG_AT=copy FAKE_IC_SIG=TERM -- --installation-credential kos --operator alice ;;
        esac
        unset inst_cred_out inst_cred_v inst_cred_secret inst_cred_reply
        [ "$rc" = "$h4r" ] || b95="$b95 [$h4s: want exit $h4r: rc=$rc]"
        grep -q '^h4_ctrl_260=CTRL95$' "$T/envdump95" 2>/dev/null || b95="$b95 [$h4s: the dump never held the control name: it proves nothing]"
        h4seen=$(grep -E '^(inst_cred_out|inst_cred_v|inst_cred_secret|inst_cred_reply)=' "$T/envdump95" 2>/dev/null | grep -v '=DECOY' | sed 's/=.*//' | sort -u | tr '\n' ' ' || :)
        [ -z "$h4seen" ] || b95="$b95 [$h4s: a child of the installer saw the assigned name(s) EXPORTED: $h4seen]"
      done
      unset h4_ctrl_260
    else b95="$b95 [the joined subject could not be built]"; fi
    if [ -z "$b95" ]; then ok "IT-M95 (0.2.3 H4, Mac) inst_cred_out, inst_cred_v, inst_cred_secret and inst_cred_reply are never exported once the installer assigns them, whatever the caller exported: no child sees them, to the end, at a TERM at the failing core's capture and at a TERM at the copy-out boundary"; else bad "IT-M95 the assigned names and the children" "$b95"; fi
  fi

  # ---- IT-M96 (the Linux IT-262's twin, the maintainer H4-A1 and the maintainer ): THE WHOLE FILE IS THE ONE VALUE LINE. (a) a core that writes 'value, newline, tail': exit 7 ('the value is not an installation credential'), no installation file, no stage, no container copy, neither line of it in the output, the log or the home; (b) a core that ends its value with ONE newline: accepted, the published file ends with exactly that newline; (c) a tail planted after the value of a published file (still private): the re-run refuses to send it (exit 7 'could not be tested') and NO probe request is made
  if pq_want IT-M96; then
    b96=""
    if joinpq a; then
      sum_machine
      h4first='ctx2_fedcba9876543210fedcba9876543210.TAILCASE96abcdefghij'
      printf '%s\nSECONDFRAGMENT96' "$h4first" > "$T/h4val96"
      h4m_run FAKE_IC_VALUE_FILE="$T/h4val96" -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'the value is not an installation credential' "$T/out" && [ ! -e "$T/h/installation.kos.token" ]; } || b96="$b96 [(a) a value followed by a newline and a tail: want exit 7 'the value is not an installation credential' and no installation file: rc=$rc]"
      { ! grep -rqF -e "$h4first" -e SECONDFRAGMENT96 "$T/out" "$T/log" "$T/h"; } || b96="$b96 [(a) the value or its tail is in the output, the log or the home]"
      [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b96="$b96 [(a) a stage was left in the home]"
      [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b96="$b96 [(a) the copy in the container was left]"
      h4m_run FAKE_IC_VALUE="$h4first" FAKE_IC_FINAL_NL=1 -- --installation-credential kos --operator alice
      { [ "$rc" = 0 ] && [ -f "$T/h/installation.kos.token" ] && [ "$(wc -l < "$T/h/installation.kos.token" | tr -d ' ')" = 1 ] && [ "$(wc -c < "$T/h/installation.kos.token" | tr -d ' ')" = "$((${#h4first} + 1))" ]; } || b96="$b96 [(b) a value that ends with one newline: want exit 0 and the file published with that newline: rc=$rc]"
      h4m_run -- --installation-credential kos --operator alice
      { [ "$rc" = 0 ] && [ -f "$T/h/installation.kos.token" ]; } || b96="$b96 [(c) the first run did not publish: rc=$rc]"
      if [ -f "$T/h/installation.kos.token" ]; then printf '\nTAILAFTER96' >> "$T/h/installation.kos.token" || b96="$b96 [(c) the fixture: the tail could not be appended]"; fi
      pq_fresh=0; h4m_run -- --installation-credential kos --operator alice; pq_fresh=1
      { [ "$rc" = 7 ] && grep -q 'could not be tested' "$T/out" && ! grep -q '/v2/install/interface' "$T/log"; } || b96="$b96 [(c) a tail after the value of a published file: want exit 7 'could not be tested' and NO probe request: rc=$rc probes=$(grep -c '/v2/install/interface' "$T/log" || true)]"
    else b96="$b96 [the joined subject could not be built]"; fi
    if [ -z "$b96" ]; then ok "IT-M96 (0.2.3 H4, Mac) the installation credential file is exactly one value line (an optional final newline, nothing after it): a value with a tail is refused before publication, a final newline is accepted, and a tail planted after a published value is never sent to the probe"; else bad "IT-M96 the whole value file" "$b96"; fi
  fi
  # ======================================================================================================================================================================================
  # 0.2.3 H4 pieces 3 and 4, THE MAC HALF (the maintainer and; the Linux IT-254 to IT-259, IT-261 are the twins): THE DISPLAY, THE PAIR AND THE ABORT ACCOUNTING OF THE INSTALLATION CREDENTIAL, and the signal boundaries. The credential is shown ONCE
  # on the terminal AFTER the lead's, with its OWN marker (<file>.shown), the pair of its file (label over the path) is on standard output once, the value is nowhere else; an abort names the pair of each file THIS run published (decided by the
  # FILE, the stage's recorded inode) or says ONCE that a credential may exist on the server without its file. NOT RUN ON A MAC: the terminal is the suite's file of answers, the signals come from the fake docker and curl (fake-sig-installer).
  # ======================================================================================================================================================================================
  h4m_tok='ctx2_fedcba9876543210fedcba9876543210.INSTCRED0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKL'

  # ---- IT-M97 (the Linux IT-254's twin): THE DISPLAY on the terminal, ONCE, AFTER the lead's, with its OWN marker: the block ' Installation credential (kos): SHOWN ONCE' says what the credential IS (it creates and manages KOS's own projects in this Cortex; a secret; keep it private) and that KOS's installer moves it into its own root custody and rotates it, THEN this copy stops working (never 'all projects'); the value is ONE line of the terminal; the lead's block is still there once and BEFORE it; no line of the block is wider than 78 columns; the pair 'Installation credential file (0600):' over the path is on stdout once; the value is in no stdout, stderr or log; the marker <file>.shown is 0600 with token_id and shown_at; a SECOND run shows nothing (the marker exists) and prints no pair
  if pq_want IT-M97; then
    b97=""
    if joinpq a; then
      sum_machine
      h4m_run FAKE_IC_VALUE="$h4m_tok" -- --installation-credential kos --operator alice
      h4t=$(cat "$PQ/ttyout" 2>/dev/null || :); h4tf=$(printf '%s' "$h4t" | tr -s ' \n' ' ')
      [ "$rc" = 0 ] || b97="$b97 [the run with a terminal did not finish: rc=$rc]"
      [ "$(grep -c '^ Installation credential (kos): SHOWN ONCE' "$PQ/ttyout" || true)" = 1 ] || b97="$b97 [the block ' Installation credential (kos): SHOWN ONCE' is not on the terminal exactly once]"
      for h4w in "This credential creates and manages KOS's own projects in this Cortex." "It is a secret. Keep it private." "KOS's installer moves this credential into its own root custody and rotates it; this copy then stops working." "It will not be shown again. It is also in the file named below (0600)."; do
        printf '%s' "$h4tf" | grep -qF "$h4w" || b97="$b97 [the block lacks the sentence: $(printf '%s' "$h4w" | cut -c1-50)...]"
      done
      ! grep -q 'all projects' "$PQ/ttyout" || b97="$b97 [the block says 'all projects' (the credential reaches ONLY the projects it creates)]"
      [ "$(grep -c -x -F -- "$h4m_tok" "$PQ/ttyout" || true)" = 1 ] || b97="$b97 [the value is not exactly one line of the terminal]"
      h4l1=$(grep -n '^ CORTEX CREDENTIAL: SHOWN ONCE' "$PQ/ttyout" | head -1 | cut -d: -f1); h4l2=$(grep -n '^ Installation credential (kos): SHOWN ONCE' "$PQ/ttyout" | head -1 | cut -d: -f1)
      { [ -n "$h4l1" ] && [ -n "$h4l2" ] && [ "$h4l1" -lt "$h4l2" ]; } || b97="$b97 [the installation credential's block does not come AFTER the lead's: $h4l1 $h4l2]"
      awk '/^ctx2_/ {next} length($0) > 78 { bad = 1 } END { exit bad ? 1 : 0 }' "$PQ/ttyout" || b97="$b97 [a line of the terminal is wider than 78 columns]"
      h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token" || b97="$b97 [the pair 'Installation credential file (0600):' over the path is not on stdout exactly once]"
      ! grep -qF -- "$h4m_tok" "$T/out" "$T/log" || b97="$b97 [the value is in the output or the log]"
      h4m="$T/h/installation.kos.token.shown"
      { [ -f "$h4m" ] && [ "$(h4m_mode "$h4m")" = 600 ] && grep -q '^token_id=fedcba9876543210fedcba9876543210 shown_at=[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9]\{2\}:[0-9]\{2\}:[0-9]\{2\}Z$' "$h4m"; } || b97="$b97 [the marker $h4m is missing, not 0600, or not 'token_id=... shown_at=...']"
      [ "$(h4m_mode "$T/h/installation.kos.token")" = 600 ] || b97="$b97 [the credential file is not 0600]"
      pq_fresh=0; h4m_run FAKE_IC_VALUE="$h4m_tok" -- --installation-credential kos --operator alice; pq_fresh=1
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && ! grep -q 'Installation credential file' "$T/out" && grep -Eq 'Installation credential \(kos\) \.+ ok   \(already issued\)' "$T/out"; } || b97="$b97 [the SECOND run: want nothing on the terminal, no pair, 'ok   (already issued)': rc=$rc tty=$(wc -c < "$PQ/ttyout" | tr -d ' ') bytes]"
    else b97="$b97 [the joined subject could not be built]"; fi
    if [ -z "$b97" ]; then ok "IT-M97 (0.2.3 H4, Mac) the installation credential is shown once on the terminal after the lead's, with its own marker and the words of the ruling (never 'all projects'), its pair on stdout once, the value nowhere else; a second run shows nothing and prints no pair"; else bad "IT-M97 the display of the installation credential" "$b97"; fi
  fi

  # ---- IT-M98 (the Linux IT-255's twin): NOT SHOWN: with --no-show-credentials on a terminal, and with no terminal at all, the installation credential is not displayed: the terminal stays empty, stdout says why in one line and prints the pair once, the value is nowhere
  if pq_want IT-M98; then
    b98=""
    if joinpq a; then
      sum_machine
      h4m_run FAKE_IC_VALUE="$h4m_tok" -- --no-show-credentials --installation-credential kos --operator alice
      { [ "$rc" = 0 ] && [ ! -s "$PQ/ttyout" ] && grep -qF 'Installation credential not shown: --no-show-credentials.' "$T/out" && h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token" && ! grep -qF -- "$h4m_tok" "$T/out" "$T/log"; } || b98="$b98 [--no-show-credentials on a terminal: want an empty terminal, the one-line reason, the pair once, the value nowhere: rc=$rc tty=$(wc -c < "$PQ/ttyout" | tr -d ' ') bytes]"
      h4m_run FAKE_IC_VALUE="$h4m_tok" PQ_TTY_FILE="$PQ/no-such-terminal" -- --installation-credential kos --operator alice
      { [ "$rc" = 0 ] && grep -qF 'Installation credential not shown: no terminal.' "$T/out" && h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token" && ! grep -qF -- "$h4m_tok" "$T/out" "$T/log"; } || b98="$b98 [no terminal: want the one-line reason, the pair once, the value nowhere: rc=$rc]"
    else b98="$b98 [the joined subject could not be built]"; fi
    if [ -z "$b98" ]; then ok "IT-M98 (0.2.3 H4, Mac) with --no-show-credentials, or with no terminal, the installation credential is not shown: one line says why, the pair is printed once, the value is nowhere"; else bad "IT-M98 the installation credential not shown" "$b98"; fi
  fi

  # ---- IT-M99 (the Linux IT-256's twin; IT-M74's method): THE TRACE HOLDS NO VALUE. The installer run by sh -x (and by bash -x, the shell of a Mac), the fake core writing a recognisable value to the file AND to both of its streams: the trace, stdout and the call log hold not one byte of the value (the installer switches tracing off at its first lines), with a core that succeeds and with a core that fails
  if pq_want IT-M99; then
    b99=""
    if joinpq a; then
      for sx in sh bash; do
        command -v "$sx" >/dev/null 2>&1 || continue
        sum_machine; : > "$PQ/ttyout"; SX_SH=$sx sum_xrun -x FAKE_IC_VALUE=ctx2_fedcba9876543210fedcba9876543210.INSTTRACECANARY0123456789ABCDEF -- --yes --installation-credential kos --operator alice
        { [ "$rc" = 0 ] && [ -f "$T/h/installation.kos.token" ]; } || b99="$b99 [$sx -x: the traced run did not finish and publish: rc=$rc]"
        for st in "$T/err" "$T/out" "$T/log"; do ! grep -q 'INSTTRACECANARY' "$st" || b99="$b99 [$sx -x: the value is in ${st##*/}: $(grep -m1 'INSTTRACECANARY' "$st" | cut -c1-80)]"; done
        ! grep -q 'INSTTRACECANARY' "$PQ/ttyout" || [ "$(grep -c 'INSTTRACECANARY' "$PQ/ttyout")" = 1 ] || b99="$b99 [$sx -x: the value is on the terminal more than once]"
        sum_machine; : > "$PQ/ttyout"; SX_SH=$sx sum_xrun -x FAKE_IC_MODE=fail FAKE_IC_VALUE=ctx2_fedcba9876543210fedcba9876543210.INSTTRACECANARY0123456789ABCDEF -- --yes --installation-credential kos --operator alice
        { [ "$rc" = 7 ] && ! grep -q 'INSTTRACECANARY' "$T/err" "$T/out" "$T/log"; } || b99="$b99 [$sx -x: a failing core: want exit 7 and no value in the trace, stdout or the log: rc=$rc]"
      done
    else b99="$b99 [the joined subject could not be built]"; fi
    if [ -z "$b99" ]; then ok "IT-M99 (0.2.3 H4, Mac) a run by sh -x and by bash -x leaves no byte of the installation credential in the trace, stdout or the call log, with a core that writes it to its file and both streams (and with a core that fails)"; else bad "IT-M99 the trace and the value" "$b99"; fi
  fi

  # ---- IT-M100 (the Linux IT-258 and IT-261's twins): THE ABORT SUMMARY NAMES WHAT THIS RUN PUBLISHED, once. (a) after BOTH files are published the final sign-in FAILS (the whoami answers 401: exit 6, the lead's pair is printed by the failing summary): both pairs once; (b) the CORE fails (exit 7) after the lead's file is published: the lead's pair is named and the installation credential's pair is NOT; (c) a SKIP (the core says a credential exists: asked, nothing published) and then the same failing sign-in: the sentence 'An installation credential may exist on the server without its file' is said exactly ONCE (the stop runs the abort accounting from die, fail and the exit handler)
  if pq_want IT-M100; then
    b100=""
    if joinpq a; then
      sum_machine
      h4m_run FAKE_WHOAMI=401 -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      { [ "$rc" = 6 ] && h4m_pair_once "$T/out" '   The lead'"'"'s sign-in token is in this file (0600):' "$T/h/lead.token" && h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token"; } || b100="$b100 [(a) a failing final sign-in after both files: want exit 6 and BOTH pairs once: rc=$rc lead=$(grep -c 'The lead.s sign-in token is in this file' "$T/out" || true) inst=$(grep -c 'Installation credential file' "$T/out" || true)]"
      ! printf '%s' "$h4fl" | grep -qF 'may exist on the server without its file' || b100="$b100 [(a) 'may exist without its file' is said although the file was published]"
      { [ -f "$T/h/installation.kos.token" ] && [ "$(h4m_mode "$T/h/installation.kos.token")" = 600 ]; } || b100="$b100 [(a) the installation file is missing or not 0600]"
      [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b100="$b100 [(a) a stage was left in the home]"
      [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b100="$b100 [(a) the copy in the container was left]"
      h4m_run FAKE_IC_MODE=fail -- --installation-credential kos --operator alice
      { [ "$rc" = 7 ] && grep -q 'Token file\|The lead.s token file\|The lead.s sign-in token' "$T/out" && ! grep -q 'Installation credential file' "$T/out"; } || b100="$b100 [(b) a failing core: want exit 7, the lead's pair, NO installation credential pair: rc=$rc]"
      h4m_run FAKE_IC_MODE=exists FAKE_WHOAMI=401 -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      h4n=$(printf '%s' "$h4fl" | grep -o 'An installation credential may exist on the server without its file' | wc -l | tr -d ' ')
      { [ "$rc" = 6 ] && [ "$h4n" = 1 ]; } || b100="$b100 [(c) a skip and then a failing sign-in: want exit 6 and the sentence 'may exist on the server without its file' exactly ONCE: rc=$rc count=$h4n]"
    else b100="$b100 [the joined subject could not be built]"; fi
    if [ -z "$b100" ]; then ok "IT-M100 (0.2.3 H4, Mac) the abort accounting names the installation credential's pair once after the lead's (a failing final sign-in), not at all when the core failed, and says 'may exist without its file' once after a skip and a later stop"; else bad "IT-M100 the abort accounting and the pairs" "$b100"; fi
  fi

  # ---- IT-M101 (the Linux IT-259's twin): A SIGNAL AT EACH BOUNDARY OF THE INSTALLATION CREDENTIAL. The fake signals the installer's MAIN shell (the shell handles it right after the command that is running returns, so each boundary is a command's end): core (the core's call returned: the container file exists, no stage content yet), copy (the copy-out returned: the stage is filled, its inode not recorded yet), published (the file is published and the container copy removed), probe (the probe's request is running). Each boundary is run with a SKIP control (no signal: exit 0, which proves the boundary exists) and with TERM and HUP (exit 143 and 129): the signal is delivered; the reservation is released; no stage and no container copy are left; the value is in no stdout, stderr or log; the lead's pair is named once; BEFORE the publication (core, copy) no installation file, no installation pair and ONE sentence 'An installation credential may exist on the server without its file' with the reissue named; FROM the publication on (published, probe) the file is there (0600), its pair is named once and that sentence is NOT said
  if pq_want IT-M101; then
    b101=""
    if joinpq a; then
      sum_machine
      for h4p in core copy published probe; do
        for h4s in SKIP TERM HUP; do
          case $h4s in SKIP) h4r=0 ;; TERM) h4r=143 ;; HUP) h4r=129 ;; esac
          rm -f "$T/state/ic.sig.sent" "$T/state/ic.sig.copy.path"
          if [ "$h4s" = SKIP ]; then h4m_run FAKE_IC_VALUE="$h4m_tok" -- --installation-credential kos --operator alice
          else h4m_run FAKE_IC_VALUE="$h4m_tok" FAKE_IC_SIG_AT=$h4p FAKE_IC_SIG=$h4s FAKE_IC_HOME="$T/h" -- --installation-credential kos --operator alice; fi
          h4t="$h4p/$h4s"
          [ "$rc" = "$h4r" ] || b101="$b101 [$h4t: want exit $h4r: rc=$rc]"
          [ "$h4s" = SKIP ] || [ -e "$T/state/ic.sig.sent" ] || b101="$b101 [$h4t: the boundary was never reached (no signal was sent)]"
          if [ "$h4p" = copy ] && [ "$h4s" != SKIP ]; then
            [ "$(cat "$T/state/ic.sig.copy.path" 2>/dev/null)" = /run/cortex/installation.kos.token ] || b101="$b101 [$h4t: the signal was not sent at the installation credential copy path]"   # portable: ok the /run path is inside the Linux server container
            { [ -f "$T/h/lead.token" ] && [ "$(h4m_mode "$T/h/lead.token")" = 600 ]; } || b101="$b101 [$h4t: the lead token was not published before the installation credential copy]"
          fi
          [ ! -e "$T/acct/.cortex-mint.reservation" ] || b101="$b101 [$h4t: the mint reservation was left]"
          [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b101="$b101 [$h4t: a stage was left in the home]"
          [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b101="$b101 [$h4t: the copy in the container was left]"
          ! grep -qF -- "$h4m_tok" "$T/out" "$T/log" || b101="$b101 [$h4t: the value is in the output, the log or a fake's argv]"
          [ "$h4s" = SKIP ] && continue
          h4m_pair_once "$T/out" 'The lead'"'"'s token file (0600):' "$T/h/lead.token" || b101="$b101 [$h4t: the exact early-abort lead label and next-line path are not present exactly once]"
          h4fl=$(h4m_flat)
          case $h4p in
            core|copy)
              [ ! -e "$T/h/installation.kos.token" ] || b101="$b101 [$h4t: an installation file exists before its publication]"
              ! grep -q 'Installation credential file' "$T/out" || b101="$b101 [$h4t: an installation pair is named for a file that was not published]"
              [ "$(printf '%s' "$h4fl" | grep -o 'An installation credential may exist on the server without its file' | wc -l | tr -d ' ')" = 1 ] || b101="$b101 [$h4t: the abort does not say ONCE that a credential may exist without its file]"
              printf '%s' "$h4fl" | grep -qF 'cortex install-credential reissue --label kos' || b101="$b101 [$h4t: the abort does not name the reissue]" ;;
            *)
              { [ -f "$T/h/installation.kos.token" ] && [ "$(h4m_mode "$T/h/installation.kos.token")" = 600 ]; } || b101="$b101 [$h4t: the published file is missing or not 0600]"
              h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token" || b101="$b101 [$h4t: the installation pair is not named once]"
              ! printf '%s' "$h4fl" | grep -qF 'may exist on the server without its file' || b101="$b101 [$h4t: 'may exist without its file' is said although the file was published]" ;;
          esac
        done
      done
      # The earlier lead-token copy has no published token pair yet. The private EXIT hook writes a stdout witness from the parent shell: a function-level copy redirection would swallow it into the stage.
      h4m_run SUM_NO_TOKEN_SAID=1 FAKE_BOOTSTRAP_FAIL=1 -- --installation-credential kos --operator alice
      [ "$rc" = 7 ] && [ "$(grep -c '^install: No new token file was published; the server may already have replaced the old token:' "$T/out" || true)" = 1 ] || b101="$b101 [lead-copy ordinary fail: recovery notice was not printed exactly once: rc=$rc]"
      # In this private joined copy, signal after the notice write but before its done flag. The shipped source must defer the signal across both actions.
      [ "$(grep -c -x '  SUM_NO_TOKEN_SAID=1' "$e25/j-a/install.sh" || true)" = 1 ] || b101="$b101 [notice pre-mark seam does not have exactly one anchor]"
      cp "$e25/j-a/install.sh" "$e25/j-a/install.sh.before-notice-signal"
      sed 's/^  SUM_NO_TOKEN_SAID=1$/  kill -TERM $$; SUM_NO_TOKEN_SAID=1/' "$e25/j-a/install.sh.before-notice-signal" > "$e25/j-a/install.sh"
      h4m_run SUM_NO_TOKEN_SAID=1 FAKE_BOOTSTRAP_FAIL=1 -- --installation-credential kos --operator alice
      [ "$rc" = 143 ] && [ "$(grep -c '^install: No new token file was published; the server may already have replaced the old token:' "$T/out" || true)" = 1 ] || b101="$b101 [notice pre-mark TERM: want exit 143 and exactly one recovery notice: rc=$rc]"
      cp "$e25/j-a/install.sh.before-notice-signal" "$e25/j-a/install.sh"
      rm -f "$e25/j-a/install.sh.before-notice-signal"
      printf '%s\n' head > "$PQ/eh-hook.pos"
      printf '%s\n' 'printf "%s\n" "PARENT-STDOUT-LEAD-COPY"' > "$PQ/eh-hook.cmd"
      for h4s in TERM HUP; do
        case $h4s in TERM) h4r=143 ;; HUP) h4r=129 ;; esac
        rm -f "$T/state/ic.sig.sent" "$T/state/lead.sig.copy.path"
        export PQ_ERR="$T/err"
        h4m_run SUM_NO_TOKEN_SAID=1 FAKE_LEAD_SIG_AT=copy FAKE_LEAD_SIG=$h4s -- --installation-credential kos --operator alice
        unset PQ_ERR
        [ "$rc" = "$h4r" ] || b101="$b101 [lead-copy/$h4s: want exit $h4r: rc=$rc]"
        [ -e "$T/state/ic.sig.sent" ] && [ "$(cat "$T/state/lead.sig.copy.path" 2>/dev/null)" = /run/cortex/bootstrap.token ] || b101="$b101 [lead-copy/$h4s: no signal dispatched at the exact lead-copy path]"   # portable: ok the /run path is inside the Linux server container
        [ "$(grep -c -x 'PARENT-STDOUT-LEAD-COPY' "$T/out" || true)" = 1 ] && ! grep -q 'PARENT-STDOUT-LEAD-COPY' "$T/err" || b101="$b101 [lead-copy/$h4s: the parent stdout witness did not reach stdout exactly once]"
        [ "$(grep -c '^install: No new token file was published; the server may already have replaced the old token:' "$T/err" || true)" = 1 ] || b101="$b101 [lead-copy/$h4s: recovery notice did not reach stderr exactly once]"
        [ ! -e "$T/h/lead.token" ] || b101="$b101 [lead-copy/$h4s: the lead token was published after the signal]"
        [ ! -e "$T/acct/.cortex-mint.reservation" ] || b101="$b101 [lead-copy/$h4s: the mint reservation was left]"
        [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b101="$b101 [lead-copy/$h4s: a private stage was left]"
        [ ! -e "$T/state/bootstrap.token" ] || b101="$b101 [lead-copy/$h4s: the container copy was left]"
        ! grep -qF -- "FAKE-TOKEN-1$TOKSUF" "$T/out" "$T/err" "$T/log" || b101="$b101 [lead-copy/$h4s: the lead token reached output or log]"
      done
      rm -f "$PQ/eh-hook.pos" "$PQ/eh-hook.cmd"
    else b101="$b101 [the joined subject could not be built]"; fi
    if [ -z "$b101" ]; then ok "IT-M101 (0.2.3 H4, Mac) TERM or HUP at the lead-token copy preserves parent stdout and prints the recovery notice once, as does an ordinary bootstrap failure; signals at each installation-credential boundary leave no reservation, stage, container copy or value; before its publication the abort says ONCE a credential may exist without its file, from publication on it names the file pair once"; else bad "IT-M101 the signal boundaries of the installation credential and lead-token copy" "$b101"; fi
  fi

  # ---- IT-M102 (the Linux IT-259's inst-link and IT-261's marker boundaries, the maintainer H4-R2 and H4-R3): A SIGNAL AT THE LINK, before the publication is recorded, and at the installation credential's display marker, after the lead's pair. The plain ln on the private test PATH is wrapped: after a REAL link of an installation.<label>.token (the destination, phase link) or of its marker (phase marker) it signals the installer's main shell and returns, so the signal is handled right after the link, before the next statement. link: the file is published (0600), its pair is named once by the abort (decided by the recorded inode, not by the flag), 'may exist without its file' is NOT said, no stage, no container copy, no reservation. marker: the lead's pair and display are out, the installation credential's display is not: the pair is named once
  if pq_want IT-M102; then
    b102=""
    if joinpq a; then
      sum_machine
      if [ ! -d "$PQ_PATHBIN" ]; then b102="$b102 [the private PATH directory is absent]"
      else
        cat > "$PQ_PATHBIN/ln" <<'FLN102'
#!/bin/sh
/bin/ln "$@" || exit $?
for ga in "$@"; do gt=$ga; done
case $gt in
  */installation.kos.token.shown) gp=marker ;;
  */installation.kos.token) gp=link ;;
  *) exit 0 ;;
esac
[ "${FAKE_IC_SIG_AT:-}" = "$gp" ] || exit 0
[ -f "$gt" ] || exit 1
"$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}" || exit $?
[ -e "$FAKE_STATE/ic.sig.sent" ] || exit 1
printf '%s\n' "$gp" > "$FAKE_STATE/ic.sig.ln.phase"
FLN102
        chmod 755 "$PQ_PATHBIN/ln"
        for h4p in link marker; do
          for h4s in TERM HUP; do
            case $h4s in TERM) h4r=143 ;; HUP) h4r=129 ;; esac
            rm -f "$T/state/ic.sig.sent" "$T/state/ic.sig.ln.phase"
            h4m_run FAKE_IC_VALUE="$h4m_tok" FAKE_IC_SIG_AT=$h4p FAKE_IC_SIG=$h4s -- --installation-credential kos --operator alice
            h4t="$h4p/$h4s"
            printf 'IT-M102 seam=plain-ln phase=%s signal=%s dispatched=%s\n' "$h4p" "$h4s" "$([ -e "$T/state/ic.sig.sent" ] && [ "$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null)" = "$h4p" ] && echo yes || echo no)"
            { [ "$rc" = "$h4r" ] && [ -e "$T/state/ic.sig.sent" ] && [ "$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null)" = "$h4p" ]; } || b102="$b102 [$h4t: want exit $h4r with confirmed signal dispatch after the real link: rc=$rc dispatched=$([ -e "$T/state/ic.sig.sent" ] && echo yes || echo NO) phase=$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null || echo none)]"
            [ "$h4p" != marker ] || { [ -f "$T/h/installation.kos.token.shown" ] && [ "$(h4m_mode "$T/h/installation.kos.token.shown")" = 600 ]; } || b102="$b102 [$h4t: the display marker is missing or not 0600]"
            h4m_pair_once "$T/out" '   Installation credential file (0600):' "$T/h/installation.kos.token" || b102="$b102 [$h4t: the installation pair is not named exactly once]"
            ! printf '%s' "$(h4m_flat)" | grep -qF 'may exist on the server without its file' || b102="$b102 [$h4t: 'may exist without its file' is said although the file was published]"
            { [ -f "$T/h/installation.kos.token" ] && [ "$(h4m_mode "$T/h/installation.kos.token")" = 600 ]; } || b102="$b102 [$h4t: the installation file is missing or not 0600]"
            [ ! -e "$T/acct/.cortex-mint.reservation" ] || b102="$b102 [$h4t: the mint reservation was left]"
            [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b102="$b102 [$h4t: a stage was left in the home]"
            [ ! -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b102="$b102 [$h4t: the copy in the container was left]"
            ! grep -qF -- "$h4m_tok" "$T/out" "$T/log" || b102="$b102 [$h4t: the value is in the output or the log]"
          done
        done
        cat > "$PQ/sig-refuse" <<'FSIG102'
#!/bin/sh
: > "$FAKE_STATE/ic.sig.stub.reached"
: > "$FAKE_STATE/ic.sig.sent"   # a deliberately false pre-kill marker must not pass the dispatch check
exit 1
FSIG102
        chmod 755 "$PQ/sig-refuse"
        h4m_dispatch_state() {
          [ -e "$T/state/ic.sig.sent" ] && [ "$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null)" = link ] && printf yes || printf no
        }
        h4m_failed_dispatch_facts() {
          [ -e "$T/state/ic.sig.stub.reached" ] && [ "$rc" = 7 ] && [ -e "$T/state/ic.sig.sent" ] && [ ! -e "$T/state/ic.sig.ln.phase" ] && [ "$(h4m_dispatch_state)" = no ]
        }
        rm -f "$T/state/ic.sig.stub.reached" "$T/state/ic.sig.sent" "$T/state/ic.sig.ln.phase"
        h4m_run FAKE_IC_VALUE="$h4m_tok" FAKE_IC_SIG_AT=link FAKE_IC_SIG=TERM FAKE_SIG_BIN="$PQ/sig-refuse" -- --installation-credential kos --operator alice
        if h4m_failed_dispatch_facts; then
          printf 'IT-M102 control=failed-dispatch facts=PASS dispatched=%s rc=%s stub=reached marker=yes phase=none\n' "$(h4m_dispatch_state)" "$rc"
        else
          b102="$b102 [failed-dispatch control missed its facts: rc=$rc stub=$([ -e "$T/state/ic.sig.stub.reached" ] && echo reached || echo MISSED) marker=$([ -e "$T/state/ic.sig.sent" ] && echo yes || echo no) phase=$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null || echo none) dispatched=$(h4m_dispatch_state)]"
        fi
        cp "$PQ_PATHBIN/ln" "$PQ/ln-confirmed"
        cat > "$PQ_PATHBIN/ln" <<'FLN102OLD'
#!/bin/sh
/bin/ln "$@" || exit $?
for ga in "$@"; do gt=$ga; done
case $gt in
  */installation.kos.token.shown) gp=marker ;;
  */installation.kos.token) gp=link ;;
  *) exit 0 ;;
esac
[ "${FAKE_IC_SIG_AT:-}" = "$gp" ] || exit 0
[ -f "$gt" ] || exit 1
printf '%s\n' "$gp" > "$FAKE_STATE/ic.sig.ln.phase"
"$FAKE_SIG_BIN" "${FAKE_IC_SIG:-TERM}"
[ -e "$FAKE_STATE/ic.sig.sent" ] || exit 1
FLN102OLD
        chmod 755 "$PQ_PATHBIN/ln"
        rm -f "$T/state/ic.sig.stub.reached" "$T/state/ic.sig.sent" "$T/state/ic.sig.ln.phase"
        h4m_run FAKE_IC_VALUE="$h4m_tok" FAKE_IC_SIG_AT=link FAKE_IC_SIG=TERM FAKE_SIG_BIN="$PQ/sig-refuse" -- --installation-credential kos --operator alice
        if h4m_failed_dispatch_facts || [ "$rc" != 0 ] || [ ! -e "$T/state/ic.sig.stub.reached" ] || [ ! -e "$T/state/ic.sig.sent" ] || [ "$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null)" != link ] || [ "$(h4m_dispatch_state)" != yes ]; then
          b102="$b102 [former-wrapper control was not RED for the intended false dispatch: rc=$rc stub=$([ -e "$T/state/ic.sig.stub.reached" ] && echo reached || echo MISSED) marker=$([ -e "$T/state/ic.sig.sent" ] && echo yes || echo no) phase=$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null || echo none) dispatched=$(h4m_dispatch_state)]"
        else
          printf 'IT-M102 control=former-wrapper predicate=RED rc=%s stub=reached marker=yes phase=link dispatched=yes\n' "$rc"
        fi
        cp "$PQ/ln-confirmed" "$PQ_PATHBIN/ln"; chmod 755 "$PQ_PATHBIN/ln"
        rm -f "$T/state/ic.sig.stub.reached" "$T/state/ic.sig.sent" "$T/state/ic.sig.ln.phase"
        h4m_run FAKE_IC_VALUE="$h4m_tok" FAKE_IC_SIG_AT=missed FAKE_IC_SIG=TERM FAKE_SIG_BIN="$PQ/sig-refuse" -- --installation-credential kos --operator alice
        if h4m_failed_dispatch_facts || [ "$rc" != 0 ] || [ -e "$T/state/ic.sig.stub.reached" ] || [ -e "$T/state/ic.sig.sent" ] || [ -e "$T/state/ic.sig.ln.phase" ] || [ "$(h4m_dispatch_state)" != no ]; then
          b102="$b102 [missed-stub control was not RED for the intended absent dispatch: rc=$rc stub=$([ -e "$T/state/ic.sig.stub.reached" ] && echo reached || echo MISSED) marker=$([ -e "$T/state/ic.sig.sent" ] && echo yes || echo no) phase=$(cat "$T/state/ic.sig.ln.phase" 2>/dev/null || echo none) dispatched=$(h4m_dispatch_state)]"
        else
          printf 'IT-M102 control=missed-stub predicate=RED rc=%s stub=MISSED marker=no phase=none dispatched=no\n' "$rc"
        fi
        rm -f "$PQ/ln-confirmed"
        rm -f "$PQ/sig-refuse"
        rm -f "$PQ_PATHBIN/ln"
      fi
    else b102="$b102 [the joined subject could not be built]"; fi
    if [ -z "$b102" ]; then ok "IT-M102 (0.2.3 H4, Mac) a TERM or a HUP right after the link of the installation credential, before the publication is recorded, and right after its display marker, after the lead's pair, still names the published file's pair exactly once and never says it may not exist"; else bad "IT-M102 the link and the marker boundaries" "$b102"; fi
  fi

  # ---- IT-M103 (0.2.3 H4 rework 13, the maintainer point 2; the Linux IT-263's twin): A FAILED REMOVAL OF THE CONTAINER COPY IS NOT HIDDEN. (a) After the file is published and its stage dropped, the removal of the copy in the container FAILS (FAKE_IC_RM_FAIL: the fake keeps the copy): the run STOPS with the typed failure (exit 7, ONE problem and ONE fix, the cause says the copy could not be removed), the published file stays (0600, the issued value, no stage) and the abort summary names its pair once, the probe is NOT made, the summary does not say ok for the installation credential, the credential is in no output or log. (b) When the core fails and the removal fails too, the stop is the core's (exit 7, 'a credential may exist on the server without its file'), the removal is TRIED AGAIN by the exit handler (more calls than the pre-clean and the one made at once: a failed removal does not mark the copy as done) and the warning of a failed removal is said ONCE.
  if pq_want IT-M103; then
    b103=""
    if joinpq a; then
      sum_machine
      h4m_run FAKE_IC_RM_FAIL=1 -- --installation-credential kos --operator alice
      h4v=$(cat "$T/state/ic.active.kos" 2>/dev/null || :); h4f=$T/h/installation.kos.token; h4fl=$(h4m_flat)
      { [ "$rc" = 7 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && grep -q '^problem: the installation credential was published, but its temporary copy in the server container could not be removed' "$T/out"; } || b103="$b103 [(a) a failing removal of the copy after the publication: want exit 7, ONE problem and ONE fix, the typed cause: rc=$rc problems=$(grep -c '^problem: ' "$T/out" || true) text='$(grep -m1 '^problem: ' "$T/out" | cut -c1-120)']"
      { [ -n "$h4v" ] && [ -f "$h4f" ] && [ "$(h4m_mode "$h4f")" = 600 ] && [ "$(cat "$h4f")" = "$h4v" ]; } || b103="$b103 [(a) the published file must stay, 0600, with the issued value]"
      h4m_pair_once "$T/out" '   Installation credential file (0600):' "$h4f" || b103="$b103 [(a) the abort summary does not name the pair of the published installation credential exactly once]"
      [ -e "$T/state/ctr-_run_cortex_installation.kos.token" ] || b103="$b103 [(a) control: the copy in the container is gone although its removal was made to fail]"
      [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b103="$b103 [(a) a stage was left in the home]"
      [ "$(grep -c '/v2/install/interface' "$T/log" || true)" = 0 ] || b103="$b103 [(a) the probe was made after the stop]"
      ! printf '%s' "$h4fl" | grep -Eq 'Installation credential \(kos\) \.+ ok' || b103="$b103 [(a) the summary says ok for the installation credential after a stop]"
      { [ -z "$h4v" ] || ! grep -qF -- "$h4v" "$T/out" "$T/log"; } || b103="$b103 [(a) the issued value is in the output or the log]"
      h4m_run FAKE_IC_MODE=fail FAKE_IC_RM_FAIL=1 -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      { [ "$rc" = 7 ] && printf '%s' "$h4fl" | grep -q 'a credential may exist on the server without its file'; } || b103="$b103 [(b) a failing core and a failing removal: want the core's stop, exit 7, 'a credential may exist on the server without its file': rc=$rc]"
      [ "$(grep -c 'could not be removed (it lives only as long as the container)' "$T/out" || true)" = 1 ] || b103="$b103 [(b) the warning of a failed removal must be said ONCE: said $(grep -c 'could not be removed (it lives only as long as the container)' "$T/out" || true) times]"
      [ "$(grep -c '^rm -f /run/cortex/installation.kos.token' "$T/state/ic.rm.calls" 2>/dev/null || true)" -ge 3 ] || b103="$b103 [(b) a failed removal must be TRIED AGAIN by the exit handler (the pre-clean, the one at once and the retry): calls=$(grep -c '^rm -f /run/cortex/installation.kos.token' "$T/state/ic.rm.calls" 2>/dev/null || true)]"
      # (0.2.3 H4 rework 14, the maintainer + the maintainer; the Linux IT-263 (c) and (d)) (c) THE EXACT EXISTS REFUSAL WITH A FAILING CLEANUP IS NOT A SKIP: the core says installation_credential_exists (exit 1, stderr exactly the name) and the removal of the copy in the container fails (the pre-clean can fail too, so the exact refusal does not prove that a stale copy is gone): the run STOPS (exit 7, ONE problem and ONE fix, the leftover named, no new publication claimed, the skip words NOT said), no installation file, no stage, no probe, and the exit handler tries the removal again. (d) the CONTROL: the same refusal with a removal that works is still the normal SKIP.
      h4m_run FAKE_IC_MODE=exists FAKE_IC_RM_FAIL=1 -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      { [ "$rc" = 7 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && grep -q '^problem: an installation credential of this label already exists on the server and this run made and published nothing, but the temporary copy in the server container could not be removed' "$T/out"; } || b103="$b103 [(c) the exact exists refusal with a failing removal of the copy: want a typed stop (exit 7, one problem and one fix, the leftover named), not a skip: rc=$rc text='$(grep -m1 -E '^(problem|install): ' "$T/out" | cut -c1-120)']"
      ! grep -qF 'exists on the server and no file of it is present' "$T/out" || b103="$b103 [(c) the SKIP words were said although the cleanup failed]"
      { grep -q '^fix: .*Restart the server container when the stack can stop for a moment' "$T/out" && ! grep -q '^fix: .*stage' "$T/out"; } || b103="$b103 [(c) the fix of the copy-only case must scope the restart to the container copy and not speak of a stage: '$(grep -m1 '^fix: ' "$T/out" | cut -c1-160)']"
      ! printf '%s' "$h4fl" | grep -Eq 'Installation credential \(kos\) \.+ skipped' || b103="$b103 [(c) the summary says skipped after a stop]"
      [ ! -e "$T/h/installation.kos.token" ] || b103="$b103 [(c) an installation credential file exists after a run that only met the exists refusal]"
      [ -z "$(ls -A "$T/h" | grep '\.part\.' || :)" ] || b103="$b103 [(c) a stage was left in the home]"
      [ "$(grep -c '/v2/install/interface' "$T/log" || true)" = 0 ] || b103="$b103 [(c) the probe was made after the stop]"
      [ "$(grep -c '^rm -f /run/cortex/installation.kos.token' "$T/state/ic.rm.calls" 2>/dev/null || true)" -ge 3 ] || b103="$b103 [(c) a failed removal must be TRIED AGAIN by the exit handler (the pre-clean, the one in the exists branch and the retry): calls=$(grep -c '^rm -f /run/cortex/installation.kos.token' "$T/state/ic.rm.calls" 2>/dev/null || true)]"
      [ "$(grep -c 'could not be removed (it lives only as long as the container)' "$T/out" || true)" = 1 ] || b103="$b103 [(c) the warning of the failed removal must be said ONCE: said $(grep -c 'could not be removed (it lives only as long as the container)' "$T/out" || true) times]"
      h4m_run FAKE_IC_MODE=exists -- --installation-credential kos --operator alice
      h4fl=$(h4m_flat)
      { [ "$rc" = 0 ] && grep -qF 'exists on the server and no file of it is present' "$T/out"; } || b103="$b103 [(d) control: the exact exists refusal with a removal that works must stay the normal SKIP (exit 0, the skip words): rc=$rc]"
      ! grep -q '^problem: an installation credential of this label already exists' "$T/out" || b103="$b103 [(d) control: the stop of the unclean case was taken although the cleanup worked]"
      # (0.2.3 H4 rework 15, the maintainer, the maintainer ) (e) THE HOST STAGE THAT CANNOT BE REMOVED: the exact exists refusal while the home folder is locked (the fake core locks it as it refuses): the stage this run made BEFORE the core was asked stays; the run STOPS (exit 7, ONE problem and ONE fix) naming the EXACT stage path, the fix says that a restart of the server container does NOT remove it and that the installer does not try again, and speaks of no container copy (its removal worked); the skip words are not said. (f) both leftovers: the removal of the copy fails too: the both text, the two actions separately, the same exact path. The folder is unlocked at once after each run.
      if [ "$(id -u)" = 0 ]; then skipped "IT-M103 (e)(f) NOT RUN: the suite runs as root and a locked folder does not stop root"
      else
        h4m_run FAKE_IC_MODE=exists FAKE_IC_HOME="$T/h" FAKE_IC_LOCK_HOME=1 -- --installation-credential kos --operator alice; chmod 700 "$T/h"
        h4sp=$(ls "$T/h" | grep '^installation\.kos\.token\.part\.' | head -n 1 || :)
        h4fl=$(h4m_flat)
        [ -n "$h4sp" ] || b103="$b103 [(e) control: no stage was left although its removal was made to fail]"
        { [ "$rc" = 7 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && [ -n "$h4sp" ] && grep -q "^problem: an installation credential of this label already exists on the server and this run made and published nothing, but its private stage file [^ ]*/$h4sp in the home could not be removed" "$T/out"; } || b103="$b103 [(e) the exact exists refusal with a host stage that cannot be removed: want a typed stop (exit 7, one problem naming the exact stage path), not a skip: rc=$rc text='$(grep -m1 -E '^(problem|install): ' "$T/out" | cut -c1-200)']"
        { printf '%s' "$h4fl" | grep -q "fix: .*delete [^ ]*/$h4sp yourself" && printf '%s' "$h4fl" | grep -qF 'restarting the server container does not remove it' && printf '%s' "$h4fl" | grep -qF 'The installer does not try to remove it again' && ! grep -q '^fix: .*Restart the server container' "$T/out"; } || b103="$b103 [(e) the fix must name the exact stage path, say that a restart does not remove it and that the installer does not try again, and not offer the restart for the copy: '$(grep -m1 '^fix: ' "$T/out" | cut -c1-200)']"
        ! grep -qF 'exists on the server and no file of it is present' "$T/out" || b103="$b103 [(e) the SKIP words were said although the stage could not be removed]"
        [ ! -e "$T/h/installation.kos.token" ] || b103="$b103 [(e) an installation credential file exists after a run that only met the exists refusal]"
        [ "$(grep -c 'could not be removed (it lives only as long as the container)' "$T/out" || true)" = 0 ] || b103="$b103 [(e) the copy was removed: no warning of a failed copy removal may be said]"
        rm -f "$T/h"/installation.kos.token.part.* 2>/dev/null || :
        h4m_run FAKE_IC_MODE=exists FAKE_IC_RM_FAIL=1 FAKE_IC_HOME="$T/h" FAKE_IC_LOCK_HOME=1 -- --installation-credential kos --operator alice; chmod 700 "$T/h"
        h4sp=$(ls "$T/h" | grep '^installation\.kos\.token\.part\.' | head -n 1 || :)
        h4fl=$(h4m_flat)
        { [ "$rc" = 7 ] && [ "$(grep -c '^problem: ' "$T/out" || true)" = 1 ] && [ "$(grep -c '^fix: ' "$T/out" || true)" = 1 ] && [ -n "$h4sp" ] && grep -q "^problem: an installation credential of this label already exists on the server and this run made and published nothing, but two leftovers could not be removed: the temporary copy in the server container, and its private stage file [^ ]*/$h4sp in the home" "$T/out"; } || b103="$b103 [(f) both leftovers: want the both text (exit 7, one problem naming the copy and the exact stage path): rc=$rc text='$(grep -m1 -E '^(problem|install): ' "$T/out" | cut -c1-200)']"
        { printf '%s' "$h4fl" | grep -qF '(1) The copy is the file named like the credential file' && printf '%s' "$h4fl" | grep -qF '(2) The stage is the private file' && printf '%s' "$h4fl" | grep -q "delete [^ ]*/$h4sp yourself" && printf '%s' "$h4fl" | grep -qF 'restarting the server container does not remove it'; } || b103="$b103 [(f) the both text must give the two actions separately, name the exact stage path and scope the restart to the copy]"
        rm -f "$T/h"/installation.kos.token.part.* 2>/dev/null || :
      fi
    else b103="$b103 [the joined subject could not be built]"; fi
    if [ -z "$b103" ]; then ok "IT-M103 (0.2.3 H4 rework 13, Mac) a failed removal of the container copy is not hidden: after the publication it is a typed stop (exit 7, one problem and fix, the published file kept and named, no probe, no ok), and in a stop that is under way it is tried again by the exit handler and warned once, and the exact exists refusal with a copy or a host stage that cannot be removed is a typed stop with the two actions separate and the exact stage path"; else bad "IT-M103 the failed removal of the container copy" "$b103"; fi
  fi
fi
# CELLS END
# IT-M38 THE SUITE COMPLETES WHERE ITS JOIN SET-UP IS ABSENT (the Mac test kit's payload has no scripts/release_manifest.py and no fixture, so IT-M25, IT-M27 and IT-M29 skip): the first kit run of this suite found IT-M28 reading the unset $e25 and ending under set -u with no summary. The suite is run in a tree that lacks those two files: it must END with its summary line and exit 77 (cells skipped), never abort. INSTALL_MAC_INNER marks that inner run (no recursion); INSTALL_MAC_NO_SELFRUN (set only by the mutation run: this cell tests the SUITE, not the installer) skips the cell.
m38_summary_line() { grep '^install-mac-test: [0-9][0-9]* passed, [0-9][0-9]* failed, [0-9][0-9]* not run$' | tail -n 1; }
m38_fail_ids() { awk '/^FAIL IT-M[0-9]+([[:space:]]|$)/ { if (n < 8) { if (n) printf ","; printf "%s", $2 } n++ } END { if (n > 8) printf ",+%d more", n-8; printf "\n" }'; }
if [ "${INSTALL_MAC_INNER:-0}" != 1 ] && [ "${INSTALL_MAC_NO_SELFRUN:-0}" != 1 ]; then
  b38=""; k38=$T/kitlike; rm -rf "$k38"; mkdir -p "$k38/scripts"
  cp -R "$repo/mac" "$k38/mac"; cp -R "$repo/deploy" "$k38/deploy"; cp "$repo/scripts/install-mac-test.sh" "$repo/scripts/install-mac-required-cells.txt" "$k38/scripts/"
  for f38 in mac-port-scan mac-port-run mac-port-test.sh; do [ ! -e "$repo/scripts/$f38" ] || cp "$repo/scripts/$f38" "$k38/scripts/"; done
  rm -f "$k38/scripts/release_manifest.py" "$k38/scripts/install-mac-fixture.py"
  k38o=$(env -u INSTALL_MAC_SH -u INSTALL_MAC_ONLY -u INSTALL_MAC_REQUIRE_SET -u INSTALL_MAC_REQUIRE_ALL -u MAC_SET_DIR -u MAC_SET_KEYFILE INSTALL_MAC_INNER=1 sh "$k38/scripts/install-mac-test.sh" 2>&1) && k38rc=0 || k38rc=$?
  k38summary=$(printf '%s\n' "$k38o" | m38_summary_line)
  if [ -z "$k38summary" ]; then b38="$b38 [the suite in a tree without the join set-up ended with no summary line (aborted?): rc=$k38rc $(printf '%s\n' "$k38o" | tail -1 | cut -c1-120)]"
  else
    k38failed=$(printf '%s\n' "$k38summary" | sed 's/^install-mac-test: [0-9][0-9]* passed, \([0-9][0-9]*\) failed, [0-9][0-9]* not run$/\1/')
    [ "$k38failed" = 0 ] || b38="$b38 [the nested suite completed with $k38failed failure(s): $(printf '%s\n' "$k38o" | m38_fail_ids)]"
  fi
  k38control=$(printf 'FAIL IT-M12 synthetic\ninstall-mac-test: 34 passed, 1 failed, 6 not run\n' | m38_summary_line)
  [ "$k38control" = 'install-mac-test: 34 passed, 1 failed, 6 not run' ] && [ "$(printf 'FAIL IT-M12 synthetic\n' | m38_fail_ids)" = IT-M12 ] || b38="$b38 [the failure-summary diagnostic control did not retain IT-M12]"
  ! printf '%s\n' "$k38o" | grep -qi 'unbound variable' || b38="$b38 [an unbound variable: $(printf '%s\n' "$k38o" | grep -i 'unbound variable' | head -1 | cut -c1-120)]"
  [ "$k38rc" = 77 ] || b38="$b38 [exit $k38rc, want 77 (cells skipped: IT-M25, IT-M27, IT-M29)]"
  printf '%s\n' "$k38o" | grep -q '^skip IT-M25 / IT-M27 NOT RUN' || b38="$b38 [IT-M25 / IT-M27 were not skipped in a tree without the join set-up]"
  if [ -z "$b38" ]; then ok "IT-M38 the suite COMPLETES in a tree without the join set-up (the Mac kit's payload): its summary line, exit 77, IT-M25 / IT-M27 / IT-M29 skipped, no unbound variable"; else bad "IT-M38 the suite where the join set-up is absent" "$b38"; fi
fi

# IT-M46 THE MUTATION RUNNER'S SKIP RULE (the maintainer MAC-MIKE-03 and -07): the runner judges a baseline or a mutant only on a run whose skips are IT-M29 and nothing else; a mandatory skip beside the expected FAIL, a skip record without a cell id and an exit 77 without a skip line are NOT judged (fake suites, scripts/install-mac-mutants-runner-test.py)
if [ -z "$py_t" ] || [ ! -f "$repo/scripts/install-mac-mutants-runner-test.py" ] || [ ! -f "$repo/scripts/install_mac_mutants.py" ]; then skipped "IT-M46 NOT RUN: the runner's skip-rule test needs a usable python3, scripts/install_mac_mutants.py and scripts/install-mac-mutants-runner-test.py"
else
  if "$py_t" -I "$repo/scripts/install-mac-mutants-runner-test.py" > "$T/runner-test.out" 2>&1; then ok "IT-M46 the mutation runner's skip rule: only a skip of IT-M29 is accepted, on every result (a mandatory skip beside the expected FAIL, a skip with no cell id and an exit 77 with no skip line are not judged)"; else bad "IT-M46 the mutation runner's skip rule" "$(grep WRONG "$T/runner-test.out" | head -3 | tr '\n' '|' | cut -c1-300)"; fi
fi

# IT-M30 the suite's verdict (the maintainer MAC-MIKE-03): a suite with a mandatory cell NOT RUN is not a pass. finish_suite is run in a subshell with chosen counts; a required IT-M29 without a set is a FAILURE.
b30=""
# the maintainer / the maintainer: the cases are run TWICE, once as they are and once with INSTALL_MAC_REQUIRE_ALL=1 in the environment of the whole run (the release check's own setting): every case sets or needs the variable for ITSELF, so the verdict cell holds under the release check too, and a skipped mandatory cell still fails closed there (the REQUIRE_ALL=1 / IT-M99 case)
it30_cases() {
fo=$( ( pass=5; fail=0; skip=0; skip_ids=""; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 0 ] && ! printf '%s\n' "$fo" | grep -q '^NOT_RUN: '; } || b30="$b30 [no failure and no skip is not exit 0 without a NOT_RUN line: rc=$frc]"
fo=$( ( pass=5; fail=0; skip=2; skip_ids=" IT-M77 IT-M78"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 77 ] && [ "$(printf '%s\n' "$fo" | tail -1 | cut -c1-9)" = "NOT_RUN: " ]; } || b30="$b30 [one skipped cell must exit 77 with a LAST line 'NOT_RUN: <reason>' (ci.sh gate): rc=$frc last=$(printf '%s\n' "$fo" | tail -1 | cut -c1-60)]"
printf '%s\n' "$fo" | tail -1 | grep -qF '(IT-M77 IT-M78)' || b30="$b30 [the NOT_RUN line does not name the skipped cells (it carries their ids in parentheses): $(printf '%s\n' "$fo" | tail -1 | cut -c1-80)]"
fo=$( ( pass=5; fail=1; skip=1; skip_ids=" IT-M29"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && ! printf '%s\n' "$fo" | grep -q '^NOT_RUN: '; } || b30="$b30 [a failure is exit 1 and never NOT_RUN: rc=$frc]"
fo=$( ( INSTALL_MAC_REQUIRE_SET=1; pass=0; fail=0; skip=0; skip_ids=""; not_run_29 "no set was given"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M29' && ! printf '%s\n' "$fo" | grep -q '^NOT_RUN: '; } || b30="$b30 [INSTALL_MAC_REQUIRE_SET=1 without a set must FAIL IT-M29 (exit 1), not skip it: rc=$frc]"
fo=$( ( INSTALL_MAC_REQUIRE_ALL=1; pass=2; fail=0; skip=0; skip_ids=""; skipped "IT-M99 NOT RUN: no python3"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M99' && ! printf '%s\n' "$fo" | grep -q '^NOT_RUN: ' && ! printf '%s\n' "$fo" | grep -q '^skip '; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1: ANY skipped cell must be a FAIL (exit 1), never a skip or a NOT_RUN: rc=$frc]"
fo=$( ( INSTALL_MAC_REQUIRE_ALL=0; pass=2; fail=0; skip=0; skip_ids=""; skipped "IT-M99 NOT RUN: no python3"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 77 ] && printf '%s\n' "$fo" | grep -q '^skip IT-M99' && [ "$(printf '%s\n' "$fo" | tail -1 | cut -c1-9)" = "NOT_RUN: " ]; } || b30="$b30 [without REQUIRE_ALL a skipped cell stays a skip and the suite exits 77: rc=$frc]"
fo=$( env -u INSTALL_MAC_SH -u INSTALL_MAC_NO_SELFRUN -u INSTALL_MAC_ONLY INSTALL_MAC_REQUIRE_ALL=1 INSTALL_MAC_INNER=1 sh "$0" 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_INNER=1'; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_INNER=1 (a run that omits IT-M38) must be refused before anything runs: rc=$frc]"
fo=$( env -u INSTALL_MAC_SH -u INSTALL_MAC_INNER -u INSTALL_MAC_ONLY INSTALL_MAC_REQUIRE_ALL=1 INSTALL_MAC_NO_SELFRUN=1 sh "$0" 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_NO_SELFRUN=1'; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_NO_SELFRUN=1 (a run that omits IT-M38) must be refused before anything runs: rc=$frc]"
# THE REQUIRED-CELLS LIST (the maintainer MAC-MIKE-04), in a directory of its own with a list of two cells: under INSTALL_MAC_REQUIRE_ALL=1 a LISTED cell that did not print ok is a FAILURE; a cell that printed ok and is NOT listed is a FAILURE in any mode; a missing list is a FAILURE
rq=$T/rq; mkdir -p "$rq"; printf '# list\nIT-M01\nIT-M29\n' > "$rq/install-mac-required-cells.txt"
fo=$( ( here=$rq; INSTALL_MAC_REQUIRE_ALL=1; pass=1; fail=0; skip=0; skip_ids=""; ok_ids=" IT-M01"; finish_suite final ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M29' && printf '%s\n' "$fo" | grep -q 'the required cell IT-M29 did not print ok'; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1: a LISTED cell with no ok (IT-M29) must be a FAIL: rc=$frc]"
fo=$( ( here=$rq; INSTALL_MAC_REQUIRE_ALL=0; pass=2; fail=0; skip=0; skip_ids=""; ok_ids=" IT-M01 IT-M99"; finish_suite final ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M99' && printf '%s\n' "$fo" | grep -q 'is not in scripts/install-mac-required-cells.txt'; } || b30="$b30 [a cell that printed ok and is NOT in the required list (IT-M99) must be a FAIL in any mode: rc=$frc]"
fo=$( ( here=$rq; INSTALL_MAC_REQUIRE_ALL=0; pass=1; fail=0; skip=0; skip_ids=""; ok_ids=" IT-M01"; finish_suite final ) 2>&1 ) && frc=0 || frc=$?
[ "$frc" = 0 ] || b30="$b30 [without INSTALL_MAC_REQUIRE_ALL a listed cell that did not run (IT-M29, no set) is no failure here (it is a skip elsewhere): rc=$frc $(printf '%s\n' "$fo" | head -2 | tr '\n' '|' | cut -c1-100)]"
fo=$( ( here=$T/no-such-dir; INSTALL_MAC_REQUIRE_ALL=0; pass=1; fail=0; skip=0; skip_ids=""; ok_ids=" IT-M01"; finish_suite final ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M00'; } || b30="$b30 [a missing required-cells list must be a FAIL: rc=$frc]"
fo=$( env -u INSTALL_MAC_NO_SELFRUN -u INSTALL_MAC_INNER -u INSTALL_MAC_ONLY INSTALL_MAC_REQUIRE_ALL=1 INSTALL_MAC_SH=/nonexistent sh "$0" 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_SH set'; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_SH set (another installer) must be refused before anything runs (exit 1): rc=$frc $(printf '%s\n' "$fo" | head -1 | cut -c1-80)]"
fo=$( env -u INSTALL_MAC_SH -u INSTALL_MAC_NO_SELFRUN -u INSTALL_MAC_INNER INSTALL_MAC_REQUIRE_ALL=1 INSTALL_MAC_ONLY=IT-M33 sh "$0" 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 1 ] && printf '%s\n' "$fo" | grep -q '^FAIL IT-M00 INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_ONLY set'; } || b30="$b30 [INSTALL_MAC_REQUIRE_ALL=1 with INSTALL_MAC_ONLY set (a narrowed run) must be refused before anything runs (exit 1): rc=$frc $(printf '%s\n' "$fo" | head -1 | cut -c1-80)]"
fo=$( ( INSTALL_MAC_REQUIRE_ALL=0; INSTALL_MAC_REQUIRE_SET=0; pass=0; fail=0; skip=0; skip_ids=""; not_run_29 "no set was given"; finish_suite ) 2>&1 ) && frc=0 || frc=$?
{ [ "$frc" = 77 ] && printf '%s\n' "$fo" | grep -q '^skip IT-M29 NOT RUN' && [ "$(printf '%s\n' "$fo" | tail -1 | cut -c1-9)" = "NOT_RUN: " ]; } || b30="$b30 [without the requirement a missing set is a skip and the suite exits 77: rc=$frc]"
}
it30_saved=${INSTALL_MAC_REQUIRE_ALL-unset}
for it30_o in 0 1; do INSTALL_MAC_REQUIRE_ALL=$it30_o; export INSTALL_MAC_REQUIRE_ALL; it30_cases; done
if [ "$it30_saved" = unset ]; then unset INSTALL_MAC_REQUIRE_ALL; else INSTALL_MAC_REQUIRE_ALL=$it30_saved; export INSTALL_MAC_REQUIRE_ALL; fi
if [ -z "$b30" ]; then ok "IT-M30 the suite's verdict: no failure and no skip exits 0; a skipped mandatory cell exits 77 with the last line 'NOT_RUN: <reason>' naming it (scripts/ci.sh reads that as NOT_RUN, a failure under --strict); a failure exits 1; INSTALL_MAC_REQUIRE_SET=1 turns a missing IT-M29 set into a FAIL"; else bad "IT-M30 the suite's verdict" "$b30"; fi

finish_suite final
