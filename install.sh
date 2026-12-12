#!/bin/sh
# Installe Cockpia sur un serveur nu (Ubuntu ou Debian), en une commande :
#   curl -fsSL https://raw.githubusercontent.com/Schangiwalem/cockpia-releases/main/install.sh | sudo sh
# Il télécharge la dernière version de Cockpia (un paquet prêt, vérifié par sa somme de contrôle),
# installe Node.js (sa propre copie, vérifiée), PostgreSQL, ntfy et Caddy (HTTPS
# automatique), crée l'utilisateur « cockpia », installe le cockpit et le worker comme services,
# puis donne l'adresse et le code d'installation : le premier compte, la double authentification
# et la mise en route (l'IA, les e-mails, les serveurs, les sauvegardes) se font dans le navigateur.
# Il dit ce qu'il va faire avant d'agir, et peut être relancé : il met à jour sans rien perdre.
#
# Options (toutes facultatives quand on répond aux questions) :
#   --version <x.y.z>   une version précise (la dernière par défaut)
#   --package <fichier> un paquet déjà sur ce serveur (cockpia.tar.gz, vérifié si son .sha256 est à côté)
#   --from <dépôt>      pour le développement : depuis les sources (adresse Git ou dossier),
#                       construites sur le serveur ; --ref <branche> (main par défaut)
#   --domain <nom>      l'adresse de Cockpia (cockpia.exemple.fr) ; HTTPS automatique
#   --no-domain         sans domaine : Cockpia sur http://<adresse du serveur>
#   --http              le domaine en HTTP, sans certificat (un réseau local, une machine d'essai)
#   --email <e-mail> --name <nom>   le premier compte
#   --host-products yes|no          ce serveur héberge aussi vos produits (son propre agent)
#   --yes               aucune question (les options manquantes prennent leur valeur par défaut)
#   --plan              montre ce qu'il ferait (les questions, le plan), puis s'arrête sans rien changer
set -eu

FROM=''
REF='main'
WANT_VERSION=''
PACKAGE=''
RELEASES='Schangiwalem/cockpia-releases'
DOMAIN=''
NO_DOMAIN=0
HTTP_ONLY=0
EMAIL=''
NAME=''
HOST_PRODUCTS=''
YES=0
PLAN_ONLY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --from) FROM="$2"; shift 2 ;;
    --ref) REF="$2"; shift 2 ;;
    --version) WANT_VERSION="$2"; shift 2 ;;
    --package) PACKAGE="$2"; shift 2 ;;
    --domain) DOMAIN="$2"; shift 2 ;;
    --no-domain) NO_DOMAIN=1; shift ;;
    --http) HTTP_ONLY=1; shift ;;
    --email) EMAIL="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --host-products) HOST_PRODUCTS="$2"; shift 2 ;;
    --yes) YES=1; shift ;;
    --plan) PLAN_ONLY=1; shift ;;
    *) echo "Option inconnue : $1" >&2; exit 2 ;;
  esac
done

# The paths given as typed (from where the command was typed), then everything from the root: the
# commands run under Cockpia's accounts cannot enter the home it was typed in (2026-12-12: `git
# config` under the AI's account stopped an update started from ~/cockpia-0.6.8).
case "$PACKAGE" in ''|/*) ;; *) PACKAGE="$PWD/$PACKAGE" ;; esac
case "$FROM" in ''|/*) ;; *) if [ -d "$FROM" ]; then FROM="$PWD/$FROM"; fi ;; esac
cd /

APP=/opt/cockpia/app
NODE_DIR=/opt/cockpia/node
DATA=/var/lib/cockpia
CONF=/etc/cockpia
# The AI's own account and home: its development machine (decision 0011).
AI_USER=cockpia-ai
AI_HOME=/var/lib/cockpia-ai
PORT=3120
# ---- The screen (mockup docs/project/design/cockpia-installer-terminal.html) -----------------
# On a terminal: Cockpia's colours, each question with what its answers mean, the plan in a frame,
# then the step at work turning with what it does above a bar of the steps, each step closed with
# ✓, what it did and its time, and the end in a frame. Without one (a log, NO_COLOR, TERM=dumb):
# plain lines. Once the steps begin, what the commands print goes to the log, its last lines shown
# when a step fails: the screen has fd 3, the errors fd 4.
LOG=/var/log/cockpia/install.log
exec 3>&1 4>&2
ESC=$(printf '\033')
FANCY=0
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then FANCY=1; fi
if [ "$FANCY" = 1 ]; then
  BOLD="${ESC}[1m"; DIM="${ESC}[38;5;245m"; RED="${ESC}[31m"; GREEN="${ESC}[32m"; YELLOW="${ESC}[33m"; CYAN="${ESC}[36m"; PINK="${ESC}[38;5;205m"; MARK="${ESC}[1;38;5;16;48;5;205m"; OFF="${ESC}[0m"
else
  BOLD=''; DIM=''; RED=''; GREEN=''; YELLOW=''; CYAN=''; PINK=''; MARK=''; OFF=''
fi
# This script has its terminal's foreground. Under sudo (use_pty, the default of Ubuntu and
# Debian), a script that comes through a pipe (`curl … | sudo sh`) runs in the background of
# sudo's terminal until it first reads it. Writing there is fine; asking it its size is not
# everywhere: Ubuntu 26.04's stty (uutils) then stops for good, and the screen stayed empty
# (2026-12-12). So the terminal is asked only when this script has it (install/tests checks it on
# the three systems before every release).
# shellcheck disable=SC2046 # the fields are meant to be split
in_front() { set -- $(sed 's/^.*) //' /proc/$$/stat 2>/dev/null); [ $# -ge 6 ] && [ "$3" = "$6" ]; }
# The screen's width (80 until the terminal can be asked: after the first answer, at the latest);
# the frames' (76, less on a narrower screen); where a step's details start.
COLS=80
measure() {
  if [ "$FANCY" = 1 ] && in_front; then
    cols=$( { stty size <&3; } 2>/dev/null | awk '{ print $2 }')
    case "$cols" in ''|0|*[!0-9]*) ;; *) COLS=$cols ;; esac
  fi
  W=76
  [ "$COLS" -ge 80 ] || W=$((COLS - 4))
  [ "$W" -ge 40 ] || W=40
  ROOM=$((COLS - 43))
  [ "$ROOM" -ge 20 ] || ROOM=20
}
measure
INDENT='                                          '
# Something on the screen at once: the machine and the latest version are read first (a few
# seconds, through the network); the title takes this line's place.
if [ "$FANCY" = 1 ]; then printf '\n  %s◆%s  %sCockpia%s  %slit la machine et cherche la dernière version…%s\n' "$PINK" "$OFF" "$BOLD" "$OFF" "$DIM" "$OFF" >&3
else printf 'Cockpia : lit la machine et cherche la dernière version…\n' >&3; fi
NL='
'
START=$(date +%s)
STEP=''; STEP_N=0; STEP_TOTAL=8; STEP_AT=0; STEP_SAID=''; STEP_TITLE=''; BAR=''; LIVE=0; FAILED=0; BUSY=''
STEP_TAIL=''; STEP_TAIL_N=0; STEP_KEEP=''; SPIN_NOW='·'; WHAT_NOW=''

# "8 s", "2 min 05 s".
took() { t=$(($(date +%s) - $1)); if [ "$t" -ge 60 ]; then printf '%d min %02d s' $((t / 60)) $((t % 60)); else printf '%d s' "$t"; fi; }
# Megabytes in gigabytes: "3,8".
gb() { awk -v m="$1" 'BEGIN { printf "%.1f", m / 1024 }' | tr . ,; }
# Its width on screen (colours left out, an accent counted once); the text padded to a width.
width() { printf '%s' "$1" | sed "s/$ESC\[[0-9;]*m//g" | LC_ALL=C.UTF-8 wc -m; }
pad() { w=$(width "$1"); printf '%s' "$1"; while [ "$w" -lt "$2" ]; do printf ' '; w=$((w + 1)); done; }
rule() { i=0; while [ "$i" -lt "$1" ]; do printf '─'; i=$((i + 1)); done; }
# frame top | bottom | "a line": a frame, line by line; a line too wide for the screen goes without
# its right side. Plain lines without a terminal.
frame() {
  if [ "$FANCY" = 0 ]; then
    case "$1" in top|bottom) ;; *) printf '  %s\n' "$1" >&3 ;; esac
    return 0
  fi
  case "$1" in
    top) printf '   %s╭%s╮%s\n' "$DIM" "$(rule $((W - 2)))" "$OFF" ;;
    bottom) printf '   %s╰%s╯%s\n' "$DIM" "$(rule $((W - 2)))" "$OFF" ;;
    *) if [ "$(width "$1")" -le $((W - 5)) ]; then printf '   %s│%s  %s %s│%s\n' "$DIM" "$OFF" "$(pad "$1" $((W - 5)))" "$DIM" "$OFF"; else printf '   %s│%s  %s\n' "$DIM" "$OFF" "$1"; fi ;;
  esac >&3
}

# The step at work, at the bottom of the screen: its spinner, its title, what it does now, the last
# lines said under it; then the bar of the steps done, how many, the time so far. Redrawn in place,
# cut at the screen's edge (never wrapped, or it could not be redrawn). Without arguments: the same
# spinner and words as before.
live() {
  [ "$FANCY" = 1 ] && [ -n "$STEP" ] || return 0
  if [ $# -gt 0 ]; then SPIN_NOW=$1; WHAT_NOW=${2:-}; fi
  live_up
  printf '\r%s[?7l%s[J   %s%s%s %s%s%s%s\n' "$ESC" "$ESC" "$PINK" "$SPIN_NOW" "$OFF" "$STEP_TITLE" "$DIM" "$WHAT_NOW" "$OFF" >&3
  if [ -n "$STEP_TAIL" ]; then printf '%s\n' "$STEP_TAIL" >&3; fi
  printf '   %s  %s%s/%s%s %s· %s%s%s[?7h' "$BAR" "$BOLD" $((STEP_N - 1)) "$STEP_TOTAL" "$OFF" "$DIM" "$(took "$START")" "$OFF" "$ESC" >&3
  LIVE=$((STEP_TAIL_N + 2))
}
live_up() {
  if [ "$LIVE" -gt 0 ]; then printf '\r' >&3; fi
  if [ "$LIVE" -gt 1 ]; then printf '%s[%sA' "$ESC" $((LIVE - 1)) >&3; fi
}
live_clear() { if [ "$LIVE" -gt 0 ]; then live_up; printf '%s[J' "$ESC" >&3; LIVE=0; fi; }
# The step at work closed: ✓, its title, its time, what it did (in lines that fit the screen), then
# what went wrong in it.
step_done() {
  [ -n "$STEP" ] || return 0
  live_clear
  if [ "$FANCY" = 1 ]; then
    head="   ${GREEN}✓${OFF} $STEP_TITLE${DIM}$(pad "$(took "$STEP_AT")" 11)"
    line=''
    while IFS= read -r seg; do
      if [ -n "$line" ] && [ "$(width "$line · $seg")" -gt "$ROOM" ]; then
        printf '%s%s%s\n' "$head" "$line" "$OFF" >&3
        head="$INDENT$DIM"; line=$seg
      else line="${line:+$line · }$seg"; fi
    done <<SAID
$STEP_SAID
SAID
    printf '%s%s%s\n' "$head" "$line" "$OFF" >&3
    if [ -n "$STEP_KEEP" ]; then printf '%s\n' "$STEP_KEEP" >&3; fi
  else
    said=''
    while IFS= read -r seg; do said="${said:+$said · }$seg"; done <<SAID
$STEP_SAID
SAID
    printf '[ok] %s%s (%s)\n' "$STEP" "${said:+ : $said}" "$(took "$STEP_AT")" >&3
  fi
  STEP=''; STEP_SAID=''; STEP_TAIL=''; STEP_TAIL_N=0; STEP_KEEP=''
}
# A new step: the previous one closed, this one at work.
say() {
  step_done
  STEP_N=$((STEP_N + 1))
  [ "$STEP_N" -le "$STEP_TOTAL" ] || STEP_TOTAL=$STEP_N
  STEP=$1; STEP_AT=$(date +%s)
  if [ "$FANCY" = 1 ]; then
    STEP_TITLE=$(pad "$1" 26)
    full=$(((STEP_N - 1) * 28 / STEP_TOTAL)); BAR=$PINK; i=0
    while [ "$i" -lt 28 ]; do
      [ "$i" -ne "$full" ] || BAR="$BAR$DIM"
      if [ "$i" -lt "$full" ]; then BAR="$BAR█"; else BAR="$BAR░"; fi
      i=$((i + 1))
    done
    BAR="$BAR$OFF"
    live '·'
  else
    printf '[%s/%s] %s…\n' "$STEP_N" "$STEP_TOTAL" "$1" >&3
  fi
}
# What the step did, said on its line once done (outside a step: a line of its own).
info() { if [ -n "$STEP" ]; then STEP_SAID="${STEP_SAID:+$STEP_SAID$NL}$1"; else printf '  %s\n' "$1" >&3; fi; }
# under "line" pass|keep: a line under the step at work, in sight while it works (the last six);
# kept under its ✓ when it says something went wrong. Plain lines without a terminal.
under() {
  if [ "$FANCY" = 0 ]; then printf '    %s\n' "$1" >&3; return 0; fi
  STEP_TAIL="${STEP_TAIL:+$STEP_TAIL$NL}     $1"; STEP_TAIL_N=$((STEP_TAIL_N + 1))
  if [ "$STEP_TAIL_N" -gt 6 ]; then STEP_TAIL=${STEP_TAIL#*"$NL"}; STEP_TAIL_N=6; fi
  if [ "$2" = keep ]; then STEP_KEEP="${STEP_KEEP:+$STEP_KEEP$NL}     $1"; fi
  live
}
# Something to know: under the step at work, and kept.
warn() { if [ -n "$STEP" ]; then under "${RED}! $1${OFF}" keep; else printf '   %s! %s%s\n' "$RED" "$1" "$OFF" >&3; fi; }
# A line the command prints, as it comes: "  ✓ …" a setting done, "  ✗ …" one that failed, "  – …"
# one left aside; a line without its two spaces is what the step did.
sub() {
  case "$1" in
    '  ✓ '*) under "${GREEN}✓${OFF} ${DIM}${1#  ✓ }${OFF}" pass ;;
    '  ✗ '*) under "${RED}✗ ${1#  ✗ }${OFF}" keep ;;
    '  '*) under "${DIM}${1#  }${OFF}" keep ;;
    *)
      rest=${1#Ce serveur : }
      while case "$rest" in *' ; '*) true ;; *) false ;; esac; do info "${rest%% ; *}"; rest=${rest#* ; }; done
      info "$rest" ;;
  esac
}
spinner() { case $(($1 % 10)) in 0) SPIN='⠋' ;; 1) SPIN='⠙' ;; 2) SPIN='⠹' ;; 3) SPIN='⠸' ;; 4) SPIN='⠼' ;; 5) SPIN='⠴' ;; 6) SPIN='⠦' ;; 7) SPIN='⠧' ;; 8) SPIN='⠇' ;; *) SPIN='⠏' ;; esac; }
# busy "what it does…" command…: the command, the step's line turning meanwhile; its status returned.
busy() {
  what=$1; shift
  if [ "$FANCY" = 0 ]; then "$@"; return; fi
  "$@" &
  BUSY=$!; n=0
  while kill -0 "$BUSY" 2>/dev/null; do spinner "$n"; live "$SPIN" "$what"; n=$((n + 1)); sleep 0.1; done
  s=0; wait "$BUSY" || s=$?
  BUSY=''
  return "$s"
}
# The same, each line the command prints said under the step as it comes (see sub).
busy_lines() {
  what=$1; shift
  out=$(mktemp)
  "$@" >"$out" &
  BUSY=$!; n=0; seen=0
  while :; do
    alive=0; kill -0 "$BUSY" 2>/dev/null && alive=1
    lines=$(wc -l <"$out")
    while [ "$seen" -lt "$lines" ]; do seen=$((seen + 1)); sub "$(sed -n "${seen}p" "$out")"; done
    [ "$alive" = 1 ] || break
    spinner "$n"; live "$SPIN" "$what"; n=$((n + 1)); sleep 0.1
  done
  s=0; wait "$BUSY" || s=$?
  BUSY=''
  cat "$out"; rm -f "$out"
  return "$s"
}
# A failure: ✗ and the step, why, the log's last lines and what to do (before the steps: why only).
failure() {
  live_clear
  {
    if [ -z "$STEP" ]; then printf '\n'
    elif [ "$FANCY" = 1 ]; then
      printf '   %s✗ %s%s  %sau bout de %s%s\n' "$RED" "$STEP" "$OFF" "$DIM" "$(took "$STEP_AT")" "$OFF"
      if [ -n "$STEP_KEEP" ]; then printf '%s\n' "$STEP_KEEP"; fi
      printf '\n'
    else printf '[échec] %s (%s)\n' "$STEP" "$(took "$STEP_AT")"; fi
    printf '   %sCockpia : %s%s\n' "$RED" "$1" "$OFF"
    if [ -n "$STEP" ]; then
      if [ -s "$LOG" ]; then
        printf '\n     %sLes dernières lignes du journal (%s) :%s\n' "$DIM" "$LOG" "$OFF"
        tail -n 6 "$LOG" | while IFS= read -r l; do printf '     %s│%s %s\n' "$DIM" "$OFF" "$l"; done
      fi
      printf '\n   %sQue faire%s  relancez la même commande : elle reprend où elle s’est arrêtée,\n              sans rien perdre. Le journal entier : %s\n' "$YELLOW" "$OFF" "$LOG"
    fi
    printf '\n'
  } >&4
}
fail() { FAILED=1; failure "$1"; exit 1; }
# A command that fails without its own message (set -e), or Ctrl-C: said the same way; the command
# at work stopped, the cursor given back.
on_exit() {
  if [ -n "$BUSY" ]; then kill "$BUSY" 2>/dev/null || true; fi
  if [ "$1" != 0 ] && [ "$FAILED" = 0 ]; then
    if [ "$1" -gt 128 ]; then failure "installation interrompue."; else failure "une commande a échoué (code $1)."; fi
  fi
  if [ "$FANCY" = 1 ]; then printf '%s[?25h' "$ESC" >&3; fi
}
trap 'on_exit $?' EXIT
trap 'exit 130' INT TERM HUP

# Questions on the terminal even when the script comes through a pipe.
INTERACTIVE=0
if [ "$YES" = 0 ] && [ -e /dev/tty ] && (: </dev/tty) 2>/dev/null; then INTERACTIVE=1; fi
# ask VARIABLE "question" "default" ["what an answer means"…]: the answer in VARIABLE, read in this
# shell, never in a subshell: under sudo-rs (Ubuntu 26.04), `curl … | sudo sh` stops a subshell
# that reads the terminal, and the question waits forever. "o" or "n" as the default: yes or no.
ask() {
  ask_var=$1; ask_q=$2; ask_def=$3; shift 3
  answer=''
  if [ "$INTERACTIVE" = 1 ]; then
    case "$ask_def" in
      o) choices="${BOLD}Oui${OFF} / non  ${DIM}[O]${OFF}" ;;
      n) choices="oui / ${BOLD}Non${OFF}  ${DIM}[N]${OFF}" ;;
      '') choices='' ;;
      *) choices="${DIM}[$ask_def]${OFF}" ;;
    esac
    live_clear
    {
      printf '\n %s?%s %s%s%s\n' "$YELLOW" "$OFF" "$BOLD" "$ask_q" "$OFF"
      for l in "$@"; do printf '   %s%s%s\n' "$DIM" "$l" "$OFF"; done
      printf '   %s›%s %s ' "$PINK" "$OFF" "$choices"
      if [ "$FANCY" = 1 ]; then printf '%s[?25h' "$ESC"; fi
    } >/dev/tty
    read -r answer </dev/tty || answer=''
    # Having read it, this script has the terminal: its real width, for what comes next.
    measure
    # The answer said in full on its line (Entrée: the default).
    if [ "$FANCY" = 1 ]; then
      case "${answer:-$ask_def}" in o|O|oui|Oui|y|yes) said=Oui ;; n|N|non|Non|no) said=Non ;; *) said=${answer:-$ask_def} ;; esac
      if [ -n "$said" ]; then printf '%s[1A\r%s[2K   %s›%s %s  %s%s%s\n' "$ESC" "$ESC" "$PINK" "$OFF" "$choices" "$BOLD" "$said" "$OFF" >/dev/tty; fi
      if [ -n "$STEP" ]; then printf '%s[?25l' "$ESC" >/dev/tty; live; fi
    fi
  fi
  eval "$ask_var=\${answer:-\$ask_def}"
}
as_cockpia() { runuser -u cockpia -- env HOME="$DATA" PATH="$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin" GIT_SSH_COMMAND='ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes' "$@"; }
# Cockpia's command line (accounts, this server as one of its own), with its settings.
admin() {
  f=src/admin.ts; [ -f "$APP/apps/cockpit/src/admin.mjs" ] && f=src/admin.mjs
  runuser -u cockpia -- sh -c "cd '$APP/apps/cockpit' && exec '$NODE_DIR/bin/node' --env-file='$CONF/cockpia.env' $f \"\$@\"" admin "$@"
}
up() { [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/agent/install.sh" 2>/dev/null)" = 200 ]; }
wait_up() { for _ in $(seq 1 60); do up && return 0; sleep 1; done; return 1; }
random() { head -c 48 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c "$1"; }

# ---- The machine ---------------------------------------------------------------------------
[ "$(id -u)" = 0 ] || fail "lancez la commande avec sudo (ou connecté en root)."
[ "$(uname -s)" = Linux ] || fail "Linux seulement."
command -v systemctl >/dev/null 2>&1 || fail "systemd est nécessaire."
command -v apt-get >/dev/null 2>&1 || fail "Ubuntu ou Debian seulement (apt)."
case "$(uname -m)" in x86_64|amd64) ARCH=x64 ;; aarch64|arm64) ARCH=arm64 ;; *) fail "processeur non pris en charge : $(uname -m)." ;; esac
MEM_MB=$(awk '/MemTotal/ { print int($2 / 1024) }' /proc/meminfo)
FREE_GB=$(df -Pk / | awk 'NR == 2 { print int($4 / 1048576) }')
[ "$FREE_GB" -ge 5 ] || fail "il faut au moins 5 Go libres sur le disque ($FREE_GB Go aujourd'hui)."
. /etc/os-release
UPDATE=0
[ -f "$CONF/cockpia.env" ] && UPDATE=1

# ---- What it brings, where it answers ------------------------------------------------------
# Where Cockpia comes from: a release (by default), or its sources for development (--from, or
# an installation already made from them).
if [ -z "$FROM" ] && [ -d "$APP/.git" ] && [ ! -L "$APP" ]; then FROM=$(git -C "$APP" remote get-url origin 2>/dev/null || true); fi
MODE=package
[ -n "$FROM" ] && MODE=sources
# Its version: the package's, the one asked, or the latest (then downloaded by its number).
NEW_VERSION=$WANT_VERSION
if [ "$MODE" = package ] && [ -n "$PACKAGE" ]; then
  [ -f "$PACKAGE" ] || fail "paquet introuvable : $PACKAGE"
  NEW_VERSION=$(tar -tzf "$PACKAGE" 2>/dev/null | head -1 | cut -d/ -f1 | sed 's/^cockpia-//')
elif [ "$MODE" = package ] && [ -z "$WANT_VERSION" ]; then
  latest=$(curl -fsS --max-time 10 -o /dev/null -w '%{redirect_url}' "https://github.com/$RELEASES/releases/latest" 2>/dev/null || true)
  case "$latest" in */tag/cockpia-v[0-9]*) WANT_VERSION=${latest##*/tag/cockpia-v}; NEW_VERSION=$WANT_VERSION ;; esac
fi
OLD_VERSION=''
[ "$UPDATE" = 1 ] && OLD_VERSION=$(cat "$APP/VERSION" 2>/dev/null || true)
# The version already installed, again (`cockpia setup`): only what the machine lacks for it.
SAME=0
[ -n "$OLD_VERSION" ] && [ "$OLD_VERSION" = "$NEW_VERSION" ] && SAME=1

PUBLIC_IP=$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || hostname -I | awk '{ print $1 }')
# What people type for an address, made a host name: « https://Cockpia.exemple.fr/ » is
# cockpia.exemple.fr (2026-12-12: an address typed as a link was refused, and the installer stopped).
host_of() { printf '%s' "$1" | tr -d '[:space:]' | sed -e 's#^[A-Za-z][A-Za-z0-9+.-]*://##' -e 's#[/?\#].*$##' -e 's#:[0-9]*$##' -e 's#\.$##' | tr 'A-Z' 'a-z'; }
is_ipv4() { printf '%s' "$1" | grep -Eq '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; }
is_host() { case "$1" in *[!a-z0-9.-]*|.*|*..*|-*|*.-*|*-.*|*-) return 1 ;; *.*) return 0 ;; *) return 1 ;; esac; }
# The address: the domain's (in HTTPS, unless --http), an address of the server typed as it is
# (in HTTP), or the server's own without one. False when what was given is not an address.
address() {
  DOMAIN=$(host_of "$DOMAIN")
  if [ -z "$DOMAIN" ]; then URL="http://$PUBLIC_IP"
  elif is_ipv4 "$DOMAIN"; then URL="http://$DOMAIN"; DOMAIN=''
  elif is_host "$DOMAIN"; then
    URL="https://$DOMAIN"
    [ "$HTTP_ONLY" = 0 ] || URL="http://$DOMAIN"
  else return 1; fi
}
url_note() { case "$URL" in https://*) echo 'HTTPS automatique' ;; http://[0-9]*) echo 'sans domaine' ;; *) echo 'sans certificat' ;; esac; }
URL=''
if [ "$UPDATE" = 1 ]; then URL=$(sed -n 's/^COCKPIA_URL=//p' "$CONF/cockpia.env")
elif [ -n "$DOMAIN" ] || [ "$NO_DOMAIN" = 1 ] || [ "$INTERACTIVE" = 0 ]; then
  address || fail "adresse invalide : $DOMAIN (un nom comme cockpia.exemple.fr)"
fi

TITLE="${NEW_VERSION:+$NEW_VERSION · }installation"
[ "$MODE" = package ] || TITLE='installation depuis les sources'
[ "$UPDATE" = 0 ] || TITLE="${NEW_VERSION:+$NEW_VERSION · }mise à jour${OLD_VERSION:+ depuis $OLD_VERSION}"
[ "$SAME" = 0 ] || TITLE="$NEW_VERSION · la machine mise à niveau"
dot=" ${DIM}·${OFF} "
{
  if [ "$FANCY" = 1 ]; then
    printf '%s[1A\r%s[2K  %s◆%s  %sCockpia%s %s%s%s\n' "$ESC" "$ESC" "$PINK" "$OFF" "$BOLD" "$OFF" "$DIM" "$TITLE" "$OFF"
    printf '  %s%s%s\n' "$DIM" "$(rule "$W")" "$OFF"
    printf '  %sMachine%s   %s\n' "$DIM" "$OFF" "$(uname -n)$dot${PRETTY_NAME:-Linux}$dot$(nproc) cœurs$dot$(gb "$MEM_MB") Go$dot$FREE_GB Go libres"
    [ -z "$URL" ] || printf '  %sAdresse%s   %s%s%s %s(%s)%s\n' "$DIM" "$OFF" "$CYAN" "$URL" "$OFF" "$DIM" "$(url_note)" "$OFF"
  else
    printf 'Cockpia · %s\nMachine : %s\n' "$TITLE" "$(uname -n)$dot${PRETTY_NAME:-Linux}$dot$(nproc) cœurs$dot$(gb "$MEM_MB") Go$dot$FREE_GB Go libres"
    [ -z "$URL" ] || printf 'Adresse : %s (%s)\n' "$URL" "$(url_note)"
  fi
} >&3
[ "$MEM_MB" -ge 1800 ] || warn "Moins de 2 Go de mémoire : Cockpia tournera, mais l'IA et les constructions seront à l'étroit."

# ---- The questions -------------------------------------------------------------------------
# Not an address: said, and asked again (never the end of the installation).
while [ -z "$URL" ]; do
  ask DOMAIN "À quelle adresse ouvrirez-vous Cockpia ?" "" \
    "Avec un nom de domaine (par exemple cockpia.mondomaine.fr) qui pointe" \
    "vers ce serveur ($PUBLIC_IP) : Cockpia s’ouvre en HTTPS, sécurisé." \
    "Sans domaine, appuyez sur Entrée : Cockpia s’ouvre sur http://$PUBLIC_IP."
  typed=$DOMAIN
  address || { URL=''; warn "« $typed » n’est pas une adresse."; }
done
# A domain that points to a local network's address (a machine at home, a test VM): the automatic
# HTTPS needs the server reachable from the internet and would never come; HTTP on that domain is
# proposed instead (2026-12-12, vm1.smu.nsservice.fr → 192.168.47.210).
is_local() { case "$1" in 10.*|192.168.*|127.*|169.254.*|172.1[6-9].*|172.2[0-9].*|172.3[01].*) return 0 ;; *) return 1 ;; esac; }
if [ "$UPDATE" = 0 ] && [ -n "$DOMAIN" ] && [ "$HTTP_ONLY" = 0 ]; then
  RESOLVED=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk 'NR == 1 { print $1 }' || true)
  if is_local "$RESOLVED"; then
    ask LOCAL_HTTP "Cockpia en HTTP sur $DOMAIN ?" "o" \
      "$DOMAIN pointe vers $RESOLVED, une adresse de votre réseau local :" \
      "le HTTPS automatique y est impossible (il faut être joignable depuis internet)." \
      "Oui : Cockpia s’ouvre sur http://$DOMAIN, sans certificat." \
      "Non : en HTTPS, qui ne viendra qu’une fois le domaine pointé vers $PUBLIC_IP."
    case "$LOCAL_HTTP" in o|O|oui|y|yes) HTTP_ONLY=1; URL="http://$DOMAIN" ;; esac
  elif [ "$RESOLVED" != "$PUBLIC_IP" ]; then
    warn "$DOMAIN pointe vers ${RESOLVED:-rien} et non vers $PUBLIC_IP : le HTTPS se mettra en place dès que ce sera le cas."
  fi
fi
if [ -z "$HOST_PRODUCTS" ] && [ "$UPDATE" = 0 ]; then
  ask HOST_PRODUCTS "Vos applications tourneront-elles aussi sur ce serveur ?" "o" \
    "Oui : leur version de test (pré-production) et leur version en ligne" \
    "(production) tournent ici, à côté de Cockpia." \
    "Non : vous ajouterez d’autres serveurs pour elles, depuis Cockpia."
fi
case "$HOST_PRODUCTS" in o|O|oui|y|yes) HOST_PRODUCTS=yes ;; *) HOST_PRODUCTS=no ;; esac
CONFORM=no
if [ "$HOST_PRODUCTS" = yes ] || [ -f /etc/cockpia-agent/config.json ]; then CONFORM=yes; fi

# ---- What will be done, before anything is -------------------------------------------------
plan() { frame "${PINK}✦${OFF} $1"; }
if [ "$FANCY" = 1 ]; then printf '\n   %sCe qui va être fait%s\n' "$BOLD" "$OFF" >&3; else printf '\nCe qui va être fait :\n' >&3; fi
frame top
if [ "$MODE" = sources ]; then plan "Cockpia depuis ses sources, construit ici avec pnpm"
elif [ "$SAME" = 1 ]; then plan "Cockpia $NEW_VERSION, déjà installé, son paquet vérifié à nouveau"
elif [ "$UPDATE" = 1 ]; then plan "Cockpia ${NEW_VERSION:-dans sa dernière version}${OLD_VERSION:+ à la place de $OLD_VERSION}, un paquet vérifié"
else plan "Cockpia ${NEW_VERSION:-dans sa dernière version}, un paquet vérifié"; fi
if [ "$UPDATE" = 1 ]; then
  plan "les secrets, les comptes et les données restent"
  plan "ce que cette version attend de la machine : le compte de l’IA, les services…"
  [ "$CONFORM" = no ] || plan "ce serveur remis en conformité"
else
  plan "Node.js, PostgreSQL, Caddy et Docker sur cette machine"
  plan "un compte pour l’IA, son propre Docker, Cockpia hors de sa portée"
  plan "deux services : le cockpit et le worker (l’IA)"
  plan "l’adresse : $URL ($(url_note))"
  [ "$CONFORM" = no ] || plan "l’agent de Cockpia, et ce serveur mis en conformité"
fi
frame bottom
if [ "$INTERACTIVE" = 1 ]; then
  ask go "On y va ?" "o"
  case "$go" in o|O|oui|y|yes) ;; *) fail "rien n'a été fait." ;; esac
fi
# --plan: the questions and the plan, nothing done (and what the installer's tests check).
if [ "$PLAN_ONLY" = 1 ]; then
  printf '\n  %sRien n’a été fait (--plan) : la même commande sans --plan installe.%s\n' "$DIM" "$OFF" >&3
  exit 0
fi

# The steps, what each command prints in the log from here on (root's alone).
[ "$MODE" = package ] || STEP_TOTAL=$((STEP_TOTAL + 1))
[ "$UPDATE" = 1 ] || [ -z "$EMAIL" ] || [ -z "$NAME" ] || [ "$INTERACTIVE" = 0 ] || STEP_TOTAL=$((STEP_TOTAL + 1))
[ "$HOST_PRODUCTS" = no ] || [ -f /etc/cockpia-agent/config.json ] || STEP_TOTAL=$((STEP_TOTAL + 1))
[ "$CONFORM" = no ] || STEP_TOTAL=$((STEP_TOTAL + 1))
mkdir -p /var/log/cockpia
(umask 077 && : >>"$LOG")
printf '\n==== %s · Cockpia %s\n' "$(date '+%F %T')" "$TITLE" >>"$LOG"
exec >>"$LOG" 2>&1
if [ "$FANCY" = 1 ]; then printf '%s[?25l' "$ESC" >&3; fi
printf '\n' >&3

# ---- Packages ------------------------------------------------------------------------------
say "Paquets du système"
export DEBIAN_FRONTEND=noninteractive
busy "met à jour la liste des paquets…" apt-get update -qq || fail "la liste des paquets n'a pas pu être mise à jour (apt-get update)."
# poppler-utils: the text of a PDF joined to a new product (pdftotext), for the AI; sudo: the four
# root commands Cockpia may run for the engines of the development databases (cockpia engine); jq:
# the safety hook of the AI's work reads each command with it; uidmap, slirp4netns,
# dbus-user-session: the AI's own Docker, without root (decision 0011).
busy "installe git, PostgreSQL et les outils…" apt-get install -y -qq git curl ca-certificates gnupg libatomic1 postgresql postgresql-contrib rsync debian-keyring debian-archive-keyring apt-transport-https poppler-utils sudo jq uidmap slirp4netns dbus-user-session \
  || fail "les paquets du système n'ont pas pu être installés."
# Docker on Cockpia's machine in every case: the AI builds and runs there (its own daemon); the
# system's one runs the products when this machine hosts them.
if ! command -v docker >/dev/null 2>&1 || ! command -v dockerd-rootless-setuptool.sh >/dev/null 2>&1; then
  busy "installe Docker (son script officiel)…" sh -c 'curl -fsSL https://get.docker.com | sh' || fail "Docker n'a pas pu être installé (script officiel get.docker.com)."
fi
if ! command -v caddy >/dev/null 2>&1; then
  busy "ajoute le dépôt de Caddy…" sh -c 'curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key | gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg && curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt -o /etc/apt/sources.list.d/caddy-stable.list && apt-get update -qq' \
    || fail "le dépôt de Caddy n'a pas pu être ajouté."
  busy "installe Caddy…" apt-get install -y -qq caddy || fail "Caddy n'a pas pu être installé."
fi
info "PostgreSQL $(pg_config --version 2>/dev/null | awk '{ print $2 }' || true)"
info "Caddy $(caddy version 2>/dev/null | awk '{ print $1 }' | sed 's/^v//')"
info "Docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || docker --version 2>/dev/null | awk '{ print $3 }' | tr -d ,)"

say "Node.js"
WANT=$(curl -fsSL https://nodejs.org/dist/index.json | tr '{' '\n' | sed -n 's/.*"version":"\(v26\.[0-9.]*\)".*/\1/p' | head -1)
[ -n "$WANT" ] || fail "impossible de connaître la dernière version de Node.js 26."
if [ "$("$NODE_DIR/bin/node" -v 2>/dev/null || true)" != "$WANT" ]; then
  TMP=$(mktemp -d)
  FILE="node-$WANT-linux-$ARCH.tar.gz"
  busy "télécharge Node.js ${WANT#v}…" curl -fsSL "https://nodejs.org/dist/$WANT/$FILE" -o "$TMP/$FILE" || fail "Node.js n'a pas pu être téléchargé."
  curl -fsSL "https://nodejs.org/dist/$WANT/SHASUMS256.txt" -o "$TMP/SHASUMS256.txt"
  (cd "$TMP" && grep " $FILE\$" SHASUMS256.txt | sha256sum -c - >/dev/null) || fail "le téléchargement de Node.js ne correspond pas à sa somme de contrôle."
  rm -rf "$NODE_DIR" && mkdir -p "$NODE_DIR"
  busy "installe Node.js…" tar -xzf "$TMP/$FILE" -C "$NODE_DIR" --strip-components=1
  rm -rf "$TMP"
  info "${WANT#v}, vérifié"
else
  info "${WANT#v}, déjà là"
fi
# No AI tool here (decision 0005): the first steps in the browser ask which one the user codes
# with, and Cockpia installs it in its own folder (~cockpia/ai/<tool>), at the version it pins.
# npm runs with this Node on its PATH.
npm_g() { PATH="$NODE_DIR/bin:$PATH" "$NODE_DIR/bin/npm" install -g --silent "$@" >/dev/null 2>&1; }

# ---- The user and the code -----------------------------------------------------------------
say "Le code de Cockpia"
id cockpia >/dev/null 2>&1 || useradd --system --home-dir "$DATA" --create-home --shell /bin/bash cockpia
mkdir -p "$DATA" /opt/cockpia "$CONF"
chown cockpia:cockpia "$DATA"
chmod 750 "$DATA"
get_code() {
  if [ -d "$FROM" ] && [ ! -d "$FROM/.git" ]; then
    # A plain folder: copied as it is (the node_modules, builds and local settings left out).
    rsync -a --delete --exclude node_modules --exclude dist --exclude .env.local "${FROM%/}/" "$APP/"
    chown -R cockpia:cockpia "$APP"
  elif [ -d "$APP/.git" ]; then
    # Already here: the branch (or tag) as it is now on the repository.
    as_cockpia git -C "$APP" fetch --quiet --tags --force origin
    as_cockpia git -C "$APP" checkout --quiet "$REF"
    if as_cockpia git -C "$APP" rev-parse --verify --quiet "origin/$REF" >/dev/null; then as_cockpia git -C "$APP" reset --quiet --hard "origin/$REF"; fi
  else
    find "$APP" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    as_cockpia git clone --quiet --branch "$REF" "$FROM" "$APP"
  fi
}
if [ "$MODE" = package ]; then
  # A release: downloaded, checked, unpacked next to the previous ones (to go back), then made the
  # current one.
  BASE="https://github.com/$RELEASES/releases/latest/download"
  [ -n "$WANT_VERSION" ] && BASE="https://github.com/$RELEASES/releases/download/cockpia-v$WANT_VERSION"
  TMP=$(mktemp -d)
  if [ -n "$PACKAGE" ]; then
    cp "$PACKAGE" "$TMP/cockpia.tar.gz"
    [ -f "$PACKAGE.sha256" ] && cp "$PACKAGE.sha256" "$TMP/cockpia.tar.gz.sha256"
  else
    busy "télécharge le paquet…" curl -fsSL "$BASE/cockpia.tar.gz" -o "$TMP/cockpia.tar.gz" || fail "Cockpia n'a pas pu être téléchargé ($BASE)."
    curl -fsSL "$BASE/cockpia.tar.gz.sha256" -o "$TMP/cockpia.tar.gz.sha256" || fail "la somme de contrôle de Cockpia n'a pas pu être téléchargée."
  fi
  CHECKED=''
  if [ -f "$TMP/cockpia.tar.gz.sha256" ]; then
    (cd "$TMP" && sha256sum -c cockpia.tar.gz.sha256 >/dev/null 2>&1) || fail "le paquet de Cockpia ne correspond pas à sa somme de contrôle."
    CHECKED=', paquet vérifié'
  else
    warn "Pas de somme de contrôle à côté du paquet : il n'a pas été vérifié."
  fi
  TOP=$(tar -tzf "$TMP/cockpia.tar.gz" | head -1 | cut -d/ -f1)
  case "$TOP" in cockpia-[0-9]*) ;; *) fail "ce paquet n'est pas celui de Cockpia." ;; esac
  mkdir -p /opt/cockpia/releases
  rm -rf "/opt/cockpia/releases/$TOP"
  busy "décompresse le paquet…" tar -xzf "$TMP/cockpia.tar.gz" -C /opt/cockpia/releases
  chown -R cockpia:cockpia "/opt/cockpia/releases/$TOP"
  rm -rf "$TMP"
  # An installation from the sources before: kept aside.
  if [ -d "$APP" ] && [ ! -L "$APP" ]; then mv "$APP" "/opt/cockpia/releases/sources-$(date +%Y%m%d-%H%M%S)"; fi
  ln -sfn "/opt/cockpia/releases/$TOP" "$APP"
  info "Cockpia $(cat "$APP/VERSION")$CHECKED"
else
[ -L "$APP" ] && rm -f "$APP"
mkdir -p "$APP" && chown cockpia:cockpia "$APP"
if ! busy "récupère le code…" get_code 2>"$DATA/.clone-error"; then
  case "$FROM" in
    git@*|ssh://*)
      # A private repository over SSH: a read-only key for this server, added once to the
      # repository (a "deploy key").
      [ -f "$DATA/.ssh/id_ed25519" ] || as_cockpia sh -c "mkdir -p ~/.ssh && chmod 700 ~/.ssh && ssh-keygen -q -t ed25519 -N '' -C 'cockpia@$(uname -n)' -f ~/.ssh/id_ed25519"
      live_clear
      printf '\n     Le dépôt est privé. Ajoutez cette clé, en lecture seule, aux clés de déploiement du dépôt :\n\n     %s%s%s\n' "$BOLD" "$(cat "$DATA/.ssh/id_ed25519.pub")" "$OFF" >&3
      [ "$INTERACTIVE" = 1 ] || fail "ajoutez la clé, puis relancez la même commande."
      ask _ "Appuyez sur Entrée une fois la clé ajoutée." ""
      busy "récupère le code…" get_code 2>"$DATA/.clone-error" || fail "le dépôt reste inaccessible : $(tail -1 "$DATA/.clone-error")"
      ;;
    *) fail "le code n'a pas pu être récupéré : $(tail -1 "$DATA/.clone-error")" ;;
  esac
fi
rm -f "$DATA/.clone-error"
info "$(as_cockpia git -C "$APP" log -1 --format='%h · %s' 2>/dev/null || echo 'copié depuis le dossier')"

say "Les dépendances et l’interface"
PNPM=$(sed -n 's/.*"packageManager": *"pnpm@\([0-9.]*\)".*/\1/p' "$APP/package.json")
busy "installe pnpm…" npm_g "pnpm@${PNPM:-12}" || fail "pnpm n'a pas pu être installé."
busy "installe les dépendances…" as_cockpia sh -c "cd '$APP' && pnpm config set store-dir '$DATA/.pnpm-store' >/dev/null && pnpm install --frozen-lockfile --reporter=silent" || fail "l'installation des dépendances a échoué."
busy "construit l’interface (quelques minutes)…" as_cockpia sh -c "cd '$APP' && pnpm --filter @cockpia/cockpit build" >"$DATA/build.log" 2>&1 || fail "la construction de l'interface a échoué : $(tail -3 "$DATA/build.log")"
info "dépendances installées, interface construite"
fi
# The programs: assembled in a release, the sources themselves otherwise.
SERVER=src/server.ts; [ -f "$APP/apps/cockpit/src/server.mjs" ] && SERVER=src/server.mjs
WORKER=src/main.ts; [ -f "$APP/apps/worker/src/main.mjs" ] && WORKER=src/main.mjs

# ---- The database and the settings ---------------------------------------------------------
say "La base et les réglages"
busy "démarre PostgreSQL…" systemctl enable --now postgresql || fail "PostgreSQL ne démarre pas : journalctl -u postgresql -n 50"
# The products' development databases: Cockpia makes their database and role itself (a first
# install or an update).
grant_dev() { runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_roles WHERE rolname = 'cockpia'" | grep -q 1 && runuser -u postgres -- psql -q -c "ALTER ROLE cockpia CREATEDB CREATEROLE" >/dev/null || true; }
grant_dev
if [ "$UPDATE" = 0 ]; then
  DB_PASS=$(random 32)
  runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_roles WHERE rolname = 'cockpia'" | grep -q 1 || runuser -u postgres -- psql -q -c "CREATE ROLE cockpia LOGIN PASSWORD '$DB_PASS'"
  runuser -u postgres -- psql -q -c "ALTER ROLE cockpia PASSWORD '$DB_PASS'"
  runuser -u postgres -- psql -qtA -c "SELECT 1 FROM pg_database WHERE datname = 'cockpia'" | grep -q 1 || runuser -u postgres -- psql -q -c "CREATE DATABASE cockpia OWNER cockpia"
  grant_dev
  TZ_NAME=$(timedatectl show -p Timezone --value 2>/dev/null || echo Europe/Paris)
  umask 077
  cat > "$CONF/cockpia.env" <<ENV
# Cockpia's settings (made by the installer). Never shown, never given to the AI.
DATABASE_URL=postgres://cockpia:$DB_PASS@127.0.0.1:5432/cockpia
BETTER_AUTH_SECRET=$(random 48)
COCKPIA_WORKER_TOKEN=$(random 48)
COCKPIA_URL=$URL
HOST=127.0.0.1
PORT=$PORT
COCKPIA_DATA=$DATA
COCKPIA_REPOS=$DATA/repos
COCKPIA_PRODUCTS_DIR=$DATA/products
COCKPIA_TIMEZONE=${TZ_NAME:-Europe/Paris}
COCKPIA_CLAUDE_ENV=$CONF/claude.env
ENV
  # The worker's own: its token and where things are, never the database's nor the session's.
  { sed -n 's/^\(COCKPIA_WORKER_TOKEN=.*\)$/\1/p' "$CONF/cockpia.env"; echo "COCKPIA_COCKPIT_URL=http://127.0.0.1:$PORT"; echo "COCKPIA_PRODUCTS_DIR=$DATA/products"; echo "COCKPIA_TIMEZONE=${TZ_NAME:-Europe/Paris}"; } > "$CONF/worker.env"
  touch "$CONF/claude.env"
  umask 022
fi
# Read by root (systemd) and by Cockpia's own user, nobody else.
chown root:cockpia "$CONF" "$CONF"/*.env
chmod 750 "$CONF"
chmod 640 "$CONF"/*.env
# The first account is made from the first visit, with this code (until an account exists).
if ! grep -q '^COCKPIA_SETUP_CODE=' "$CONF/cockpia.env"; then
  SETUP=''
  while [ "${#SETUP}" -lt 12 ]; do SETUP="$SETUP$(head -c 256 /dev/urandom | tr -dc 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789')"; done
  printf 'COCKPIA_SETUP_CODE=%s-%s-%s\n' "$(echo "$SETUP" | cut -c1-4)" "$(echo "$SETUP" | cut -c5-8)" "$(echo "$SETUP" | cut -c9-12)" >> "$CONF/cockpia.env"
fi
grep -q '^COCKPIA_CLAUDE_ENV=' "$CONF/cockpia.env" || printf 'COCKPIA_CLAUDE_ENV=%s/claude.env\n' "$CONF" >> "$CONF/cockpia.env"
mkdir -p "$DATA/repos" && chown cockpia:cockpia "$DATA/repos"
info "base « cockpia », réglages dans $CONF"

# Where the AI works, for the cockpit and the worker: its own home, its account apart (decision 0011).
set_env() { # set_env <file> <NAME> <value>: replaced, or added
  if grep -q "^$2=" "$1"; then sed -i "s|^$2=.*|$2=$3|" "$1"; else printf '%s=%s\n' "$2" "$3" >> "$1"; fi
}
. "$APP/install/ai-machine.sh"
for f in "$CONF/cockpia.env" "$CONF/worker.env"; do
  set_env "$f" COCKPIA_PRODUCTS_DIR "$AI_HOME/products"
  set_env "$f" COCKPIA_AI_HOME "$AI_HOME"
  set_env "$f" COCKPIA_AI_ISOLATED 1
done
set_env "$CONF/worker.env" DOCKER_HOST "$AI_DOCKER_HOST"

# ---- The services --------------------------------------------------------------------------
say "Les services"
cat > /etc/systemd/system/cockpia.service <<UNIT
[Unit]
Description=Cockpia (the cockpit)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
User=cockpia
# Its files in the AI's home stay writable by the AI (their shared group).
UMask=0007
WorkingDirectory=$APP/apps/cockpit
EnvironmentFile=$CONF/cockpia.env
Environment=PATH=$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$NODE_DIR/bin/node $SERVER
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
cat > /etc/systemd/system/cockpia-worker.service <<UNIT
[Unit]
Description=Cockpia worker (the AI: Claude Code, Codex)
After=cockpia.service

[Service]
# The AI's own account (decision 0011): free in its home and its own Docker, Cockpia out of reach;
# within the machine's means.
User=$AI_USER
Group=$AI_USER
UMask=0007
WorkingDirectory=$APP/apps/worker
EnvironmentFile=$CONF/worker.env
EnvironmentFile=-$CONF/claude.env
Environment=HOME=$AI_HOME
Environment=PATH=$AI_HOME/.local/bin:$NODE_DIR/bin:/usr/local/bin:/usr/bin:/bin
MemoryHigh=${AI_MEM_HIGH}M
MemoryMax=${AI_MEM_MAX}M
CPUWeight=50
ExecStart=$NODE_DIR/bin/node $WORKER
Restart=always
RestartSec=10

[Install]
WantedBy=multi-user.target
UNIT
install -m 755 "$APP/install/cockpia" /usr/local/bin/cockpia
# The engines of the development databases: the few root commands Cockpia may run (cockpia engine).
/usr/local/bin/cockpia engine setup
systemctl daemon-reload
systemctl enable cockpia cockpia-worker >/dev/null 2>&1
busy "démarre le cockpit…" systemctl restart cockpia
busy "attend que le cockpit réponde…" wait_up || fail "le cockpit ne démarre pas : journalctl -u cockpia -n 50"
busy "démarre le worker…" systemctl restart cockpia-worker
info "cockpit et worker démarrés"

# ---- ntfy: the alerts on the phone -----------------------------------------------------------
# A small push server next to Cockpia (decision of 2026-12-07): closed to everyone, Cockpia alone
# publishes; each person reads their own private topic from the ntfy app. Served by Caddy on its own
# port of the same address (same certificate, no DNS record). iPhones get instant notifications
# through ntfy.sh's wake-up relay (a message id only, never its content).
say "Les notifications (ntfy)"
NTFY_VERSION=2.38.3
NTFY_PORT=2586
NTFY_LOCAL=12586
NTFY_DIR=/opt/cockpia/ntfy
case "$ARCH" in x64) NTFY_ARCH=amd64 ;; *) NTFY_ARCH=$ARCH ;; esac
if [ "$("$NTFY_DIR/ntfy" --help 2>/dev/null | sed -n '/^VERSION:/{n;p}' | tr -d ' ')" != "$NTFY_VERSION" ]; then
  TMP=$(mktemp -d)
  FILE="ntfy_${NTFY_VERSION}_linux_${NTFY_ARCH}.tar.gz"
  busy "télécharge ntfy…" curl -fsSL "https://github.com/binwiederhier/ntfy/releases/download/v$NTFY_VERSION/$FILE" -o "$TMP/$FILE" || fail "ntfy n'a pas pu être téléchargé."
  curl -fsSL "https://github.com/binwiederhier/ntfy/releases/download/v$NTFY_VERSION/checksums.txt" -o "$TMP/checksums.txt"
  (cd "$TMP" && grep " $FILE\$" checksums.txt | sha256sum -c - >/dev/null) || fail "le téléchargement de ntfy ne correspond pas à sa somme de contrôle."
  tar -xzf "$TMP/$FILE" -C "$TMP"
  mkdir -p "$NTFY_DIR" && install -m 755 "$TMP/ntfy_${NTFY_VERSION}_linux_${NTFY_ARCH}/ntfy" "$NTFY_DIR/ntfy"
  rm -rf "$TMP"
fi
NTFY_URL="$URL:$NTFY_PORT"
mkdir -p "$DATA/ntfy" && chown cockpia:cockpia "$DATA/ntfy"
cat > "$CONF/ntfy.yml" <<NTFY
# ntfy for Cockpia (written by its installer): closed by default, Cockpia alone publishes.
base-url: "$NTFY_URL"
listen-http: "127.0.0.1:$NTFY_LOCAL"
behind-proxy: true
cache-file: "$DATA/ntfy/cache.db"
auth-file: "$DATA/ntfy/auth.db"
auth-default-access: "deny-all"
enable-signup: false
enable-login: false
upstream-base-url: "https://ntfy.sh"
NTFY
chown root:cockpia "$CONF/ntfy.yml" && chmod 640 "$CONF/ntfy.yml"
cat > /etc/systemd/system/cockpia-ntfy.service <<UNIT
[Unit]
Description=Cockpia notifications (ntfy)
After=network-online.target

[Service]
User=cockpia
ExecStart=$NTFY_DIR/ntfy serve --config $CONF/ntfy.yml
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable cockpia-ntfy >/dev/null 2>&1
systemctl restart cockpia-ntfy
for v in "COCKPIA_NTFY_URL=$NTFY_URL" "COCKPIA_NTFY_LOCAL=http://127.0.0.1:$NTFY_LOCAL" "COCKPIA_NTFY_BIN=$NTFY_DIR/ntfy" "COCKPIA_NTFY_CONFIG=$CONF/ntfy.yml"; do
  sed -i "/^${v%%=*}=/d" "$CONF/cockpia.env" && printf '%s\n' "$v" >> "$CONF/cockpia.env"
done
busy "redémarre le cockpit…" systemctl restart cockpia
info "ntfy $NTFY_VERSION, port $NTFY_PORT"

# ---- Caddy: the address, in HTTPS ----------------------------------------------------------
say "L’adresse"
SITE=$(printf '%s' "$URL" | sed 's#^https://##; s#^http://.*#:80#')
NTFY_SITE=$(printf '%s' "$URL" | sed 's#^https://##; s#^http://.*##')
cat > /etc/caddy/cockpia-cockpit.caddy <<SITE
# Cockpia itself (written by its installer).
$SITE {
	reverse_proxy 127.0.0.1:$PORT
}

# Its notifications server (ntfy), on its own port of the same address.
$NTFY_SITE:$NTFY_PORT {
	reverse_proxy 127.0.0.1:$NTFY_LOCAL
}
SITE
MAIN=/etc/caddy/Caddyfile
# Caddy's own example page is replaced; any other configuration is kept and imports Cockpia's.
if [ ! -f "$MAIN" ] || grep -q '/usr/share/caddy' "$MAIN"; then
  printf '# Cockpia, and the products it deploys on this server.\nimport /etc/caddy/cockpia-cockpit.caddy\nimport /etc/caddy/cockpia/*.caddy\n' > "$MAIN"
  mkdir -p /etc/caddy/cockpia
elif ! grep -q 'cockpia-cockpit.caddy' "$MAIN"; then
  printf '\nimport /etc/caddy/cockpia-cockpit.caddy\n' >> "$MAIN"
fi
caddy validate --config "$MAIN" --adapter caddyfile >/dev/null 2>&1 || fail "la configuration de Caddy est refusée : caddy validate --config $MAIN"
systemctl enable caddy >/dev/null 2>&1
busy "règle Caddy…" sh -c 'systemctl reload caddy 2>/dev/null || systemctl restart caddy' || fail "Caddy ne démarre pas : journalctl -u caddy -n 50"
if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then ufw allow 80/tcp >/dev/null && ufw allow 443/tcp >/dev/null && ufw allow "$NTFY_PORT/tcp" >/dev/null; fi
info "${URL#*://}, $(url_note)"

# ---- The first account ---------------------------------------------------------------------
# Made here with --email and --name (the password asked on the terminal); otherwise at the first
# visit, with the setup code given at the end.
if [ -n "$EMAIL" ] && [ -n "$NAME" ] && [ "$INTERACTIVE" = 1 ] && [ -z "$(admin users 2>/dev/null)" ]; then
  say "Le premier compte"
  live_clear
  if admin user add "$EMAIL" "$NAME" </dev/tty >&3 2>&4; then info "$EMAIL"; else warn "Le compte n'a pas été créé : sudo cockpia admin user add <e-mail> <nom>"; fi
fi

# ---- Claude Code's credentials ----------------------------------------------------------------
# Claude Code itself is installed and plugged in from the first steps in the browser ("Mise en
# route"); `sudo cockpia claude` pastes a token on a server without a browser: the file exists,
# empty, readable by Cockpia only.
[ -f "$CONF/claude.env" ] || : > "$CONF/claude.env"
chown root:cockpia "$CONF/claude.env" && chmod 640 "$CONF/claude.env"

# ---- Everything on one server --------------------------------------------------------------
if [ "$HOST_PRODUCTS" = yes ] && [ ! -f /etc/cockpia-agent/config.json ]; then
  say "L’agent de ce serveur"
  CMD=$(admin server local 2>/dev/null | tail -1)
  case "$CMD" in
    curl\ *) if busy "installe l’agent…" sh -c "$CMD"; then info "agent installé : ce serveur héberge aussi vos produits"; else warn "L'agent n'a pas pu être installé : ajoutez ce serveur depuis Serveurs."; fi ;;
    *) info "déjà enregistré dans Cockpia" ;;
  esac
fi
# This machine, when it hosts the products: put in conformity with the whole server profile before
# the address is given (a first install, or an update): the first steps show no gap (decision 0011).
if [ -f /etc/cockpia-agent/config.json ]; then
  say "La mise en conformité"
  busy_lines "règle ce serveur…" admin server conform-local || warn "La mise en conformité n'a pas pu se faire ici : Serveurs le montre, et « Tout mettre en conformité » la reprend."
fi

# ---- Ready ---------------------------------------------------------------------------------
step_done
CODE=''
[ -n "$(admin users 2>/dev/null)" ] || CODE=$(sed -n 's/^COCKPIA_SETUP_CODE=//p' "$CONF/cockpia.env")
if [ "$FANCY" = 1 ]; then
  printf '\n' >&3
  frame top
  frame "$(pad "${GREEN}✓${OFF} ${BOLD}Cockpia est prêt${OFF}" 30)${DIM}en $(took "$START")${OFF}"
  frame ''
  frame "${DIM}Ouvrez${OFF}   ${CYAN}$URL${OFF}"
  if [ -n "$CODE" ]; then
    frame "${DIM}Code${OFF}     ${MARK} $CODE ${OFF}"
    frame ''
    frame "Ensuite, dans le navigateur : le premier compte, avec ce code, la"
    frame "double authentification, puis la mise en route (l’IA, les e-mails,"
    frame "vos serveurs, les sauvegardes)."
  else
    frame ''
    if [ "$UPDATE" = 1 ]; then frame "Connectez-vous comme d’habitude : vos comptes et vos produits restent."
    else
      frame "Connectez-vous : à la première connexion, Cockpia vous fait régler"
      frame "la double authentification."
    fi
  fi
  frame bottom
  printf '   %ssudo cockpia status · logs · update · setup-code%s\n\n' "$DIM" "$OFF" >&3
else
  {
    printf '\nCockpia est prêt (en %s) : %s\n' "$(took "$START")" "$URL"
    if [ -n "$CODE" ]; then
      printf '  Code d’installation : %s (sudo cockpia setup-code le réaffiche)\n' "$CODE"
      printf '  Ensuite, dans le navigateur : le premier compte, avec ce code, la double authentification, puis la mise en route (l’IA, les e-mails, vos serveurs, les sauvegardes).\n'
    elif [ "$UPDATE" = 1 ]; then
      printf '  Connectez-vous comme d’habitude : vos comptes et vos produits restent.\n'
    else
      printf '  Connectez-vous : à la première connexion, Cockpia vous fait régler la double authentification.\n'
    fi
    printf 'sudo cockpia status · logs · update · setup-code\n'
  } >&3
fi
