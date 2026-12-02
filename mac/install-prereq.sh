# install-prereq.sh: the CHECK-ONLY prerequisite include of the Mac installer (the maintainer (A), the maintainer ). Sourced by install-mac.sh, never run alone; it has no shebang and no 'set'.
# It LOOKS at this Mac and CHANGES NOTHING: no sudo, no installer, no download, no file, no setting. It makes NO TRUST DECISION (the release check is the shared fetch include's, unchanged).
# What it checks: the install home is under a folder Docker Desktop shares; Docker Desktop is installed and RUNNING; docker compose is version 2 (the override file uses YAML tags that need it); the
# memory Docker Desktop gives its VM is at or above the floor. Every refusal is ONE problem line and ONE fix line (prereq_msg: the installer's msg looks here first) and ends with the exit code of the
# catalogue (EX_MACHINE 2 for the home, EX_PREREQ 3 for Docker Desktop). The Homebrew GNU tools are checked by install-mac.sh itself (its seam block), not here.
# MAC_DOCKER_TEAM_ID: Docker Inc's Apple Team ID. SOURCE (the maintainer, 15 Nov 2026 01:27Z, evidence S5-evidence/-docker-teamid-20261115T0127Z/): Docker's docs pages do NOT publish it; it was READ from the Apple code signature of the file at Docker's own download address
# https://desktop.docker.com/mac/main/arm64/Docker.dmg (CodeDirectory team identifier, and the leaf certificate 'Developer ID Application: Docker Inc (9BNSXJN65R)'); it is NOT yet read from Docker.app itself, and a Mac has not shown it (the kit's K1 can: codesign -dv).
# DRAFT FLOORS (ASK-A-MAC, NOT RUN on a Mac): the memory floor is the maintainer's M-1b figure (3.5 GB of limits) and the Compose floor is 2.24.4, the first version that has the YAML tags the override uses (the maintainer MAC-MIKE-01: a major.minor floor of 2.24 let 2.24.0 to 2.24.3 through; the PATCH is compared too).
prereq_floors() { MAC_MEM_FLOOR_MIB=3584; MAC_COMPOSE_FLOOR_MAJOR=2; MAC_COMPOSE_FLOOR_MINOR=24; MAC_COMPOSE_FLOOR_PATCH=4; MAC_DOCKER_TEAM_ID=9BNSXJN65R; MAC_DOCKER_DMG_URL=https://desktop.docker.com/mac/main/arm64/Docker.dmg; MAC_BREW_SCRIPT_URL=https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh; }   # a function: an included source holds functions only (S5-10), sourcing it runs nothing
prereq_msg() {
  prereq_floors
  pm_again="then run this installer again"
  case $1 in
    home_not_shared) pm_cause="the install home is not under a folder that Docker Desktop shares with its containers${2:+ ($2)}"; pm_fix="choose a --home under /Users, /Volumes, /private, /tmp or /var/folders (the folders Docker Desktop shares by default), or add the folder under Docker Desktop > Settings > Resources > File sharing, $pm_again" ;;
    docker_missing) pm_cause="Docker Desktop is not installed (no docker command was found)"; pm_fix="run this installer without --check and agree to its plan (it installs Docker Desktop from docker.com), or install Docker Desktop yourself and start it, $pm_again" ;;
    arch_unsupported) pm_cause="this installer is for Apple-silicon Macs (arm64) and this Mac reports ${2:-another processor}"; pm_fix="use an Apple-silicon Mac (this release has no Intel build); on an Apple-silicon Mac, open a terminal that does not run under Rosetta, $pm_again" ;;
    not_admin) pm_cause="installing ${2:-the missing software} needs an administrator of this Mac, and this user is not one"; pm_fix="run this installer as an administrator of this Mac, or ask one to install ${2:-it}, $pm_again" ;;
    no_tty) pm_cause="a terminal is required to confirm the plan of changes to this Mac"; pm_fix="run again from a terminal, or with --yes to accept the printed plan (--yes never gives a password, never accepts a licence)" ;;
    consent_declined) pm_cause="the plan of changes to this Mac was not approved; nothing was changed"; pm_fix="read the plan again and answer y when you agree, $pm_again" ;;
    script_needs_person) pm_cause="Homebrew's installer is a script that this installer does not sign: it needs your own yes at a terminal, even with --yes, and there is no terminal"; pm_fix="run this installer from a terminal, or install Homebrew yourself from brew.sh, $pm_again" ;;
    script_declined) pm_cause="you did not agree to run Homebrew's installer script; nothing was changed"; pm_fix="answer y at that question to let this installer install Homebrew, or install Homebrew yourself from brew.sh, $pm_again" ;;
    sudo_failed) pm_cause="sudo did not give this installer administrator rights${2:+ ($2)}"; pm_fix="check that you are an administrator of this Mac and type your own password when sudo asks for it, $pm_again" ;;
    brew_download_failed) pm_cause="Homebrew's installer script could not be downloaded${2:+ ($2)}"; pm_fix="check the network (and any proxy), $pm_again" ;;
    brew_failed) pm_cause="Homebrew's installer ended with an error${2:+ (status $2)}"; pm_fix="read its output above and fix what it names, $pm_again: it continues where it stopped" ;;
    brew_missing) pm_cause="Homebrew's installer finished but $MAC_BREW_BIN is not there"; pm_fix="read its output above, or install Homebrew yourself from brew.sh, $pm_again" ;;
    formulae_failed) pm_cause="brew could not install ${2:-the GNU tools and python}"; pm_fix="read the brew output above and fix what it names (brew doctor helps), $pm_again" ;;
    formulae_missing) pm_cause="brew finished but ${2:-a tool} is still missing at its fixed place"; pm_fix="run brew doctor and read its output, $pm_again" ;;
    tmp_unsafe) pm_cause="the place for the downloads (${2:-TMPDIR}) could be replaced by another user: it, or a directory above it, can be written by others and is not sticky"; pm_fix="set TMPDIR to a directory that only you can write (one under your home is fine), $pm_again" ;;
    docker_download_failed) pm_cause="the Docker Desktop disk image could not be downloaded${2:+ ($2)}"; pm_fix="check the network (and any proxy) and the free disk space, or install Docker Desktop yourself from docker.com, $pm_again" ;;
    docker_mount_failed) pm_cause="the Docker Desktop disk image could not be opened${2:+ ($2)}"; pm_fix="check the free disk space, or install Docker Desktop yourself from docker.com, $pm_again" ;;
    docker_signature) pm_cause="the Docker Desktop download did not pass the signature check${2:+ ($2)}: it was NOT installed"; pm_fix="do not install it by hand either: report this message, or download Docker Desktop from docker.com in a browser and check it, $pm_again" ;;
    docker_install_failed) pm_cause="Docker's own install command failed${2:+ (status $2)}"; pm_fix="read its output above and fix what it names, $pm_again" ;;
    docker_app_missing) pm_cause="Docker's install command finished but ${2:-/Applications/Docker.app} is not there"; pm_fix="read its output above, or install Docker Desktop yourself from docker.com, $pm_again" ;;
    docker_open_failed) pm_cause="Docker Desktop could not be started with the open command${2:+ ($2)}"; pm_fix="start Docker Desktop yourself (Applications > Docker) in your logged-in desktop session and wait until it says it is running, $pm_again" ;;
    prereq_incomplete) pm_cause="after the installs this Mac still lacks: ${2:-something}"; pm_fix="read the output above, $pm_again" ;;
    docker_start_timeout) pm_cause="Docker Desktop did not answer within ${2:-the time allowed}: its window is probably waiting for you (its terms of service, a sign-in choice or a macOS dialog)"; pm_fix="look at the Docker Desktop window and answer what it asks (this installer never accepts its terms for you), wait until it says it is running, $pm_again" ;;
    docker_not_desktop) pm_cause="the Docker engine that answers (${2:-docker}) is not Docker Desktop (${3:-its 'Operating System' line does not say Docker Desktop}): this installer is for Docker Desktop and changes nothing for another engine, or when it cannot tell which engine answers"; pm_fix="select Docker Desktop (docker context use desktop-linux) or stop the other engine and start Docker Desktop, or install Docker Desktop from docker.com, $pm_again" ;;
    docker_down) pm_cause="Docker Desktop is installed but not running (the docker command cannot reach it)"; pm_fix="start Docker Desktop, wait until it says it is running, $pm_again" ;;
    compose_missing) pm_cause="docker compose is not available in this Docker Desktop"; pm_fix="update Docker Desktop (it bundles docker compose version 2), $pm_again" ;;
    compose_form) pm_cause="the docker compose version has a form this installer does not recognise${2:+ ($2)}: a pre-release or a build cannot be placed against $MAC_COMPOSE_FLOOR_MAJOR.$MAC_COMPOSE_FLOOR_MINOR.$MAC_COMPOSE_FLOOR_PATCH"; pm_fix="use the docker compose that comes with a Docker Desktop release (a plain version, or one that ends in -desktop.N), $pm_again" ;;
    compose_old) pm_cause="docker compose is older than version $MAC_COMPOSE_FLOOR_MAJOR.$MAC_COMPOSE_FLOOR_MINOR.$MAC_COMPOSE_FLOOR_PATCH${2:+ (found $2)}"; pm_fix="update Docker Desktop to a version that bundles docker compose $MAC_COMPOSE_FLOOR_MAJOR.$MAC_COMPOSE_FLOOR_MINOR.$MAC_COMPOSE_FLOOR_PATCH or newer, $pm_again" ;;
    docker_memory) pm_cause="Docker Desktop gives its virtual machine too little memory${2:+ ($2)}: the stack needs at least $MAC_MEM_FLOOR_MIB MiB"; pm_fix="raise the memory under Docker Desktop > Settings > Resources, apply and restart it, $pm_again" ;;
    docker_memory_unread) pm_cause="the memory of the Docker Desktop virtual machine could not be read from 'docker info'"; pm_fix="check that 'docker info' works and prints a 'Total Memory' line, $pm_again" ;;
    *) return 1 ;;
  esac
  printf 'problem: %s\n' "$pm_cause" >&2
  printf 'fix: %s\n' "$pm_fix" >&2
}
# prereq_mem_mib TEXT: the memory of 'docker info' (the value of its 'Total Memory:' line, such as 7.656GiB or 7840MiB) as whole MiB on stdout, or -1 for text that is not a number with MiB, GiB or TiB.
prereq_mem_mib() {
  LC_ALL=C awk -v s="$1" 'BEGIN { n = s + 0; u = s; sub(/^[0123456789.]+/, "", u); if (s !~ /^[0123456789]/) m = -1; else if (u == "MiB") m = n; else if (u == "GiB") m = n * 1024; else if (u == "TiB") m = n * 1048576; else m = -1; printf "%d\n", m }'
}
# machine_look: the whole look. Called bare by install-mac.sh (its status ends the shell as it is; every refusal goes through stop, which prints the cause and the fix).
# prereq_home_shared: the home is under a folder Docker Desktop shares with its containers (called FIRST by the prerequisite step, so that nothing is installed for a home that would be refused, and again by machine_look)
prereq_home_shared() {
  case $home_dir in /Users/*|/Volumes/*|/private/*|/tmp/*|/var/folders/*) ;; *) stop "$EX_MACHINE" home_not_shared "$home_dir" "the home $home_dir is not under a folder that Docker Desktop shares" ;; esac
}
machine_look() {
  prereq_floors
  prereq_home_shared
  [ -n "$DOCKER_BIN" ] || stop "$EX_PREREQ" docker_missing "" "Docker Desktop is not installed"
  pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" info || stop "$EX_PREREQ" docker_down "" "Docker Desktop is not running"
  pl_info=$PQ_OUTTXT
  pq_is_desktop "$pl_info" || stop "$EX_PREREQ" docker_not_desktop "$DOCKER_BIN" "the engine that answers is not Docker Desktop"
  pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" compose version || stop "$EX_PREREQ" compose_missing "" "docker compose is not available"
  pl_cv=$PQ_OUTTXT
  pl_raw=${pl_cv##*ersion }; pl_raw=${pl_raw#v}; pl_cvn=${pl_raw%%[!0123456789.]*}
  # the text after the numbers: NONE, or Docker Desktop's own stable form -desktop.<digits>; ANYTHING ELSE (-rc1, -beta.1, +dev, a build tag) is refused: a pre-release of 2.24.4 is OLDER than 2.24.4 and nothing proves what another form is (the maintainer, re-read of )
  pl_suf=${pl_raw#"$pl_cvn"}
  case $pl_suf in
    "") ;;
    -desktop.*) case ${pl_suf#-desktop.} in ""|*[!0123456789]*) stop "$EX_PREREQ" compose_form "$pl_cv" "the docker compose version has a suffix this installer does not recognise" ;; esac ;;
    *) stop "$EX_PREREQ" compose_form "$pl_cv" "the docker compose version has a suffix this installer does not recognise" ;;
  esac
  case $pl_cvn in ""|.*|*..*) stop "$EX_PREREQ" compose_old "$pl_cv" "the docker compose version could not be read" ;; esac
  pl_maj=${pl_cvn%%.*}; pl_rest=${pl_cvn#*.}; pl_min=${pl_rest%%.*}
  case $pl_maj in ""|*[!0123456789]*) stop "$EX_PREREQ" compose_old "$pl_cvn" "the docker compose version could not be read" ;; esac
  case $pl_min in ""|*[!0123456789]*) pl_min=0 ;; esac
  case $pl_rest in *.*) pl_pat=${pl_rest#*.}; pl_pat=${pl_pat%%.*} ;; *) pl_pat=0 ;; esac   # a missing or unreadable PATCH counts as 0: it fails closed (below the floor)
  case $pl_pat in ""|*[!0123456789]*) pl_pat=0 ;; esac
  pl_below=0
  if [ "$pl_maj" -lt "$MAC_COMPOSE_FLOOR_MAJOR" ]; then pl_below=1
  elif [ "$pl_maj" -eq "$MAC_COMPOSE_FLOOR_MAJOR" ]; then
    if [ "$pl_min" -lt "$MAC_COMPOSE_FLOOR_MINOR" ]; then pl_below=1
    elif [ "$pl_min" -eq "$MAC_COMPOSE_FLOOR_MINOR" ] && [ "$pl_pat" -lt "$MAC_COMPOSE_FLOOR_PATCH" ]; then pl_below=1
    fi
  fi
  if [ "$pl_below" = 1 ]; then
    stop "$EX_PREREQ" compose_old "$pl_cvn" "docker compose $pl_cvn is older than $MAC_COMPOSE_FLOOR_MAJOR.$MAC_COMPOSE_FLOOR_MINOR.$MAC_COMPOSE_FLOOR_PATCH"
  fi
  pl_mem=$(printf '%s\n' "$pl_info" | sed -n 's/^ *Total Memory: *//p' | sed -n 1p)
  pl_mib=$(prereq_mem_mib "$pl_mem") || pl_mib=-1
  case $pl_mib in ""|-*|*[!0123456789]*) stop "$EX_PREREQ" docker_memory_unread "" "the Docker Desktop memory could not be read" ;; esac
  [ "$pl_mib" -ge "$MAC_MEM_FLOOR_MIB" ] || stop "$EX_PREREQ" docker_memory "$pl_mem" "Docker Desktop's virtual machine has $pl_mem, less than $MAC_MEM_FLOOR_MIB MiB"
}

# ============================================================================================================================================================================================
# (the CTO; the maintainer, the maintainer ): THE PREREQUISITE STEP. LOOK (read-only), PLAN (always printed), CONSENT, INSTALL, LOOK AGAIN. The Mac counterpart of deploy/install-prereq.sh's pattern (check, say plainly, ask, do, check again),
# NOT its code. What it can install: Homebrew (its OFFICIAL script, which this installer does not sign), the formulae coreutils findutils gnu-tar python (Homebrew's own bottles), Docker Desktop (Docker's disk image, its three
# documented commands, NEVER --accept-license), and start Docker Desktop with open. What stays the person's: the administrator password (asked by sudo itself), Docker's licence screen, the plain yes for Homebrew's script (even with --yes),
# any macOS dialog. --yes accepts THE PRINTED PLAN only. NOT RUN ON A MAC: everything here runs only against fakes (ASK-A-MAC).
# Tools are the fixed absolute paths assigned in install-mac.sh (MAC_SUDO, MAC_HDIUTIL, MAC_CODESIGN, MAC_SPCTL, MAC_OPEN, MAC_CURL, MAC_MKTEMP, MAC_SHASUM, MAC_BASH, MAC_BREW_BIN, MAC_PY_BIN, MAC_DOCKER_APP, MAC_TTY).
# ============================================================================================================================================================================================
pq_formula_add() { case " $PQ_FORMULAE " in *" $1 "*) ;; *) PQ_FORMULAE="${PQ_FORMULAE:+$PQ_FORMULAE }$1" ;; esac; }
pq_changed() { pq_nl='
'; PQ_CHANGES="${PQ_CHANGES}${PQ_CHANGES:+$pq_nl}$1"; [ -z "${2:-}" ] || PQ_SHORT="${PQ_SHORT}${PQ_SHORT:+, }$2"; }   # $2: the short name for the install summary
# pq_begin TEXT / pq_end TEXT (the maintainer -MIKE-02): a step that may change the Mac is recorded BEFORE its command runs, as POSSIBLE; a stop reports it so; pq_end records what is known to have been done (and clears the possibility)
pq_begin() { PQ_PENDING=$1; }
pq_end() { pq_changed "$1" "${2:-}"; PQ_PENDING=""; }
# prereq_answers: Docker (by its pinned absolute path) answers 'docker info' within CORTEX_DOCKER_PROBE seconds (default 15)
prereq_answers() { [ -n "$DOCKER_BIN" ] && pq_bounded "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" info; }
# pq_is_desktop TEXT (the maintainer -MIKE-07): the engine that answered is Docker Desktop when its own 'docker info' says so (the 'Operating System:' line reads Docker Desktop); another engine selected by a persistent docker context (Colima, OrbStack, a remote one) answers 'docker info' too and is NOT Docker Desktop
# (the maintainer -MIKE-17) the FIELD, anchored: a line whose text (after its leading blanks) BEGINS 'Operating System: Docker Desktop' and ends or goes on after a blank: the phrase inside another field (a label, a name) is no proof
pq_is_desktop() {
  pd_r=$(printf '%s\n' "$1" | while IFS= read -r pd_l || [ -n "$pd_l" ]; do pd_t=${pd_l#"${pd_l%%[! ]*}"}; case $pd_t in ("Operating System: Docker Desktop"|"Operating System: Docker Desktop "*) echo y; break ;; esac; done)
  [ "$pd_r" = y ]
}
# pq_tools_present: every GNU tool and a python3 are already there (nothing of the plan's Homebrew part is needed): the release proof can run before anything is installed
pq_tools_present() { for pk_t in $MAC_GNU_TOOLS; do gnu_find_tool "$pk_t" || return 1; done; py_present; }
# prereq_cleanup: what THIS run made and still holds, undone best effort on EVERY end (a trapped HUP, INT or TERM too), before sudo's credential is dropped: the disk image this run attached, the private download directory (the maintainer -MIKE-03)
prereq_cleanup() {
  if [ "$PQ_ATTACHED" = 1 ] && [ -n "$PQ_VOLDIR" ]; then prereq_docker_detach; fi   # (a failed eject keeps PQ_ATTACHED: this is its second try; PQ_KEEP then keeps the folder)
  pq_tmp_drop
}
# py_present: a python3 EXISTS (Homebrew's at the fixed path, or a real one on PATH, never Apple's stub); it is not trusted here (py_pick does that)
# (the maintainer -MIKE-08) a python3 is PRESENT only when it RUNS and says Python 3: the fixed Homebrew one (after the same trust check py_pick makes: nothing untrusted is run) or a real one on PATH
py_present() {
  if [ -f "$MAC_PY_BIN" ] && [ -x "$MAC_PY_BIN" ]; then
    gnu_trust_ok python3 "$MAC_PY_BIN"
    ! py_runs "$MAC_PY_BIN" || return 0
  fi
  py_usable
}
# prereq_look: read only. Sets PQ_ITEMS (the ids of what is missing, in the order they are done: brew, formulae, docker_install, docker_start), PQ_FORMULAE and PQ_ADMIN. pq_need_tools and pq_need_python say whether this run needs
# the GNU tools and python3 (a release is to be fetched and checked).
prereq_look() {
  prereq_floors
  PQ_ITEMS="" PQ_FORMULAE="" PQ_ADMIN=0
  case " $(id -Gn 2>/dev/null || :) " in *" admin "*) PQ_ADMIN=1 ;; esac
  if [ "${pq_need_tools:-0}" = 1 ]; then
    for pk_t in $MAC_GNU_TOOLS; do gnu_find_tool "$pk_t" || pq_formula_add "$(gnu_formula "$pk_t")"; done
  fi
  if [ "${pq_need_python:-0}" = 1 ] && ! py_present; then pq_formula_add python; fi
  if [ -n "$PQ_FORMULAE" ]; then
    [ -x "$MAC_BREW_BIN" ] || PQ_ITEMS="brew"
    PQ_ITEMS="${PQ_ITEMS}${PQ_ITEMS:+ }formulae"
  fi
  # Docker Desktop is the APP (the maintainer -MIKE-05): its presence is read from the app, never from a docker program on PATH, and every probe is bounded (-MIKE-04)
  PQ_OTHER_ENGINE=0; pl_ans=0; pl_desk=0
  if [ -n "$DOCKER_BIN" ] && pq_out "${CORTEX_DOCKER_PROBE:-15}" "$DOCKER_BIN" info; then pl_ans=1; if pq_is_desktop "$PQ_OUTTXT"; then pl_desk=1; fi; fi   # ONE bounded call: it answers, and who answers
  if [ -d "$MAC_DOCKER_APP" ]; then
    if [ "$pl_ans" = 0 ]; then PQ_ITEMS="${PQ_ITEMS}${PQ_ITEMS:+ }docker_start"
    elif [ "$pl_desk" = 0 ]; then PQ_OTHER_ENGINE=1   # Docker Desktop is installed but ANOTHER engine answers (a persistent docker context selects it): refused, not used (the maintainer -MIKE-07)
    fi
  elif [ "$pl_ans" = 1 ]; then
    PQ_OTHER_ENGINE=1   # a Docker engine answers but there is no Docker Desktop: refused by prereq_engine_check (nothing is planned for another engine)
  else
    PQ_ITEMS="${PQ_ITEMS}${PQ_ITEMS:+ }docker_install docker_start"   # no app: install it, whether or not a stale docker program is on PATH
  fi
}
# prereq_engine_check: a docker engine that answers while Docker Desktop is not installed is not ours to plan for: ONE problem, ONE fix, nothing changed
prereq_engine_check() { [ "$PQ_OTHER_ENGINE" != 1 ] || stop "$EX_PREREQ" docker_not_desktop "$DOCKER_BIN" "the Docker engine that answers is not Docker Desktop"; }
# pq_has ID: the plan holds the item
pq_has() { case " $PQ_ITEMS " in *" $1 "*) return 0 ;; esac; return 1; }
# prereq_plan_print: ALWAYS printed before anything is changed, even with --yes: for each item what runs, where it comes from, what it needs from the person and what it changes. $1 = the heading.
prereq_plan_print() {
  say "$1"
  pp_n=0
  if pq_has brew; then
    pp_n=$((pp_n + 1))
    say "install:   $pp_n. install Homebrew (the package manager), from github.com/Homebrew"
    say "install:        runs: your sudo password check, then Homebrew's own installer script ($MAC_BREW_SCRIPT_URL) with NONINTERACTIVE=1"
    say "install:        needs: your administrator password (typed to sudo, never to this installer). Homebrew's installer ALSO installs Apple's Command Line Tools if they are missing (a large download)."
    say "install:        changes: creates $MAC_BREW_PREFIX and files under /etc/paths.d. THIS SCRIPT IS NOT SIGNED BY US and its address always serves its latest version: you are asked for a plain yes at this step, even with --yes."
  fi
  if pq_has formulae; then
    pp_n=$((pp_n + 1))
    say "install:   $pp_n. install with Homebrew: $PQ_FORMULAE (Homebrew's own bottles; undo with brew uninstall)"
    say "install:        runs: $MAC_BREW_BIN install $PQ_FORMULAE (as you, no sudo)"
    say "install:        needs: nothing from you if the network works. changes: files under $MAC_BREW_PREFIX only."
  fi
  if pq_has docker_install; then
    pp_n=$((pp_n + 1))
    say "install:   $pp_n. install Docker Desktop, from docker.com (Docker's own disk image)"
    say "install:        runs: download $MAC_DOCKER_DMG_URL, check Apple's signature on the app inside (codesign and spctl, team $MAC_DOCKER_TEAM_ID), then Docker's three documented commands with sudo: hdiutil attach, the app's install --user=$(id -un 2>/dev/null || echo you), hdiutil detach"
    say "install:        needs: your administrator password. This installer NEVER passes --accept-license: Docker Desktop shows its terms at its first start and you accept them or not."
    say "install:        changes: creates /Applications/Docker.app and Docker's own links and helper (Docker's installer does that)."
  fi
  if pq_has docker_start; then
    pp_n=$((pp_n + 1))
    say "install:   $pp_n. start Docker Desktop (open -a $MAC_DOCKER_APP) and wait up to ${CORTEX_DOCKER_WAIT:-300} seconds for it to answer"
    say "install:        needs: a logged-in desktop session; Docker Desktop's own window may ask you something (its terms, a sign-in choice, a macOS dialog): this installer never answers for you."
    say "install:        changes: starts Docker Desktop. Its settings are never edited here (if its memory is below the floor you are told the one setting to change)."
  fi
  say "install:   Nothing is changed before you agree."
}
# pq_tty_ok: a terminal is there to ask on ($MAC_TTY, /dev/tty: a test lane points it at a file)
pq_tty_ok() { [ -r "$MAC_TTY" ] && ( : < "$MAC_TTY" ) 2>/dev/null; }
# pq_ask PROMPT: 0 for a yes, 1 for anything else, 2 when there is no terminal. The terminal is opened ONCE on descriptor 3 (so several questions read on, one answer each) and closed by pq_ask_close before any program is started.
pq_ask() {
  pq_tty_ok || return 2
  if [ "$PQ_FD_OPEN" -eq 0 ]; then exec 3< "$MAC_TTY" || return 2; PQ_FD_OPEN=1; fi
  say "$1"
  pq_ans=""
  IFS= read -r pq_ans <&3 || pq_ans=""
  case $pq_ans in y|Y|yes|Yes|YES) return 0 ;; esac
  return 1
}
pq_ask_close() { if [ "$PQ_FD_OPEN" -eq 1 ]; then exec 3<&-; PQ_FD_OPEN=0; fi; }
# prereq_consent: --yes accepts the printed plan (and nothing else); otherwise ask on the terminal; no terminal and no --yes is ONE problem, ONE fix
prereq_consent() {
  if [ "${CORTEX_YES:-0}" = 1 ]; then say "install: --yes: the plan printed above is accepted (a password, Docker's terms and the yes for Homebrew's script stay yours)"; return 0; fi
  pq_rc=0; pq_ask "install: Proceed with these changes? [y/N]" || pq_rc=$?
  pq_has brew || pq_ask_close   # the terminal stays open for Homebrew's own yes, which comes next, and is closed there
  case $pq_rc in
    0) return 0 ;;
    2) stop "$EX_PREREQ" no_tty "" "a terminal is required to confirm the plan" ;;
    *) stop "$EX_PREREQ" consent_declined "" "the plan was not approved" ;;
  esac
}
# pq_tmp_parent_ok DIR (the maintainer -MIKE-14): the place of the private download and mount directory must not be replaceable by another user between the signature check and the install command: DIR and EVERY directory above it (resolved, so a link such as /var is followed once, here) is a real directory owned by you or by root and NOT writable by group or others, or sticky (as /tmp is: others cannot rename or replace what is yours there)
pq_tmp_parent_ok() {
  pt_p=$(cd -- "$1" 2>/dev/null && pwd -P) || return 1
  case $pt_p in /*) ;; *) return 1 ;; esac
  pt_me=$(id -u 2>/dev/null) || return 1
  while :; do
    [ -d "$pt_p" ] && [ ! -L "$pt_p" ] || return 1
    pt_l=$(LC_ALL=C ls -ldn -- "$pt_p" 2>/dev/null) || return 1
    set -f; set -- $pt_l; set +f
    pt_m=$1; pt_o=$3
    [ "$pt_o" = 0 ] || [ "$pt_o" = "$pt_me" ] || return 1
    pt_open=0; case $pt_m in ?????w*) pt_open=1 ;; esac; case $pt_m in ????????w*) pt_open=1 ;; esac
    pt_sticky=0; case $pt_m in ?????????[tT]*) pt_sticky=1 ;; esac
    [ "$pt_open" -eq 0 ] || [ "$pt_sticky" -eq 1 ] || return 1
    [ "$pt_p" != / ] || return 0
    pt_p=${pt_p%/*}; [ -n "$pt_p" ] || pt_p=/
  done
}
pq_tmp_check() { pq_tmp_parent_ok "${TMPDIR:-/tmp}" || stop "$EX_PREREQ" tmp_unsafe "${TMPDIR:-/tmp}" "the place for the downloads could be replaced by another user"; }
# pq_tmp_make / pq_tmp_drop: a private directory for the downloads, removed after the step (and by the caller's stop paths)
pq_tmp_make() {
  pq_tmp_check   # (the plan has already checked it: this is the backstop for a place that changed since)
  PQ_TMP=$("$MAC_MKTEMP" -d "${TMPDIR:-/tmp}/cortex-prereq.XXXXXX") || stop "$EX_PREREQ" cannot_write "${TMPDIR:-/tmp}" "a private directory for the downloads could not be made"
  case $PQ_TMP in /*) ;; *) PQ_TMP=""; stop "$EX_PREREQ" cannot_write "${TMPDIR:-/tmp}" "the directory for the downloads is not an absolute path" ;; esac
}
pq_tmp_drop() { if [ "$PQ_KEEP" = 1 ]; then PQ_VOLDIR=""; PQ_TMP=""; return 0; fi   # (the maintainer -MIKE-15) a still-mounted image is never removed from under the system (the warning named the folder)
  PQ_VOLDIR=""; if [ -n "$PQ_TMP" ] && [ -d "$PQ_TMP" ]; then rm -rf "${PQ_TMP:?}" || warn "the private download directory $PQ_TMP could not be removed: remove it yourself"; fi; PQ_TMP=""; }   # (the maintainer -MIKE-10: a failing removal is a warning, never the end of the exit handler)
# pq_sudo WHY: sudo is asked for the person's password HERE (sudo itself prompts at the terminal; no password passes through this installer)
pq_sudo() {
  PQ_SUDO_USED=1   # BEFORE sudo -v (the maintainer -MIKE-13): a TERM that arrives while sudo validates is handled after it returns, with the credential already cached: the exit handler must then drop it (sudo -k is harmless when nothing was cached)
  "$MAC_SUDO" -v || stop "$EX_PREREQ" sudo_failed "$1" "sudo did not give administrator rights"
}
# prereq_sudo_drop: the administrator credential that sudo cached for this terminal is dropped when the run ends (a good end or any stop): nothing keeps administrator rights after the installer
prereq_sudo_drop() {
  [ "$PQ_SUDO_USED" = 1 ] || return 0
  PQ_SUDO_USED=0
  "$MAC_SUDO" -k >/dev/null 2>&1 || :
}
# pq_nodmg_env: the clean environment Homebrew's script runs in: the person's HOME, user, TERM, LANG and proxy names (they are theirs to set), a fixed PATH, NONINTERACTIVE=1, nothing else
pq_run_brew_script() {
  pq_u=$(id -un 2>/dev/null) || pq_u=""
  /usr/bin/env -i HOME="${HOME:-/nonexistent}" USER="$pq_u" LOGNAME="$pq_u" PATH=/usr/bin:/bin:/usr/sbin:/sbin TERM="${TERM:-dumb}" LANG="${LANG:-C}" NONINTERACTIVE=1 \
    ${http_proxy:+"http_proxy=$http_proxy"} ${https_proxy:+"https_proxy=$https_proxy"} ${HTTP_PROXY:+"HTTP_PROXY=$HTTP_PROXY"} ${HTTPS_PROXY:+"HTTPS_PROXY=$HTTPS_PROXY"} \
    ${all_proxy:+"all_proxy=$all_proxy"} ${ALL_PROXY:+"ALL_PROXY=$ALL_PROXY"} ${no_proxy:+"no_proxy=$no_proxy"} ${NO_PROXY:+"NO_PROXY=$NO_PROXY"} \
    "$MAC_BASH" "$1"
}
prereq_do_brew() {
  say "install: step: Homebrew"
  pq_rc=0; pq_ask "install: Homebrew's installer is a script from $MAC_BREW_SCRIPT_URL that this installer does not sign, and that serves its latest version. Run it? [y/N]" || pq_rc=$?
  pq_ask_close
  case $pq_rc in 0) ;; 2) stop "$EX_PREREQ" script_needs_person "" "there is no terminal to ask for the yes of Homebrew's script" ;; *) stop "$EX_PREREQ" script_declined "" "Homebrew's script was not approved" ;; esac
  pq_sudo "Homebrew"
  pq_tmp_make
  "$MAC_CURL" -q --proto '=https' --tlsv1.2 -fsSL -o "$PQ_TMP/brew-install.sh" "$MAC_BREW_SCRIPT_URL" || { pq_tmp_drop; stop "$EX_PREREQ" brew_download_failed "" "Homebrew's installer script could not be downloaded"; }
  pq_h=$("$MAC_SHASUM" -a 256 "$PQ_TMP/brew-install.sh" 2>/dev/null | { read -r pq_h1 _; printf '%s' "$pq_h1"; }) || pq_h=""
  say "install: Homebrew's script was downloaded; its sha256 is ${pq_h:-unknown} (recorded, not checked: the address always serves the latest version)"
  pq_begin "Homebrew's installer script was started: it may have created $MAC_BREW_PREFIX and files under /etc/paths.d and may have installed Apple's Command Line Tools"
  pq_rc=0; pq_run_brew_script "$PQ_TMP/brew-install.sh" || pq_rc=$?
  pq_tmp_drop
  [ "$pq_rc" -eq 0 ] || stop "$EX_PREREQ" brew_failed "$pq_rc" "Homebrew's installer ended with status $pq_rc"
  [ -x "$MAC_BREW_BIN" ] || stop "$EX_PREREQ" brew_missing "" "$MAC_BREW_BIN is not there after Homebrew's installer"
  pq_end "Homebrew was installed at $MAC_BREW_PREFIX (its installer also installs Apple's Command Line Tools when they are missing)" "Homebrew"
}
prereq_do_formulae() {
  say "install: step: $MAC_BREW_BIN install $PQ_FORMULAE"
  pq_begin "brew install $PQ_FORMULAE was started: some of them may have been installed under $MAC_BREW_PREFIX"
  pq_rc=0; HOMEBREW_NO_ANALYTICS=1 "$MAC_BREW_BIN" install $PQ_FORMULAE || pq_rc=$?
  [ "$pq_rc" -eq 0 ] || stop "$EX_PREREQ" formulae_failed "$PQ_FORMULAE" "brew install $PQ_FORMULAE ended with status $pq_rc"
  pq_end "installed with Homebrew: $PQ_FORMULAE" "$PQ_FORMULAE"   # brew said it finished: recorded BEFORE the tools are looked for, so a tool still missing is reported with what was installed
  if [ "${pq_need_tools:-0}" = 1 ]; then
    for pk_t in $MAC_GNU_TOOLS; do gnu_find_tool "$pk_t" || stop "$EX_PREREQ" formulae_missing "$pk_t" "$pk_t is still missing after brew install"; done
  fi
  if [ "${pq_need_python:-0}" = 1 ]; then py_present || stop "$EX_PREREQ" formulae_missing "python3" "python3 is still missing after brew install"; fi
}
# prereq_docker_detach: leave Docker's disk image (best effort; never hides the cause that is being reported)
# (the maintainer -MIKE-12) the image is attached with -mountpoint at a directory THIS run made inside its private download directory (mode 0700), so what is mounted there is this run's and nothing else's: the eject names that directory,
# never /Volumes/Docker or any name another process may hold. An attach that never mounted leaves an empty directory (nothing to eject, nothing to say); a mounted image that cannot be ejected is said.
prereq_docker_detach() {
  if "$MAC_SUDO" "$MAC_HDIUTIL" detach "$PQ_VOLDIR" >/dev/null 2>&1; then PQ_ATTACHED=0; PQ_KEEP=0; return 0; fi
  # (the maintainer -MIKE-15) the eject failed: nothing is cleared that the image may still be using. An empty mount folder means nothing is mounted (the attach never mounted): that is all. Anything in it means the image is STILL MOUNTED: it, and the folder above it, are kept (never removed, never recursed into), the exit handler tries the eject once more, and the person is told
  if [ -z "$(ls -A "$PQ_VOLDIR" 2>/dev/null)" ]; then PQ_ATTACHED=0; return 0; fi
  PQ_ATTACHED=1
  if [ "$PQ_KEEP" != 1 ]; then PQ_KEEP=1; warn "the disk image is still mounted at $PQ_VOLDIR and the folder $PQ_TMP that holds it is left in place: eject it yourself (Finder or diskutil eject), then remove $PQ_TMP"; fi
}
prereq_do_docker_install() {
  say "install: step: Docker Desktop"
  pq_sudo "Docker Desktop"
  pq_tmp_make
  say "install: downloading $MAC_DOCKER_DMG_URL (a large file)"
  "$MAC_CURL" -q --proto '=https' --tlsv1.2 -fL -# -o "$PQ_TMP/Docker.dmg" "$MAC_DOCKER_DMG_URL" || { pq_tmp_drop; stop "$EX_PREREQ" docker_download_failed "" "the Docker Desktop disk image could not be downloaded"; }
  pq_h=$("$MAC_SHASUM" -a 256 "$PQ_TMP/Docker.dmg" 2>/dev/null | { read -r pq_h1 _; printf '%s' "$pq_h1"; }) || pq_h=""
  say "install: the disk image was downloaded; its sha256 is ${pq_h:-unknown} (recorded; Docker publishes no checksum: the check is Apple's signature below)"
  # documented command 1 of 3
  PQ_VOLDIR="$PQ_TMP/volume"
  mkdir -m 700 "$PQ_VOLDIR" || { PQ_VOLDIR=""; pq_tmp_drop; stop "$EX_PREREQ" cannot_write "$PQ_TMP" "the directory for the disk image could not be made"; }
  PQ_ATTACHED=1   # BEFORE the attach (the maintainer -MIKE-09: a TERM delivered while the attach runs is handled after it returns, when the image is already mounted); the mount point is THIS run's own directory (-MIKE-12), so every end of the run ejects exactly what this run mounted (prereq_cleanup)
  "$MAC_SUDO" "$MAC_HDIUTIL" attach -mountpoint "$PQ_VOLDIR" "$PQ_TMP/Docker.dmg" || { prereq_docker_detach; pq_tmp_drop; stop "$EX_PREREQ" docker_mount_failed "" "the disk image could not be attached"; }
  pq_app="$PQ_VOLDIR/Docker.app"
  # THE SIGNATURE IS CHECKED BEFORE ANY INSTALL COMMAND RUNS AS ROOT: Apple's own check (codesign, spctl) and Docker's team
  pq_why=""
  [ -d "$pq_app" ] || pq_why="there is no Docker.app in the disk image"
  [ -n "$pq_why" ] || "$MAC_CODESIGN" --verify --deep --strict "$pq_app" >/dev/null 2>&1 || pq_why="codesign --verify did not accept the app"
  if [ -z "$pq_why" ]; then
    pq_team=$("$MAC_CODESIGN" -dv --verbose=2 "$pq_app" 2>&1 | sed -n 's/^TeamIdentifier=//p' | sed -n 1p) || pq_team=""
    [ "$pq_team" = "$MAC_DOCKER_TEAM_ID" ] || pq_why="the team of the signature is ${pq_team:-unreadable}, not $MAC_DOCKER_TEAM_ID (Docker Inc)"
  fi
  [ -n "$pq_why" ] || "$MAC_SPCTL" --assess --type execute "$pq_app" >/dev/null 2>&1 || pq_why="spctl (Gatekeeper) did not accept the app"
  if [ -n "$pq_why" ]; then prereq_docker_detach; pq_tmp_drop; stop "$EX_PREREQ" docker_signature "$pq_why" "the Docker Desktop disk image failed the signature check: $pq_why"; fi
  say "install: Docker.app passed Apple's signature check (codesign, spctl) and is signed by team $MAC_DOCKER_TEAM_ID"
  # documented command 2 of 3: NEVER --accept-license
  pq_u=$(id -un 2>/dev/null) || pq_u=""
  pq_begin "Docker's install command was started: it may have created $MAC_DOCKER_APP, Docker's links and its privileged helper"
  pq_rc=0; "$MAC_SUDO" "$pq_app/Contents/MacOS/install" "--user=$pq_u" || pq_rc=$?
  # documented command 3 of 3
  prereq_docker_detach
  pq_tmp_drop
  [ "$pq_rc" -eq 0 ] || stop "$EX_PREREQ" docker_install_failed "$pq_rc" "Docker's install command ended with status $pq_rc"
  [ -d "$MAC_DOCKER_APP" ] || stop "$EX_PREREQ" docker_app_missing "$MAC_DOCKER_APP" "$MAC_DOCKER_APP is not there after Docker's install command"
  pq_end "Docker Desktop was installed at $MAC_DOCKER_APP (its terms of service are shown at its first start: you accept them or not)" "Docker Desktop"
}
prereq_do_docker_start() {
  say "install: step: starting Docker Desktop"
  pq_begin "Docker Desktop was launched with open -a: it may be running now"
  "$MAC_OPEN" -a "$MAC_DOCKER_APP" || stop "$EX_PREREQ" docker_open_failed "" "open -a $MAC_DOCKER_APP failed"
  pd_wait=${CORTEX_DOCKER_WAIT:-300}; pd_poll=${CORTEX_INSTALL_POLL:-3}
  valid_secs "$pd_poll" || stop "$EX_USAGE" bad_number CORTEX_INSTALL_POLL "CORTEX_INSTALL_POLL must be a whole number of seconds from 1 to 99999"
  # the wait is measured on the WALL CLOCK (the maintainer -MIKE-04): each probe is bounded by CORTEX_DOCKER_PROBE and by what is left, each pause by what is left, so the whole wait ends within CORTEX_DOCKER_WAIT seconds (at most one second more: a probe is never shorter than one)
  pd_t0=$(date +%s) || pd_t0=0
  while :; do
    [ -n "$DOCKER_BIN" ] || pin_docker   # pinned once, by absolute path (a docker function that already exists would make 'command -v' name the function, not a path)
    pd_left=$((pd_wait - $(date +%s) + pd_t0))
    if [ -n "$DOCKER_BIN" ]; then
      pd_b=${CORTEX_DOCKER_PROBE:-15}; [ "$pd_b" -le "$pd_left" ] || pd_b=$pd_left; [ "$pd_b" -ge 1 ] || pd_b=1
      if pq_bounded "$pd_b" "$DOCKER_BIN" info; then break; fi
    fi
    pd_left=$((pd_wait - $(date +%s) + pd_t0))
    [ "$pd_left" -gt 0 ] || stop "$EX_PREREQ" docker_start_timeout "$pd_wait seconds" "Docker Desktop did not answer within $pd_wait seconds"
    pd_s=$pd_poll; [ "$pd_s" -le "$pd_left" ] || pd_s=$pd_left
    sleep "$pd_s"
  done
  pq_end "Docker Desktop was started" "Docker Desktop started"
}
# prereq_changes_say [2]: what this run changed OUTSIDE the Cortex home, said once: at the end of a good run (stdout) and by the exit handler on a stop (stderr: argument 2)
prereq_changes_say() {
  [ -n "$PQ_CHANGES$PQ_PENDING" ] && [ "$PQ_CHANGES_SAID" != 1 ] || return 0
  PQ_CHANGES_SAID=1
  pc_head="install: THIS RUN CHANGED YOUR MAC OUTSIDE THE CORTEX HOME:"
  if [ "${1:-1}" = 2 ]; then printf '%s\n' "$pc_head" >&2 || :; else say "$pc_head"; fi
  pq_nl='
'; pc_old=$IFS; IFS=$pq_nl
  for pc_l in $PQ_CHANGES; do if [ "${1:-1}" = 2 ]; then printf 'install:   - %s\n' "$pc_l" >&2 || :; else say "install:   - $pc_l"; fi; done
  IFS=$pc_old
  if [ -n "$PQ_PENDING" ]; then   # started and not known to have finished: said as POSSIBLE, never as done and never left out (the maintainer -MIKE-02)
    if [ "${1:-1}" = 2 ]; then printf 'install:   - POSSIBLY, it was started and did not finish cleanly: %s\n' "$PQ_PENDING" >&2 || :; else say "install:   - POSSIBLY, it was started and did not finish cleanly: $PQ_PENDING"; fi
  fi
}
# prereq_step: the whole step. A look that finds nothing missing prints and asks nothing. A read-only mode (--check) prints the plan and changes nothing.
prereq_step() {
  home_check; prereq_home_shared   # a home that would be refused later is refused BEFORE anything is installed
  valid_secs "${CORTEX_DOCKER_WAIT:-300}" || stop "$EX_USAGE" bad_number CORTEX_DOCKER_WAIT "CORTEX_DOCKER_WAIT must be a whole number of seconds from 0 to 99999"
  prereq_look
  prereq_engine_check
  if [ "$(uname -s)" = Darwin ]; then
    pa_m=$(uname -m 2>/dev/null) || pa_m=""
    [ "$pa_m" = arm64 ] || stop "$EX_PREREQ" arch_unsupported "${pa_m:-an unknown processor}" "this Mac is not an Apple-silicon Mac"
  fi
  [ -n "$PQ_ITEMS" ] || return 0
  if pq_has brew || pq_has docker_install; then
    pq_tmp_check   # (the maintainer -MIKE-14) BEFORE sudo, the plan and anything else: the downloads and the mounted image live in a place only you can write
    [ "$PQ_ADMIN" = 1 ] || stop "$EX_PREREQ" not_admin "$(if pq_has brew; then echo Homebrew; else echo Docker Desktop; fi)" "this user is not an administrator of this Mac"
  fi
  prereq_plan_print "install: this Mac is missing software the installer needs. THE PLAN (nothing has been changed yet):"
  prereq_consent
  pq_has brew && prereq_do_brew
  pq_has formulae && prereq_do_formulae
  pq_has docker_install && prereq_do_docker_install
  pq_has docker_start && prereq_do_docker_start
  prereq_look
  prereq_engine_check
  [ -z "$PQ_ITEMS" ] || stop "$EX_PREREQ" prereq_incomplete "$PQ_ITEMS" "the look after the installs still finds: $PQ_ITEMS"
  return 0
}
