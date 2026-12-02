#!/bin/sh
# Cortex v2 installer for macOS (Docker Desktop and launchd): the Mac counterpart of deploy/install.sh. One command, safe to run twice. Run it with sh (sh install-mac.sh), not bash install-mac.sh.
# mac/install-mac.sh --check (looks at this Mac only: Docker Desktop, its memory, Compose and the Homebrew GNU tools; prints the plan of what a run would install; changes nothing)
# mac/install-mac.sh --project <name> --lead <worker> [--home DIR] [--port N] [--no-start] [--yes] [--no-show-credentials] [--release V (--from DIR | --base-url URL)]
# mac/install-mac.sh --project <name> --lead <worker> [--home DIR] --reissue-token
# mac/install-mac.sh --project <name> --lead <worker> [--home DIR] [--installation-credential kos|nuvo] [--operator ID]
# THE TRUST ANCHOR of THIS installer (the maintainer's page the internal design notes): the three statements below are EMPTY in the tree (the development layout: a release run refuses before anything is
# fetched, fail closed) and the join step of the release build fills each with its value in single quotes: the principal, the public key (68 characters) and its fingerprint (SHA256: and 43 characters).
# They stay the FIRST three statements, whole lines, each exactly once, in this order. Nothing of the environment is ever the anchor.
CORTEX_ANCHOR_PRINCIPAL=''
CORTEX_ANCHOR_KEY=''
CORTEX_ANCHOR_FPR=''
# (the maintainer and -04, the maintainer items 03 and 04) a trace holds every secret the installer reads, makes or sends, and the installer's own parsing does not survive one: tracing is switched OFF here, before any secret exists, whatever the caller set (sh -x, set -x in the environment), and every name that carries a secret is UN-EXPORTED (unset) so that a name the caller exported can never carry the secret into a child's environment
set +x
unset val ms_v inf_v sw_t stc_t sms_l sw_wb sw_json
set -eu
#
# What it does on a Mac: looks at the machine (check-only: it changes nothing), writes three secret FILES (random values, a 0700 directory under the home, never printed and never
# replaced), copies the config example to $HOME_DIR/cortex.toml, LOADS the release's images (nothing is built) and starts the two containers on the cv2-s5-* names with docker compose
# (compose.yml and docker/compose.docker.yml, after a rendering check), waits (bounded) for both to be healthy, runs `cortex-server bootstrap` once to mint the first lead token (written
# inside the container, piped out into a 0600 file, then removed) and installs the two launchd backup agents. It never prints a secret or the token.
#
# --reissue-token (the maintainer ): re-mints the lead's token into a NEW 0600 file, $HOME_DIR/<lead>.token.<UTC stamp>; the old
# token is superseded, the old file is left alone, only the new path is printed. Starts nothing, creates no secret: the stack
# must be healthy. ANY existing project (one run per project, exact names); it NEVER CREATES: --require-existing makes the
# server refuse (exit 3, no file) for a missing project or lead, or a lead that is not that project's (contract r0.3).
# INTERIM(ponytail): a script around compose is the 0.2.001 bridge; the package install (P-6) replaces it in 0.2.003.
# the maintainer RF-1 (the maintainer ): bash IMPORTS EXPORTED FUNCTIONS (also under sh and --posix): an exported [ or printf or command would shadow the builtin every check relies on. So the first statements below
# remove every function the environment brought, before anything is defined or sourced (globbing off: a name is not a pattern; compgen itself first, an exported one could hide the rest; a shell
# without compgen has no imported functions to remove).
set -f
unset -f compgen 2>/dev/null || :
for f in $(compgen -A function 2>/dev/null); do unset -f "$f"; done
set +f
umask 077   # AFTER the removal (the maintainer 6E-2): an exported umask function would have been what ran here before

project="" lead="" home_dir="${HOME:-/nonexistent}/cortex-v2" port="8601" start=1 reissue=0 without_backups=1   # u2 BY DEFAULT in the 0.2.2 Mac installer (the maintainer, the CTO: no working Mac backup tools in this release): the install FINISHES, ONE warning and the closing lines say the backups are NOT scheduled. Only argv can turn the launchd step on (--with-backups): the shell imports every exported variable, so it is set here, before the arguments
SECRET_FILE_MODE=444   # DRAFT (the maintainer or the maintainer rule it): the secret files are made with this mode, inside a 0700 directory
usage() { sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'; }

# ---- the interface of the install lanes: exit-code symbols, say, warn, fail, the message catalogue, the joined files ----
EX_OK=0 EX_USAGE=1 EX_MACHINE=2 EX_PREREQ=3 EX_TRUST=4 EX_FETCH=5 EX_START=6 EX_WORKER=7 EX_BACKUP=8 EX_STAGE=9
show_cred=1 SUM_N=0 SUM_TOKEN_PATH="" SUM_TOKEN_INODE="" SUM_PAIR_DONE=0 SUM_PUBLISHED=0 SUM_SIG=0 EH_ON=0 EH_SIG=0 MINT_RES="" MINT_PART="" MINT_CTR=0 MINT_REACHED=0 MINT_RAN=0 SUM_NO_TOKEN_SAID=0
# (0.2.3 H4, the maintainer; the design notes section 2) the installation credential option: set here, from argv only, never from the environment
inst_cred_label='' inst_cred_operator='' inst_cred_given=0 inst_cred_op_given=0
inst_cred_dest='' inst_cred_part='' inst_cred_file_id='' inst_cred_copy_done=1 inst_cred_copy_warned=0 inst_cred_part_done=1 inst_cred_ran=0 inst_cred_published=0 inst_cred_skip=0 inst_cred_name='' inst_cred_note='' inst_cred_pair_done=0 inst_cred_said=0 inst_cred_skip_words=''
# (0.2.3 H4 rework, the maintainer, the maintainer ) the four names that hold the core's output or the credential (inst_cred_out, inst_cred_v, inst_cred_secret, inst_cred_reply) are NOT initialised here (an assignment keeps the export attribute a caller gave a name): each function that assigns one UNSETS it first, so the assigned variable is never exported and no child carries it
CORTEX_YES=0 CORTEX_LOG=${CORTEX_LOG:-} check_only=0 CORTEX_RELEASE="" CORTEX_BASE_URL="" CORTEX_FROM=""
release_given=0 base_given=0 from_given=0
# The trust anchor is the three CORTEX_ANCHOR_* statements at the very top of this file (, the maintainer V6E-03, the maintainer r1): anchor_ok checks them, stage_make writes the key line from them.
log_line() { [ -z "$CORTEX_LOG" ] || printf '%s\n' "$1" >> "$CORTEX_LOG" || :; }
say() { say_rc=0; printf '%s\n' "$*" || say_rc=$?; log_line "$*"; return "$say_rc"; }   # the status of the PRINT, not of the log (the maintainer F-7: a plan that could not be shown must not be consented to)
warn() { printf 'install: warning: %s\n' "$*" >&2; log_line "warning: $*"; }
# sum_path LABEL PATH (SPEC r4, the maintainer RPLACE-MIKE-02): a path the reader must use is printed as a short label line (within 78 columns, ending with a colon) and then the PATH ALONE on the next line, from column 1, never wrapped, never indented, nothing else on that line (copyability wins over the 78 columns, as for the token). ONE printf writes both lines (the maintainer: a signal never leaves a label without its path)
# sum_defer_begin / sum_defer_end [noexit] (the maintainer, the maintainer item 6): the pair's bytes AND its done-state are ONE transition: a HUP, INT or TERM that arrives inside it is only NOTED and handled right after (the run then ends with the signal's status; inside the exit handler it is dropped, the run is ending), so the pair is never printed twice nor left half-recorded
# eh_note N (the maintainer, the Mac side of ): the exit handler only RECORDS a HUP, INT or TERM (the first one stands) until its last cleanup, its words and the release are done
eh_note() { [ "${EH_SIG:-0}" -ne 0 ] || EH_SIG=$1; }
# eh_main_sig N (the maintainer, the HEAD; ): the MAIN HUP, INT and TERM traps. The FIRST signal marks the exit handler ACTIVE before it ends the run, so a second signal before the handler's first line is only RECORDED; once the handler is active every signal is only recorded. Every way INTO the handler is marked by its first instruction: the EXIT trap's action (an errexit and an unbound variable included) and every deliberate end (fail, run_step's own status, the explicit ends, the normal end). The one residue, ACCEPTED by the maintainer as a named limit: the shell's own step from 'the run ends' into the first assignment of the EXIT action (no POSIX construct closes it): a second interrupt in that instant can end the installer before its cleanup runs; run the installer again
eh_main_sig() { if [ "${EH_ON:-0}" -eq 1 ]; then eh_note "$1"; return 0; fi; EH_ON=1; exit "$1"; }
# INSIDE the exit handler (EH_ON) both are no-ops: the handler's own recording traps stay armed, a nested section never re-arms the exiting traps and never exits
sum_defer_begin() { [ "${EH_ON:-0}" -eq 1 ] && return 0; SUM_SIG=0; trap 'SUM_SIG=129' HUP; trap 'SUM_SIG=130' INT; trap 'SUM_SIG=143' TERM; }
sum_defer_end() { [ "${EH_ON:-0}" -eq 1 ] && return 0; trap 'eh_main_sig 129' HUP; trap 'eh_main_sig 130' INT; trap 'eh_main_sig 143' TERM; [ "${1:-}" = noexit ] || [ "${SUM_SIG:-0}" -eq 0 ] || eh_main_sig "$SUM_SIG"; return 0; }
# sum_pair_hook: the cells' seam at the exact point between the pair's bytes and its done-state. In the shipped bytes it DOES NOTHING: it is ONE line, and only a PRIVATE test copy of this file has that line replaced (cell IT-M78 reads the shipped line); no variable, environment or file can make it run anything
sum_pair_hook() { :; }
# eh_hook POSITION (the maintainer ): the cells' seam at three places of the exit handler (head: its first line; mid: before the recorded signal is adopted; tail: after it, before the exit). In the shipped bytes it DOES NOTHING: ONE line, replaced only in a PRIVATE test copy (cell IT-M78 reads the shipped line)
eh_hook() { :; }
sum_path() { sp_rc=0; printf '%s\n%s\n' "$1" "$2" || sp_rc=$?; log_line "$1"; log_line "$2"; return "$sp_rc"; }
# sum_mode FILE: the permission bits of FILE as four octal digits (0600), measured (the maintainer: a 0400 token file is accepted by the repeat check and must not be labelled 0600); 'mode unknown' when they cannot be read
sum_mode() { sm_b=$(mode_of "$1") && printf '0%s' "$sm_b" || printf 'mode unknown'; }
# sum_label TEXT: TEXT with the first @M replaced by the measured mode of the token file
sum_label() { case $1 in *@M*) sl_pre=${1%%@M*}; sl_post=${1#*@M}; printf '%s%s%s' "$sl_pre" "$(sum_mode "$SUM_TOKEN_PATH")" "$sl_post" ;; *) printf '%s' "$1" ;; esac; }
# sum_pair_at_stop (SPEC r4 addendum 1, section 2; the maintainer ): a run that ends AFTER the token file exists, by a stop or by a signal, ends with the token file's ONE r4 pair on standard output, unless the pair was already printed: the reader is never left without the path and never gets it twice. It is marked printed AFTER it is printed (a signal in between can only print it twice, never not at all)
sum_pair_at_stop() {
  [ "${SUM_PUBLISHED:-0}" -eq 1 ] && [ -n "${SUM_TOKEN_PATH:-}" ] && [ "${SUM_PAIR_DONE:-0}" -eq 0 ] || return 0
  # (the maintainer item 3) the identity of what THIS run published was captured BEFORE the link and is REQUIRED: the pair names the file only while it still is that file (by its inode); an empty identity or a decoy under the name is never claimed
  [ -n "${SUM_TOKEN_INODE:-}" ] && [ "$(ls -di -- "$SUM_TOKEN_PATH" 2>/dev/null | cut -d' ' -f1)" = "$SUM_TOKEN_INODE" ] || return 0
  # (the maintainer ) owed only once THIS run published a token file or the marker of one: before that the run names no token path
  sum_defer_begin
  sum_path "$(sum_label "The lead's token file (@M):")" "$SUM_TOKEN_PATH" || :
  sum_pair_hook
  SUM_PAIR_DONE=1
  sum_defer_end noexit
}
# inst_cred_pair [noexit] (0.2.3 H4; mike's rework lessons H4-R2 and H4-R3): the installation credential file's ONE pair on standard output, once per run. The mode lookup and the write are INSIDE the deferral of the lead's pair (sum_defer_begin and sum_defer_end) and the done-mark is committed AFTER the write, so a signal anywhere in it is handled after the pair is printed and marked: never marked and unprinted, never printed twice
inst_cred_pair() {
  [ "${inst_cred_pair_done:-0}" -eq 0 ] || return 0
  sum_defer_begin
  sum_path "   Installation credential file ($(sum_mode "$inst_cred_dest")):" "$inst_cred_dest" || :
  sum_pair_hook
  inst_cred_pair_done=1
  sum_defer_end "${1:-}"
}
# inst_cred_pair_at_stop: the abort accounting of the installation credential, ONCE and idempotent (fail and the exit handler both call it): the pair of the file THIS run published, decided by the FILE (the destination holds the inode recorded for the stage BEFORE the link: the flag can lag the link by a signal), or, when the core was asked and no file is ours, ONE sentence that a credential may exist on the server without its file (unless the stop's own words say so already)
inst_cred_pair_at_stop() {
  if [ -n "${inst_cred_file_id:-}" ] && [ -n "${inst_cred_dest:-}" ] && [ -f "$inst_cred_dest" ] && [ ! -L "$inst_cred_dest" ] && [ -O "$inst_cred_dest" ] && [ "$(ls -di -- "$inst_cred_dest" 2>/dev/null | cut -d' ' -f1)" = "$inst_cred_file_id" ]; then
    inst_cred_published=1
    inst_cred_pair noexit
    return 0
  fi
  [ "${inst_cred_published:-0}" != 1 ] || return 0
  [ "${inst_cred_ran:-0}" = 1 ] || return 0
  case ${die_id:-} in inst_cred_failed|inst_cred_left) return 0 ;; esac
  [ "${inst_cred_said:-0}" != 1 ] || return 0
  printf '%s\n' "install: An installation credential may exist on the server without its file: cortex install-credential reissue --label $inst_cred_label revokes it." >&2 || :
  inst_cred_said=1
}
# sum_no_token_words (the maintainer item 09): a run that reached the mint stage and PUBLISHED nothing says in words what happened to the token: the server mint did not run, or it ran and no file was published (the server may already have replaced the old token)
sum_no_token_words() {
  [ "${MINT_REACHED:-0}" -eq 1 ] && [ "${SUM_PUBLISHED:-0}" -eq 0 ] || return 0
  [ "${SUM_NO_TOKEN_SAID:-0}" -eq 0 ] || return 0
  sum_defer_begin
  if [ "${MINT_RAN:-0}" -eq 1 ]; then printf '%s\n' "install: No new token file was published; the server may already have replaced the old token: run --reissue-token again." >&2 || :
  else printf '%s\n' "install: No new token was made; your existing token files are unchanged." >&2 || :; fi
  SUM_NO_TOKEN_SAID=1
  sum_defer_end
}
fail() { fail_code=$1; shift; printf 'install: %s\n' "$*" >&2; log_line "install: $*"; sum_no_token_words || :; sum_pair_at_stop || :; inst_cred_pair_at_stop || :; EH_ON=1; eh_hook fail; exit "$fail_code"; }
# sum_stop_lines: a STOP before the end prints the steps reached (to stderr) BEFORE its one problem and one fix; no credential section (defined here: die can run before the summary's functions below exist, and then SUM_N is 0)
sum_stop_lines() {
  [ "$SUM_N" -eq 1 ] || return 0
  SUM_N=0
  { printf ' What was done (reached before the stop)\n'; sum_steps_text; } >&2 || :
}
die() { sum_stop_lines; [ -z "${die_id:-}" ] || msg "$die_id" "${die_arg:-}" || :; fail "${die_code:-$EX_USAGE}" "$@"; }   # die_code, die_id and die_arg are set by stop (or on the line before a probed class line)
# msg ID [ARG]: the cause and the fix of one problem, from the lane that owns the id (prereq_msg, fetch_msg, then this file's inst_msg); 1 for an id nobody knows
msg() {
  for msg_table in prereq_msg fetch_msg inst_msg; do
    if command -v "$msg_table" >/dev/null 2>&1 && "$msg_table" "$@"; then return 0; fi
  done
  return 1
}
# the Homebrew formula that holds a GNU tool (the maintainer (B)): the fix line of the seam startup check names it
gnu_formula() { case $1 in gfind) printf 'findutils' ;; gtar) printf 'gnu-tar' ;; *) printf 'coreutils' ;; esac; }
# this file's table: a "problem:" line and a "fix:" line on stderr; no secret, no command that deletes (IT-87 checks every id)
inst_msg() {
  m_again="then run this installer again: it continues where it stopped"
  case $1 in
    bad_name) m_cause="the ${2:-project} name is not allowed: it must start with a small letter, then only small letters, digits and hyphens, 32 characters at most"; m_fix="give --${2:-project} a name such as cortex-1 (a small letter first, then small letters, digits or hyphens, 32 characters at most) and run this installer again" ;;
    inst_cred_usage) m_cause="the installation credential option is not valid${2:+: $2}"; m_fix="use --installation-credential kos (or nuvo), with --operator NAME (1 to 64 letters, digits, _ or -; your login name is the default when it is such a name), as a normal user, and not together with --reissue-token, --check or --no-start" ;;
    inst_cred_failed) m_cause="the installation credential could not be made${2:+ ($2)}; no credential file was written, and a credential may exist on the server without its file"; m_fix="read docker logs cv2-s5-server; then ask the operator of this host to run: cortex install-credential reissue --label ${inst_cred_label:-LABEL} (it replaces every credential of the label), $m_again" ;;
    inst_cred_left) m_cause="the installation credential file could not be made, and the partial file${2:+ $2} could not be removed: IT MAY STILL HOLD A VALID CREDENTIAL"; m_fix="delete ${2:-the partial file} yourself; if anyone else could have read it, replace the credential: cortex install-credential reissue --label ${inst_cred_label:-LABEL} on this host" ;;
    inst_cred_stage_left) m_cause="the installation credential was published, but its private stage could not be removed"; m_fix="a leftover copy is still on disk: it is the file named like the credential file with .part and a number added to its name. Remove ONLY that file, by hand, after checking that no installer is running" ;;
    inst_cred_exists_copy) m_cause="an installation credential of this label already exists on the server and this run made and published nothing, but the temporary copy in the server container could not be removed: an earlier run may have left it there"; m_fix="the credential file in the home was not touched. The copy is the file named like the credential file in /run/cortex inside the server container, a temporary storage that ends when the container is replaced or restarted; while it is there, anyone who can run commands in that container can read it. Restart the server container when the stack can stop for a moment, or ask the operator of this host to remove that file inside the container; $m_again" ;;
    inst_cred_exists_stage) m_cause="an installation credential of this label already exists on the server and this run made and published nothing, but its private stage file${2:+ $2} in the home could not be removed"; m_fix="the credential file in the home was not touched and the server container holds no leftover copy. The stage is the private file that a copy would be written to; this run wrote nothing into it, so it holds no credential. The installer does not try to remove it again, and restarting the server container does not remove it: delete ${2:-that file} yourself; $m_again" ;;
    inst_cred_exists_both) m_cause="an installation credential of this label already exists on the server and this run made and published nothing, but two leftovers could not be removed: the temporary copy in the server container, and its private stage file${2:+ $2} in the home"; m_fix="the credential file in the home was not touched. (1) The copy is the file named like the credential file in /run/cortex inside the server container, a temporary storage that ends when the container is replaced or restarted; while it is there, anyone who can run commands in that container can read it: restart the server container when the stack can stop for a moment, or ask the operator of this host to remove that file inside the container. (2) The stage is the private file that a copy would be written to; this run wrote nothing into it, so it holds no credential; the installer does not try to remove it again, and restarting the server container does not remove it: delete ${2:-that file} yourself. $m_again" ;;
    inst_cred_copy_left) m_cause="the installation credential was published, but its temporary copy in the server container could not be removed"; m_fix="the credential file in the home was kept as it is; the copy is the file named like it in /run/cortex inside the server container, a temporary storage that ends when the container is replaced or restarted. While it is there, anyone who can run commands in that container can read it: restart the server container when the stack can stop for a moment, or ask the operator of this host to remove that one file; $m_again" ;;
    inst_cred_not_private) m_cause="the installation credential file in the home is not a private regular file of yours"; m_fix="it was not sent anywhere and was left unchanged; replace it: cortex install-credential reissue --label ${inst_cred_label:-LABEL} on this host" ;;
    inst_cred_invalid) m_cause="the installation credential in the home was refused by the server (revoked, or the data was restored)"; m_fix="if KOS took custody it holds the working copy; otherwise run cortex install-credential reissue --label ${inst_cred_label:-LABEL} on this host. The installer never reissues it for you" ;;
    inst_cred_measure) m_cause="the installation credential could not be tested: the server did not answer as expected"; m_fix="read docker logs cv2-s5-server, $m_again; the file in the home was left as it is" ;;
    inst_cred_gate) m_cause="the server is not running healthy on the expected port, so the installation credential was not requested or tested"; m_fix="$m_again" ;;
    inst_cred_marker) m_cause="the record that the installation credential was shown${2:+ ($2)} is not as it must be"; m_fix="do not edit it; the credential is in its private file; if it is lost, run cortex install-credential reissue --label ${inst_cred_label:-LABEL} on this host" ;;
    inst_cred_marker_write) m_cause="the record that the installation credential was shown could not be written${2:+ next to $2}: the credential was NOT shown"; m_fix="check the permissions and the free space of the install home; the credential is in its private file" ;;
    not_root) m_cause="this installer runs as your own user, not as root: Docker Desktop runs as you"; m_fix="run it again as a normal user" ;;
    python_missing) m_cause="python3 is not usable here: the release check reads the release's manifest with it${2:+ ($2)}"; m_fix="run this installer again and agree to its plan (it installs python with Homebrew), or install a python3 of your own, then run this installer again" ;;
    marker_bad) m_cause="the record that the lead's sign-in token was shown${2:+ ($2)} is not as it must be"; m_fix="do not edit it; if the token is lost, run this installer again with --reissue-token: it makes a new token, shown once (the old one is superseded)" ;;
    marker_write_failed) m_cause="the record that the credential was shown could not be written${2:+ next to $2}: the token was NOT shown"; m_fix="check the permissions and the free space of the install home, then run this installer again (the token is in its 0600 file and is shown once by the next run that ends well)" ;;
    project_lookup_stalled) m_cause="the project lookup in the database did not answer within ${2:-the time allowed}: the install itself finished, but the sign-in cannot be bound to the project"; m_fix="check that the database container answers (docker ps, docker logs cv2-s5-db), then run this installer again: it finds the finished install and makes the checks" ;;
    summary_failed) m_cause="Cortex is installed but NOT working${2:+: $2}"; m_fix="read the failing line of the summary above and docker logs cv2-s5-server, then run this installer again (it continues where it stopped; the stack is left as it is for diagnosis)" ;;
    docker_not_found) m_cause="Docker Desktop is not installed (no docker command was found)"; m_fix="run this installer again and agree to its plan (it installs Docker Desktop from docker.com), or install Docker Desktop yourself and start it, then run this installer again" ;;
    stack_env_bad) m_cause="the release's stack.env cannot be used"; m_fix="fetch the release again; do not edit stack.env by hand" ;;
    not_healthy) m_cause="the database or the server did not become healthy in time${2:+ ($2)}"; m_fix="read the logs with docker logs cv2-s5-server and docker logs cv2-s5-db, fix what they show, $m_again" ;;
    token_left) m_cause="the first lead's sign-in file could not be made, and the partial file${2:+ $2} could not be removed: IT MAY STILL HOLD A VALID SIGN-IN TOKEN"; m_fix="remove ${2:-the partial file} by hand; if anyone else could have read it, replace the sign-in token: run this installer again with --reissue-token and the same --project and --lead" ;;
    token_failed) m_cause="the first lead's sign-in file could not be made${2:+ ($2)}; no sign-in file was written"; m_fix="read docker logs cv2-s5-server, $m_again" ;;
    token_exists) m_cause="a sign-in file of this name already exists${2:+ ($2)}"; m_fix="wait one second and run the same command again; nothing was replaced" ;;
    mint_reserved) m_cause="another install or token reissue of this account is running, or one was killed and left its reservation${2:+: $2}"; m_fix="check that no installer is running, then remove that directory (its owner file first, then the directory itself: it is not a token file) and run the same command again" ;;
    mint_place) m_cause="the place of the one-at-a-time reservation of the mint could not be made${2:+ ($2)}"; m_fix="the reservation lives in your account's home directory as macOS gives it: check that it exists and is yours, $m_again" ;;
    stage_left) m_cause="the token file was published and is valid, but a leftover copy of the token is still on disk: it is the file named below with .part.${2:-<number>} added to its name"; m_fix="remove ONLY that file, by hand, after checking that no installer is running; the token file itself is fine" ;;
    release_incomplete) m_cause="the release is missing a file the install needs${2:+: $2}"; m_fix="fetch the release again (do not copy files into it by hand), $m_again" ;;
    release_not_installed) m_cause="no release is installed in this home and none was asked for"; m_fix="run this installer with --release VERSION and --from DIR (or --base-url URL): the Mac installer installs a release, never a checkout" ;;
    step_status) m_cause="a step ended with a status the installer does not know${2:+ ($2)}"; m_fix="$m_again; if it repeats, report the status and the install log" ;;
    home_not_real) m_cause="the install home is not a real directory of yours${2:+: $2}"; m_fix="the installer never follows a link or changes a directory that is not yours: choose another --home or make a real directory yourself, $m_again" ;;
    trust_tool_missing) m_cause="a tool the release check needs is missing from this Mac${2:+: $2}"; m_fix="macOS ships it in /usr/bin: reinstall the Command Line Tools (xcode-select --install), then run this installer again: it does not install tools before the release is proven" ;;
    stage_parent) m_cause="there is no directory of yours to stage the release in${2:+ (near $2)}"; m_fix="give --home a path under a directory you own (a link, or a directory of someone else, is not used), then run this installer again" ;;
    port_differs) m_cause="the stack is already installed on another port${2:+ ($2)}"; m_fix="run this installer with the port the stack uses${2:+ (--port $2)}: it never reinstalls over a running stack" ;;
    anchor_unusable) m_cause="this installer carries no usable trust anchor to check a release against (an empty or damaged principal, key or fingerprint)"; m_fix="fetch the complete installer again from the release location (do not edit it)" ;;
    trust_missing) m_cause="this installer has no way to verify a release, so it will not unpack one"; m_fix="fetch the complete installer again from the release location (do not edit it)" ;;
    release_differs) m_cause="a different release is already installed in this home${2:+ ($2)}"; m_fix="use cortex upgrade to move between releases: this installer does not replace an installed release" ;;
    secret_unreadable) m_cause="a secret file of the stack exists but is not a plain file of yours holding 64 hex characters${2:+ ($2)}"; m_fix="the installer never deletes or replaces one: look at the file, and if you are sure that it is wrong remove that one file yourself, $m_again" ;;
    release_unverified) m_cause="the installed release could not be verified${2:+ ($2)}"; m_fix="fetch the release again with this installer (do not edit or copy files into it by hand): current must be the link to the verified releases directory, $m_again" ;;
    secret_create_failed) m_cause="a secret file of the stack could not be created${2:+ ($2)}"; m_fix="check the permissions and the free space under the install home, $m_again" ;;
    bad_path) m_cause="PATH holds an empty or a relative element (a command could then be taken from the current directory)"; m_fix="run the installer with a PATH of absolute directories only, for example PATH=/usr/bin:/bin:/usr/sbin:/sbin, $m_again" ;;
    bad_number) m_cause="${2:-a setting} is not a plain whole number of seconds"; m_fix="unset it or set it to a whole number (the poll from 1, the wait from 0, at most 99999, no sign, no fraction, no leading zero), $m_again" ;;
    no_random) m_cause="the machine did not give the random bytes the install needs for its credentials"; m_fix="check that /dev/urandom can be read and that head and od work, $m_again" ;;
    dir_symlink) m_cause="a directory the install needs is a symbolic link${2:+: $2}"; m_fix="move the link away and make a real directory (the installer never follows or removes it), $m_again" ;;
    cannot_write) m_cause="the install could not write${2:+ $2}"; m_fix="check the permissions and the free space there, $m_again" ;;
    config_modules) m_cause="the [modules] list in the install's cortex.toml is missing, empty, on several lines or holds an invalid id"; m_fix="edit cortex.toml in the install home so that [modules] has one line such as enabled = [\"records\"], $m_again" ;;
    compose_up_failed) m_cause="docker compose could not start the stack"; m_fix="read the compose output above and free what it names (a port or a name in use), $m_again; a volume is never deleted for you" ;;
    render_failed) m_cause="the Docker Desktop configuration failed its own check (the rendering gate)"; m_fix="read the output of the check above, which names what was weakened or is missing; do not edit the compose files by hand, $m_again" ;;
    db_unreadable) m_cause="the database's access rules could not be read"; m_fix="read docker logs cv2-s5-db, $m_again" ;;
    db_trust) m_cause="the database accepts connections without asking for a login (it was made before the auth settings)"; m_fix="this refusal changed nothing in the database and the installer deletes no volume: read S5-PEER-AUTH-MAP.md for the explicit step, then run this installer again (that is safe)" ;;
    roles_failed) m_cause="the database roles for the modules could not be made"; m_fix="read the message above and docker logs cv2-s5-db, $m_again" ;;
    shim_failed) m_cause="the private helper directory for the roles step could not be made${2:+ ($2)}"; m_fix="check the permissions and the free space under the install home, $m_again" ;;
    docker_path_unsafe) m_cause="the path of the docker command holds a character this installer does not pass on${2:+ ($2)}"; m_fix="use a Docker Desktop whose docker command is at a plain path (letters, digits and . _ / + - only), $m_again" ;;
    migrate_failed) m_cause="the database migrations failed${2:+ ($2)}; the server was not started"; m_fix="read docker logs cv2-s5-migrate, $m_again" ;;
    gnu_tool_missing) m_cause="the GNU tool ${2:-it needs} is not installed in Homebrew's directories (the release check needs GNU options that the tools of macOS do not have)"; m_fix="install it with: brew install $(gnu_formula "${2:-}"), then run this installer again: it does not install tools before the release is proven" ;;
    gnu_tool_not_gnu) m_cause="${2:-a tool} in Homebrew's directory does not say GNU in its --version text, and the release check would misread another tool's output"; m_fix="install the GNU tool with: brew install $(gnu_formula "${2:-}"), and make sure that no other program stands at that path, then run this installer again" ;;
    gnu_tool_unsafe) m_cause="a GNU tool that this installer is about to trust could be replaced by other users (${2:-it})"; m_fix="make it writable only by you and root (for example chmod o-w on the path named above, or reinstall it with: brew reinstall $(gnu_formula "${2%%:*}")), then run this installer again" ;;
    launchd_failed) m_cause="the backup agents could not be installed with launchd${2:+ ($2)}: the stack is running but the backups are NOT scheduled"; m_fix="read the message above (it comes from the launchd backup tool), $m_again" ;;
    *) return 1 ;;
  esac
  printf 'problem: %s\n' "$m_cause" >&2
  printf 'fix: %s\n' "$m_fix" >&2
}
# stop CODE ID ARG SENTENCE...: the catalogue's cause and fix for ID (ARG is an optional detail), then "install: SENTENCE" and the exit CODE (6e: every failure after the
# arguments uses it, so the code, the cause and the fix are decided in one place). The lines that scripts/probe-classes.sh takes out of this file VERBATIM keep a plain
# die call (the probe's stub knows only die): the code and id are set on the line before them.
stop() { die_code=$1; die_id=$2; die_arg=$3; shift 3; die "$@"; }
# the maintainer 6E-4: a PATH with an empty or a relative element is refused BEFORE anything runs (an empty element means the current directory). The variables that make a program load or read something the caller
# chose (loader, Python, OpenSSL and its TLS certificate locations SSL_CERT_FILE and SSL_CERT_DIR, shell startup, and the docker and compose variables that name another daemon, context, configuration or project file) are
# unset for the whole run. docker is found ONCE, by absolute path, and every later call (this file's and the joined includes') goes to that path, even if a step changes PATH.
case ${PATH:-} in ""|:*|*:|*::*|[!/]*|*:[!/]*) stop "$EX_USAGE" bad_path "" "PATH holds an empty or a relative element" ;; esac
unset LD_PRELOAD LD_LIBRARY_PATH LD_AUDIT DYLD_INSERT_LIBRARIES DYLD_LIBRARY_PATH DYLD_FRAMEWORK_PATH DYLD_FALLBACK_LIBRARY_PATH DYLD_FALLBACK_FRAMEWORK_PATH PYTHONPATH PYTHONHOME PYTHONSTARTUP BASH_ENV ENV CDPATH OPENSSL_CONF OPENSSL_MODULES OPENSSL_ENGINES SSL_CERT_FILE SSL_CERT_DIR GCONV_PATH CURL_CA_BUNDLE SSLKEYLOGFILE CURL_SSL_BACKEND QLOGDIR DOCKER_HOST DOCKER_CONTEXT DOCKER_CONFIG DOCKER_CERT_PATH DOCKER_TLS_VERIFY DOCKER_API_VERSION COMPOSE_FILE COMPOSE_PROJECT_NAME COMPOSE_PROFILES COMPOSE_ENV_FILES
# the maintainer O-2 (curl is started with -q, which shuts out its configuration file but not its environment): CURL_CA_BUNDLE (curl reads it as the --cacert value: the caller would choose what the release download trusts), SSLKEYLOGFILE (the file curl writes the session's TLS secrets to),
# QLOGDIR (the directory a curl built with HTTP/3 writes its logs to: this machine's curl has none, unset for the rule's sake) and CURL_SSL_BACKEND (the TLS backend of a curl built with more than one: measured no effect on this machine's curl, unset as a defence for another build)
# are unset for the whole run, with SSL_CERT_FILE and SSL_CERT_DIR in the list above. THE PROXY NAMES ARE NOT IN THIS LIST ON PURPOSE (the maintainer, ): only the release download runs without them (rel_fetch_noproxy), so that every later step keeps the caller's: docker pulls the database image of
# compose.yml through the operator's proxy (Docker Desktop's own proxy settings), and nobody decided to change that (the image is pinned by digest: a proxy cannot change its bytes). The release download uses no proxy and only the system trust store; what it brings is checked against the signed list afterwards, but it does not go through a proxy the caller chose.
# rel_fetch_noproxy runs rel_fetch in THIS shell with the eight names taken out and puts the caller's back afterwards, each one exactly as it was (set or not, empty or not): a subshell would hold a TERM or HUP until the fetch ended, and the Linux suite's IT-108 signal cases would fail (the same text, copied byte for byte from deploy/install.sh; the Mac's cell is IT-M24).
rel_fetch_noproxy() {
  rfn_set=""
  for rfn_n in http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY; do
    eval "if [ \"\${$rfn_n+x}\" = x ]; then rfn_v_$rfn_n=\$$rfn_n; rfn_set=\"\$rfn_set $rfn_n\"; fi"   # the names are the literals of the list above
  done
  unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY all_proxy ALL_PROXY no_proxy NO_PROXY
  rfn_rc=0; rel_fetch "$@" || rfn_rc=$?
  for rfn_n in $rfn_set; do eval "$rfn_n=\$rfn_v_$rfn_n; export $rfn_n"; done
  return "$rfn_rc"
}
SAFE_PATH=$PATH   # the PATH that was checked above: put back after every step of a joined lane (a lane may change it, and child processes such as db-roles.sh look podman up in PATH, not in this shell's functions)
DOCKER_BIN=""
pin_docker() {   # docker by absolute path, ONCE
  [ -z "$DOCKER_BIN" ] || return 0
  DOCKER_BIN=$(command -v docker 2>/dev/null) || DOCKER_BIN=""
  case $DOCKER_BIN in /*) docker() { "$DOCKER_BIN" "$@"; } ;; *) DOCKER_BIN="" ;; esac
}
pin_docker
# THE OWN DIRECTORY BY THE SHELL ALONE (Q17d, the maintainer's step 1b): no outside program runs before the included parts. here_dir is what dirname gives for $0: no slash is '.', the part before the last slash with the slashes at its end taken off ('x//y' is 'x', '/y' and '//y' are '/').
# cd and pwd are builtins; the supported Bash premise (compgen, cd, pwd) is the one of the exported-function removal above. The line that sets here keeps its start: the gate matrix replaces exactly that line.
case $0 in
  */*) here_dir=${0%/*}
       while case $here_dir in ?*/) true ;; *) false ;; esac; do here_dir=${here_dir%/}; done
       [ -n "$here_dir" ] || here_dir=/ ;;
  *) here_dir=. ;;
esac
here=$(CDPATH= cd -- "$here_dir" && pwd)
# Homebrew's GNU tools at TWO FIXED ABSOLUTE PATHS, never PATH (the maintainer (B) (c1)): assigned HERE, whole line, before the first include is sourced, so the environment cannot name them (a test lane include reassigns them).
MAC_GNU_DIRS='/opt/homebrew/bin /usr/local/bin'
# The Mac's own stat, the same way (the maintainer ): it looks at the GNU tools before they are trusted, so it is NOT one of the tools it looks at and is not named by the environment.
MAC_STAT='/usr/bin/stat'
# (the CTO; the maintainer ): the tools and places of the PREREQUISITE STEP (the include's prereq_step), the same way: FIXED ABSOLUTE PATHS, assigned HERE, whole lines, before the first include is sourced, so the environment cannot name them (a test lane include reassigns them).
MAC_SUDO='/usr/bin/sudo' MAC_HDIUTIL='/usr/bin/hdiutil' MAC_CODESIGN='/usr/bin/codesign' MAC_SPCTL='/usr/sbin/spctl' MAC_OPEN='/usr/bin/open' MAC_CURL='/usr/bin/curl' MAC_MKTEMP='/usr/bin/mktemp' MAC_SHASUM='/usr/bin/shasum' MAC_BASH='/bin/bash'
MAC_BREW_PREFIX='/opt/homebrew' MAC_BREW_BIN='/opt/homebrew/bin/brew' MAC_PY_BIN='/opt/homebrew/bin/python3' MAC_DOCKER_APP='/Applications/Docker.app' MAC_TTY='/dev/tty'
PQ_PROBE_PID="" PQ_PROBE_FILE="" PQ_OUTTXT="" PQ_ITEMS="" PQ_SHORT="" PQ_FORMULAE="" PQ_CHANGES="" PQ_PENDING="" PQ_CHANGES_SAID=0 PQ_FD_OPEN=0 PQ_TMP="" PQ_VOLDIR="" PQ_KEEP=0 PQ_ATTACHED=0 PQ_OTHER_ENGINE=0 PQ_ADMIN=0 PQ_SUDO_USED=0 pq_need_tools=0 pq_need_python=0 MAC_PYTHON="" SEAMS_ARMED=0 proof_done=0
# the files of the other install lanes: the Mac check-only prerequisite file and the SHARED fetch file, which is reused UNCHANGED (the release builder replaces each of these lines with the text of the file; the gate s5-deploy reads them in this exact form)
[ ! -f "$here/install-prereq.sh" ] || . "$here/install-prereq.sh"   # @include
[ ! -f "$here/install-fetch.sh" ] || . "$here/install-fetch.sh"   # @include

while [ $# -gt 0 ]; do
  case $1 in
    --project) [ $# -ge 2 ] || die "--project needs a value"; project=$2; shift 2 ;;
    --lead)    [ $# -ge 2 ] || die "--lead needs a value"; lead=$2; shift 2 ;;
    --home)    [ $# -ge 2 ] || die "--home needs a value"; home_dir=$2; shift 2 ;;
    --port)    [ $# -ge 2 ] || die "--port needs a value"; port=$2; shift 2 ;;
    --no-start) start=0; shift ;;
    --without-backups) without_backups=1; shift ;;   # the default since 0.2.2; kept so that an old command line still works
    --with-backups) without_backups=0; shift ;;   # argv only: schedules the two launch agents (scripts/launchd-backup), for a release whose backup tools work on a Mac (0.2.2 has none)
    --yes) CORTEX_YES=1; shift ;;
    --no-show-credentials) show_cred=0; shift ;;   # item C: the install summary does not show the credential (its file path is still printed)
    --check) check_only=1; shift ;;
    --release) [ $# -ge 2 ] || die "--release needs a value"; CORTEX_RELEASE=$2; release_given=1; shift 2 ;;
    --base-url) [ $# -ge 2 ] || die "--base-url needs a value"; CORTEX_BASE_URL=$2; base_given=1; shift 2 ;;
    --from) [ $# -ge 2 ] || die "--from needs a value"; CORTEX_FROM=$2; from_given=1; shift 2 ;;
    --reissue-token) reissue=1; shift ;;
    --installation-credential) [ $# -ge 2 ] || die "--installation-credential needs a value"; inst_cred_label=$2; inst_cred_given=1; shift 2 ;;
    --operator) [ $# -ge 2 ] || die "--operator needs a value"; inst_cred_operator=$2; inst_cred_op_given=1; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done
[ "$check_only" -eq 1 ] || { [ -n "$project" ] && [ -n "$lead" ]; } || die "--project and --lead are required (try --help)"
# (0.2.3 H4, the maintainer Q2; the design notes section 2) the installation credential option is checked BEFORE anything is read, made or started: the label is exactly kos or nuvo; the operator is 1 to 64 of
# letters, digits, _ and - (a caller claim: it is passed as given and never vouched for), by default the login name of the installing user when that is such a name; root is refused; --operator alone, and the
# option with --reissue-token, --check or --no-start, are refused. The alphabet is spelled out (a range follows the locale).
inst_cred_usage() { stop "$EX_USAGE" inst_cred_usage "$1" "the installation credential option is not valid: $1"; }
if [ "$inst_cred_given" = 1 ] || [ "$inst_cred_op_given" = 1 ]; then
  [ "$inst_cred_given" = 1 ] || inst_cred_usage '--operator is only for --installation-credential'
  case $inst_cred_label in kos|nuvo) ;; *) inst_cred_usage 'the label must be kos or nuvo' ;; esac
  { [ "$reissue" -eq 0 ] && [ "$check_only" -eq 0 ]; } || inst_cred_usage 'it cannot be combined with --reissue-token or --check'
  [ "$start" -eq 1 ] || inst_cred_usage 'it needs the stack to start: not with --no-start'
  [ "$(id -u 2>/dev/null)" != 0 ] || inst_cred_usage 'run as a normal user, not root'
  if [ "$inst_cred_op_given" != 1 ]; then inst_cred_operator=$(id -un 2>/dev/null) || inst_cred_operator=''; fi
  case $inst_cred_operator in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*) inst_cred_usage '--operator must be 1 to 64 letters, digits, _ or - (your login name is the default when it is such a name)' ;; esac
  [ "${#inst_cred_operator}" -le 64 ] || inst_cred_usage '--operator must be 1 to 64 letters, digits, _ or - (your login name is the default when it is such a name)'
fi
case $port in *[!0123456789]*|"") die "--port must be a number" ;; esac
case $port in 8501|5499|5500|8765|8766) die "port $port belongs to the live v1 stack" ;; esac
case $home_dir in /*) ;; *) die "--home must be an absolute path" ;; esac
# The home is written into launchd agents (the backup tool's templates) and passed through sed: letters, digits and. _ / - only. A space, | & \ % $ or a quote or a newline would
# change an agent or the substitution. The class is spelled out (a range follows the locale).
case $home_dir in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]*) die "--home may contain only letters, digits and . _ / - (it is written into launchd agents)" ;; esac
# No empty component (a double slash, a trailing slash, the root alone) and no.. component (the maintainer 5q; the engine's render of the same units uses the same rule).
case $home_dir in */|*//*|*/..|*/../*) die "--home may not hold an empty or a .. component (a double slash, a trailing slash or a ..)" ;; esac
# A worker or project name: the data pack's rule ^[a-z][a-z0-9-]{0,31}$ (hyphen, no underscore). $lead is used in a path.
valid_name() { case $1 in ""|[!abcdefghijklmnopqrstuvwxyz]*|*[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;; esac; [ "${#1}" -le 32 ]; }
[ "$check_only" -eq 1 ] || valid_name "$project" || stop "$EX_USAGE" bad_name project "--project must start with a small letter, then only small letters, digits and hyphens, 32 characters at most; use such a name"
[ "$check_only" -eq 1 ] || valid_name "$lead" || stop "$EX_USAGE" bad_name lead "--lead must start with a small letter, then only small letters, digits and hyphens, 32 characters at most; use such a name"
# valid_semver is the engine's parse_version: strict SemVer 2.0 WITHOUT build metadata, at most 64 bytes, not ending in.part; MAJOR.MINOR.PATCH with no leading zero
# (up to 19 digits: the engine allows u64), then an optional -PRERELEASE of dot-separated identifiers (letters, digits, hyphen; none empty; a numeric one has no leading
# zero). The alphabets are spelled out (a range follows the locale). 0 for a version, else 1.
valid_semver() {
  vs=$1
  [ "${#vs}" -le 64 ] || return 1
  case $vs in ""|*.part|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-]*) return 1 ;; esac
  vs_core=${vs%%-*}; vs_pre=""
  if [ "$vs_core" != "$vs" ]; then vs_pre=${vs#*-}; [ -n "$vs_pre" ] || return 1; fi
  case $vs_core in .*|*.|*..*) return 1 ;; esac
  vs_ifs=$IFS; IFS=.; set -- $vs_core; IFS=$vs_ifs
  [ "$#" -eq 3 ] || return 1
  for vs_n in "$1" "$2" "$3"; do
    case $vs_n in *[!0123456789]*|0?*) return 1 ;; esac   # (no empty field gets here: the dot checks above refuse it)
    [ "${#vs_n}" -le 19 ] || return 1
  done
  if [ -n "$vs_pre" ]; then
    case $vs_pre in .*|*.|*..*) return 1 ;; esac
    IFS=.; set -- $vs_pre; IFS=$vs_ifs
    for vs_n in "$@"; do
      case $vs_n in *[!0123456789]*|0) ;; 0*) return 1 ;; esac
    done
  fi
  return 0
}
# the arguments of the install lanes: validated here, before anything is looked at or started (the class lines spell the alphabets out: a range follows the locale)
if [ "$release_given" -eq 1 ]; then
  # the engine's rule and no looser one (the maintainer P-2): the value goes into file names, argv and labels, and `<v>.part` is the engine's staging name
  valid_semver "$CORTEX_RELEASE" || die "--release must be a SemVer such as 0.2.1 or 0.2.1-rc.2"
fi
if [ "$base_given" -eq 1 ]; then
  case $CORTEX_BASE_URL in https://?*) ;; *) die "--base-url must start with https:// (plain http is refused)" ;; esac
  case $CORTEX_BASE_URL in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._~:/%@+-]*) die "--base-url may contain only letters, digits and . _ ~ : / % @ + - (no space, query or quote)" ;; esac
fi
# the maintainer's rel_fetch reads FETCH_BASE_URL, this file holds CORTEX_BASE_URL (the maintainer's G12 inventory, the maintainer ): ONE place sets the one from the other, ALWAYS (empty when no
# --base-url was given), so an inherited FETCH_BASE_URL can never turn the online channel on without the checks above.
FETCH_BASE_URL=$CORTEX_BASE_URL
if [ "$from_given" -eq 1 ]; then
  case $CORTEX_FROM in /*) ;; *) die "--from must be an absolute path" ;; esac
  case $CORTEX_FROM in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]*) die "--from may contain only letters, digits and . _ / -" ;; esac
  case $CORTEX_FROM in */|*//*|*/..|*/../*) die "--from may not hold an empty or a .. component" ;; esac
fi
# HOME is read by the units and by the machine look: absolute, checked HERE so that a bad one stops everything before anything is looked at or started (6e, G7: no half-install)
case ${HOME:-} in /*) ;; *) die "HOME must be an absolute path (the agents go to \$HOME/Library/LaunchAgents)" ;; esac
# ---- the compose vectors and the GNU tool seams -------------------------------------------------------------------------------------------------------
# The ONE way this file runs compose: docker compose with BOTH files, the base first (the Docker Desktop override is merged over it). Every call goes through here (IT-M05).
compose_run() { docker compose -f "$rel_dir/compose.yml" -f "$rel_dir/docker/compose.docker.yml" "$@"; }
# THE SEAMS (the maintainer (B) (c1), the maintainer ): the shared fetch file calls its tools through rel_tool_* functions at fixed absolute paths of a Linux machine and passes them GNU-only options (find -printf,
# stat -c, ln -s -T, mv -T, sha256sum, the output of tar --numeric-owner -tvzf). They are redefined HERE, after the fetch file is sourced and only after the GNU tools proved themselves: the six GNU tools of
# Homebrew (coreutils, findutils, gnu-tar) at the two fixed directories of MAC_GNU_DIRS, the six plain tools of macOS in /bin (not /usr/bin: macOS keeps cat, cp, mkdir, rm, rmdir and chmod there), and
# docker for podman. A tool that is missing, or that does not say GNU in its --version text, is a REFUSAL naming it and the brew command (exit 3) BEFORE anything is fetched or unpacked: a BSD tool
# behind a GNU-option seam must never run silently. The environment cannot name a directory or a tool (the paths are assigned above, and the variables below are always assigned by the check).
# NOT PROVEN from here (ASK-A-MAC, NOT RUN until M-6): the g-tools at those paths, their behaviour, and the paths of /bin.
MAC_GNU_TOOLS="gsha256sum gfind gstat gtar gmv gln"
mg_sha="" mg_find="" mg_stat="" mg_tar="" mg_mv="" mg_ln=""
gnu_find_tool() {   # gnu_find_tool NAME: gt_path is the FIRST directory of MAC_GNU_DIRS that holds NAME as an executable file (1 when none does)
  gt_path=""
  for gt_d in $MAC_GNU_DIRS; do
    if [ -f "$gt_d/$1" ] && [ -x "$gt_d/$1" ]; then gt_path="$gt_d/$1"; return 0; fi
  done
  return 1
}
# gnu_resolve PATH: the real file behind symbolic links (Homebrew's bin entries link into the Cellar; BSD readlink has no -f): at most 20 links, a relative target is taken from the link's own directory
gnu_resolve() {
  gr_p=$1; gr_n=0
  while [ -L "$gr_p" ]; do
    gr_n=$((gr_n + 1)); [ "$gr_n" -le 20 ] || return 1
    gr_t=$(/usr/bin/readlink "$gr_p") || return 1
    case $gr_t in /*) gr_p=$gr_t ;; *) gr_p="${gr_p%/*}/$gr_t" ;; esac
  done
  printf '%s\n' "$gr_p"
}
# gnu_trust_ok TOOL PATH (the maintainer, the maintainer ): the directory named in MAC_GNU_DIRS, the RESOLVED real file and its physical directory must not be replaceable by others: refused when WORLD-WRITABLE or owned by a user who is neither
# root nor the invoker. GROUP-writable (Homebrew's normal state for the admin group) is NOT refused: a weaker trust root than /usr/bin, named in the packet (ASK-A-MAC, NOT RUN). The Mac's own stat does the looking (MAC_STAT, BSD format
# '%u %Lp'), never the GNU seam; a path that cannot be inspected is a refusal. The tool is not run before it has passed.
gnu_trust_ok() {
  gtu_t=$1; gtu_f=$2
  gtu_me=$(id -u) || stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: the invoking user could not be read" "the GNU tool $gtu_t is not trusted"
  gtu_real=$(gnu_resolve "$gtu_f") || stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: $gtu_f could not be resolved (a link loop, or more than 20 links)" "the GNU tool $gtu_t is not trusted"
  gtu_rd=$(CDPATH= cd -P -- "${gtu_real%/*}/" 2>/dev/null && pwd -P) || stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: the directory of $gtu_real could not be read" "the GNU tool $gtu_t is not trusted"
  for gtu_p in "${gtu_f%/*}" "$gtu_real" "$gtu_rd"; do
    gtu_s=$("$MAC_STAT" -f '%u %Lp' -- "$gtu_p" 2>/dev/null) || stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: $gtu_p could not be inspected" "the GNU tool $gtu_t is not trusted"
    gtu_u=${gtu_s%% *}; gtu_m=${gtu_s#* }
    case $gtu_u in ""|*[!0123456789]*) stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: the owner of $gtu_p could not be read" "the GNU tool $gtu_t is not trusted" ;; esac
    case $gtu_m in ""|*[!01234567]*) stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: the mode of $gtu_p could not be read" "the GNU tool $gtu_t is not trusted" ;; esac
    { [ "$gtu_u" = 0 ] || [ "$gtu_u" = "$gtu_me" ]; } || stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: $gtu_p is owned by user $gtu_u, who is neither root nor you" "the GNU tool $gtu_t is not trusted"
    gtu_m=000$gtu_m; gtu_m=${gtu_m#"${gtu_m%???}"}
    case ${gtu_m#??} in 2|3|6|7) stop "$EX_PREREQ" gnu_tool_unsafe "$gtu_t: $gtu_p is writable by everyone" "the GNU tool $gtu_t is not trusted" ;; esac
  done
}
gnu_seams_arm() {
  for gs_t in $MAC_GNU_TOOLS; do
    gnu_find_tool "$gs_t" || stop "$EX_PREREQ" gnu_tool_missing "$gs_t" "the GNU tool $gs_t is not in $MAC_GNU_DIRS"
    gnu_trust_ok "$gs_t" "$gt_path"
    gs_v=$("$gt_path" --version 2>/dev/null | sed -n 1p) || gs_v=""
    case $gs_v in *GNU*) ;; *) stop "$EX_PREREQ" gnu_tool_not_gnu "$gs_t" "$gt_path does not say GNU in its --version text" ;; esac
    case $gs_t in gsha256sum) mg_sha=$gt_path ;; gfind) mg_find=$gt_path ;; gstat) mg_stat=$gt_path ;; gtar) mg_tar=$gt_path ;; gmv) mg_mv=$gt_path ;; gln) mg_ln=$gt_path ;; esac
  done
  rel_tool_sha256sum() { "$mg_sha" "$@"; }
  rel_tool_find() { "$mg_find" "$@"; }
  rel_tool_stat() { "$mg_stat" "$@"; }
  rel_tool_tar() { [ -z "${TAR_OPTIONS+x}" ] || return 1; "$mg_tar" "$@"; }
  rel_tool_mv() { "$mg_mv" "$@"; }
  rel_tool_ln() { "$mg_ln" "$@"; }
  rel_tool_cat() { /bin/cat "$@"; }
  rel_tool_cp() { /bin/cp "$@"; }
  rel_tool_mkdir() { /bin/mkdir "$@"; }
  rel_tool_rm() { /bin/rm "$@"; }
  rel_tool_rmdir() { /bin/rmdir "$@"; }
  rel_tool_chmod() { /bin/chmod "$@"; }
  rel_tool_podman() { [ -z "${DOCKER_HOST+x}${DOCKER_CONTEXT+x}${DOCKER_CONFIG+x}${DOCKER_CERT_PATH+x}${DOCKER_TLS_VERIFY+x}${DOCKER_API_VERSION+x}" ] || return 1; [ -n "$DOCKER_BIN" ] || return 1; "$DOCKER_BIN" "$@"; }
}
# py_usable: python3 is used only when it is a real one: on a Mac without the Command Line Tools /usr/bin/python3 is a stub that opens an install dialog; and (the maintainer ) a python3 on PATH is used only when it RUNS and says Python 3: a broken executable or a Python 2 named python3 is not usable (it would suppress the Python install and fail later)
py_usable() {
  pu_p=$(command -v python3 2>/dev/null) || return 1
  [ -n "$pu_p" ] || return 1
  if [ "$pu_p" = /usr/bin/python3 ] && [ "$(uname -s)" = Darwin ] && ! xcode-select -p >/dev/null 2>&1; then return 1; fi
  py_runs "$pu_p"
}
# py_runs FILE (the maintainer -MIKE-08): FILE RUNS with --version, ends with status 0 (the version command's OWN status: it is captured before anything is piped) and its first line says 'Python 3.'
py_runs() {
  pr_v=$("$1" --version 2>&1) || return 1
  pr_v=$(printf '%s\n' "$pr_v" | sed -n 1p)
  case $pr_v in "Python 3."*) return 0 ;; esac
  return 1
}
# py_pick (): the python3 the release check uses: Homebrew's at the FIXED path first (trusted like the GNU tools, and it must say Python 3), then a real python3 on PATH (never Apple's stub). MAC_PYTHON is an absolute path.
py_pick() {
  MAC_PYTHON=""
  if [ -f "$MAC_PY_BIN" ] && [ -x "$MAC_PY_BIN" ]; then
    gnu_trust_ok python3 "$MAC_PY_BIN"
    if py_runs "$MAC_PY_BIN"; then MAC_PYTHON=$MAC_PY_BIN; return 0; fi
  fi
  if py_usable; then MAC_PYTHON=$(command -v python3); return 0; fi
  return 1
}
# mode_of PATH: the permission bits of PATH as three octal digits (such as 700), read from ls -ld (the same on Linux and on macOS: no stat, whose options differ); 1 for a path that cannot be read and for a special bit
mode_of() {
  mo_l=$(LC_ALL=C ls -ld -- "$1" 2>/dev/null) || return 1
  mo_s=${mo_l%% *}; mo_t=${mo_s#?}; mo_n=""
  for mo_i in 1 2 3; do
    mo_x=$(printf '%.3s' "$mo_t"); mo_t=${mo_t#???}
    case $mo_x in ---) mo_d=0 ;; --x) mo_d=1 ;; -w-) mo_d=2 ;; -wx) mo_d=3 ;; r--) mo_d=4 ;; r-x) mo_d=5 ;; rw-) mo_d=6 ;; rwx) mo_d=7 ;; *) return 1 ;; esac
    mo_n=$mo_n$mo_d
  done
  printf '%s\n' "$mo_n"
}
valid_secs() { case $1 in ""|*[!0123456789]*|0?*) return 1 ;; esac; [ "${#1}" -le 5 ]; }
{ valid_secs "${CORTEX_DOCKER_PROBE:-15}" && [ "${CORTEX_DOCKER_PROBE:-15}" != 0 ]; } || stop "$EX_USAGE" bad_number CORTEX_DOCKER_PROBE "CORTEX_DOCKER_PROBE must be a whole number of seconds from 1 to 99999"
# pq_bounded SECONDS COMMAND [ARG...] (the maintainer -MIKE-04): the command runs for at most SECONDS (a whole number, at least 1) with its output thrown away: 0 = it ended with status 0 in time, 1 = it ended with another status, 124 = it did not end in time and was
# stopped: TERM, then KILL, to that ONE process id only (never by name or pattern). COMMAND is an external program by its absolute path (a shell function would be a subshell, and the program inside it would survive the kill). The clock is the wall clock.
pq_bounded() { pb_s0=$1; shift; pq_bounded_to /dev/null "$pb_s0" "$@"; }
# pq_bounded_to OUTFILE SECONDS COMMAND [ARG...]: the same, with the command's standard output written to OUTFILE (its errors are thrown away). The probe's process id is held in PQ_PROBE_PID while it runs, so that the EXIT handler ends it by its own id when the installer itself is interrupted (the maintainer -MIKE-06); the grace after TERM is one second, so a bound of S seconds ends within S + 1 + 1 (a probe is never bounded below one second) whole seconds
pq_bounded_to() {
  pb_o=$1; pb_s=$2; shift 2
  "$@" > "$pb_o" 2>/dev/null &
  pb_p=$!
  PQ_PROBE_PID=$pb_p
  pb_t0=$(date +%s) || pb_t0=0
  while kill -0 "$pb_p" 2>/dev/null; do
    pb_n=$(date +%s) || pb_n=$pb_t0
    if [ $((pb_n - pb_t0)) -ge "$pb_s" ]; then
      kill -TERM "$pb_p" 2>/dev/null || :
      sleep 1
      kill -KILL "$pb_p" 2>/dev/null || :
      wait "$pb_p" 2>/dev/null || :
      PQ_PROBE_PID=""
      return 124
    fi
    sleep 0.2 2>/dev/null || sleep 1   # a fifth of a second where sleep takes a fraction (macOS and GNU do), a second where it does not
  done
  pb_rc=0; wait "$pb_p" || pb_rc=$?
  PQ_PROBE_PID=""
  [ "$pb_rc" -eq 0 ]
}
# pq_inspect FORMAT NAME (the maintainer -MIKE-16): docker inspect of NAME, BOUNDED by CORTEX_DOCKER_PROBE seconds and ended by its own process id (the answer is in PQ_OUTTXT; the status is that of pq_out: 0, 1, 124); a stalled inspect is an unknown state, never a hang
pq_inspect() { [ -n "$DOCKER_BIN" ] || pin_docker; [ -n "$DOCKER_BIN" ] || return 1; pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" inspect --format "$1" "$2"; }
# pq_out SECONDS COMMAND [ARG...]: the command's standard output, BOUNDED, in PQ_OUTTXT (a variable, not a command substitution: the probe's process id must stay known to this shell); the status is that of pq_bounded_to (0, 1, 124)
pq_out() {
  po_s=$1; shift
  PQ_OUTTXT=""
  PQ_PROBE_FILE=$("$MAC_MKTEMP" "${TMPDIR:-/tmp}/cortex-probe.XXXXXXXX") || return 1
  po_rc=0; pq_bounded_to "$PQ_PROBE_FILE" "$po_s" "$@" || po_rc=$?
  PQ_OUTTXT=$(cat "$PQ_PROBE_FILE" 2>/dev/null) || PQ_OUTTXT=""
  rm -f -- "$PQ_PROBE_FILE" 2>/dev/null || :
  PQ_PROBE_FILE=""
  return "$po_rc"
}
# pq_probe_kill: the exit handler ends a probe that is still running (by its OWN process id, TERM then KILL) and removes its answer file
pq_probe_kill() {
  if [ -n "$PQ_PROBE_PID" ] && kill -0 "$PQ_PROBE_PID" 2>/dev/null; then
    kill -TERM "$PQ_PROBE_PID" 2>/dev/null || :
    sleep 1
    kill -KILL "$PQ_PROBE_PID" 2>/dev/null || :
  fi
  PQ_PROBE_PID=""
  if [ -n "$PQ_PROBE_FILE" ]; then rm -f -- "$PQ_PROBE_FILE" 2>/dev/null || :; PQ_PROBE_FILE=""; fi
}
# --check is the machine look (the prerequisite file's machine_look) and the check of the GNU tools: it changes nothing and returns its status
if [ "$check_only" -eq 1 ]; then
  # (the maintainer -MIKE-06) the traps of a normal run are armed further down: --check has its own, BEFORE its first bounded probe, so a HUP, INT or TERM while a probe hangs ends that probe by its own id and removes its answer file
  check_exit() {
    pq_probe_kill || :   # the probe it was waiting for is ended (TERM, a second, KILL) and its answer file removed, a second signal during that only RECORDED
    if [ "$ce_st" -ne 0 ]; then trap "exit $ce_st" HUP INT TERM; else trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; fi   # (the maintainer, the tail) re-armed BEFORE the final status is read
    [ "$ce_st" -ne 0 ] || [ "${EH_SIG:-0}" -eq 0 ] || ce_st=$EH_SIG
    exit "$ce_st"
  }
  trap 'ce_st=$? EH_ON=1; check_exit' EXIT   # (the maintainer ) the mark is the FIRST simple command of the action
  trap 'eh_main_sig 129' HUP
  trap 'eh_main_sig 130' INT
  trap 'eh_main_sig 143' TERM
  command -v machine_look >/dev/null 2>&1 || die "--check is not available in this build (the machine look is not part of it)"
  if command -v prereq_look >/dev/null 2>&1; then
    pq_need_tools=1; pq_need_python=0; if command -v verify_release_dir >/dev/null 2>&1; then pq_need_python=1; fi; prereq_look
    if command -v prereq_home_shared >/dev/null 2>&1; then prereq_home_shared; fi   # the home is refused first, as before (exit 2)...
    if command -v prereq_engine_check >/dev/null 2>&1; then prereq_engine_check; fi   #... then another Docker engine, BEFORE any plan is printed (the maintainer -MIKE-11)
    if [ -n "$PQ_ITEMS" ]; then prereq_plan_print "install: --check changes nothing. Run without --check and this installer would change this Mac as follows (it asks first):"; fi
  fi
  machine_look   # bare (the maintainer 6E3-1): errexit stays on inside it; its status ends the shell as it is
  gnu_seams_arm
  EH_ON=1; exit 0
fi

# Bounded waiting: a fresh start may need to build; a reissue only needs a stack that is already up.
if [ "$reissue" -eq 1 ]; then wait_max=${CORTEX_INSTALL_WAIT:-30}; else wait_max=${CORTEX_INSTALL_WAIT:-180}; fi
poll=${CORTEX_INSTALL_POLL:-5}
# Both reach shell arithmetic, and bash runs a command substitution that sits inside an arithmetic operand (a value such as HOME[$(...)]): each is a plain whole number or the
# install stops here, before anything is looked at or started (the maintainer, the maintainer's G12 inventory). Digits only, no leading zero (octal), at most 5 digits; a poll of 0 would never end.
valid_secs "$wait_max" || stop "$EX_USAGE" bad_number CORTEX_INSTALL_WAIT "CORTEX_INSTALL_WAIT must be a whole number of seconds from 0 to 99999"
{ valid_secs "$poll" && [ "$poll" != 0 ]; } || stop "$EX_USAGE" bad_number CORTEX_INSTALL_POLL "CORTEX_INSTALL_POLL must be a whole number of seconds from 1 to 99999"

wait_healthy() {   # wait_healthy <container>...: (the maintainer -MIKE-16) the wait is measured on the WALL CLOCK (wait_max seconds, plus at most one probe bound), every inspect is bounded by CORTEX_DOCKER_PROBE and ended by its own process id: a stalled inspect is an unknown state
  wh_t0=$(date +%s) || wh_t0=0
  while :; do
    bad=""
    for c in "$@"; do
      if pq_inspect '{{.State.Health.Status}}' "$c"; then st=$PQ_OUTTXT; else st=missing; fi
      [ "$st" = "healthy" ] || bad="$bad $c=$st"
    done
    [ -z "$bad" ] && return 0
    wh_e=$(( $(date +%s) - wh_t0 ))
    [ "$wh_e" -lt "$wait_max" ] || stop "$EX_START" not_healthy "$bad" "not healthy after $wait_max s:$bad (see: docker logs cv2-s5-server)"
    wh_s=$poll; [ "$wh_s" -le $((wait_max - wh_e)) ] || wh_s=$((wait_max - wh_e))
    sleep "$wh_s"
  done
}

# the path of the token INSIDE the Linux container (docker exec runs there, not on the Mac)
token_in_container=/run/cortex/bootstrap.token   # portable: ok the path is inside the Linux container that docker exec enters, not on this Mac
# bootstrap_call: a first run CREATES the project and its lead; a reissue must not, so it passes the server's refuse-if-missing
# flag. Two literal command lines, on purpose: nothing a caller sets can change the flag, and there is no fallback to the
# creating form if the server does not know it. The server's own stderr line is left to reach the terminal.
bootstrap_call() {
  if [ "$reissue" -eq 1 ]; then
    docker exec cv2-s5-server /usr/local/bin/cortex-server bootstrap --project "$project" --lead "$lead" --token-file "$token_in_container" --require-existing
  else
    docker exec cv2-s5-server /usr/local/bin/cortex-server bootstrap --project "$project" --lead "$lead" --token-file "$token_in_container"
  fi
}

# token_copy_drop: remove the temporary copy of the token in the server container (its tmpfs). A removal that FAILS is a WARNING that names it, never silent (the maintainer ): the copy lasts only as long as the container.
token_copy_drop() {
  token_copy_rm || warn "the temporary copy of the token in the server container could not be removed (it lives only as long as the container)"
  MINT_CTR=0
}
# token_copy_rm: the quiet removal, run in a SYNCHRONOUS SUBSHELL with the install traps cleared there (the maintainer, the maintainer ): a signal that arrives while it runs is handled by the PARENT after it returns, with the parent's REAL stdout (the recovery pair), not the /dev/null of this command; the subshell opens no new descriptor of the parent's
token_copy_rm() { ( trap - EXIT HUP INT TERM; docker exec cv2-s5-server rm -f "$token_in_container" >/dev/null 2>&1 ); }
# mint_cleanup (the maintainer item 4, the maintainer ): what THIS run owns of a mint is removed on EVERY end, a trapped signal included, BEFORE the reservation is released: its stage file (never a file of another run), and the copy of the token in the container, which the server may have made already (bounded, ended by its own process id)
mint_cleanup() {
  if [ -n "${MINT_PART:-}" ]; then
    mcl_p=$MINT_PART; MINT_PART=""
    { [ -f "$mcl_p" ] && [ ! -L "$mcl_p" ] && [ -O "$mcl_p" ]; } && { rm -f -- "$mcl_p" 2>/dev/null || warn "a leftover copy of the token could not be removed: it is in your install home, named like the token file with .part.$$ added to its name; remove ONLY that file, by hand, after checking that no installer is running"; }
  fi
  if [ "${MINT_CTR:-0}" -eq 1 ]; then MINT_CTR=0; { [ -n "${DOCKER_BIN:-}" ] && pq_bounded 10 "$DOCKER_BIN" exec cv2-s5-server rm -f "$token_in_container" >/dev/null 2>&1; } || warn "the temporary copy of the token in the server container could not be removed (it lives only as long as the container)" || :; fi   # (the maintainer, the maintainer ) never silent (the maintainer ): a failed or stalled removal of the copy inside the exit handler is reported, in the words token_copy_drop uses; no value, no path
}
# acct_dirsvc NAME: the home of the account NAME as the directory service gives it (the shell's own ~NAME expansion, which asks getpwnam); NAME is checked by the caller. ONE line: the cells' seam (only a PRIVATE test copy of this file has it replaced; cell IT-M78 reads the shipped line)
acct_dirsvc() { eval "printf '%s' ~$1"; }
# acct_home (the maintainer ): the ACCOUNT's home directory as the directory service gives it, never $HOME
acct_home() {
  ah_u=$(id -un 2>/dev/null) || ah_u=""
  case $ah_u in ""|*[!A-Za-z0-9._-]*) return 1 ;; esac
  ah=$(acct_dirsvc "$ah_u") || return 1
  case $ah in /*) ;; *) return 1 ;; esac
  { [ -d "$ah" ] && [ ! -L "$ah" ] && [ -O "$ah" ]; } || return 1
  printf '%s' "$ah"
}
# mint_reserve / mint_release (the maintainer, ): ONE mint at a time per USER ACCOUNT (the container, and the token path inside it, belong to the account, not to an install home or a lead). A directory made atomically (mkdir fails when it exists) at a FIXED place of the account (<account home>/.cortex-mint.reservation), mode 0700, with a record (process id, start time, host and the install home it serves; no secret), BEFORE any bootstrap or mint, held until AFTER the credential section and its pair (item 9), released on every end by the exit handler AFTER the owned cleanups. A contender stops BEFORE any bootstrap (one problem, one fix, no token path); a STALE one (its owner killed) is never deleted and never stolen: it fails closed naming the DIRECTORY and showing its record
mint_reserve() {
  MINT_REACHED=1
  mr_h=$(acct_home) || stop "$EX_WORKER" mint_place "" "the account's home directory could not be found or is not yours"
  mr_d="$mr_h/.cortex-mint.reservation"
  MINT_RES=$mr_d   # claimed BEFORE the mkdir: a signal handled between the mkdir and a later assignment can still release it (identity-checked by its record); cleared at once when the mkdir is refused
  if mkdir -m 700 "$mr_d" 2>/dev/null; then
    { printf 'pid=%s\n' "$$"; printf 'started=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; printf 'host=%s\n' "$(uname -n 2>/dev/null || echo unknown)"; printf 'home=%s\n' "$home_dir"; } > "$mr_d/owner" 2>/dev/null || :
    chmod 600 "$mr_d/owner" 2>/dev/null || :
    return 0
  fi
  MINT_RES=""
  mr_r=""; [ ! -f "$mr_d/owner" ] || mr_r=$(tr '\n' ' ' < "$mr_d/owner" 2>/dev/null) || mr_r=""
  stop "$EX_WORKER" mint_reserved "$mr_d${mr_r:+ ($mr_r)}" "another install or token reissue of this account is running"
}
mint_release() {
  [ -n "${MINT_RES:-}" ] || return 0
  mrl_d=$MINT_RES
  { [ -d "$mrl_d" ] && [ ! -L "$mrl_d" ] && [ -O "$mrl_d" ]; } || { MINT_RES=""; return 0; }
  # identity: a reservation that holds a record of ANOTHER process is not ours (a contender whose mkdir was refused never removes it)
  if [ -f "$mrl_d/owner" ]; then mrl_p=$(sed -n 's/^pid=//p' "$mrl_d/owner" 2>/dev/null | sed -n 1p); [ "$mrl_p" = "$$" ] || { MINT_RES=""; return 0; }; fi
  # released by an atomic RENAME (the record is kept until the name is free): a removal that fails afterwards leaves a name that blocks nobody, never a reservation without its record
  if mv -- "$mrl_d" "$mrl_d.released.$$" 2>/dev/null; then
    MINT_RES=""
    rm -f -- "$mrl_d.released.$$/owner" 2>/dev/null || :
    rmdir -- "$mrl_d.released.$$" 2>/dev/null || warn "a leftover directory of the mint reservation could not be removed: it is named $mrl_d.released.$$ (not a token file); remove it by hand"
  else
    MINT_RES=""
    warn "the mint reservation $mrl_d could not be released: remove that directory by hand once no installer is running"
  fi
}
# mint_token <dest>: reserve, run bootstrap in the server, copy the token from its tmpfs into a stage (0600, unique per run, owned), publish by the no-replace link. The reservation is NOT released here (the maintainer item 9): it is held until the pair is printed
mint_token() {
  dest=$1
  mint_reserve
  { [ ! -e "$dest" ] && [ ! -L "$dest" ]; } || stop "$EX_WORKER" token_exists "" "a sign-in file of this name already exists"   # the destination is re-checked AFTER the reservation is held (no token path in the message)
  part="$dest.part.$$"
  MINT_PART=$part   # tracked BEFORE it is made (every end of the run removes it, never a file of another run)
  ( umask 077; set -C; : > "$part" ) 2>/dev/null || { MINT_PART=""; stop "$EX_WORKER" cannot_write "$home_dir" "the stage file of the new token could not be made"; }
  token_copy_rm || true   # the PRE-CLEAN of a stale copy from a crashed run, masked ON PURPOSE (the maintainer ): rm -f of nothing is success, and a container that cannot be reached fails the bootstrap call next with its own cause
  MINT_CTR=1; MINT_RAN=1   # the server may now make its copy and replace the old token: a stop from here says so in words
  reason=""
  if ! bootstrap_call; then
    reason="bootstrap failed"
  elif ! ( trap - EXIT HUP INT TERM; docker exec cv2-s5-server cat "$token_in_container" ) > "$part"; then
    reason="the token copy failed"
  elif [ ! -s "$part" ]; then
    reason="the token copy was empty"
  fi
  if [ -n "$reason" ]; then
    token_copy_drop   # the maintainer: FIRST, so a partial file that cannot be removed (the token_left stop just below) no longer leaves the container copy behind
    rm -f "$part" || stop "$EX_WORKER" token_left "$part" "$reason; the partial file $part could not be removed (remove it by hand)"   # the maintainer I6E-SAM01: a failing removal ends in exit 7 with its cause and a fix that NAMES the leftover
    MINT_PART=""
    stop "$EX_WORKER" token_failed "$reason" "$reason; no token file was written"
  fi
  chmod 600 "$part" || { token_copy_drop; rm -f "$part" || stop "$EX_WORKER" token_left "$part" "the token file could not be made private; the partial file $part could not be removed (remove it by hand)"; MINT_PART=""; stop "$EX_WORKER" token_failed "the file could not be made private" "the token file could not be made private; no token file was written"; }
  # (the maintainer, item 3) the IDENTITY of what is about to be published is captured BEFORE the link and must be there; the destination is then CLAIMED, and published by the atomic NO-REPLACE hard link (it fails when the name exists: a file of another run is never replaced)
  SUM_TOKEN_INODE=$(ls -di -- "$part" 2>/dev/null | cut -d' ' -f1) || SUM_TOKEN_INODE=""
  [ -n "$SUM_TOKEN_INODE" ] || { token_copy_drop; rm -f "$part" 2>/dev/null || :; MINT_PART=""; stop "$EX_WORKER" token_failed "the identity of the new file could not be read" "the token file could not be published; no token file was written"; }
  SUM_TOKEN_PATH=$dest; SUM_PUBLISHED=1
  if ln "$part" "$dest" 2>/dev/null && [ "$(ls -di -- "$dest" 2>/dev/null | cut -d' ' -f1)" = "$SUM_TOKEN_INODE" ]; then
    :
  else
    SUM_PUBLISHED=0; SUM_TOKEN_PATH=""; SUM_TOKEN_INODE=""
    token_copy_drop; rm -f "$part" || stop "$EX_WORKER" token_left "$part" "a sign-in file of this name appeared while it was being made, and the partial file $part could not be removed (remove it by hand)"
    MINT_PART=""
    stop "$EX_WORKER" token_exists "" "a sign-in file of this name appeared while it was being made; nothing was replaced"
  fi
  # the server's copy is removed whatever comes next (a failing removal is a WARNING: it lives only as long as the container); then the stage name: a failing removal after a PUBLICATION is the stop of the maintainer (its own cause, its own exit, the ONE pair, nothing retried or deleted silently)
  token_copy_drop
  if rm -f -- "$part" 2>/dev/null; then MINT_PART=""; else MINT_PART=""; stop "$EX_STAGE" stage_left "$$" "the token file was published; a leftover copy of the token is still on disk"; fi
}

# ---- (0.2.3 H4, the maintainer and; the design notes; the Linux installer's twin) the INSTALLATION CREDENTIAL: ONE minting path, the lead token's machinery with a second name. The server core (cortex-server install-credential) writes the value ONLY to a file
# inside the container; this file copies it out into a private stage (0600 from the first byte), publishes it as <home>/installation.<label>.token by the no-replace link, removes the container copy and tests it with ONE audited probe. The core's own output is
# never printed (only a NAME from the contract's closed list reaches the terminal), and every bearer request is behind sum_port_ours (both containers running healthy, the port ours). ----
inst_cred_ctr_rm() {   # the temporary copy in the container, by its EXACT name (no glob, no follow: rm removes a link itself), in a SYNCHRONOUS SUBSHELL with the install traps cleared there: a signal that arrives meanwhile is handled by the PARENT after it returns
  ( trap - EXIT HUP INT TERM; docker exec cv2-s5-server rm -f "/run/cortex/installation.$inst_cred_label.token" >/dev/null 2>&1 )   # portable: ok the /run path is inside the Linux server container entered by docker exec
}
inst_cred_copy_drop() {   # (0.2.3 H4 rework 13, the maintainer, the Linux installer's twin) 0 = the copy is gone; 1 = its removal FAILED: inst_cred_copy_done stays 0 (the exit handler tries once more) and the caller decides: the success path stops with a typed failure, a path that is stopping already goes on to its own stop; the warning is said once per mint
  if inst_cred_ctr_rm; then
    inst_cred_copy_done=1
    return 0
  fi
  if [ "$inst_cred_copy_warned" != 1 ]; then
    inst_cred_copy_warned=1
    warn "the temporary copy of the installation credential in the server container could not be removed (it lives only as long as the container)"
  fi
  return 1
}
inst_cred_stage_drop() {   # the stage by its exact name: 0 = gone
  inst_cred_stage_rc=0
  rm -f -- "$inst_cred_part" 2>/dev/null || inst_cred_stage_rc=$?
  inst_cred_part_done=1
  return "$inst_cred_stage_rc"
}
inst_cred_cleanup() {   # (the exit handler, BEFORE the reservation is released) what THIS run owns of the credential: the container copy and the stage; a contender (inst_cred_dest empty) owns nothing
  [ -n "$inst_cred_dest" ] || return 0
  if [ "$inst_cred_copy_done" != 1 ]; then
    inst_cred_copy_done=1
    { [ -n "${DOCKER_BIN:-}" ] && pq_bounded 10 "$DOCKER_BIN" exec cv2-s5-server rm -f "/run/cortex/installation.$inst_cred_label.token" >/dev/null 2>&1; } || { [ "$inst_cred_copy_warned" = 1 ] || warn "the temporary copy of the installation credential in the server container could not be removed (it lives only as long as the container)"; }   # (0.2.3 H4 rework 13) not said twice: copy_drop may have said it already # portable: ok the /run path is inside the Linux server container entered by docker exec
  fi
  if [ "$inst_cred_part_done" != 1 ]; then
    inst_cred_part_done=1
    if [ ! -e "$inst_cred_part" ] && [ ! -L "$inst_cred_part" ]; then :
    elif { [ -f "$inst_cred_part" ] && [ ! -L "$inst_cred_part" ] && [ -O "$inst_cred_part" ]; } && { [ -z "$inst_cred_file_id" ] || [ "$(ls -di -- "$inst_cred_part" 2>/dev/null | cut -d' ' -f1)" = "$inst_cred_file_id" ]; }; then
      rm -f -- "$inst_cred_part" 2>/dev/null || warn "the private installation credential stage $inst_cred_part could not be removed and may still hold a valid credential; remove it by hand"
    else warn 'the private installation credential stage no longer matches this mint and was left alone'; fi
  fi
}
# the core: ONE literal command line (the label and the operator are the two validated values); its stdout is DROPPED and its stderr CAPTURED, matched EXACTLY against the contract's closed list of names (with the exit status 1) and DROPPED, all in this one function
# (the maintainer H4-2): 0 = the core made the credential; 1 = it did not, and inst_cred_name holds the closed name it gave, or '' (nothing else of its text is ever kept or shown)
inst_cred_core() {
  inst_cred_name=''
  unset inst_cred_out   # (0.2.3 H4 rework, ) before the capture: never an exported name
  inst_cred_core_rc=0
  inst_cred_out=$(docker exec cv2-s5-server /usr/local/bin/cortex-server install-credential issue --label "$inst_cred_label" --operator "$inst_cred_operator" --reason install.issue_credential --token-file "/run/cortex/installation.$inst_cred_label.token" 2>&1 >/dev/null) || inst_cred_core_rc=$?   # (0.2.3 H4 rework 13, the maintainer ) STDERR ONLY: the contract's refusal record lives on stderr and stdout is empty, so stdout is dropped here and a name on any other channel is never read # portable: ok the token-file path is an argument to cortex-server inside the Linux container
  if [ "$inst_cred_core_rc" = 0 ]; then
    inst_cred_out=''; return 0
  fi
  # the ONE agreed record: exit status 1 AND stderr that is exactly one of the closed names (the end-of-line characters are cut by the capture). A substring, a name with anything else beside it, another status (docker's own 125 to 127 included) or another channel is a failure the core did not describe: no name, the fixed recovery message
  if [ "$inst_cred_core_rc" = 1 ]; then
    case $inst_cred_out in
      installation_credential_exists|lingering_off|output_not_private|operator_invalid|reason_not_allowed) inst_cred_name=$inst_cred_out ;;
    esac
  fi
  inst_cred_out=''
  return 1
}
# inst_cred_oneline FILE LEN (0.2.3 H4 rework, the maintainer H4-A1): the WHOLE file is the one value line of LEN bytes (the length of the line that was read): exactly LEN bytes with no newline, or LEN bytes and ONE final newline, and nothing else (a second fragment after a newline, a second line, a NUL byte the shell's read would drop)
inst_cred_oneline() {
  inst_cred_ol_size=$(wc -c < "$1" 2>/dev/null | tr -d ' ') || return 1
  inst_cred_ol_lines=$(wc -l < "$1" 2>/dev/null | tr -d ' ') || return 1
  case $inst_cred_ol_size$inst_cred_ol_lines in ''|*[!0123456789]*) return 1 ;; esac
  { [ "$inst_cred_ol_size" -eq "$2" ] && [ "$inst_cred_ol_lines" -eq 0 ]; } || { [ "$inst_cred_ol_size" -eq $(($2 + 1)) ] && [ "$inst_cred_ol_lines" -eq 1 ]; }
}
# the value: at most 1024 bytes, one line, the ctx2_ alphabet; read into a variable only here and dropped at once
inst_cred_value_ok() {
  [ "$(wc -c < "$1" | tr -d ' ')" -le 1024 ] || return 1
  [ "$(wc -l < "$1" | tr -d ' ')" -le 1 ] || return 1
  unset inst_cred_v   # (0.2.3 H4 rework, ) before the value is read: never an exported name
  inst_cred_v=''
  { IFS= read -r inst_cred_v < "$1" || [ -n "$inst_cred_v" ]; } 2>/dev/null || { inst_cred_v=''; return 1; }
  case $inst_cred_v in ctx2_*) ;; *) inst_cred_v=''; return 1 ;; esac
  case $inst_cred_v in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) inst_cred_v=''; return 1 ;; esac
  inst_cred_oneline "$1" "${#inst_cred_v}" || { inst_cred_v=''; return 1; }
  inst_cred_v=''
}
# inst_cred_mint: publishes <home>/installation.<label>.token, or (the core says a credential of the label exists, nothing written) sets inst_cred_skip=1; anything else ends the run
inst_cred_mint() {
  [ -n "${MINT_RES:-}" ] || mint_reserve   # one mint at a time per user account: the lead's reservation when it is held, a new one when the lead's file already existed
  inst_cred_dest=$home_dir/installation.$inst_cred_label.token
  inst_cred_part=$inst_cred_dest.part.$$
  { [ ! -e "$inst_cred_dest" ] && [ ! -L "$inst_cred_dest" ]; } || stop "$EX_WORKER" inst_cred_not_private '' 'the installation credential file appeared meanwhile; it was not touched'
  rm -f -- "$inst_cred_part" 2>/dev/null || stop "$EX_WORKER" cannot_write "$inst_cred_part" "cannot remove the old $inst_cred_part"
  inst_cred_part_done=0   # tracked BEFORE it is made: every end of the run removes it, never a file of another run
  ( umask 077; set -C; : > "$inst_cred_part" ) 2>/dev/null || { inst_cred_part_done=1; stop "$EX_WORKER" cannot_write "$home_dir" "the stage file of the installation credential could not be made"; }
  inst_cred_ctr_rm || :   # the PRE-CLEAN of a stale copy (and of a planted link), by the exact name, masked on purpose: a container that is not there fails the call below
  inst_cred_copy_warned=0   # (0.2.3 H4 rework 13) the one warning of a failed removal is said once per mint
  inst_cred_copy_done=0; inst_cred_ran=1
  if ! inst_cred_core; then
    inst_cred_copy_failed=0; inst_cred_stage_failed=0   # (0.2.3 H4 rework 14 and 15, the maintainer and, the maintainer and ) the exact exists refusal does not prove that the pre-clean removed a stale copy: the SKIP needs BOTH removals resolved, and a stop says WHICH leftover remains (two different actions: a container restart clears the copy, never the stage)
    inst_cred_copy_drop || inst_cred_copy_failed=1
    inst_cred_stage_drop || inst_cred_stage_failed=1
    if [ "$inst_cred_name" = installation_credential_exists ]; then
      case $inst_cred_copy_failed$inst_cred_stage_failed in
        00) ;;
        10) stop "$EX_WORKER" inst_cred_exists_copy '' 'an installation credential of the label already exists on the server and nothing new was made, but the copy in the server container could not be removed (see the fix line)' ;;
        01) stop "$EX_WORKER" inst_cred_exists_stage "$inst_cred_part" 'an installation credential of the label already exists on the server and nothing new was made, but the private stage file in the home could not be removed (see the fix line)' ;;
        *) stop "$EX_WORKER" inst_cred_exists_both "$inst_cred_part" 'an installation credential of the label already exists on the server and nothing new was made, but the copy in the server container and the private stage file in the home could not be removed (see the fix line)' ;;
      esac
      inst_cred_skip=1; return 0
    fi
    stop "$EX_WORKER" inst_cred_failed "${inst_cred_name:-the core did not make it}" "the installation credential could not be made (${inst_cred_name:-the core did not make it})"
  fi
  inst_cred_reason=''
  if ! ( trap - EXIT HUP INT TERM; docker exec cv2-s5-server sh -c 'test -f "$1" && test ! -L "$1" && cat "$1"' sh "/run/cortex/installation.$inst_cred_label.token" ) > "$inst_cred_part"; then   # portable: ok the /run path is read by sh inside the Linux container; the redirection writes to the Mac-private stage
    inst_cred_reason='the copy failed'
  elif [ ! -s "$inst_cred_part" ]; then
    inst_cred_reason='the copy was empty'
  elif ! inst_cred_file_id=$(ls -di -- "$inst_cred_part" 2>/dev/null | cut -d' ' -f1) || [ -z "$inst_cred_file_id" ]; then
    inst_cred_reason='the private file could not be confirmed'
  elif ! { [ -f "$inst_cred_part" ] && [ ! -L "$inst_cred_part" ] && [ -O "$inst_cred_part" ] && [ "$(mode_of "$inst_cred_part")" = 600 ]; }; then
    inst_cred_reason='the private file is not private'
  elif ! inst_cred_value_ok "$inst_cred_part"; then
    inst_cred_reason='the value is not an installation credential'
  fi
  if [ -n "$inst_cred_reason" ]; then
    inst_cred_copy_drop || :
    inst_cred_stage_drop || stop "$EX_WORKER" inst_cred_left "$inst_cred_part" "$inst_cred_reason; the partial file $inst_cred_part could not be removed (remove it by hand)"
    stop "$EX_WORKER" inst_cred_failed "$inst_cred_reason" "$inst_cred_reason; no installation credential file was written"
  fi
  # the no-replace link: it fails when the name exists (a file of another run is never replaced); the stage's inode was recorded BEFORE it, so an abort that comes between the link and the flag still knows the file is this run's
  if ln "$inst_cred_part" "$inst_cred_dest" 2>/dev/null && [ "$(ls -di -- "$inst_cred_dest" 2>/dev/null | cut -d' ' -f1)" = "$inst_cred_file_id" ]; then
    inst_cred_published=1
  else
    inst_cred_copy_drop || :
    inst_cred_stage_drop || stop "$EX_WORKER" inst_cred_left "$inst_cred_part" "the file could not be moved into place; the partial file $inst_cred_part could not be removed (remove it by hand)"
    stop "$EX_WORKER" inst_cred_failed 'the file could not be moved into place' 'the installation credential file could not be moved into place'
  fi
  inst_cred_stage_drop || stop "$EX_WORKER" inst_cred_stage_left '' 'the installation credential is published, but its private stage with .part appended could not be removed (remove it by hand)'
  inst_cred_copy_drop || stop "$EX_WORKER" inst_cred_copy_left '' 'the installation credential is published, but its temporary copy in the server container could not be removed (see the fix line)'   # (0.2.3 H4 rework 13, the maintainer ) a copy that could not be removed is an unresolved typed failure, never an ordinary success; the published file stays and the abort summary names it
}
# inst_cred_json_ok TEXT: 0 = ONE bounded (65536 bytes) top-level JSON object with ONE "versions" array of strings that holds "1.0" (the value of any other key is skipped, nested or not; a duplicate "versions", an escape in a key or in a version, or anything after the object refuses the whole answer)
inst_cred_json_ok() {
  [ "${#1}" -le 65536 ] || return 1
  ij_o=$(printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { RS = "\001" }
    { s = $0 }
    END {
      n = length(s); i = 1; seen = 0; vok = 0; first = 1
      while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
      if (substr(s, i, 1) != "{") { print "BAD"; exit }
      i++
      while (1) {
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        c = substr(s, i, 1)
        if (c == "}") { i++; break }
        if (!first) { if (c != ",") { print "BAD"; exit } i++; while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++; c = substr(s, i, 1) }
        first = 0
        if (c != "\"") { print "BAD"; exit }
        i++; key = ""
        while (i <= n && (c = substr(s, i, 1)) != "\"") { if (c == "\\") { print "BAD"; exit } key = key c; i++ }
        if (i > n) { print "BAD"; exit }
        i++
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        if (substr(s, i, 1) != ":") { print "BAD"; exit }
        i++
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        c = substr(s, i, 1)
        if (key == "versions") {
          if (seen) { print "BAD"; exit }
          seen = 1
          if (c != "[") { print "BAD"; exit }
          i++; afirst = 1
          while (1) {
            while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
            c = substr(s, i, 1)
            if (c == "]") { i++; break }
            if (!afirst) { if (c != ",") { print "BAD"; exit } i++; while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++; c = substr(s, i, 1) }
            afirst = 0
            if (c != "\"") { print "BAD"; exit }
            i++; val = ""
            while (i <= n && (c = substr(s, i, 1)) != "\"") { if (c == "\\") { print "BAD"; exit } val = val c; i++ }
            if (i > n) { print "BAD"; exit }
            i++
            if (val == "1.0") vok = 1
          }
        } else if (c == "\"") {
          i++
          while (i <= n && (c = substr(s, i, 1)) != "\"") { if (c == "\\") i++; i++ }
          if (i > n) { print "BAD"; exit }
          i++
        } else if (c == "{" || c == "[") {
          depth = 0; instr = 0
          while (i <= n) {
            c = substr(s, i, 1)
            if (instr) { if (c == "\\") i++; else if (c == "\"") instr = 0 }
            else if (c == "\"") instr = 1
            else if (c == "{" || c == "[") depth++
            else if (c == "}" || c == "]") { depth--; if (depth == 0) { i++; break } }
            i++
          }
          if (depth != 0) { print "BAD"; exit }
        } else {
          while (i <= n && (c = substr(s, i, 1)) != "," && c != "}") i++
        }
      }
      while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
      if (i <= n) { print "BAD"; exit }
      print (seen && vok) ? "OK" : "BAD"
    }' ) || return 1
  [ "$ij_o" = OK ]
}
# the probe: ONE audited GET /v2/install/interface with the bearer on stdin as a curl configuration (never argv, printf is a builtin); 0 = 200 and 1.0 in versions, 2 = 401, 1 = anything else. The gate is checked again right before the bearer goes out.
inst_cred_probe() (
  unset inst_cred_secret inst_cred_reply
  { [ -f "$1" ] && [ ! -L "$1" ] && [ -O "$1" ] && [ -s "$1" ]; } || exit 1
  case $(mode_of "$1") in 600|400) ;; *) exit 1 ;; esac
  [ "$(wc -c < "$1" | tr -d ' ')" -le 1024 ] || exit 1
  inst_cred_secret=''
  { IFS= read -r inst_cred_secret < "$1" || [ -n "$inst_cred_secret" ]; } 2>/dev/null || exit 1
  case $inst_cred_secret in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) exit 1 ;; esac
  inst_cred_oneline "$1" "${#inst_cred_secret}" || exit 1
  sum_port_ours || exit 1   # the gate again, right before the bearer goes out
  inst_cred_reply=$(printf 'header = "Authorization: Bearer %s"\n' "$inst_cred_secret" | curl -q --silent --noproxy '*' --max-time 10 --max-filesize 65536 -K - -H "X-On-Behalf-Of: person:$inst_cred_operator" -H 'X-Reason: install.interface_probe' -w '\n%{http_code}' "http://127.0.0.1:$port/v2/install/interface" 2>/dev/null) || exit 1
  unset inst_cred_secret
  ip_code=$(printf '%s\n' "$inst_cred_reply" | tail -n 1)
  [ "$ip_code" != 401 ] || exit 2
  [ "$ip_code" = 200 ] || exit 1
  inst_cred_json_ok "$(printf '%s\n' "$inst_cred_reply" | sed '$d')" || exit 1
  exit 0
)
# the step, by the table of the design note (section 5)
inst_cred_step() {
  inst_cred_file=$home_dir/installation.$inst_cred_label.token
  if [ -e "$inst_cred_file" ] || [ -L "$inst_cred_file" ]; then
    inst_cred_priv=0
    if [ -f "$inst_cred_file" ] && [ ! -L "$inst_cred_file" ] && [ -O "$inst_cred_file" ] && [ -s "$inst_cred_file" ]; then case $(mode_of "$inst_cred_file") in 600|400) inst_cred_priv=1 ;; esac; fi
    [ "$inst_cred_priv" = 1 ] || stop "$EX_WORKER" inst_cred_not_private '' 'the existing installation credential file is not a private regular file of yours; it was not sent anywhere'
    sum_port_ours || stop "$EX_WORKER" inst_cred_gate '' 'the server is not running healthy on the expected port; the installation credential was not tested'
    inst_cred_probe_rc=0; inst_cred_probe "$inst_cred_file" || inst_cred_probe_rc=$?
    case $inst_cred_probe_rc in
      0) sum_set 9 ok "already issued" ;;
      2) stop "$EX_WORKER" inst_cred_invalid '' 'the installation credential in the home was refused by the server' ;;
      *) stop "$EX_WORKER" inst_cred_measure '' 'the installation credential in the home could not be tested' ;;
    esac
    return 0
  fi
  sum_port_ours || stop "$EX_WORKER" inst_cred_gate '' 'the server is not running healthy on the expected port; the installation credential was not requested'
  inst_cred_mint
  if [ "$inst_cred_skip" = 1 ]; then
    inst_cred_skip_words="If KOS did not take it into custody, run cortex install-credential reissue --label $inst_cred_label (it revokes the existing credential)."   # (0.2.3 H4 rework, the maintainer Q8) the ONE place of the sentence: the summary's note and the warning both use it; nothing here claims what the installer cannot know (it did not make this credential and cannot say who holds it)
    sum_set 9 skipped "exists on the server; no file here"
    inst_cred_note=$inst_cred_skip_words
    warn "a credential for $inst_cred_label exists on the server and no file of it is present in $home_dir; this installer did not make it and cannot say who holds it. $inst_cred_skip_words"
    return 0
  fi
  sum_port_ours || stop "$EX_WORKER" inst_cred_gate '' 'the server is not running healthy on the expected port; the new installation credential was not tested (its file is in the home)'   # the gate again before the probe of a NEW credential
  inst_cred_probe_rc=0; inst_cred_probe "$inst_cred_file" || inst_cred_probe_rc=$?   # the new credential: tested before it is called ok
  [ "$inst_cred_probe_rc" = 0 ] || stop "$EX_WORKER" inst_cred_measure '' 'the new installation credential could not be tested (its file is in the home)'
  sum_set 9 ok "$(sum_mode "$inst_cred_file"), path below"
}

# ---- (0.2.3 H4 piece 3) the display and the pair of the installation credential (the design notes section 8): AFTER the lead's, with its OWN marker, once, on the terminal; one pair for a file THIS run published ----
inst_cred_id() {   # the id part of the value in FILE (between ctx2_ and the first dot) into inst_cred_idv; 1 when the file does not hold a credential
  unset inst_cred_v
  inst_cred_v=''; inst_cred_idv=''
  { IFS= read -r inst_cred_v < "$1" || [ -n "$inst_cred_v" ]; } 2>/dev/null || { inst_cred_v=''; return 1; }
  case $inst_cred_v in ctx2_?*) ;; *) inst_cred_v=''; return 1 ;; esac
  inst_cred_idv=${inst_cred_v#ctx2_}; inst_cred_idv=${inst_cred_idv%%.*}
  inst_cred_v=''
  case $inst_cred_idv in ''|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) inst_cred_idv=''; return 1 ;; esac
}
# inst_cred_marker_write FILE ID: the display marker <FILE>.shown, published WITHOUT REPLACING (a complete 0600 temporary file in the same folder, hard-linked to the name): 0 = this run published it (it alone may show the credential), 3 = the name already existed (nothing is shown), 1 = failed. It holds the id and the time, NO secret; it never touches the lead's claims (SUM_PUBLISHED, SUM_TOKEN_INODE)
inst_cred_marker_write() {
  icm_t=$(mktemp "$1.shown.XXXXXXXX" 2>/dev/null) || return 1
  if printf 'token_id=%s shown_at=%s\n' "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$icm_t" 2>/dev/null && chmod 600 "$icm_t" 2>/dev/null; then
    if ln "$icm_t" "$1.shown" 2>/dev/null; then rm -f -- "$icm_t" 2>/dev/null || :; return 0; fi
    if [ -e "$1.shown" ] || [ -L "$1.shown" ]; then rm -f -- "$icm_t" 2>/dev/null || :; return 3; fi
  fi
  rm -f -- "$icm_t" 2>/dev/null || :
  return 1
}
# inst_cred_tty FILE: the credential block on descriptor 4, the value on ONE line from column 1 after the line that says to copy the whole next line; the shell's read and printf only. 0 = written, 1 = failed
inst_cred_tty() {
  unset inst_cred_v
  inst_cred_v=''
  { IFS= read -r inst_cred_v < "$1" || [ -n "$inst_cred_v" ]; } 2>/dev/null || { inst_cred_v=''; return 1; }
  case $inst_cred_v in ctx2_?*) ;; *) inst_cred_v=''; return 1 ;; esac
  case $inst_cred_v in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*) inst_cred_v=''; return 1 ;; esac
  case $inst_cred_label in kos) ic_up=KOS ;; *) ic_up=NUVO ;; esac
  {
    printf '\n %s\n' "Installation credential ($inst_cred_label): SHOWN ONCE"
    printf '   This credential creates and manages %s'"'"'s own projects in this Cortex.\n' "$ic_up"
    printf '   It is a secret. Keep it private.\n'
    printf '   %s'"'"'s installer moves this credential into its own root custody and\n' "$ic_up"
    printf '   rotates it; this copy then stops working.\n'
    printf '   It will not be shown again. It is also in the file named below (%s).\n' "$(sum_mode "$1")"
    printf '   Use --no-show-credentials for recorded sessions.\n'
    printf '   Copy the WHOLE next line (one line, no spaces):\n'
    printf '%s\n' "$inst_cred_v"
    printf '\n'
  } >&4 2>/dev/null || { inst_cred_v=''; return 1; }
  inst_cred_v=''
}
# inst_cred_end: after the lead's display, only for a credential THIS run published
inst_cred_end() {
  [ "$inst_cred_published" = 1 ] || return 0
  inst_cred_id "$inst_cred_dest" || stop "$EX_WORKER" inst_cred_marker "$inst_cred_dest" "the installation credential file does not hold a credential: read it as it is"
  ic_mark_rc=0; sum_marker_state "$inst_cred_dest" "$inst_cred_idv" || ic_mark_rc=$?
  [ "$ic_mark_rc" -ne 1 ] || stop "$EX_WORKER" inst_cred_marker "$inst_cred_dest.shown" "the installation credential's display record is not as it must be"
  if [ "$ic_mark_rc" -eq 0 ]; then
    say " Installation credential not shown again: it was shown before. Read the private file below."; inst_cred_pair
  elif [ "$show_cred" -ne 1 ]; then
    say " Installation credential not shown: --no-show-credentials. Read the private file below."; inst_cred_pair
  elif ! sum_tty_open; then
    say " Installation credential not shown: no terminal. Read the private file below."; inst_cred_pair
  else
    ic_wr=0; inst_cred_marker_write "$inst_cred_dest" "$inst_cred_idv" || ic_wr=$?
    case $ic_wr in
      0) if ! inst_cred_tty "$inst_cred_dest"; then say " The installation credential could not be shown. It is in this file:"; fi; exec 4>&-; inst_cred_pair ;;
      3) exec 4>&-; say " Installation credential not shown again: it was shown before. Read the private file below."; inst_cred_pair ;;
      *) exec 4>&-; stop "$EX_WORKER" inst_cred_marker_write "$inst_cred_dest" "the record that the installation credential was shown could not be written: it was NOT shown" ;;
    esac
  fi
}

# ---- the tree the install reads (6d): a RELEASE laid out by the fetch step (<home>/current holding stack.env: compose.yml, db-roles.sh, cortex.toml.example,
# bin/, systemd/ and the images named by stack.env), or this directory (a source checkout: the files beside this script, the image built here).
# read_stack_env follows the engine's parse_stack_env (stack_env.rs), rule for rule: at most 8192 bytes; blank lines (only spaces, tabs, CR, VT, FF) and #-comments (after
# leading ones of those) are skipped; any other line is KEY=VALUE with KEY one of CORTEX_VERSION, CORTEX_SERVER_IMAGE, CORTEX_DB_IMAGE, none twice, any order, and VALUE
# non-empty, at most 300 bytes, of letters, digits and. _: / @ - (so a CR, a space or a + is refused); the version is valid_semver; the two images are name@sha256:<64
# lower hex> (the name is what is before the LAST @sha256: not empty, no @). A file with a NUL byte ANYWHERE is refused (the engine refuses one in a line or a value; bash's read would drop the byte; one inside a comment is stricter than the engine: a known difference, fail closed). A last line without a newline is fine. 0 with CORTEX_VERSION, CORTEX_SERVER_IMAGE and
# CORTEX_DB_IMAGE's values in sv, ss and sd, or 1 with STACK_WHY (a fixed sentence and a line number, never the text of the line). Known limit: the engine's blank test is
# Unicode white space and it refuses a file that is not UTF-8; this accepts only the ASCII blanks above and does not look at the encoding of a comment.
read_stack_env() {
  STACK_WHY=""; sv=""; ss=""; sd=""; se_seen=""; se_n=0
  se_tab=$(printf '\t'); se_cr=$(printf '\r'); se_vt=$(printf '\v'); se_ff=$(printf '\f')
  [ "$(wc -c < "$1")" -le 8192 ] || { STACK_WHY="the file is larger than 8192 bytes"; return 1; }
  [ "$(tr -d '\000' < "$1" | wc -c)" -eq "$(wc -c < "$1")" ] || { STACK_WHY="the file holds a NUL byte"; return 1; }   # bash read drops a NUL byte; the engine refuses it (the maintainer P-1)
  while IFS= read -r se_line || [ -n "$se_line" ]; do
    se_n=$((se_n + 1)); se_t=$se_line
    while :; do case $se_t in " "*|"$se_tab"*|"$se_cr"*|"$se_vt"*|"$se_ff"*) se_t=${se_t#?} ;; *) break ;; esac; done
    case $se_t in "") continue ;; "#"*) continue ;; esac
    se_key=${se_line%%=*}
    [ "$se_key" != "$se_line" ] || { STACK_WHY="line $se_n is not KEY=VALUE, a comment or blank"; return 1; }
    case $se_key in CORTEX_VERSION|CORTEX_SERVER_IMAGE|CORTEX_DB_IMAGE) ;; *) STACK_WHY="line $se_n names a key this file may not hold"; return 1 ;; esac
    case " $se_seen " in *" $se_key "*) STACK_WHY="line $se_n repeats a key"; return 1 ;; esac
    se_seen="$se_seen $se_key"; se_val=${se_line#*=}
    { [ -n "$se_val" ] && [ "${#se_val}" -le 300 ]; } || { STACK_WHY="line $se_n has an empty or too long value"; return 1; }
    case $se_val in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/@-]*) STACK_WHY="line $se_n has a value with a character outside the allowed ones"; return 1 ;; esac
    case $se_key in CORTEX_VERSION) sv=$se_val ;; CORTEX_SERVER_IMAGE) ss=$se_val ;; CORTEX_DB_IMAGE) sd=$se_val ;; esac
  done < "$1"
  [ -n "$sv" ] || { STACK_WHY="CORTEX_VERSION is missing"; return 1; }
  [ -n "$ss" ] || { STACK_WHY="CORTEX_SERVER_IMAGE is missing"; return 1; }
  [ -n "$sd" ] || { STACK_WHY="CORTEX_DB_IMAGE is missing"; return 1; }
  valid_semver "$sv" || { STACK_WHY="CORTEX_VERSION is not a SemVer without build metadata"; return 1; }
  for se_img in "$ss" "$sd"; do
    case $se_img in *@sha256:*) ;; *) STACK_WHY="an image is not name@sha256:<64 lower-case hex digits>"; return 1 ;; esac
    se_name=${se_img%@sha256:*}; se_dig=${se_img##*@sha256:}
    { [ -n "$se_name" ] && [ "${#se_dig}" -eq 64 ]; } || { STACK_WHY="an image has an empty name or a digest that is not 64 digits"; return 1; }
    case $se_name in *@*) STACK_WHY="an image name holds a second @"; return 1 ;; esac
    case $se_dig in *[!0123456789abcdef]*) STACK_WHY="an image digest is not 64 lower-case hex digits"; return 1 ;; esac
  done
  return 0
}
# ---- the home ( (c): check_home in shell): a real directory of the user's. A link is never followed and nothing is changed through one. home_check looks only (it runs before
# anything else reads the home); home_make creates the home, 0700 (it runs before a fetch and where the install first writes: a refusal before that makes nothing, IT-62).
home_check() {
  [ ! -L "$home_dir" ] || stop "$EX_MACHINE" home_not_real "$home_dir" "$home_dir is a symbolic link; it must be a real directory"
  [ ! -e "$home_dir" ] || [ -d "$home_dir" ] || stop "$EX_MACHINE" home_not_real "$home_dir" "$home_dir exists and is not a directory"
  [ ! -d "$home_dir" ] || [ -O "$home_dir" ] || stop "$EX_MACHINE" home_not_real "$home_dir" "$home_dir is not a directory of yours"
}
# home_parent_check (the maintainer ): the home will be MADE where it does not exist: its nearest existing ancestor must be a directory that you can write in, so a file in the way is refused BEFORE anything is installed (not by the mkdir after it)
home_parent_check() {
  [ ! -d "$home_dir" ] || return 0
  hc_p=${home_dir%/*}
  while :; do [ -n "$hc_p" ] || hc_p=/; { [ -e "$hc_p" ] || [ -L "$hc_p" ]; } && break; hc_p=${hc_p%/*}; done
  { [ -d "$hc_p" ] && [ -w "$hc_p" ]; } || stop "$EX_MACHINE" home_not_real "$home_dir" "$home_dir cannot be made: $hc_p is not a directory that you can write in"
}
home_make() {
  home_check
  mkdir -p "$home_dir" || stop "$EX_START" cannot_write "$home_dir" "cannot create $home_dir"
  chmod 700 "$home_dir" || stop "$EX_START" cannot_write "$home_dir" "cannot set the mode of $home_dir"
  home_check
}

# ---- the READ-ONLY refusals (the maintainer -MIKE-01): everything that needs no missing tool and changes nothing runs BEFORE the prerequisite step may install anything; the proof of an installed release needs the GNU tools and python, so it runs
# before the plan only when they are already there (proof_installed), and otherwise after the installs, with a message that does not claim 'nothing was changed' when this run already changed the Mac.
changes_claim() { if [ -n "$PQ_CHANGES$PQ_PENDING" ]; then printf 'this run had already changed the Mac outside the Cortex home (listed below)'; else printf 'nothing was changed'; fi; }
refuse_release_differs() {
  # A --release that differs from the release installed in this home is REFUSED, read-only, before anything runs (the maintainer N-2): moving between releases is cortex upgrade, never a silent reinstall of the old one. No --release means "whatever is installed".
  if [ "$reissue" -eq 0 ] && [ -n "$CORTEX_RELEASE" ] && [ -f "$home_dir/current/stack.env" ] && read_stack_env "$home_dir/current/stack.env" && [ "$sv" != "$CORTEX_RELEASE" ]; then
    stop "$EX_USAGE" release_differs "$sv" "release $sv is installed in $home_dir, not $CORTEX_RELEASE"
  fi
}
refuse_stack_env_bad() {
  if [ "$reissue" -eq 0 ] && [ -f "$home_dir/current/stack.env" ]; then
    read_stack_env "$home_dir/current/stack.env" || { msg stack_env_bad || :; fail "$EX_FETCH" "the release at $home_dir/current has a stack.env that cannot be used ($STACK_WHY); $(changes_claim)"; }
  fi
}
refuse_port_differs() {
  # Another --port while the stack is up is refused too (the maintainer ): read-only, and before anything runs. What it cannot read is not a refusal. The probe is bounded (a hung Docker cannot hold the refusal back).
  if [ "$reissue" -eq 0 ] && [ -n "$DOCKER_BIN" ] && pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" port cv2-s5-server 8601/tcp; then
    ip=$(printf '%s\n' "$PQ_OUTTXT" | sed -n 's/^.*://p' | sed -n 1p) || ip=""
    case $ip in ""|*[!0123456789]*) ;; *) [ "$ip" = "$port" ] || stop "$EX_USAGE" port_differs "$ip" "the stack is already installed on port $ip, not $port" ;; esac
  fi
}
early_refusals() { home_check; if command -v prereq_home_shared >/dev/null 2>&1; then prereq_home_shared; fi; home_parent_check; refuse_release_differs; refuse_stack_env_bad; refuse_port_differs; }
# An INSTALLED release is PROVEN before anything else changes the machine (the maintainer V6E-01, on this path too): in a build that installs releases, current must be the link to releases/V and the shell verifier must say yes. Read-only; a failure
# or an unavailable proof stops here with a cause and fix. Needs the seams and python, so it is called when they are armed.
proof_installed() {
  [ "$proof_done" = 0 ] || return 0
  if [ "$reissue" -eq 0 ] && [ -f "$home_dir/current/stack.env" ]; then
    read_stack_env "$home_dir/current/stack.env" || { msg stack_env_bad || :; fail "$EX_FETCH" "the release at $home_dir/current has a stack.env that cannot be used ($STACK_WHY); $(changes_claim)"; }
    release_verified "$sv" || stop "$EX_FETCH" release_unverified "$sv" "the installed release $sv could not be verified; $(changes_claim)"
  fi
  proof_done=1
}
seams_arm_once() { [ "$SEAMS_ARMED" = 1 ] || { gnu_seams_arm; SEAMS_ARMED=1; }; }
# Steps 1 and 2 (the prerequisite file's machine_look and prereq_run): a build without the file skips them, and a reissue needs neither. 0 passes; the codes each step may give pass through
# (the lane has printed its own cause and fix); any other status becomes the step's own code with one cause and fix of ours (: the real table).
run_step() {   # run_step CODE-FOR-AN-UNKNOWN-STATUS "ALLOWED CODES" COMMAND [ARGUMENT...]
  rs_dflt=$1; rs_allowed=$2; shift 2
  rs_rc=0; "$@" || rs_rc=$?
  arm_traps; PATH=$SAFE_PATH; export PATH   # a lane step may replace both (the maintainer, line 109's own promise: every step)
  [ "$rs_rc" -ne 0 ] || return 0
  for rs_ok in $rs_allowed; do [ "$rs_rc" -ne "$rs_ok" ] || { EH_ON=1; exit "$rs_rc"; }; done
  stop "$rs_dflt" step_status "$1 $rs_rc" "$1 ended with status $rs_rc, which the installer does not know"
}
backup_scripts="cortex-dump cortex-dump-status cortex-dump-alert cortex-restore restore-compare"
# report_strays: what the home holds that is not part of the install is KEPT and named in ONE line ( (c): what is not recognised is left alone and reported). Only the top level is read.
report_strays() {
  rs_list=""
  for rs_e in "$home_dir"/* "$home_dir"/.[!.]*; do
    { [ -e "$rs_e" ] || [ -L "$rs_e" ]; } || continue
    rs_b=${rs_e##*/}
    case $rs_b in
      bin|cortex.toml|current|releases|secrets|dumps|dump-status|"$lead.token"|"$lead.token.shown"|"$lead".token.[0123456789]*|installation.kos.token|installation.nuvo.token|installation.kos.token.shown|installation.nuvo.token.shown) ;;   # (the marker of a shown credential is part of the install)
      *) rs_list="$rs_list $rs_b" ;;
    esac
  done
  [ -z "$rs_list" ] || say "install: left alone (not part of the install, never removed):$rs_list"
}
# install_finished: 0 only if the MACHINE shows a finished install of this home and lead ( (a)). Each check VERIFIES (a length, a mode, an owner, a checksum, an answer), and a check
# that cannot run (a tool missing, a file unreadable, a command refused) is NOT a pass: the whole sequence then runs again, and every step of it is idempotent. No state file is read.
# On a Mac the secrets are FILES, the backups are two launch agents (the backup tool's own status says so, and the check is skipped for a --without-backups run), and only a release is installed.
install_finished() {
  inf_uid=$(id -u) || return 1
  { [ ! -L "$home_dir" ] && [ -d "$home_dir" ] && [ -O "$home_dir" ]; } || return 1
  { command -v docker >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; } || return 1
  inf_tok="$home_dir/$lead.token"
  { [ -f "$inf_tok" ] && [ ! -L "$inf_tok" ] && [ -s "$inf_tok" ] && [ -O "$inf_tok" ]; } || return 1
  case $(mode_of "$inf_tok") in 600|400) ;; *) return 1 ;; esac
  { [ -f "$home_dir/cortex.toml" ] && [ -s "$home_dir/cortex.toml" ]; } || return 1
  { [ -d "$home_dir/secrets" ] && [ ! -L "$home_dir/secrets" ] && [ -O "$home_dir/secrets" ] && [ "$(mode_of "$home_dir/secrets")" = 700 ]; } || return 1
  for inf_s in db-superuser owner-password app-password; do
    inf_f="$home_dir/secrets/$inf_s"
    { [ -f "$inf_f" ] && [ ! -L "$inf_f" ] && [ -O "$inf_f" ] && [ "$(mode_of "$inf_f")" = "$SECRET_FILE_MODE" ]; } || return 1
    inf_v=$(cat "$inf_f" 2>/dev/null) || return 1
    case $inf_v in ""|*[!0123456789abcdef]*) return 1 ;; esac
    [ "${#inf_v}" -eq 64 ] || return 1
    inf_v=""
  done
  # (0.2.3 L7, the maintainer (1)) RUNNING and healthy, as sum_port_ours asks: a stopped container keeps its last health field, and a second run must not take such an install for the finished one
  for inf_c in cv2-s5-db cv2-s5-server; do
    { pq_inspect '{{.State.Status}} {{.State.Health.Status}}' "$inf_c" && [ "$PQ_OUTTXT" = "running healthy" ]; } || return 1   # (bounded: the maintainer -MIKE-16)
  done
  { pq_inspect '{{.State.Status}} {{.State.ExitCode}}' cv2-s5-migrate && [ "$PQ_OUTTXT" = "exited 0" ]; } || return 1
  [ -f "$home_dir/current/stack.env" ] || return 1
  read_stack_env "$home_dir/current/stack.env" || return 1
  { [ -z "$CORTEX_RELEASE" ] || [ "$sv" = "$CORTEX_RELEASE" ]; } || return 1
  release_verified "$sv" quiet || return 1
  inf_rel=$sv; inf_dir="$home_dir/current"; inf_scripts="$inf_dir/bin"
  inf_doc=$(curl --silent --show-error --fail --noproxy '*' --max-time 5 "http://127.0.0.1:$port/v2/health" 2>/dev/null) || return 1
  inf_flat=$(printf '%s' "$inf_doc" | tr -d ' \n\r\t') || return 1
  case $inf_flat in *'"ready":true'*) ;; *) return 1 ;; esac
  case $inf_flat in *"\"version\":\"$inf_rel\""*) ;; *) return 1 ;; esac
  for inf_d in bin dumps dump-status; do { [ -d "$home_dir/$inf_d" ] && [ ! -L "$home_dir/$inf_d" ]; } || return 1; done
  for inf_f in $backup_scripts; do
    [ "$without_backups" -eq 0 ] || [ -f "$inf_scripts/$inf_f" ] || continue
    { [ -f "$inf_scripts/$inf_f" ] && [ -f "$home_dir/bin/$inf_f" ] && [ ! -L "$home_dir/bin/$inf_f" ]; } || return 1
    [ "$(cksum < "$inf_scripts/$inf_f")" = "$(cksum < "$home_dir/bin/$inf_f")" ] || return 1
    [ "$(mode_of "$home_dir/bin/$inf_f")" = 755 ] || return 1
  done
  if [ "$without_backups" -eq 0 ]; then
    { [ -f "$home_dir/bin/launchd-run" ] && [ ! -L "$home_dir/bin/launchd-run" ] && [ "$(mode_of "$home_dir/bin/launchd-run")" = 755 ]; } || return 1
    "$here/../scripts/launchd-backup" status >/dev/null 2>&1 || return 1
  fi
  return 0
}

# release_verified VERSION [quiet]: in a build that installs releases (rel_fetch joined) the installed release is the VERIFIED one: <home>/current is the link to <home>/releases/VERSION (compared by
# physical path) and the shell verifier (the maintainer's verify_release_dir RELEASE_DIR, read-only, 0 only for a complete verified directory) says yes. A verifier that is missing is "cannot run" = no. A build
# that installs no release (a checkout) has nothing to verify here: 0.
release_verified() {
  command -v rel_fetch >/dev/null 2>&1 || return 0
  command -v verify_release_dir >/dev/null 2>&1 || return 1
  rv_dir="$home_dir/releases/$1"
  { [ -L "$home_dir/current" ] && [ -d "$rv_dir" ] && [ ! -L "$rv_dir" ]; } || return 1
  rv_a=$(cd -P -- "$home_dir/current" 2>/dev/null && pwd -P) || return 1
  rv_b=$(cd -P -- "$rv_dir" 2>/dev/null && pwd -P) || return 1
  [ "$rv_a" = "$rv_b" ] || return 1
  if [ "${2:-}" = quiet ]; then verify_release_dir "$rv_dir" >/dev/null 2>&1; else verify_release_dir "$rv_dir"; fi
}

# ---- the stage of the release: a PRIVATE directory made by mktemp -d (.cortex-install-stage.XXXXXXXX, 0700) inside the nearest EXISTING ancestor of the target home. The
# installer creates neither the home nor any directory above it before the release is proven. The stage is removed on EVERY exit (success, failure, HUP, INT, TERM); a leftover of a lost run
# (kill -9) is NEVER trusted: a stale real 0700 one of the user's is removed by its name, anything else is kept and named. A leftover ANCHOR directory (.cortex-install-anchor.*) is IGNORED: never used,
# never adopted, never removed (it holds public data only; a lost run cannot clean it, and an installer must not delete what it did not just make).
stage_made="" key_made="" shim_made="" lint_made=""
# anchor_remove: the key file is not needed after the trust step, so the anchor directory goes as soon as rel_trust is done (the maintainer I6E-SAM02: its removal then does not depend on any trap), and again in the cleanup of every exit
anchor_remove() {
  if [ -n "$key_made" ]; then
    case ${key_made##*/} in .cortex-install-anchor.????????) { [ -d "$key_made" ] && [ ! -L "$key_made" ]; } && rm -rf -- "$key_made" || : ;; esac
    key_made=""
  fi
}
stage_cleanup() {
  if [ -n "$stage_made" ]; then
    case ${stage_made##*/} in .cortex-install-stage.????????) { [ -d "$stage_made" ] && [ ! -L "$stage_made" ]; } && rm -rf -- "$stage_made" || : ;; esac
    stage_made=""
  fi
  if [ -n "$shim_made" ]; then
    case ${shim_made##*/} in .cortex-install-shim.????????) { [ -d "$shim_made" ] && [ ! -L "$shim_made" ]; } && rm -rf -- "$shim_made" || : ;; esac
    shim_made=""
  fi
  if [ -n "$lint_made" ]; then
    case ${lint_made##*/} in .cortex-install-lint.????????) { [ -d "$lint_made" ] && [ ! -L "$lint_made" ]; } && rm -rf -- "$lint_made" || : ;; esac
    lint_made=""
  fi
  anchor_remove
}
# The two 6b wrappers (machine_look, prereq_run) are called BARE (the maintainer 6E-1): inside a tested context (|| && ! if) errexit is OFF in the whole body, so an unchecked failing command would go on. The status they
# end the shell with is mapped HERE, in the EXIT handler, while cur_step names the step: a status the step may give passes (the lane printed its own cause and fix), a signal exit passes, any other becomes the
# step's own code with one cause and fix of ours. A lane may REPLACE the traps (the maintainer's prereq_requalify_compose does): arm_traps puts ours back after each step.
cur_step="" cur_default=0 cur_allowed=""
exit_handler() {
  trap '' PIPE   # (the maintainer ) the FIRST statement of the handler: a write to a stdout pipe whose reader has gone then fails with EPIPE (every '||:' takes it) instead of ending the shell by SIGPIPE before mint_release; handler-only, so no pipeline of the run changes
  eh_hook head
  trap 'eh_note 129' HUP; trap 'eh_note 130' INT; trap 'eh_note 143' TERM   # (the maintainer ) from its FIRST line to the end of the release a HUP, INT or TERM is only recorded: a second signal never skips a cleanup, the pair or the release
  case $eh_st in 0|129|130|143) ;; *)
    if [ -n "$cur_step" ]; then
      eh_ok=0; for eh_c in $cur_allowed; do [ "$eh_st" -ne "$eh_c" ] || eh_ok=1; done
      if [ "$eh_ok" -eq 0 ]; then
        msg step_status "$cur_step $eh_st" || :
        printf 'install: %s ended with status %s, which the installer does not know\n' "$cur_step" "$eh_st" >&2 || :   # the maintainer 6E3-2: a closed stderr must not skip the cleanup below
        eh_st=$cur_default
      fi
    fi ;;
  esac
  stage_cleanup
  pq_probe_kill || :   # a probe that is still running (the installer was interrupted while waiting for it)
  if command -v prereq_cleanup >/dev/null 2>&1; then prereq_cleanup || :; fi   # the disk image this run attached and its private download directory, BEFORE sudo's credential is dropped (the eject needs it): every end, trapped signals too
  if command -v prereq_sudo_drop >/dev/null 2>&1; then prereq_sudo_drop || :; fi
  if [ "$eh_st" -ne 0 ] && command -v prereq_changes_say >/dev/null 2>&1; then prereq_changes_say 2 || :; fi
  inst_cred_cleanup || :   # (0.2.3 H4) the installation credential's stage and container copy, by the same rule, before the reservation is released
  unset inst_cred_out inst_cred_v inst_cred_secret inst_cred_reply   # (0.2.3 H4) a last cleanup of the four names (each function unsets its own first)
  mint_cleanup || :   # (the maintainer item 4) what THIS run owns of a mint (its stage file, the server's copy of the token) BEFORE the reservation is released, whatever ended the run
  if [ "$eh_st" -ne 0 ]; then sum_no_token_words || :; sum_pair_at_stop || :; inst_cred_pair_at_stop || :; fi   # (the maintainer ) (0.2.3 H4) the installation credential's pair, or its one sentence, by the same rule a trapped HUP, INT or TERM after the token file exists names the file too
  mint_release || :   # (the maintainer, items 4 and 9) the reservation LAST: after the cleanups and after the pair
  # (the maintainer, the TAIL) after the last cleanup and BEFORE the final status is read the traps are re-armed so that a signal from then on ends the run with exactly the status it ends with (a status-0 handler: 128+n of that signal; otherwise its own); THEN the recorded signal is adopted; then exit
  if [ "$eh_st" -ne 0 ]; then trap "exit $eh_st" HUP INT TERM; else trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM; fi
  eh_hook mid
  [ "$eh_st" -ne 0 ] || [ "${EH_SIG:-0}" -eq 0 ] || eh_st=$EH_SIG   # (the maintainer, ) the entry status stands; only a status-0 handler adopts the recorded signal (128+n)
  eh_hook tail
  exit "$eh_st"
}
arm_traps() {
  trap 'eh_st=$? EH_ON=1; exit_handler' EXIT   # (the maintainer ) ONE simple command of assignments, FIRST: $? is read before anything else and the handler is marked active at once, whatever ended the run
  trap 'eh_main_sig 129' HUP
  trap 'eh_main_sig 130' INT
  trap 'eh_main_sig 143' TERM
}
arm_traps
# stage_parent: the nearest existing ancestor of the home; a real directory (not a link), owned by the user and writable by the user, or 1 (it never goes further up to find a better one)
stage_parent() {
  sp=${home_dir%/*}
  while :; do
    [ -n "$sp" ] || sp=/
    { [ -e "$sp" ] || [ -L "$sp" ]; } && break
    sp=${sp%/*}
  done
  { [ -d "$sp" ] && [ ! -L "$sp" ] && [ -O "$sp" ] && [ -w "$sp" ]; } || return 1
  printf '%s\n' "$sp"
}
# stage_leftovers PARENT: a leftover is a real directory of the user's with mode 0700 and NOTHING in it changed for 30 minutes (a live run of another install keeps touching its own): removed by
# its exact path and said. Anything else of that name (a link, a file, another mode, a young one) is KEPT and named.
stage_leftovers() {
  sl_keep=""
  for sl_d in "$1"/.cortex-install-stage.*; do
    { [ -e "$sl_d" ] || [ -L "$sl_d" ]; } || continue
    if [ -d "$sl_d" ] && [ ! -L "$sl_d" ] && [ -O "$sl_d" ] && [ "$(mode_of "$sl_d")" = 700 ] && [ -z "$(find "$sl_d" -mmin -30 2>/dev/null | sed -n 1p)" ]; then
      rm -rf -- "$sl_d" && say "install: removed the leftover stage directory $sl_d of a lost run" || sl_keep="$sl_keep ${sl_d##*/}"
    else
      sl_keep="$sl_keep ${sl_d##*/}"
    fi
  done
  [ -z "$sl_keep" ] || say "install: left alone (not removed, never trusted):$sl_keep"
}
# anchor_ok: the three literals are all filled and each is in rel_trust's own grammar (the maintainer r1 section 2, confirmed by the maintainer 12:33Z): principal 1 to 64 of [A-Za-z0-9._@-] not starting with a hyphen; key 68 of
# [A-Za-z0-9+/] starting AAAAC3NzaC1lZDI1NTE5AAAAI (an key and nothing else: another type's blob has another prefix); fingerprint SHA256: and exactly 43 of [A-Za-z0-9+/]. The letters are spelled out
# (a range depends on the locale). Checked here so that a bad literal refuses BEFORE anything is fetched and before a key file is written.
anchor_ok() {
  [ -n "$CORTEX_ANCHOR_PRINCIPAL" ] && [ -n "$CORTEX_ANCHOR_KEY" ] && [ -n "$CORTEX_ANCHOR_FPR" ] || return 1
  [ "${#CORTEX_ANCHOR_PRINCIPAL}" -le 64 ] || return 1
  case $CORTEX_ANCHOR_PRINCIPAL in -*|*[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._@-]*) return 1 ;; esac
  [ "${#CORTEX_ANCHOR_KEY}" -eq 68 ] || return 1
  case $CORTEX_ANCHOR_KEY in AAAAC3NzaC1lZDI1NTE5AAAAI*) ;; *) return 1 ;; esac
  case $CORTEX_ANCHOR_KEY in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/]*) return 1 ;; esac
  case $CORTEX_ANCHOR_FPR in SHA256:*) ;; *) return 1 ;; esac
  af_b=${CORTEX_ANCHOR_FPR#SHA256:}
  [ "${#af_b}" -eq 43 ] || return 1
  case $af_b in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/]*) return 1 ;; esac
  return 0
}
stage_make() {
  sm_parent=$(stage_parent) || stop "$EX_MACHINE" stage_parent "$home_dir" "no directory of yours to stage the release in near $home_dir"
  stage_leftovers "$sm_parent"
  stage_made=$(mktemp -d "$sm_parent/.cortex-install-stage.XXXXXXXX") || stop "$EX_MACHINE" cannot_write "$sm_parent" "cannot make a stage directory in $sm_parent"
  CORTEX_STAGE_DIR=$stage_made; export CORTEX_STAGE_DIR
  # the anchor's key line "PRINCIPAL ssh- KEY" goes into a private 0600 file in a fresh 0700 directory BESIDE the stage (never inside it: the stage holds exactly the seven files), a new mktemp name every
  # run, removed on every exit that can run a trap; an old anchor directory of a lost run is ignored. anchor_ok has passed before this function is called.
  key_made=$(mktemp -d "$sm_parent/.cortex-install-anchor.XXXXXXXX") || stop "$EX_MACHINE" cannot_write "$sm_parent" "cannot make an anchor directory in $sm_parent"
  { printf '%s ssh-ed25519 %s\n' "$CORTEX_ANCHOR_PRINCIPAL" "$CORTEX_ANCHOR_KEY" > "$key_made/key" && chmod 0600 "$key_made/key"; } || stop "$EX_MACHINE" cannot_write "$key_made" "cannot write the key file in $key_made"
  key_file="$key_made/key"
}
# trust_tools_ok: step 3, read-only. The tools of macOS the release check itself needs: gzip and ssh-keygen (sha256sum and tar are the GNU tools that the seam check above proved), and curl for the online channel only. A missing one
# stops here with the exact command (EX_MACHINE): nothing was fetched, nothing changed, and the installer does not install these before the release is proven.
trust_tools_ok() {
  for tt in gzip ssh-keygen; do
    command -v "$tt" >/dev/null 2>&1 || stop "$EX_MACHINE" trust_tool_missing "$tt" "the tool $tt is missing, and the release cannot be checked without it"
  done
  [ -n "$CORTEX_FROM" ] || command -v curl >/dev/null 2>&1 || stop "$EX_MACHINE" trust_tool_missing curl "the tool curl is missing, and an online release cannot be fetched without it"
}

# ---- THE INSTALL SUMMARY ( item C; the maintainer INSTALL-SUMMARY-SPEC-0.2.2-cox-r0.md, the maintainer ): what was done (each step ok, skipped with why or FAILED, from the facts the step measured), a TEST RESULT of real calls (health, the containers, a sign-in with the NEW credential),
# and the credential SHOWN ONCE, written ONLY to the terminal device ($MAC_TTY, /dev/tty): never to stdout or stderr, the install log, a file but its own 0600 one, an environment variable or a command line (the token is read from its file by the shell's own read, printed by printf, a builtin, and
# sent to the server through a curl configuration read on STDIN, so it is on no command line). A failing test makes the install FAIL (exit EX_START, 'installed but NOT working'). Plain ASCII, at most 78 columns. The step lines live in SUMR_n / SUMD_n (n = 1 to 8), set where the step passes.
sum_ascii() { printf '%s' "$1" | LC_ALL=C tr -c ' -~' '?'; }   # printable ASCII only
sum_set() { # sum_set N RESULT [DETAIL]: step N (1 to 8) reached, with its result and the facts it measured
  eval "SUMR_$1=\$2; SUMD_$1=\${3:-}"
  SUM_N=1
}
sum_name() { case $1 in 1) echo "Checked this machine" ;; 2) echo "Prerequisites" ;; 3) echo "Release fetched and verified" ;; 4) echo "Images loaded" ;; 5) echo "Containers started" ;; 6) echo "Project and lead created" ;; 7) echo "Lead's credential written" ;; 8) echo "Backups" ;; 9) echo "Installation credential ($inst_cred_label)" ;; esac; }
# sum_oneline TEXT: TEXT with every newline replaced by ', ' (SPEC r4 addendum 2 rule 3: no newline inside a value; a list is joined with ', ')
sum_oneline() {
  so_o=""
  while IFS= read -r so_l || [ -n "$so_l" ]; do [ -z "$so_l" ] || so_o="${so_o:+$so_o, }$so_l"; done <<EOT
$1
EOT
  printf '%s' "$so_o"
}
# sum_fpr FINGERPRINT: a key fingerprint SHORTENED, never split (addendum 2 rule 2, r0's example SHA256:UnaL...xo): the 'SHA256:' label, its first 4 characters, '...', its last 2
sum_fpr() {
  sf_v=$1
  case $sf_v in *:*) sf_p=${sf_v%%:*}: sf_b=${sf_v#*:} ;; *) sf_p="" sf_b=$sf_v ;; esac
  if [ "${#sf_b}" -gt 9 ]; then sf_h=$(printf '%.4s' "$sf_b"); sf_t=${sf_b#"${sf_b%??}"}; printf '%s%s...%s' "$sf_p" "$sf_h" "$sf_t"; else printf '%s' "$sf_v"; fi
}
# sum_wrap PREFIX TEXT SUFFIX: prints PREFIX followed by TEXT and SUFFIX as lines of at most 78 columns, broken ONLY at a space; every continuation line starts with the indent of the value it continues (the width of PREFIX); a single word that cannot fit is SHORTENED (its head, '...', its last 2 characters), never split (SPEC r4 addendum 2 rules 1 and 2)
sum_wrap() {
  sw_pre=$1; sw_txt=$(sum_oneline "$2"); sw_suf=${3:-}
  sw_in=${#sw_pre}; sw_pad=""; sw_k=0
  while [ "$sw_k" -lt "$sw_in" ]; do sw_pad="$sw_pad "; sw_k=$((sw_k + 1)); done
  sw_room=$((78 - sw_in)); [ "$sw_room" -ge 12 ] || sw_room=12
  sw_cur=$sw_pre; sw_n=0
  sw_all="$sw_txt$sw_suf"
  set -f
  for sw_w in $sw_all; do
    if [ "${#sw_w}" -gt "$sw_room" ]; then sw_h=$(printf "%.$((sw_room - 5))s" "$sw_w"); sw_w="$sw_h...${sw_w#"${sw_w%??}"}"; fi
    if [ "$sw_n" -eq 0 ]; then sw_cur="$sw_cur$sw_w"; sw_n=1
    elif [ $((${#sw_cur} + 1 + ${#sw_w})) -le 78 ]; then sw_cur="$sw_cur $sw_w"
    else printf '%s\n' "$(sum_ascii "$sw_cur")"; sw_cur="$sw_pad$sw_w"; fi
  done
  set +f
  printf '%s\n' "$(sum_ascii "$sw_cur")"
}
# sum_cap TEXT (the maintainer item 12, addendum 2 rule 2 for the HEADER): every word of TEXT longer than 16 characters is shortened to its first 16 characters and '...', never split; the full value stays in the install log and the receipts
sum_cap() {
  printf '%s\n' "$1" | {
    set -f
    while IFS= read -r sc_l || [ -n "$sc_l" ]; do
      sc_o=""
      for sc_w in $sc_l; do
        sc_c=""; case $sc_w in *,) sc_c=","; sc_w=${sc_w%,} ;; esac
        if [ "${#sc_w}" -gt 16 ]; then sc_h=$(printf '%.16s' "$sc_w"); sc_w="$sc_h..."; fi
        sc_o="${sc_o:+$sc_o }$sc_w$sc_c"
      done
      printf '%s\n' "$sc_o"
    done
  }
}
# sum_digest IMAGEREF (the maintainer item 12, addendum 2 rule 2): an image reference name@sha256:<64 hex> as 'sha256:' and the FIRST 12 hex digits, '...' (the repository is shortened away: the caller names the role; the digest is never split); anything else as its first 16 characters and '...'
sum_digest() {
  sdg_h=${1##*@sha256:}
  if [ "${#sdg_h}" -ge 12 ] && [ "$sdg_h" != "$1" ]; then printf 'sha256:%s...' "$(printf '%.12s' "$sdg_h")"; else sdg_o=$(printf '%.16s' "$1"); printf '%s...' "$sdg_o"; fi
}
# sum_wrap_items PREFIX TEXT: the header's wrap (addendum 2 rule 1): TEXT is a list joined with ', ' and breaks only AFTER a comma (a unit such as 'Docker Desktop 4.31.0' stays whole); every continuation line starts at the indent of the value (the width of PREFIX); an item that cannot fit is wrapped between its words by sum_wrap
sum_wrap_items() {
  swi_pre=$1; swi_txt=$(sum_oneline "$2")
  swi_in=${#swi_pre}; swi_pad=""; swi_k=0
  while [ "$swi_k" -lt "$swi_in" ]; do swi_pad="$swi_pad "; swi_k=$((swi_k + 1)); done
  swi_cur=$swi_pre; swi_first=1; swi_rest=$swi_txt
  while [ -n "$swi_rest" ]; do
    case $swi_rest in *", "*) swi_it=${swi_rest%%, *}; swi_rest=${swi_rest#*, }; swi_u="$swi_it," ;; *) swi_u=$swi_rest; swi_rest="" ;; esac
    if [ $((swi_in + ${#swi_u})) -gt 78 ]; then sum_wrap "$swi_pre" "$swi_txt" ""; return 0; fi   # an item wider than the line: between its words
    if [ "$swi_first" -eq 1 ]; then swi_cur="$swi_cur$swi_u"; swi_first=0
    elif [ $((${#swi_cur} + 1 + ${#swi_u})) -le 78 ]; then swi_cur="$swi_cur $swi_u"
    else printf '%s\n' "$(sum_ascii "$swi_cur")"; swi_cur="$swi_pad$swi_u"; fi
  done
  printf '%s\n' "$(sum_ascii "$swi_cur")"
}
sum_line() { # sum_line LEFT RESULT DETAIL: one line, dots between, ASCII; the dots end at column 46 or earlier so that the result and the detail fit; a line that is still over 78 columns is wrapped between words with the detail's indent (addendum 2 rule 1)
  sl_l="   $1 "; sl_r=$(sum_oneline "$2"); sl_d=$(sum_oneline "${3:-}")
  sl_tail=" $sl_r"
  [ -z "$sl_d" ] || sl_tail="$sl_tail   ($sl_d)"
  sl_col=$((78 - ${#sl_tail})); [ "$sl_col" -le 46 ] || sl_col=46
  if [ $((${#sl_l} + ${#sl_tail})) -le 78 ]; then
    while [ "${#sl_l}" -lt "$sl_col" ]; do sl_l="$sl_l."; done
    printf '%s\n' "$(sum_ascii "$sl_l$sl_tail")"
  else
    sum_wrap "$sl_l... $sl_r   (" "$sl_d" ")"
  fi
}
sum_steps_text() { # the lines of the steps that were reached, in order (r4 addendum 1: no step line carries the token file's path: step 7 says 'path below' and the ONE pair is printed by sum_token_pair). (0.2.3 H4) the installation credential's step is the internal index 9 and is shown between 7 and 8: when it was reached it is numbered 8 and Backups 9
  sst_shift=0; eval "sst_h4=\${SUMR_9+x}"; [ "$sst_h4" != x ] || sst_shift=1
  for sst_n in 1 2 3 4 5 6 7 9 8; do
    eval "sst_set=\${SUMR_$sst_n+x}"
    [ "$sst_set" = x ] || continue
    eval "sst_r=\$SUMR_$sst_n; sst_d=\$SUMD_$sst_n"
    sst_k=$sst_n
    case $sst_n in 9) sst_k=8 ;; 8) [ "$sst_shift" -eq 0 ] || sst_k=9 ;; esac
    sum_line "$sst_k. $(sum_name "$sst_n")" "$sst_r" "$sst_d"
  done
}
# sum_token_pair LABEL: the token file's ONE r4 pair on standard output (SPEC r4 addendum 1): whatever path through the code reaches it, it is printed once per run (a second call prints nothing)
sum_token_pair() {
  [ "${SUM_PAIR_DONE:-0}" -eq 0 ] || return 0
  sum_defer_begin
  sum_path "$(sum_label "$1")" "$SUM_TOKEN_PATH" || :
  sum_pair_hook
  SUM_PAIR_DONE=1
  sum_defer_end
}
sum_machine_detail() {
  sm_os=$(sw_vers -productVersion 2>/dev/null) || sm_os=""
  if [ -n "$sm_os" ]; then sm_os="macOS $sm_os"; else sm_os=$(uname -sr 2>/dev/null) || sm_os="unknown system"; fi
  sm_arch=$(uname -m 2>/dev/null) || sm_arch=""
  sm_dd=$(defaults read "$MAC_DOCKER_APP/Contents/Info" CFBundleShortVersionString 2>/dev/null) || sm_dd=""
  sm_d="$sm_os, ${sm_arch:-unknown arch}"
  if [ -n "$sm_dd" ]; then sm_d="$sm_d, Docker Desktop $sm_dd"; else sm_d="$sm_d, Docker Desktop version not read"; fi   # read from the app's own Info.plist, never by starting the app (the maintainer )
  printf '%s' "$sm_d"   # (addendum 2 rule 4) exactly these three parts: the header carries nothing else
}
# sum_step1_detail: the facts of step 1: the header's system and the Compose version the machine look measured
sum_step1_detail() { ss1_c=${pl_cvn:-}; printf '%s' "$(sum_machine_detail)${ss1_c:+, Compose $ss1_c}"; }
# sum_all_done: a repeat run on a finished install: install_finished has just VERIFIED the whole install (home, secrets, config, the release, the containers, the token file, the backup scripts), so each step line says 'ok (already done)' with the facts measured now
sum_all_done() {
  sum_set 1 "ok (already done)" "$(sum_step1_detail)"
  [ -n "${PQ_SHORT:-}" ] || sum_set 2 "ok (already done)" ""   # (SUM-7) a prerequisite step that installed nothing is 'already done'; one that installed something in this run keeps its own line
  sum_set 3 "ok (already done)" "release ${inf_rel:-unknown} verified"
  sum_set 4 "ok (already done)" "server $(sum_digest "${ss:-}"), db $(sum_digest "${sd:-}")"
  sum_set 5 "ok (already done)" "2 of 2 healthy"
  sum_set 6 "ok (already done)" ""
  sum_set 7 "ok (already done)" ""
  if [ "$without_backups" != 0 ]; then sum_set 8 "not scheduled" "no automatic backup on the Mac in 0.2.2; back your data up yourself"; else sum_set 8 "ok (already done)" ""; fi
}
# token_nonprivate_warn (0.2.3 L8, the Mac half; the maintainer, item 09): a token file of this lead in the home, a plain file of yours, that group or others can READ is never used, sent or shown (sum_candidates takes mode 0600 or 0400 only); a stale one is still a credential file others can read, so ONE warning names the HOME and the count, never a file (a stop names a token path only for a file THIS run published). The run goes on; nothing is read, changed or removed. The words are the Linux installer's.
token_nonprivate_warn() {
  [ -d "$home_dir" ] && [ ! -L "$home_dir" ] || return 0
  tnw_n=0
  for tnw_f in "$home_dir/$lead.token" "$home_dir/$lead.token."[0-9]*Z; do
    { [ -f "$tnw_f" ] && [ ! -L "$tnw_f" ] && [ -O "$tnw_f" ]; } || continue
    tnw_m=$(mode_of "$tnw_f") || continue
    case $tnw_m in [0-7]00) ;; [0-7][0-7][0-7]) tnw_n=$((tnw_n + 1)) ;; esac
  done
  if [ "$tnw_n" -eq 1 ]; then tnw_what='1 token file' tnw_it='it is' tnw_rm='it'; else tnw_what="$tnw_n token files" tnw_it='they are' tnw_rm='them'; fi
  [ "$tnw_n" -eq 0 ] || warn "$tnw_what of lead $lead in $home_dir can be read by group or others; $tnw_it not used or shown. Remove $tnw_rm and run --reissue-token for a new credential."
  return 0
}
# sum_candidates: the token files of the lead, NEWEST first: each $lead.token.<UTC stamp> (a --reissue-token made it; the old file is left alone, its token is superseded), then $lead.token (SPEC r1 LSUM-MIKE-01)
sum_candidates() {
  sc_list=""; SUM_UNSAFE=""
  if [ -n "${1:-}" ]; then set -- "$1"; else set -- "$home_dir/$lead.token."[0-9]*Z "$home_dir/$lead.token"; fi   # an argument: ONLY that file is a candidate (the reissue's new token)
  for sc_f in "$@"; do
    { [ -f "$sc_f" ] && [ ! -L "$sc_f" ]; } || continue
    # (the maintainer ) every selected credential is a plain file of yours with mode 0600 or 0400 BEFORE it is read, authenticated or shown; another is skipped and noted
    if [ -O "$sc_f" ] && { [ "$(mode_of "$sc_f")" = 600 ] || [ "$(mode_of "$sc_f")" = 400 ]; }; then
      case $sc_f in "$home_dir/$lead.token") sc_main=$sc_f ;; *) sc_list="$sc_f
$sc_list" ;; esac
    else SUM_UNSAFE="${SUM_UNSAFE:+$SUM_UNSAFE, }${sc_f##*/}"; fi
  done
  [ -z "${sc_main:-}" ] || sc_list="${sc_list}$sc_main
"
  sc_main=""
  printf '%s' "$sc_list"
}
# sum_project_id: the project's ID from the installer's OWN lookup in the database it just started (spec r2, the maintainer LSUM-MIKE-07: the sign-in is bound by the project's ID, never by a name). Empty when the lookup does not give exactly one well-formed id: then NO 'project lead of' claim is printed. $project is a validated name (a small letter first, then small letters, digits and hyphens).
sum_project_id() {
  # (the maintainer ) called in THIS shell, never in a command substitution: the result is in SUM_PID, and the probe's process id (PQ_PROBE_PID, set by pq_bounded_to) and its answer file (PQ_PROBE_FILE) are known to the exit handler, which ends the probe and removes the file on any end, a signal included
  # the WHOLE subprocess (docker exec, not only psql) runs under the bound of CORTEX_DOCKER_PROBE seconds and is ended by its own process id; a stall returns 124 (the caller fails closed), any other failure is an unknown id (SPEC r3, LSUM-MIKE-10)
  SUM_PID=""
  spi_f=$(mktemp "$home_dir/.cortex-lookup.XXXXXXXX" 2>/dev/null) || spi_f=""
  spi=""; spi_rc=1
  if [ -n "$spi_f" ]; then
    PQ_PROBE_FILE=$spi_f
    spi_rc=0; pq_bounded_to "$spi_f" "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" exec -i --user postgres cv2-s5-db psql -U postgres -d cortex -tAc "select entity_id from identity.names where entity_kind = 'project' and name_key = '$project' and current" || spi_rc=$?
    spi=$(cat "$spi_f" 2>/dev/null) || spi=""
    rm -f -- "$spi_f" 2>/dev/null || :
    PQ_PROBE_FILE=""
  fi
  [ "$spi_rc" -ne 124 ] || return 124
  [ "$spi_rc" -eq 0 ] || spi=""
  if [ "$(printf '%s\n' "$spi" | grep -c .)" = 1 ] && printf '%s\n' "$spi" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'; then SUM_PID=$spi; fi
  return 0
}
# sum_whoami FILE: GET /v2/whoami with the token of FILE (sent to curl on STDIN as a configuration line: printf is a builtin, no command line holds it); sets sw_wc (status), sw_name, sw_kind, sw_role, sw_pid, sw_tid
# sum_port_ours (the maintainer, the maintainer ): the lead's token is sent to 127.0.0.1:$port ONLY when BOTH containers are running healthy AND the port the SERVER container publishes is this $port, checked right before each call: another local account that binds a free port must never receive a bearer. It fails closed: a tool that cannot answer, an answer that is empty or names another address or port, is a no. The one caller is sum_whoami (the summary's sign-in, in a run's end, a repeat run and a reissue)
sum_port_ours() {
  [ -n "$DOCKER_BIN" ] || pin_docker
  [ -n "$DOCKER_BIN" ] || return 1
  for spo_c in cv2-s5-db cv2-s5-server; do
    { pq_inspect '{{.State.Status}} {{.State.Health.Status}}' "$spo_c" && [ "$PQ_OUTTXT" = "running healthy" ]; } || return 1   # RUNNING and healthy: a stopped container can keep a healthy-looking health field
  done
  pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" port cv2-s5-server 8601/tcp || return 1
  spo_old=$IFS; spo_any=0
  IFS='
'
  for spo_l in $PQ_OUTTXT; do
    [ "$spo_l" = "127.0.0.1:$port" ] || { IFS=$spo_old; return 1; }
    spo_any=1
  done
  IFS=$spo_old
  [ "$spo_any" = 1 ]
}
sum_whoami() {
  sw_wb=""; sw_valid=0; sw_name=""; sw_kind=""; sw_role=""; sw_pid=""; sw_tid=""
  # (the maintainer ) the real server writes the token WITHOUT a final newline: read returns non-zero at the end of such a file although the variable is set, so a non-empty value is accepted (and validated), never refused for its missing newline
  { IFS= read -r sw_t < "$1" || [ -n "$sw_t" ]; } 2>/dev/null || sw_t=""
  case $sw_t in ""|*[!A-Za-z0-9._~+/=:-]*) sw_t="" ;; esac
  if [ -n "$sw_t" ]; then
    if sum_port_ours; then
      sw_wb=$(printf 'header = "Authorization: Bearer %s"\n' "$sw_t" | curl -q --silent --noproxy '*' --max-time 10 -K - -w '\n%{http_code}' "http://127.0.0.1:$port/v2/whoami" 2>/dev/null) || sw_wb=""
    else SUM_NOSEND=1; fi   # (the maintainer ) not this server's port: NO request carries the token
    sw_t=""
  fi
  sw_wc=$(printf '%s\n' "$sw_wb" | tail -n 1)
  case $sw_wc in [0-9][0-9][0-9]) ;; *) sw_wc=000 ;; esac
  sw_json=$(printf '%s\n' "$sw_wb" | sed '$d')
  if [ "$sw_wc" = 200 ]; then sum_json_fields "$sw_json" || :; fi
  sw_json=""; sw_wb=""
}
# sum_json_fields TEXT (the maintainer item 8, the maintainer ): the whoami answer is accepted ONLY as ONE bounded (4096 bytes) top-level JSON object with no duplicate top-level key, whose wanted fields are plain strings of the exact shape expected (a nested object or array never counts, a duplicate or a mistyped field refuses the whole answer); sets sw_name, sw_kind, sw_role, sw_pid, sw_tid and sw_valid=1, or leaves them empty. Nothing of the answer is ever printed raw
sum_json_fields() {
  sw_valid=0
  sj_o=$(printf '%s' "$1" | LC_ALL=C awk '
    BEGIN { RS = "\001"; bad = 0 }
    { s = $0 }
    END {
      n = length(s)
      if (n < 2 || n > 4096) { print "BAD"; exit }
      i = 1
      while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
      if (substr(s, i, 1) != "{") { print "BAD"; exit }
      i++
      first = 1
      while (1) {
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        c = substr(s, i, 1)
        if (c == "}") { i++; break }
        if (!first) { if (c != ",") { print "BAD"; exit } i++; while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++; c = substr(s, i, 1) }
        first = 0
        if (c != "\"") { print "BAD"; exit }
        i++; key = ""
        while (i <= n && (c = substr(s, i, 1)) != "\"") { if (c == "\\") { print "BAD"; exit } key = key c; i++ }
        if (i > n) { print "BAD"; exit }
        i++
        if (key in seen) { print "BAD"; exit }
        seen[key] = 1
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        if (substr(s, i, 1) != ":") { print "BAD"; exit }
        i++
        while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
        c = substr(s, i, 1)
        if (c == "\"") {
          i++; val = ""; esc = 0
          while (i <= n) { c = substr(s, i, 1); if (c == "\\") { esc = 1; i += 2; continue } if (c == "\"") break; val = val c; i++ }
          if (i > n) { print "BAD"; exit }
          i++
          if (esc && (key == "name" || key == "kind" || key == "role" || key == "project" || key == "token_id")) { print "BAD"; exit }
          if (key == "name" || key == "kind" || key == "role" || key == "project" || key == "token_id") str[key] = val
        } else if (c == "{" || c == "[") {
          if (key == "name" || key == "kind" || key == "role" || key == "project" || key == "token_id") { print "BAD"; exit }
          depth = 0; instr = 0
          while (i <= n) {
            c = substr(s, i, 1)
            if (instr) { if (c == "\\") i++; else if (c == "\"") instr = 0 }
            else if (c == "\"") instr = 1
            else if (c == "{" || c == "[") depth++
            else if (c == "}" || c == "]") { depth--; if (depth == 0) { i++; break } }
            i++
          }
          if (depth != 0) { print "BAD"; exit }
        } else {
          if (key == "name" || key == "kind" || key == "role" || key == "project" || key == "token_id") { print "BAD"; exit }
          while (i <= n && (c = substr(s, i, 1)) != "," && c != "}") i++
        }
      }
      while (i <= n && substr(s, i, 1) ~ /[ \t\r\n]/) i++
      if (i <= n) { print "BAD"; exit }
      print "OK"
      print "name=" str["name"]; print "kind=" str["kind"]; print "role=" str["role"]; print "project=" str["project"]; print "token_id=" str["token_id"]
    }') || sj_o="BAD"
  case $sj_o in "OK
"*) ;; *) return 1 ;; esac
  sj_n=$(printf '%s\n' "$sj_o" | sed -n 's/^name=//p'); sj_k=$(printf '%s\n' "$sj_o" | sed -n 's/^kind=//p'); sj_r=$(printf '%s\n' "$sj_o" | sed -n 's/^role=//p')
  sj_p=$(printf '%s\n' "$sj_o" | sed -n 's/^project=//p'); sj_t=$(printf '%s\n' "$sj_o" | sed -n 's/^token_id=//p')
  printf '%s\n' "$sj_n" | grep -Eq '^[a-z][a-z0-9-]{0,31}$' || return 1
  printf '%s\n' "$sj_k" | grep -Eq '^[a-z_]{1,16}$' || return 1
  printf '%s\n' "$sj_r" | grep -Eq '^[a-z_]{1,32}$' || return 1
  printf '%s\n' "$sj_p" | grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' || return 1
  printf '%s\n' "$sj_t" | grep -Eq '^[A-Za-z0-9._-]{1,128}$' || return 1   # (the maintainer ) a VALID token id is required: absent, empty or malformed is no answer
  sw_name=$sj_n; sw_kind=$sj_k; sw_role=$sj_r; sw_pid=$sj_p; sw_tid=$sj_t; sw_valid=1
  return 0
}
# sum_marker_state TOKENFILE ID: 0 = a VALID marker for this token (a regular file, mode 0600, owned by the installing user, ONE line 'token_id=<id> shown_at=<UTC>', naming this token's id), 2 = no marker, 1 = a marker that is not valid (spec r2 step b)
sum_marker_state() {
  sms_m="$1.shown"
  { [ -e "$sms_m" ] || [ -L "$sms_m" ]; } || return 2
  { [ -f "$sms_m" ] && [ ! -L "$sms_m" ] && [ -O "$sms_m" ] && [ "$(mode_of "$sms_m")" = 600 ]; } || return 1
  [ "$(wc -l < "$sms_m" | tr -d ' ')" = 1 ] || return 1
  IFS= read -r sms_l < "$sms_m" || return 1
  printf '%s\n' "$sms_l" | grep -Eq '^token_id=[A-Za-z0-9._-]+ shown_at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' || return 1
  [ -n "${2:-}" ] && [ "${sms_l%% shown_at=*}" = "token_id=$2" ] || return 1   # (the maintainer ) a marker names a VALID token id: 'unknown' or an empty id is never accepted
  return 0
}
# sum_marker_write TOKENFILE ID: the marker, ATOMICALLY (a temporary file in the same folder, mode 0600, then a rename): it holds the token id and the time, NO secret. It is written BEFORE the token is shown (spec r2: a token may stay unseen after a failure, it is never shown twice).
sum_marker_write() {
  # SPEC r3 (LSUM-MIKE-08): published WITHOUT REPLACING. A complete 0600 temporary file in the same folder is HARD-LINKED to the marker name (ln fails when the name exists: a rename or mv -f would replace another run's marker), then the temporary file is removed. 0 = this run published it (it alone may show the token), 3 = the name already existed (another run published first: nothing is shown, the marker is not touched), 1 = any other failure
  smw_t=$(mktemp "$1.shown.XXXXXXXX" 2>/dev/null) || return 1
  smw_pub=${SUM_PUBLISHED:-0}
  if printf 'token_id=%s shown_at=%s\n' "$2" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$smw_t" 2>/dev/null && chmod 600 "$smw_t" 2>/dev/null; then
    [ -n "${2:-}" ] || { rm -f -- "$smw_t" 2>/dev/null || :; return 1; }   # (the maintainer ) no marker is written for a token without a valid id
    SUM_PUBLISHED=1; SUM_TOKEN_INODE=$(ls -di -- "$1" 2>/dev/null | cut -d' ' -f1) || SUM_TOKEN_INODE=""   # (the maintainer, the maintainer ) CLAIMED before the link, bound to the token file's inode
    if ln "$smw_t" "$1.shown" 2>/dev/null; then rm -f -- "$smw_t" 2>/dev/null || :; return 0; fi
    SUM_PUBLISHED=$smw_pub
    if [ -e "$1.shown" ] || [ -L "$1.shown" ]; then rm -f -- "$smw_t" 2>/dev/null || :; return 3; fi
  fi
  rm -f -- "$smw_t" 2>/dev/null || :
  return 1
}
# sum_tty_open: OPEN the terminal device for writing on descriptor 4 (nothing is written yet); 1 when it cannot be opened
sum_tty_open() {
  { [ -e "$MAC_TTY" ] && ( : >> "$MAC_TTY" ) 2>/dev/null; } || return 1
  exec 4>> "$MAC_TTY"
}
# sum_tty_credential FILE: the credential block on descriptor 4, the token on ONE line from column 1 after a line that says to copy the whole next line; the shell's read and printf only. 0 = written, 1 = the write failed.
sum_tty_credential() {
  stc_f=$1
  { IFS= read -r stc_t < "$stc_f" || [ -n "$stc_t" ]; } 2>/dev/null || { stc_t=""; return 1; }   # (the maintainer ) the real server writes no final newline: a non-empty value is read whole
  case $stc_t in ""|*[!A-Za-z0-9._~+/=:-]*) stc_t=""; return 1 ;; esac
  {
    printf '\n %s\n' "CORTEX CREDENTIAL: SHOWN ONCE"
    printf '   This is the lead'"'"'s sign-in token. It is a secret. Store it now:\n'
    printf '   it will not be shown again. It is also in the file named below (%s).\n' "$(sum_mode "$stc_f")"
    printf '   Copy the WHOLE next line (one line, no spaces):\n'
    printf '%s\n' "$stc_t"
    printf '   (Not wanted on screen next time: --no-show-credentials)\n\n'
  } >&4 2>/dev/null || { stc_t=""; return 1; }
  stc_t=""
  return 0
}
# sum_measure: (a) the THREE tests, real calls, measured BEFORE anything says 'done' or 'running': health, the containers, and the sign-in bound by the project's ID. Sets is_bad (empty = all passed), the three result lines, is_tok (the token file that signed in) and is_tid.
sum_measure() {
  is_bad=""; SUM_NOSEND=0
  is_hc=$(curl -q --silent --noproxy '*' --max-time 10 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/v2/health/ready" 2>/dev/null) || is_hc=000
  case $is_hc in 200) is_hl=$(sum_line "Health (/v2/health/ready)" "$is_hc ok" "http://127.0.0.1:$port") ;; *) is_hl=$(sum_line "Health (/v2/health/ready)" "FAILED" "answered $is_hc"); is_bad="the health route answered $is_hc" ;; esac
  is_up=0; is_all=0
  # (0.2.3 L7, the maintainer (1)) a container counts when it is RUNNING and healthy: a stopped container keeps its last health field, so the health field alone called it up
  for is_c in cv2-s5-db cv2-s5-server; do
    is_all=$((is_all + 1))
    if pq_inspect '{{.State.Status}} {{.State.Health.Status}}' "$is_c" && [ "$PQ_OUTTXT" = "running healthy" ]; then is_up=$((is_up + 1)); fi   # (bounded: the maintainer -MIKE-16)
  done
  if [ "$is_up" -eq "$is_all" ]; then is_cl=$(sum_line "Containers" "$is_up of $is_all running, healthy" ""); else is_cl=$(sum_line "Containers" "FAILED" "$is_up of $is_all running, healthy"); is_bad="${is_bad:+$is_bad; }$is_up of $is_all containers running, healthy"; fi
  # the sign-in: each candidate token, newest first; the chosen one is the first that signs in as THIS lead of THIS project (by the project's id when the installer's own lookup gave it)
  is_prc=0; sum_project_id || is_prc=$?; is_pid=${SUM_PID:-}
  [ "$is_prc" -ne 124 ] || stop "$EX_START" project_lookup_stalled "${CORTEX_DOCKER_PROBE:-15} seconds" "the project lookup in the database did not answer within ${CORTEX_DOCKER_PROBE:-15} seconds"
  is_tok="${1:-$home_dir/$lead.token}"; is_tid=""; is_first=1; is_found=0; f_wc=""; f_valid=0; f_name=""; f_kind=""; f_role=""; f_pid=""; f_tid=""
  for sm_f in $(sum_candidates "${1:-}"); do
    sum_whoami "$sm_f"
    if [ "$is_first" = 1 ]; then is_first=0; is_tok=$sm_f; f_wc=$sw_wc; f_valid=$sw_valid; f_name=$sw_name; f_kind=$sw_kind; f_role=$sw_role; f_pid=$sw_pid; f_tid=$sw_tid; fi
    if [ "$sw_wc" = 200 ] && [ "$sw_valid" = 1 ] && [ "$sw_name" = "$lead" ] && [ "$sw_kind" = worker ] && [ "$sw_role" = project_lead ] && [ -n "$is_pid" ] && [ "$sw_pid" = "$is_pid" ]; then is_found=1; is_tok=$sm_f; is_tid=$sw_tid; break; fi
  done
  if [ "$is_found" = 1 ]; then
    is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "200 ok" "$lead, project lead of $project")
  else
    if [ "${SUM_NOSEND:-0}" = 1 ]; then is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "not attempted: the server is not running healthy on port $port")   # (the maintainer ) the credential was NOT sent
    elif [ -z "$is_pid" ]; then is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "project id not read")   # (the maintainer ) fail closed: never a success without the project id
    elif [ -n "$is_pid" ] && [ "${f_wc:-000}" = 200 ] && [ "${f_valid:-0}" = 1 ] && [ "${f_name:-}" = "$lead" ] && [ "${f_pid:-}" != "$is_pid" ]; then is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "a lead of ANOTHER project")
    elif [ -z "${SUM_UNSAFE:-}" ] || [ -n "${f_wc:-}" ]; then
      # (the maintainer ) only VALIDATED, bounded facts are ever printed: a status that is three digits, and a name, kind and role that passed their shape checks; any other answer is 'invalid response', never a field of it
      if [ "${f_wc:-000}" != 200 ]; then is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "status ${f_wc:-000}")
      elif [ "${f_valid:-0}" != 1 ]; then is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "status 200, invalid response")
      else is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "status 200, name ${f_name}, kind ${f_kind}, role ${f_role}"); fi
    else is_sl=$(sum_line "Sign-in as the lead (/v2/whoami)" "FAILED" "no token file of yours with mode 0600 or 0400"); fi
    if [ "${SUM_NOSEND:-0}" = 1 ]; then is_bad="${is_bad:+$is_bad; }the credential was NOT sent: the server's containers are not running healthy on port $port"
    elif [ -z "$is_pid" ]; then is_bad="${is_bad:+$is_bad; }the project's id could not be read from the database, so the sign-in cannot be bound to this project"
    else is_bad="${is_bad:+$is_bad; }the sign-in with the new credential did not give the lead of this project (status ${f_wc:-000})"; fi
  fi
}
# sum_done_lines KIND: the closing lines that SAY SUCCESS ('already installed and healthy', 'done', the token file, the stray report, the list of changes): printed only after step c (spec r2 order)
sum_done_lines() {
  report_strays
  # (addendum 2 rule 5) ONE summary: no line before it repeats its facts (the done line, the endpoint, the token file, 'already installed', the backups): they are in the summary below. say_done is still called where a build has one (IT-M17), with a word, never the token path (addendum 1)
  if command -v say_done >/dev/null 2>&1; then
    say_done "${CORTEX_VERSION:-${inf_rel:-unknown}}" "http://127.0.0.1:$port/v2/health/ready" "see-the-summary" "${CORTEX_LOG:-none}" || :
  fi
}
# install_end KIND (fresh|again): THE END OF A RUN, in the order of spec r2 (nothing that says success is printed before step c): a the tests; b an existing marker is checked; c the terminal is OPENED and the marker WRITTEN (or the token will not be shown); d the success lines and the summary; e the credential on the terminal LAST; f a valid marker: no credential section.
install_end() {
  MINT_REACHED=1   # from here a stop that published nothing says in words what happened to the token (the maintainer item 09)
  if [ "$1" = reissue ]; then sum_measure "${2:-}"; else sum_measure; fi   # a reissue: the NEW token file alone is tried, and its pair is the one printed
  SUM_TOKEN_PATH=$is_tok   # a stop from here on ends with the pair (sum_pair_at_stop) unless a pair was already printed
  is_rule="=============================================================================="
  if [ -n "$is_bad" ]; then   # a failing test: the summary says so, NO success line, NO credential
    SUM_N=1
    is_plat=$(sum_machine_detail)
    say "$is_rule"; sum_wrap_items " Cortex $(sum_cap "${CORTEX_VERSION:-${inf_rel:-unknown}}") is installed but NOT working   " "$(sum_cap "$is_plat")" | while IFS= read -r is_l; do say "$is_l"; done; say "$is_rule"
    say " What was done"; sum_steps_text | while IFS= read -r is_l; do say "$is_l"; done
    say " Test result"; say "$is_hl"; say "$is_cl"; say "$is_sl"
    say " Credential: NOT SHOWN (a test failed)"; sum_token_pair "   The lead's sign-in token is in this file (@M):"
    say "$is_rule"
    SUM_N=0
    stop "$EX_START" summary_failed "$is_bad" "Cortex is installed but NOT working: $is_bad"
  fi
  # b: an existing marker for the token that signed in
  is_mark_rc=0; sum_marker_state "$is_tok" "$is_tid" || is_mark_rc=$?
  [ "$is_mark_rc" -ne 1 ] || stop "$EX_WORKER" marker_bad "$is_tok.shown" "the marker $is_tok.shown is not as it must be (a regular file of mode 0600 of yours, one line 'token_id=<id> shown_at=<UTC>', naming this token's id)"
  # c: open the terminal; write the marker BEFORE anything is shown
  is_show=0; is_why=""
  if [ "$is_mark_rc" -eq 0 ]; then is_why=shown
  elif [ "$show_cred" -eq 0 ]; then is_why=flag
  elif ! sum_tty_open; then is_why=noterm
  else
    is_wr=0; sum_marker_write "$is_tok" "$is_tid" || is_wr=$?
    case $is_wr in
      0) is_show=1; SUM_PUBLISHED=1 ;;
      3) is_why=shown; exec 4>&- ;;   # another run published the marker first (SPEC r3 c): only that run may show the token; this run shows nothing, leaves the marker alone and goes on as f says
      *) stop "$EX_WORKER" marker_write_failed "$is_tok" "the record that the credential was shown could not be written next to $is_tok: the token was NOT shown" ;;
    esac
  fi
  # d: the success lines and the summary
  is_ver=${CORTEX_VERSION:-${inf_rel:-unknown}}
  is_plat=$(sum_machine_detail)
  log_line "install: the header's values in full: version $is_ver; system $(sum_oneline "$is_plat")"   # (the maintainer item 12) a header word is shortened on the screen; its full value stays in the install log
  [ "$1" != again ] || sum_all_done
  sum_done_lines "$1"
  if command -v prereq_changes_say >/dev/null 2>&1; then prereq_changes_say 1; fi
  say "$is_rule"
  sum_wrap_items " Cortex $(sum_cap "$is_ver") is installed and running   " "$(sum_cap "$is_plat")" | while IFS= read -r is_l; do say "$is_l"; done
  say "$is_rule"
  say " What was done"
  sum_steps_text | while IFS= read -r is_l; do say "$is_l"; done
  say " Test result"
  say "$is_hl"; say "$is_cl"; say "$is_sl"
  case $is_why in
    shown) say " Credential: not shown (it was shown once when it was made)"; say "   --reissue-token makes a new one, shown once."; sum_token_pair "   The lead's sign-in token is in this file (@M):" ;;
    flag) say " Credential: NOT SHOWN (--no-show-credentials)"; say "   The next run that ends well on a terminal shows it once."; sum_token_pair "   The lead's sign-in token is in this file (@M):" ;;
    noterm) say " Credential: NOT SHOWN (no terminal to show it on)"; say "   The next run that ends well on a terminal shows it once."; sum_token_pair "   The lead's sign-in token is in this file (@M):" ;;
    *) say " Credential: SHOWN ONCE, on your terminal (not in this output or any log)"; say "   The file that holds it too ($(sum_mode "$SUM_TOKEN_PATH")) is named below, after this summary." ;;   # the pair follows the ONE write to the terminal (step e)
  esac
  [ -z "$inst_cred_note" ] || sum_wrap " " "$inst_cred_note" "" | while IFS= read -r is_l; do say "$is_l"; done   # (0.2.3 H4, the maintainer Q8) the ONE sentence of a skipped installation credential, under the steps
  say " Next"; say "   Sign in and make the first call: see the guide, section \"First call\"."
  say "$is_rule"
  # e: the credential on the terminal LAST, only when step c wrote the marker in THIS run
  if [ "$is_show" -eq 1 ]; then
    if sum_tty_credential "$is_tok"; then sum_token_pair "Token file (@M):"; else sum_token_pair "Credential could not be shown. It is in this file (@M):"; fi
    exec 4>&-
  fi
  return 0
}

# ---- the sequence ----------------------------------------------------------------------------------------------------------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || stop "$EX_MACHINE" not_root "" "run as a normal user: Docker Desktop runs as you"
token_nonprivate_warn
# A FINISHED install (every check of install_finished passes) is recognised FIRST, before steps 1 and 2: the machine look would call our own running stack on the port a blocking finding, and
# a second run changes nothing (G5). It says what is installed and exits 0. Anything else runs the whole sequence below, which is idempotent step by step. A reissue is never "finished".
# THE FETCH FILE (the maintainer (C)): a RELEASE was asked for (--release, --from or --base-url) but the shared fetch file is not part of this build (a checkout has none beside mac/): FAIL CLOSED, BEFORE anything is looked at, fetched or unpacked.
if { [ "$release_given" -eq 1 ] || [ "$from_given" -eq 1 ] || [ "$base_given" -eq 1 ]; } && ! command -v rel_fetch >/dev/null 2>&1; then
  stop "$EX_TRUST" trust_missing "" "a release was asked for (--release, --from or --base-url) but the release fetch and verification code is not part of this build"
fi
# THE PREREQUISITE STEP (, the CTO): look (read-only), PLAN (always printed), consent, install what is missing (Homebrew, its GNU tools and python, Docker Desktop), look again. A reissue needs none of it. It runs BEFORE the seams below:
# the seams refuse a missing Homebrew tool, so the tools are installed first and the seams are armed on what is then there. A look that finds nothing missing prints nothing and asks nothing.
if [ "$reissue" -eq 0 ] && command -v prereq_step >/dev/null 2>&1; then
  if command -v rel_fetch >/dev/null 2>&1; then pq_need_tools=1; fi
  if command -v verify_release_dir >/dev/null 2>&1; then pq_need_python=1; fi
  early_refusals   # (the maintainer -MIKE-01) every read-only refusal that needs no missing tool, BEFORE anything can be installed
  if command -v rel_fetch >/dev/null 2>&1 && command -v verify_release_dir >/dev/null 2>&1 && pq_tools_present; then
    seams_arm_once; py_pick || stop "$EX_PREREQ" python_missing "" "python3 is not usable here (Homebrew's python, or a real python3 on PATH, never Apple's stub): the release check cannot run"
    proof_installed   # the installed release is proven BEFORE the plan, when the tools for it are already there
  fi
  prereq_step
  pin_docker
  if [ -n "$PQ_SHORT" ]; then sum_set 2 ok "installed: $PQ_SHORT"; else sum_set 2 ok "nothing to install"; fi
elif [ "$reissue" -eq 1 ]; then sum_set 2 skipped "not needed for a new token"
else sum_set 2 skipped "not part of this build"; fi
# THE SEAMS (the maintainer (B)): when the shared fetch file is joined, its tools are checked, and redefined, BEFORE anything of it runs (the finished check below verifies a release with them).
if command -v rel_fetch >/dev/null 2>&1; then seams_arm_once; fi
# THE RELEASE CHECK READS THE MANIFEST WITH python3 (verify_release_dir; "unknown is not success"): on a Mac without the Command Line Tools /usr/bin/python3 is a stub that opens an install dialog, so it is judged HERE, before anything of the release is read or fetched
MAC_PYTHON=""
if [ "$reissue" -eq 0 ] && command -v verify_release_dir >/dev/null 2>&1; then
  py_pick || stop "$EX_PREREQ" python_missing "" "python3 is not usable here (Homebrew's python, or a real python3 on PATH, never Apple's stub): the release check cannot run"
fi
if [ "$reissue" -eq 0 ] && [ "$inst_cred_given" -eq 0 ] && install_finished; then   # (0.2.3 H4) with the installation credential option the whole idempotent sequence runs, so the step is reached
  # the three tests are MEASURED FIRST: 'healthy' and 'done' are said only after them, and a failing check never follows a success line (SPEC r1, the maintainer LSUM-MIKE-03)
  install_end again
  EH_ON=1; exit 0
fi
home_check
early_refusals   # (again: the same read-only refusals, cheap; the first run of them was BEFORE the prerequisite step)
proof_installed
# A release to install: --release V, the fetch functions joined, and none installed in this home (an installed one of that version is not fetched again).
need_fetch=0
if [ "$reissue" -eq 0 ] && [ -n "$CORTEX_RELEASE" ] && command -v rel_fetch >/dev/null 2>&1; then
  valid_semver "$CORTEX_RELEASE" || stop "$EX_USAGE" step_status "release" "the release $CORTEX_RELEASE is not a SemVer"
  [ -f "$home_dir/current/stack.env" ] || need_fetch=1
fi
# The order of on a Mac: 0 the GNU tools behind the seams (above, when the fetch file is joined), 1 the machine look (check-only: it changes nothing), 2 the trust tools, 3 fetch and trust in the stage, 4 unpack and load.
# A reissue needs none of them. A fetch that cannot be verified is not made (FAIL CLOSED: no rel_trust, rel_unpack or rel_load = no fetch).
if [ "$reissue" -eq 0 ]; then
  if command -v machine_look >/dev/null 2>&1; then
    cur_step=machine_look cur_default=$EX_MACHINE cur_allowed="$EX_MACHINE $EX_PREREQ"   # the maintainer's r4: a failed diagnostic output returns EX_PREREQ, which passes through
    machine_look
    cur_step=""; arm_traps; PATH=$SAFE_PATH; export PATH
    sum_set 1 ok "$(sum_step1_detail)"
  else sum_set 1 skipped "no machine look in this build"; fi
  if [ "$need_fetch" -eq 1 ]; then
    { command -v rel_trust >/dev/null 2>&1 && command -v rel_unpack >/dev/null 2>&1 && command -v rel_load >/dev/null 2>&1; } || stop "$EX_TRUST" trust_missing "" "this build has no rel_trust, rel_unpack or rel_load: it cannot verify or unpack a release"
    anchor_ok || stop "$EX_TRUST" anchor_unusable "" "this installer carries no usable trust anchor, so it will not fetch a release"
    trust_tools_ok
    stage_make
    run_step "$EX_FETCH" "$EX_FETCH" rel_fetch_noproxy "$CORTEX_RELEASE" "$CORTEX_STAGE_DIR"
    run_step "$EX_TRUST" "$EX_TRUST $EX_FETCH" rel_trust "$CORTEX_RELEASE" "$CORTEX_STAGE_DIR" "$key_file" "$CORTEX_ANCHOR_PRINCIPAL" "$CORTEX_ANCHOR_FPR"
    sum_set 3 ok "signed by $(sum_fpr "$CORTEX_ANCHOR_FPR")"
    anchor_remove
  fi
fi
[ -n "$DOCKER_BIN" ] || stop "$EX_PREREQ" docker_not_found "" "Docker Desktop is not installed"   # (the machine look says so first; this stands for a build whose look is replaced)
if [ "$need_fetch" -eq 1 ]; then
  home_make
  run_step "$EX_FETCH" "$EX_FETCH $EX_TRUST" rel_unpack "$CORTEX_RELEASE" "$CORTEX_STAGE_DIR" "$home_dir"
  run_step "$EX_FETCH" "$EX_FETCH" rel_load "$CORTEX_RELEASE" "$CORTEX_STAGE_DIR" "$home_dir"
  stage_cleanup
  [ -f "$home_dir/current/stack.env" ] || stop "$EX_FETCH" release_incomplete "$home_dir/current/stack.env" "the release was not laid down: $home_dir/current/stack.env is missing"
fi
[ -f "$home_dir/current/stack.env" ] || stop "$EX_FETCH" release_not_installed "" "no release is installed in $home_dir and none was asked for (--release)"
if [ "$need_fetch" -ne 1 ]; then sum_set 3 "ok (already done)" ""; fi
release_mode=1; rel_dir="$home_dir/current"
read_stack_env "$rel_dir/stack.env" || { msg stack_env_bad || :; fail "$EX_FETCH" "the release at $rel_dir has a stack.env that cannot be used ($STACK_WHY); nothing was started"; }
CORTEX_VERSION=$sv; CORTEX_SERVER_IMAGE=$ss; CORTEX_DB_IMAGE=$sd; export CORTEX_VERSION CORTEX_SERVER_IMAGE CORTEX_DB_IMAGE
# step 4 (addendum 2 rule 2, the maintainer item 12): the two images by their digests, each shortened (last part of the name, '@sha256:', 12 hex digits, '...'), never split
if [ "$need_fetch" -eq 1 ]; then sum_set 4 ok "server $(sum_digest "$ss"), db $(sum_digest "$sd")"; else sum_set 4 "ok (already done)" "server $(sum_digest "$ss"), db $(sum_digest "$sd")"; fi
[ "$reissue" -eq 1 ] || release_verified "$sv" || stop "$EX_FETCH" release_unverified "$sv" "the installed release $sv could not be verified; nothing was started"

# ---- preflight: the backup scripts (piece 12, the maintainer) must be there before anything is made or started: a release carries them in bin/.
scripts_src="$rel_dir/bin"
if [ "$reissue" -eq 0 ] && [ "$without_backups" -eq 0 ]; then
  for f in $backup_scripts; do [ -f "$scripts_src/$f" ] || stop "$EX_FETCH" release_incomplete "$f in $scripts_src" "backup script $f is missing in $scripts_src"; done
fi

home_make

# ---- reissue: only a new token for an existing, healthy stack -----------------------------------------------------
if [ "$reissue" -eq 1 ]; then
  wait_healthy cv2-s5-db cv2-s5-server
  new="$home_dir/$lead.token.$(date -u +%Y%m%dT%H%M%SZ)"
  [ ! -e "$new" ] || stop "$EX_WORKER" token_exists "" "a token file with this time stamp already exists; try again in a second"
  mint_token "$new"
  echo "install: a new token file was made (mode 600); its path is named below. The old token is superseded: update CORTEX_TOKEN_FILE to that path."
  # (the maintainer, the maintainer item 9) a reissue renders the FULL measured summary like an install's end: the tests (health, the containers, the sign-in with the NEW token as the lead of THIS project, bound to the project's id), then the credential section and the ONE pair by addendum 1; the reservation of the mint is held until all of it is written (the exit handler releases it, last)
  sum_set 7 ok "$(sum_mode "$new"), path below"
  install_end reissue "$new"
  EH_ON=1; exit 0
fi

# ---- secrets: random values into FILES under <home>/secrets (the maintainer's M-1b: Docker Compose reads them as file secrets; the override names db-superuser, owner-password and app-password) ----------------
# A 0700 directory of yours; each file 64 hex characters, made under umask 077 by a temporary name and a rename; the MODE is a DRAFT (the maintainer's or the maintainer's decision): Compose ignores uid, gid and mode of a FILE secret, so the container
# sees the host file's own mode, and the server's and the database's users must be able to read it. An existing file is VERIFIED (a plain file of yours, 64 hex characters), never replaced and never deleted.
secrets_dir="$home_dir/secrets"
[ ! -L "$secrets_dir" ] || stop "$EX_START" dir_symlink "$secrets_dir" "$secrets_dir is a symbolic link; it must be a real directory (a link could point anywhere)"
[ -d "$secrets_dir" ] || { mkdir "$secrets_dir" && chmod 0700 "$secrets_dir"; } || stop "$EX_START" cannot_write "$secrets_dir" "cannot create $secrets_dir"
{ [ -O "$secrets_dir" ] && [ "$(mode_of "$secrets_dir")" = 700 ]; } || stop "$EX_START" secret_unreadable "$secrets_dir" "$secrets_dir is not a 0700 directory of yours"
make_secret() {   # make_secret NAME
  ms_f="$secrets_dir/$1"
  if [ -e "$ms_f" ] || [ -L "$ms_f" ]; then
    { [ -f "$ms_f" ] && [ ! -L "$ms_f" ] && [ -O "$ms_f" ]; } || stop "$EX_START" secret_unreadable "$1" "the secret $1 exists but is not a plain file of yours"
    ms_v=$(cat "$ms_f" 2>/dev/null) || ms_v=""
    case $ms_v in ""|*[!0123456789abcdef]*) ms_v=""; stop "$EX_START" secret_unreadable "$1" "the secret $1 exists but is empty or could not be read" ;; esac
    [ "${#ms_v}" -eq 64 ] || { ms_v=""; stop "$EX_START" secret_unreadable "$1" "the secret $1 exists but is not 64 characters"; }
    ms_v=""
    return 0
  fi
  die_code=$EX_START die_id=no_random die_arg=
  # the pipeline hides a failing head, so the value is checked (64 hex characters) before it becomes a file
  val=$(head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')
  case $val in *[!0123456789abcdef]*) val=""; die "could not read random bytes for secret $1" ;; esac
  [ "${#val}" -eq 64 ] || { val=""; die "could not read random bytes for secret $1"; }
  rm -f "$ms_f.new" || { val=""; stop "$EX_START" secret_create_failed "$1" "cannot remove the old $ms_f.new"; }
  { printf '%s' "$val" > "$ms_f.new" && chmod "$SECRET_FILE_MODE" "$ms_f.new" && mv "$ms_f.new" "$ms_f"; } || { val=""; rm -f "$ms_f.new" || :; stop "$EX_START" secret_create_failed "$1" "the secret file $1 could not be written"; }
  val=""
}
make_secret db-superuser
make_secret owner-password
make_secret app-password

# ---- config: mounted, never baked --------------------------------------------------------------------------------
[ -f "$home_dir/cortex.toml" ] || { cp "$rel_dir/cortex.toml.example" "$home_dir/cortex.toml" && chmod 644 "$home_dir/cortex.toml"; } || stop "$EX_START" cannot_write "$home_dir/cortex.toml" "cannot write the config $home_dir/cortex.toml"
CORTEX_CONFIG="$home_dir/cortex.toml"; export CORTEX_CONFIG
CORTEX_PORT=$port; export CORTEX_PORT
CORTEX_SECRETS_DIR=$secrets_dir; export CORTEX_SECRETS_DIR   # the Docker Desktop override reads the three file secrets from here

# ---- the dump directories (piece 12) and the git sha of the build ------------------------------------------------------
# <home>/dumps: cortex-dump writes its sets here. PRIVATE (the maintainer, option C): 0700 when WE make it, and it is mounted into NO container. An existing
# directory keeps its files and its mode.
[ ! -L "$home_dir/dumps" ] || stop "$EX_START" dir_symlink "$home_dir/dumps" "$home_dir/dumps is a symbolic link; it must be a real directory (a link could point anywhere)"
[ -d "$home_dir/dumps" ] || { mkdir "$home_dir/dumps" && chmod 0700 "$home_dir/dumps"; } || stop "$EX_START" cannot_write "$home_dir/dumps" "cannot create $home_dir/dumps"
# <home>/dump-status: the ONLY dump thing the server sees, read-only at /var/lib/cortex-dumps. It holds LAST_GOOD alone (cortex-dump writes a temporary
# file inside it with the final mode 0644 and renames it). 0755 so any uid in the container can read it and only the owner can write it. An existing
# directory keeps its files and its mode.
[ ! -L "$home_dir/dump-status" ] || stop "$EX_START" dir_symlink "$home_dir/dump-status" "$home_dir/dump-status is a symbolic link; it must be a real directory (the server reads it, and a link to the private dumps would show it everything)"
[ -d "$home_dir/dump-status" ] || { mkdir "$home_dir/dump-status" && chmod 0755 "$home_dir/dump-status"; } || stop "$EX_START" cannot_write "$home_dir/dump-status" "cannot create $home_dir/dump-status"
CORTEX_DUMP_STATUS="$home_dir/dump-status"; export CORTEX_DUMP_STATUS
unset CORTEX_DUMPS   # compose has no use for the private tree; a stale value from the environment is not passed on
# `cortex-server --version` shows the release (a release has no checkout to name): nothing from the environment.
CORTEX_GIT_SHA=unknown; export CORTEX_GIT_SHA

# ---- the backup scripts into <home>/bin, 0755, by a temporary name and a rename (the units run cortex-dump, cortex-dump-status and cortex-dump-alert from here;
# cortex upgrade needs the installed cortex-dump before it takes a dump)
mkdir -p "$home_dir/bin" || stop "$EX_START" cannot_write "$home_dir/bin" "cannot create $home_dir/bin"
for f in $backup_scripts; do
  [ "$without_backups" -eq 0 ] || [ -f "$scripts_src/$f" ] || continue
  cp "$scripts_src/$f" "$home_dir/bin/$f.new" && chmod 0755 "$home_dir/bin/$f.new" && mv -f "$home_dir/bin/$f.new" "$home_dir/bin/$f" || stop "$EX_START" cannot_write "$home_dir/bin" "cannot install $f into $home_dir/bin"
done

# launchd-run (the maintainer's M-1c) stands in for OnFailure= and ExecStartPost= and is run by the agents from <home>/bin: the same temporary name and rename. Only the agents use it.
if [ "$without_backups" -eq 0 ]; then
  lr_src="$here/../scripts/launchd-run"
  [ -f "$lr_src" ] || stop "$EX_FETCH" release_incomplete "launchd-run in $here/../scripts" "the backup helper launchd-run is missing in $here/../scripts"
  cp "$lr_src" "$home_dir/bin/launchd-run.new" && chmod 0755 "$home_dir/bin/launchd-run.new" && mv -f "$home_dir/bin/launchd-run.new" "$home_dir/bin/launchd-run" || stop "$EX_START" cannot_write "$home_dir/bin" "cannot install launchd-run into $home_dir/bin"
fi
if [ "$start" -ne 1 ]; then   # (the maintainer, SUM-2) a step that did not run is never ok: the steps reached, then the four that were not run, as 'skipped'
  echo "install: secrets and config are ready; --no-start given, nothing started."
  for ns_n in 5 6 7 8; do sum_set "$ns_n" skipped "--no-start"; done
  say " What was done"; sum_steps_text | while IFS= read -r ns_l; do say "$ns_l"; done
  EH_ON=1; exit 0
fi

# ---- start, then wait (bounded) for both containers --------------------------------------------------------------
# The module ids come from the mounted config's single-line [modules] enabled list, so the roles match the build.
# Only the [modules] table counts: an "enabled" list in another table is not a module list (the maintainer N17). One line, no multi-line arrays.
die_code=$EX_START die_id=config_modules die_arg=
raw=$(awk '
  /^[[:space:]]*\[/ { t = $0; gsub(/[[:space:]]/, "", t); in_mod = (t == "[modules]"); next }
  in_mod && /^[[:space:]]*enabled[[:space:]]*=/ { if (index($0, "]") == 0) { print "M:"; exit } line = $0; sub(/^[^[]*\[/, "", line); sub(/\].*$/, "", line); gsub(/["[:space:]]/, "", line); gsub(/,/, " ", line); print "F:" line; exit }
' "$CORTEX_CONFIG")
[ -n "$raw" ] || die "no [modules] enabled list (one line) found in $CORTEX_CONFIG"
case $raw in "M:") die "the [modules] enabled list in $CORTEX_CONFIG must be on one line" ;; esac
modules=${raw#F:}
[ -n "$modules" ] || die "the [modules] enabled list in $CORTEX_CONFIG is empty"
for id in $modules; do
  case $id in ""|[!abcdefghijklmnopqrstuvwxyz]*|*[!abcdefghijklmnopqrstuvwxyz0123456789_]*) die "invalid module id in $CORTEX_CONFIG: $(printf '%.40s' "$id")" ;; esac
  [ "${#id}" -le 32 ] || die "invalid module id in $CORTEX_CONFIG (longer than 32 characters)"
done

# 1. the database alone, 2. the module roles (a superuser step, before any migration), 3. migrate and the server (the release's images are LOADED: nothing is built on a Mac)
# The rendering gate (the maintainer's scripts/docker-compose-render) asks Docker for the MERGED configuration of compose.yml and the Docker Desktop override and fails if anything of the base's hardening was weakened; it starts nothing. ONCE, BEFORE the first up.
# It reads CORTEX_SECRETS_DIR, CORTEX_CONFIG, CORTEX_DUMP_STATUS and CORTEX_SERVER_IMAGE (all four are exported by now).
render_tool="$rel_dir/bin/docker-compose-render"; [ -f "$render_tool" ] || render_tool="$here/../scripts/docker-compose-render"   # the release carries it in bin/ (a downloaded install.sh has no scripts/ beside it); the checkout has it beside
#: the lint runs with the python3 the release check picked (MAC_PYTHON, trusted: Homebrew's at its fixed path, or a real one on PATH): the render tool names python3 by PATH, so it gets a PRIVATE directory of one link, python3 to that file, first on ITS PATH only (Homebrew's whole bin never goes on a PATH)
render_path=$SAFE_PATH
if [ -n "$MAC_PYTHON" ] || py_usable; then
  render_lint=--lint
  if [ -n "$MAC_PYTHON" ]; then
    lint_made=$(mktemp -d "$home_dir/.cortex-install-lint.XXXXXXXX") || stop "$EX_START" shim_failed "$home_dir" "cannot make the helper directory in $home_dir"
    ln -s "$MAC_PYTHON" "$lint_made/python3" || stop "$EX_START" shim_failed "$lint_made" "cannot write the python3 link in $lint_made"
    render_path="$lint_made:$SAFE_PATH"
  fi
else render_lint=""; say "install: the hardening lint of the rendered configuration was NOT run: no usable python3 here (Homebrew's python or a real python3); Docker rendered the files and nothing was started"; fi
PATH="$render_path" sh "$render_tool" --base "$rel_dir/compose.yml" --override "$rel_dir/docker/compose.docker.yml" $render_lint >/dev/null || stop "$EX_START" render_failed "" "the Docker Desktop configuration failed its own check (see the output above); nothing was started"
case ${lint_made##*/} in .cortex-install-lint.????????) { [ -d "$lint_made" ] && [ ! -L "$lint_made" ]; } && rm -rf -- "$lint_made" || : ;; esac
lint_made=""
compose_run up -d db || stop "$EX_START" compose_up_failed "" "compose up failed for the database (see the output above)"
wait_healthy cv2-s5-db
# The initdb auth flags act on a FRESH cluster only, so read the EFFECTIVE rules, not the environment (the maintainer): a database created before the flags may still
# trust. Refuse it: change nothing IN THE DATABASE and never delete or recreate a volume to fix it. This point is reached after the home, the secrets, the configuration, the backup scripts and the database start (, the maintainer E01-SAM01, as the Linux installer): the three messages below say what the refusal did not touch and that what is made stays in place, never 'nothing was changed'.
die_code=$EX_START die_id=db_unreadable die_arg=
trust_rules=$(docker exec -i --user postgres cv2-s5-db psql -U postgres -d cortex -tAc "select count(*) from pg_hba_file_rules where auth_method = 'trust' or error is not null" 2>/dev/null) || die "could not read the database's access rules: check docker logs cv2-s5-db, then run this installer again (that is safe); this refusal did not touch the database's rules, data or volume, and what the installer has made so far stays in place"
case $trust_rules in ""|*[!0123456789]*) die "could not read a count of trust rules from the database (got: $(printf '%.20s' "$trust_rules")): check docker logs cv2-s5-db, then run this installer again (that is safe); this refusal did not touch the database's rules, data or volume, and what the installer has made so far stays in place" ;; esac
[ "$trust_rules" -eq 0 ] || stop "$EX_START" db_trust "" "the database has $trust_rules trust or broken pg_hba rule(s) (it was created before the auth flags); this refusal did not touch the database's rules, data or volume, and what the installer has made so far stays in place. See S5-PEER-AUTH-MAP.md for the explicit step; do not delete the volume"
# THE ROLES STEP: deploy/db-roles.sh (a Linux file, NOT changed here) runs `podman exec... psql` and finds podman by PATH. A private directory of ours (0700, inside the home, removed on every exit) holds ONE helper named podman
# that runs the pinned docker with the same arguments; only this one call gets that directory first on its PATH. No Linux byte changes for it (the alternative is a runtime variable in db-roles.sh: a Linux change first).
case $DOCKER_BIN in *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/+-]*) stop "$EX_START" docker_path_unsafe "$DOCKER_BIN" "the docker path holds a character that is not passed on" ;; esac
shim_made=$(mktemp -d "$home_dir/.cortex-install-shim.XXXXXXXX") || stop "$EX_START" shim_failed "$home_dir" "cannot make the helper directory in $home_dir"
{ printf '#!/bin/sh\nexec %s "$@"\n' "$DOCKER_BIN" > "$shim_made/podman" && chmod 0700 "$shim_made/podman"; } || stop "$EX_START" shim_failed "$shim_made" "cannot write the helper in $shim_made"
# the maintainer: the CALLER passes the absolute deadline E (epoch seconds); db-roles.sh reads no clock of its own and refuses to commit past E - 9. There is no engine here, so this script is the caller: now + 60 s.
# The PLATFORM role (the Linux candidate's defect J, the maintainer's first real install 9 Nov): the platform migration grants to cortex_m_platform, which no enabled module is: the roles step makes it too (db-roles.sh makes a role for any valid id).
roles_platform=platform
# shellcheck disable=SC2086
PATH="$shim_made:$SAFE_PATH" sh "$rel_dir/db-roles.sh" --deadline "$(( $(date +%s) + 60 ))" $modules $roles_platform || stop "$EX_START" roles_failed "" "creating the module roles failed (see above); nothing else was started"
case ${shim_made##*/} in .cortex-install-shim.????????) { [ -d "$shim_made" ] && [ ! -L "$shim_made" ]; } && rm -rf -- "$shim_made" || : ;; esac
shim_made=""
up_ok=1
compose_run up -d || up_ok=0
# migrate is a one-shot: it has no health status, so read its exit code. The server waits for it, so a failure stops here.
if pq_inspect '{{.State.Status}} {{.State.ExitCode}}' cv2-s5-migrate; then migrate_state=$PQ_OUTTXT; else migrate_state=missing; fi
case $migrate_state in
  "exited 0") ;;
  "exited "*) stop "$EX_START" migrate_failed "$migrate_state" "the migrations failed ($migrate_state); the server was not started (see: docker logs cv2-s5-migrate)" ;;
esac
[ "$up_ok" -eq 1 ] || stop "$EX_START" compose_up_failed "" "compose up failed (see the output above)"
wait_healthy cv2-s5-db cv2-s5-server
sum_set 5 ok "2 of 2 healthy"

# ---- the first lead token: minted once, in memory (tmpfs), piped out into a 0600 file -----------------------------
token="$home_dir/$lead.token"
if [ -s "$token" ]; then
  chmod 0600 "$token" || stop "$EX_WORKER" cannot_write "$token" "cannot set the mode of $token"
  echo "install: the lead's token file already exists; bootstrap is already done (use --reissue-token for a new one)."
  sum_set 6 "ok (already done)" ""; sum_set 7 "ok (already done)" ""; SUM_TOKEN_PATH=$token
else
  [ ! -e "$token" ] || { echo "install: the lead's token file is empty (a failed earlier run); minting a new token"; rm -f "$token" || stop "$EX_WORKER" cannot_write "$token" "cannot remove the empty $token"; }
  mint_token "$token"
  sum_set 6 ok "project \"$project\", lead \"$lead\""; sum_set 7 ok "$(sum_mode "$token"), path below"; SUM_TOKEN_PATH=$token
fi
[ "$inst_cred_given" != 1 ] || inst_cred_step   # (0.2.3 H4) the installation credential, after the lead's token, inside the mint reservation's window

# ---- the backup agents (piece 12, the maintainer's M-1c scripts/launchd-backup): the two launch agents, loaded into the user's gui domain. THEY RUN ONLY WHILE THIS USER IS LOGGED IN (a missed daily dump is not made up).
# The stack is up by now; if the tool refuses (THE FLOOR: the backup tools are not portable yet) the install fails LOUDLY (a backup that is never scheduled is a data-loss risk: u1, the maintainer's default) and a second run, which repeats all of
# this, finishes the job. --without-backups is a TEST option (argv only): ONE warning, no launchd call, and the closing lines say that the backups are not scheduled.
if [ "$without_backups" -eq 1 ]; then
  warn "the backups are NOT scheduled: no automatic backup exists on the Mac in this release (the backup tools are not available for macOS yet), so the launchd step was skipped; back your data up yourself"
else
  "$here/../scripts/launchd-backup" install --home "$home_dir" --db-container cv2-s5-db || stop "$EX_BACKUP" launchd_failed "" "the launchd backup agents could not be installed (see the message above)"
fi
if [ "$without_backups" != 0 ]; then sum_set 8 "not scheduled" "no automatic backup on the Mac in 0.2.2; back your data up yourself"; else sum_set 8 ok "the two launchd agents"; fi

# ---- step 10: say what happened (the prerequisite file's say_done when the build has it; this file's two lines otherwise)
# say_done takes a FOURTH value, the install log, and refuses an empty one (the Linux candidate's defect N, the maintainer's full pass 9 Nov). This installer keeps NO log of its own (log_line writes only when CORTEX_LOG names a file), so the value is that file
# when CORTEX_LOG is set and the plain word none when it is not.
install_end fresh
[ "$inst_cred_published" != 1 ] || inst_cred_end   # (0.2.3 H4) the installation credential's display and pair, after the lead's
EH_ON=1   # (the maintainer ) the NORMAL end marks the exit handler active before the shell ends: a signal in the handler's first instructions is only recorded
