#!/usr/bin/env bash
# =============================================================================
#  🎬 v2 – Proxmox VE One-Liner-Installer (LXC, Community-Scripts-Stil)
#  Upstream:       https://github.com/agentnativeinc/v2 (MIT)
#  Installer-Repo: https://github.com/HatchetMan111/V2-VideoServer
#
#  Installiert v2 (Version control for AI video projects) in einen
#  Debian-LXC (unprivileged, systemd):
#    - offizielles Release-Binary von v2.video (SHA-256-geprüft), git + ffmpeg
#    - Demo-Projekt unter /srv/v2/projects/demo (v2 init + Testvideo + v2 save)
#    - v2-diff.service (v2 diff, bindet nur 127.0.0.1:18080); nginx-Proxy auf :8080
#      (schreibt Host/Origin für die Loopback-Bindung von v2 diff um)
#    - ttyd-Webterminal (:8091, Basic-Auth) mit tmux-Session als User v2
#    - optional --with-claude: Claude Code CLI als User v2 (für die Agent-Arbeit)
#
#  Einzeiler (auf dem Proxmox-Host, als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)"
#
#  Modi: (ohne Flag) Install · --update · --status · --uninstall · --ctid N
# =============================================================================
set -Eeuo pipefail

# ── Konfiguration ──────────────────────────────────────────────────────────
APP_NAME="v2"
CT_HOSTNAME="${CT_HOSTNAME:-v2}"
REPO_RAW="https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh"
# shellcheck disable=SC2016  # bewusst single-quoted: kopierfertiger Literal-Einzeiler
ONE_LINER='bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)"'
UPSTREAM_URL="https://github.com/agentnativeinc/v2"

CT_USER="v2"
CT_USER_HOME="${CT_USER_HOME:-/home/v2}"
PROJECTS_ROOT="${PROJECTS_ROOT:-/srv/v2/projects}"
PROJECT_NAME="${PROJECT_NAME:-demo}"
CONFIG_DIR="${CONFIG_DIR:-/etc/v2}"
BIN_DIR="${BIN_DIR:-/usr/local/bin}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
NGINX_AVAILABLE_DIR="${NGINX_AVAILABLE_DIR:-/etc/nginx/sites-available}"
NGINX_ENABLED_DIR="${NGINX_ENABLED_DIR:-/etc/nginx/sites-enabled}"
RESOLV_FILE="${RESOLV_FILE:-/etc/resolv.conf}"
INNER_SCRIPT_PATH="${INNER_SCRIPT_PATH:-/root/.v2-inner.sh}"

APP_PORT="${APP_PORT:-8080}"      # nginx → v2-diff-UI (LAN)
TTYD_PORT="${TTYD_PORT:-8091}"    # ttyd-Webterminal (LAN, Basic-Auth)
DIFF_PORT="${DIFF_PORT:-18080}"   # v2 diff intern (nur 127.0.0.1 im CT)
TTYD_VERSION="${TTYD_VERSION:-1.7.7}"
V2_VERSION="${V2_VERSION:-latest}"   # latest oder Tag wie v0.12.6
WITH_CLAUDE="${WITH_CLAUDE:-0}"
TZ_VALUE="${TZ_VALUE:-Europe/Berlin}"

CPU="${CPU:-2}"
RAM="${RAM:-2048}"                # MB
DISK="${DISK:-8}"                 # GB (Basis + Demo; für viel Footage per pct resize vergrößern)
SWAP="${SWAP:-512}"               # MB
UNPRIV="${UNPRIV:-1}"
BRIDGE="${BRIDGE:-vmbr0}"
STORAGE="${STORAGE:-}"
STATIC_IP="${STATIC_IP:-}"        # z. B. 192.168.178.50/24, leer = DHCP
GATEWAY="${GATEWAY:-}"
CT_PASSWORD="${CT_PASSWORD:-}"
NON_INTERACTIVE="${NON_INTERACTIVE:-0}"
V2_WAIT_RETRIES="${V2_WAIT_RETRIES:-40}"
V2_WAIT_SLEEP="${V2_WAIT_SLEEP:-0.5}"
DNS_WAIT_SLEEP="${DNS_WAIT_SLEEP:-1}"

MODE="install"
CT_ID=""
FORCE=0
TEMPLATE_VOLID=""
CT_IP=""
INNER_OUT=""
TMP_INNER=""
CURRENT_STAGE="Initialisierung"
ORIG_ARGS=""

# ── Ausgabe ─────────────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'
  BL=$'\033[1;34m'; CL=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CL=""
fi
msg_info() { printf '%s[INFO]%s %s\n' "$BL" "$CL" "$*"; }
msg_ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$CL" "$*"; }
msg_warn() { printf '%s[WARN]%s %s\n' "$YW" "$CL" "$*"; }
msg_err()  { printf '%s[FAIL]%s %s\n' "$RD" "$CL" "$*" >&2; }
die()      { msg_err "$*"; exit 1; }

# Vollständige Fehlerkette statt nur der letzten Zeile.
on_error() {
  local exit_code=$1 line=$2 cmd=$3
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$exit_code"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Phase     : %s\n' "$CURRENT_STAGE"
    printf 'CTID      : %s\n' "${CT_ID:-<noch nicht gesetzt>}"
    printf '================================================\n'
  } >&2
  if [[ -n "${INNER_OUT:-}" && -s "${INNER_OUT:-}" ]]; then
    {
      printf '── Letzte Ausgabe aus dem Container ──\n'
      tail -n 30 "$INNER_OUT" | sed 's/^/    │ /' || true
    } >&2
  fi
  if [[ -n "${CT_ID:-}" ]] && pct status "$CT_ID" >/dev/null 2>&1; then
    {
      printf '── journalctl (v2-diff, v2-terminal, nginx) ──\n'
      pct exec "$CT_ID" -- journalctl -u v2-diff -u v2-terminal -u nginx -n 25 --no-pager 2>/dev/null \
        | sed 's/^/    │ /' || true
      printf 'Container %s bleibt zur Diagnose erhalten: pct enter %s\n' "$CT_ID" "$CT_ID"
    } >&2
  fi
  {
    printf 'Voller Trace: wget -qLO /tmp/v2-install.sh %s && bash -x /tmp/v2-install.sh %s\n' \
      "$REPO_RAW" "${ORIG_ARGS:-}"
    printf 'Log des Inner-Setups liegt ggf. in %s\n' "${INNER_OUT:-<keins>}"
  } >&2
  exit "$exit_code"
}
trap 'on_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

usage() {
  cat <<EOF
${APP_NAME}-Installer für Proxmox VE (LXC)

  ${ONE_LINER}

Optionen (hinter dem schließenden Anführungszeichen):
  --update           Bestehenden v2-CT aktualisieren (Binary + Units + nginx, Daten bleiben)
  --status           Status von CT, Diensten und Web-UI anzeigen
  --uninstall        CT inkl. Projekte löschen (Abfrage; mit --force ohne)
  --ctid N           Bestimmte Container-ID (Default: nächste freie ID)
  --bridge BR        Proxmox-Bridge (Default: vmbr0)
  --ip IP/24         Statische IPv4 statt DHCP (z. B. 192.168.178.50/24; --gw nötig)
  --gw GW            Gateway für --ip (z. B. 192.168.178.1)
  --with-claude      Claude Code CLI zusätzlich als User v2 installieren (opt-in)
  --v2-version TAG   v2-Version pinnen (Default: latest; z. B. v0.12.6)
  --non-interactive  Keine Rückfragen, Defaults + Umgebungsvariablen verwenden
  --force            Bestätigungsabfragen überspringen (nur --uninstall)
  --debug            Bash-Trace (set -x) für die Fehlersuche
  -h, --help         Diese Hilfe

Umgebungsvariablen: CTID CPU RAM DISK SWAP UNPRIV BRIDGE STATIC_IP GATEWAY
                    STORAGE CT_PASSWORD APP_PORT TTYD_PORT V2_VERSION WITH_CLAUDE
                    NON_INTERACTIVE
EOF
}

# ── Argumente ───────────────────────────────────────────────────────────────
# bash -c "$(wget …)" --flag landet in $0, nicht in $1 (bekannte Grube) → $0-Fallback.
# Mit "-- --flag" ist $0="--" und $1 das Flag – dann nichts voranstellen.
if [[ "${0}" == -* && "${0}" != "--" ]]; then
  set -- "$0" "$@"
fi

while (($#)); do
  case "$1" in
    --update)          MODE="update" ;;
    --uninstall)       MODE="uninstall" ;;
    --status)          MODE="status" ;;
    --ctid)
      [[ $# -ge 2 ]] || die "--ctid braucht eine Container-ID."
      CT_ID="$2"; shift ;;
    --bridge)
      [[ $# -ge 2 ]] || die "--bridge braucht einen Namen."
      BRIDGE="$2"; shift ;;
    --ip)
      [[ $# -ge 2 ]] || die "--ip braucht eine Adresse (z. B. 192.168.178.50/24)."
      STATIC_IP="$2"; shift ;;
    --gw)
      [[ $# -ge 2 ]] || die "--gw braucht eine Gateway-IP."
      GATEWAY="$2"; shift ;;
    --with-claude)     WITH_CLAUDE=1 ;;
    --v2-version)
      [[ $# -ge 2 ]] || die "--v2-version braucht einen Tag (z. B. v0.12.6)."
      V2_VERSION="$2"; shift ;;
    --non-interactive) NON_INTERACTIVE=1 ;;
    --force)           FORCE=1 ;;
    --debug|-x)        set -x ;;
    -h|--help)         usage; exit 0 ;;
    *)                 msg_err "Unbekannte Option: $1"; usage >&2; exit 1 ;;
  esac
  shift
done
ORIG_ARGS="$*"

# ── Grundchecks ─────────────────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root ausführen (Proxmox-Shell oder sudo -i)."
  command -v pct >/dev/null || die "pct nicht gefunden – bitte auf dem Proxmox-Host ausführen."
  command -v pveam >/dev/null || die "pveam nicht gefunden – Proxmox VE nötig."
}

# ── Helfer ──────────────────────────────────────────────────────────────────
gen_password() {
  local s
  s="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
  printf '%s' "${s:0:20}"
}

interactive() { (( NON_INTERACTIVE == 0 )) && [[ -t 0 ]]; }

ask() { # <prompt> <default> <zielvariable>
  local prompt=$1 default=$2 __var=$3 answer=""
  if ! interactive; then
    printf -v "$__var" '%s' "$default"
    return
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer || true
  else
    read -erp "${prompt}: " answer || true
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # <prompt> <default: y|n>
  local prompt=$1 default=${2:-n} answer=""
  if ! interactive; then
    [[ "$default" == "y" ]]
    return
  fi
  read -r -p "${prompt} [j/N]: " answer || true
  answer=${answer:-$default}
  [[ "$answer" =~ ^[jJyY]$ ]]
}

next_free_id() {
  local id
  id="$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)"
  [[ "$id" =~ ^[0-9]+$ ]] || id=100
  while pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; do
    ((id++))
  done
  printf '%s\n' "$id"
}

validate_ctid() {
  local id=$1
  [[ "$id" =~ ^[0-9]+$ ]] || { msg_err "CTID muss numerisch sein."; return 1; }
  (( id >= 100 && id <= 999999999 )) || { msg_err "CTID muss zwischen 100 und 999999999 liegen."; return 1; }
  if pct status "$id" &>/dev/null || qm status "$id" &>/dev/null; then
    msg_err "ID ${id} ist bereits belegt (CT oder VM)."
    return 1
  fi
  return 0
}

find_ct_id() {
  local id="" f cand
  # pct list zeigt den Hostnamen als letzte Spalte (Name)
  id="$(pct list 2>/dev/null | awk -v n="$CT_HOSTNAME" 'NR>1 && $NF == n {print $1; exit}' || true)"
  # Schneller Fallback: Hostname direkt in /etc/pve/lxc/*.conf suchen
  # (pct config pro CT ist auf einem vollen Host sehr langsam).
  if [[ -z "$id" && -d /etc/pve/lxc ]]; then
    for f in /etc/pve/lxc/*.conf; do
      [[ -e "$f" ]] || continue
      if grep -qE "^hostname: ${CT_HOSTNAME}\$" "$f" 2>/dev/null; then
        id="$(basename "$f" .conf)"; break
      fi
    done
  fi
  # Portabler Fallback nur ohne pmxcfs-Verzeichnis (z. B. Testumgebung)
  if [[ -z "$id" && ! -d /etc/pve/lxc ]]; then
    for cand in $(pct list 2>/dev/null | awk 'NR>1 {print $1}' || true); do
      if [[ "$(pct config "$cand" 2>/dev/null | awk -F': ' '/^hostname:/ {print $2; exit}' || true)" == "$CT_HOSTNAME" ]]; then
        id="$cand"; break
      fi
    done
  fi
  printf '%s\n' "$id"
}

resolve_existing_ct() {
  if [[ -n "$CT_ID" ]]; then
    pct status "$CT_ID" >/dev/null 2>&1 || die "Container ${CT_ID} existiert nicht (pct status ${CT_ID})."
  else
    CT_ID="$(find_ct_id)"
    [[ -n "$CT_ID" ]] || die "Kein Container mit Hostname '${CT_HOSTNAME}' gefunden – mit --ctid N angeben (pct list)."
  fi
}

get_ct_ip() {
  local ip=""
  ip="$(pct exec "$CT_ID" -- ip -4 -o addr show dev eth0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1 || true)"
  if [[ -z "$ip" ]]; then
    ip="$(pct exec "$CT_ID" -- hostname -I 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) {print $i; exit}}' || true)"
  fi
  printf '%s\n' "$ip"
}

wait_code() { # <erwarteter_code> <url> [curl-args…]  – Host-Check
  local want=$1 url=$2; shift 2
  local i code=""
  LAST_CODE=""
  for ((i=1; i<=V2_WAIT_RETRIES; i++)); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "$@" "$url" || true)"
    if [[ "$code" == "$want" ]]; then LAST_CODE="$code"; return 0; fi
    sleep "$V2_WAIT_SLEEP"
  done
  LAST_CODE="${code:-000}"
  return 1
}

wait_ct_dns() {
  local i ok=0
  for i in $(seq 1 6); do
    if pct exec "$CT_ID" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      ok=$((ok+1))
    else
      ok=0
    fi
    (( ok >= 2 )) && return 0
    sleep "$DNS_WAIT_SLEEP"
  done
  msg_warn "DNS im Container antwortet nicht – schreibe Fallback-Nameserver nach ${RESOLV_FILE}"
  pct exec "$CT_ID" -- sh -c "printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > '${RESOLV_FILE}'"
  ok=0
  for i in $(seq 1 6); do
    if pct exec "$CT_ID" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      ok=$((ok+1))
    else
      ok=0
    fi
    if (( ok >= 2 )); then
      msg_ok "DNS funktioniert (Fallback-Nameserver aktiv)"
      return 0
    fi
    sleep "$DNS_WAIT_SLEEP"
  done
  msg_warn "DNS funktioniert weiterhin nicht – apt/Downloads könnten scheitern (Resolv-Datei: ${RESOLV_FILE})"
}

select_storage() {
  CURRENT_STAGE="Storage-Auswahl"
  local name type status avail avail_gb entry
  local need_kib=$(( DISK * 1024 * 1024 ))

  if [[ -n "$STORAGE" ]]; then
    if ! pvesm status --content rootdir 2>/dev/null \
      | awk -v s="$STORAGE" 'NR>1 && $1==s && $3=="active" {found=1} END {exit !found}'; then
      die "Storage '${STORAGE}' existiert nicht, ist nicht aktiv oder unterstützt kein rootdir (pvesm status --content rootdir)."
    fi
    avail="$(pvesm status --content rootdir 2>/dev/null | awk -v s="$STORAGE" 'NR>1 && $1==s {print $6; exit}')"
    if [[ "$avail" =~ ^[0-9]+$ ]] && (( avail < need_kib )); then
      msg_warn "Storage '${STORAGE}' hat nur $(( avail / 1024 / 1024 )) GB frei – ${DISK} GB gewünscht (vorgegeben, wird verwendet)."
    else
      msg_info "Storage: ${STORAGE} (vorgegeben)"
    fi
    return
  fi

  local -a thin=() other=() thin_low=() other_low=()
  while read -r name type status avail; do
    [[ -n "$name" && "$status" == "active" ]] || continue
    [[ "$avail" =~ ^[0-9]+$ ]] || avail=0
    avail_gb=$(( avail / 1024 / 1024 ))
    case "$type" in
      lvmthin|zfspool|btrfs)
        if (( avail >= need_kib )); then thin+=("${name} ${avail_gb}"); else thin_low+=("${name} ${avail_gb}"); fi
        ;;
      dir|lvm)
        if (( avail >= need_kib )); then other+=("${name} ${avail_gb}"); else other_low+=("${name} ${avail_gb}"); fi
        ;;
    esac
  done < <(pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1, $2, $3, $6}')

  if ((${#thin[@]})); then
    entry="${thin[0]}"
    STORAGE="${entry% *}"
    msg_info "Storage automatisch gewählt: ${STORAGE} (Thin-Pool, ${entry##* } GB frei)"
  elif ((${#other[@]})); then
    entry="${other[0]}"
    STORAGE="${entry% *}"
    if ((${#thin_low[@]})); then
      msg_warn "Thin-Pool(s) zu voll für ${DISK} GB (${thin_low[*]} GB frei) – nutze '${STORAGE}' (${entry##* } GB frei)."
    else
      msg_warn "Kein Thin-Pool verfügbar – nutze '${STORAGE}' (${entry##* } GB frei). Freien Platz prüfen!"
    fi
  else
    local all=""
    for entry in "${thin_low[@]}" "${other_low[@]}"; do
      [[ -n "$entry" ]] || continue
      all+="${entry% *} (${entry##* } GB), "
    done
    die "Kein Storage hat genug Platz für ${DISK} GB: ${all%, }. Kleineres DISK setzen (z. B. DISK=4) oder auf dem Host Platz schaffen."
  fi
}

select_template() {
  CURRENT_STAGE="Template"
  local host_arch
  case "$(uname -m)" in
    x86_64|amd64)  host_arch="amd64" ;;
    aarch64|arm64) host_arch="arm64" ;;
    *) host_arch="$(dpkg --print-architecture 2>/dev/null || true)" ;;
  esac
  [[ -n "$host_arch" ]] || die "Host-Architektur nicht erkannt (uname -m: $(uname -m))."

  msg_info "Aktualisiere Template-Liste (pveam update)"
  pveam update >/dev/null 2>&1 || msg_warn "pveam update fehlgeschlagen – nutze vorhandene Template-Liste"

  local ver tpl="" available
  available="$(pveam available --section system 2>/dev/null || true)"
  for ver in 13 12; do
    # Nur Templates für die Host-Architektur (pveam listet auch arm64 auf x86_64!)
    tpl="$(awk -v p="^debian-${ver}-standard_" -v a="_${host_arch}.tar" \
      '$2 ~ p && index($2, a) {print $2}' <<<"$available" | sort -V | tail -n1 || true)"
    [[ -n "$tpl" ]] && break
  done
  [[ -n "$tpl" ]] || die "Kein debian-13/debian-12-standard Template für ${host_arch} verfügbar (pveam available --section system)."

  msg_info "Lade Template ${tpl}"
  pveam download local "$tpl" >/dev/null 2>&1 || true

  TEMPLATE_VOLID="$(pveam list local 2>/dev/null | awk '{print $1}' | grep -F "$tpl" | head -n1 || true)"
  [[ -n "$TEMPLATE_VOLID" ]] || die "Template ${tpl} wurde nicht im Storage 'local' gefunden (pveam list local)."
  msg_ok "Template: ${TEMPLATE_VOLID}"
}

create_container() {
  CURRENT_STAGE="Container-Erstellung"
  local net="name=eth0,bridge=${BRIDGE}"
  if [[ -n "$STATIC_IP" ]]; then
    net+=",ip=${STATIC_IP},gw=${GATEWAY}"
  else
    net+=",ip=dhcp"
  fi

  local -a args=(
    "$CT_ID" "$TEMPLATE_VOLID"
    --hostname "$CT_HOSTNAME"
    --cores "$CPU"
    --memory "$RAM"
    --swap "$SWAP"
    --rootfs "${STORAGE}:${DISK}"
    --net0 "$net"
    --unprivileged "$UNPRIV"
    --features "nesting=1,keyctl=1"
    --onboot 1
    --start 1
    --password "$CT_PASSWORD"
    --description "v2 – Version control for AI video projects (${UPSTREAM_URL})"
  )

  msg_info "Erstelle Container ${CT_ID}: ${CPU} vCPU, ${RAM} MB RAM, ${DISK} GB Disk, Storage ${STORAGE}"
  pct create "${args[@]}"
  msg_ok "Container ${CT_ID} erstellt"
}

wait_for_container() {
  CURRENT_STAGE="Container-Start"
  local i ip st=""
  for ((i=1; i<=20; i++)); do
    st="$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || true)"
    [[ "$st" == "running" ]] && break
    sleep 1
  done
  if [[ "$st" != "running" ]]; then
    msg_warn "Container ${CT_ID} läuft nicht (Status: ${st:-unbekannt}) – Startversuch mit Diagnose …"
    pct start "$CT_ID" 2>&1 | sed 's/^/    │ /' || true
    st="$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || true)"
    [[ "$st" == "running" ]] || die "Container ${CT_ID} startet nicht (Status: ${st:-unbekannt}; siehe Ausgabe oben)."
  fi

  for ((i=1; i<=90; i++)); do
    ip="$(get_ct_ip)"
    [[ -n "$ip" ]] && break
    sleep 1
  done
  [[ -n "$ip" ]] || die "Container ${CT_ID} hat keine IPv4-Adresse erhalten."
  CT_IP="$ip"
  msg_ok "Container ${CT_ID} läuft, IP: ${CT_IP}"
  wait_ct_dns
}

ensure_ct_running() {
  local st
  st="$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || true)"
  if [[ "$st" != "running" ]]; then
    msg_info "Container ${CT_ID} ist ${st:-gestoppt} – starte …"
    pct start "$CT_ID"
  fi
  wait_for_container
}

# ── Inner-Script (läuft IM Container; Werte kommen über INNER_*-Env) ────────
inner_script() {
  cat <<'INNEREOF'
#!/usr/bin/env bash
set -Eeuo pipefail

MODE="${INNER_MODE:?}"
APP_PORT="${INNER_APP_PORT:?}"
TTYD_PORT="${INNER_TTYD_PORT:?}"
DIFF_PORT="${INNER_DIFF_PORT:?}"
CT_USER="${INNER_CT_USER:?}"
CT_USER_HOME="${INNER_CT_USER_HOME:?}"
PROJECTS_ROOT="${INNER_PROJECTS_ROOT:?}"
PROJECT_NAME="${INNER_PROJECT_NAME:?}"
CONFIG_DIR="${INNER_CONFIG_DIR:?}"
BIN_DIR="${INNER_BIN_DIR:?}"
SYSTEMD_DIR="${INNER_SYSTEMD_DIR:?}"
NGINX_AVAILABLE_DIR="${INNER_NGINX_AVAILABLE_DIR:?}"
NGINX_ENABLED_DIR="${INNER_NGINX_ENABLED_DIR:?}"
TTYD_VERSION="${INNER_TTYD_VERSION:?}"
V2_VERSION="${INNER_V2_VERSION:?}"
WITH_CLAUDE="${INNER_WITH_CLAUDE:?}"
TZ_VALUE="${INNER_TZ:-Europe/Berlin}"
WAIT_RETRIES="${INNER_WAIT_RETRIES:-40}"
WAIT_SLEEP="${INNER_WAIT_SLEEP:-0.5}"

export DEBIAN_FRONTEND=noninteractive LC_ALL=C LANG=C

say() { echo "▸ $*"; }
ok()  { echo "✔ $*"; }
die() { echo "✘ FEHLER: $*" >&2; exit 1; }
err_trap() {
  local ec=$1 line=$2 cmd=$3
  echo "✘ FEHLER im Container-Setup, Zeile ${line} (Exit ${ec}): ${cmd}" >&2
  exit "$ec"
}
trap 'err_trap "$?" "$LINENO" "$BASH_COMMAND"' ERR

TMPD=""
cleanup() {
  if [[ -n "${TMPD:-}" && -d "${TMPD:-}" ]]; then rm -rf "$TMPD"; fi
}
trap cleanup EXIT

wait_code_in() { # <erwarteter_code> <url> [curl-args…]
  local want=$1 url=$2; shift 2
  local i code=""
  for ((i=1; i<=WAIT_RETRIES; i++)); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$@" "$url" || true)"
    [[ "$code" == "$want" ]] && return 0
    sleep "$WAIT_SLEEP"
  done
  echo "letzter HTTP-Code: ${code:-000}" >&2
  return 1
}

as_user() { su - "$CT_USER" -c "$1"; }

# 1/7 Systempakete
say "1/7 Systempakete (git, ffmpeg, nginx, tmux …)"
apt_try=0
until apt-get update -qq -o Acquire::Retries=3 && \
      apt-get install -y -qq --no-install-recommends -o Acquire::Retries=3 \
        git ffmpeg curl ca-certificates nginx tmux procps iproute2 >/dev/null; do
  apt_try=$((apt_try+1))
  if (( apt_try >= 2 )); then
    die "apt-get fehlgeschlagen – DNS/Repo im Container prüfen (getent hosts deb.debian.org)."
  fi
  sleep 2
done
ok "Systempakete installiert"

# 2/7 Benutzer + Verzeichnisse
say "2/7 Benutzer ${CT_USER} + Verzeichnisse"
if ! id "$CT_USER" >/dev/null 2>&1; then
  useradd -m -U -s /bin/bash -d "$CT_USER_HOME" "$CT_USER"
fi
mkdir -p "$PROJECTS_ROOT" "$CONFIG_DIR" "$CT_USER_HOME"
chown "${CT_USER}:${CT_USER}" "$PROJECTS_ROOT" "$CT_USER_HOME"
chmod 755 "$PROJECTS_ROOT"
if command -v timedatectl >/dev/null 2>&1; then
  timedatectl set-timezone "$TZ_VALUE" >/dev/null 2>&1 || true
fi
ok "Benutzer ${CT_USER} bereit"

# 3/7 v2-Binary (offizielles Release, SHA-256 geprüft)
say "3/7 v2 CLI (${V2_VERSION}) von v2.video laden und SHA-256 prüfen"
case "$(uname -m)" in
  x86_64|amd64)  V2_FILE="v2-linux-amd64"; TTYD_ARCH="x86_64" ;;
  aarch64|arm64) V2_FILE="v2-linux-arm64"; TTYD_ARCH="aarch64" ;;
  *) die "Nicht unterstützte Architektur: $(uname -m) (v2 unterstützt Linux amd64/arm64)." ;;
esac
mkdir -p "$BIN_DIR"
TMPD="$(mktemp -d)"
RELEASE_URL="https://v2.video/releases/${V2_VERSION}"
curl -fsSL --retry 3 -o "$TMPD/v2" "${RELEASE_URL}/${V2_FILE}"
curl -fsSL --retry 3 -o "$TMPD/checksums.txt" "${RELEASE_URL}/checksums.txt"
want_sum="$(awk -v f="$V2_FILE" '$2 == f {print $1}' "$TMPD/checksums.txt")"
got_sum="$(sha256sum "$TMPD/v2" | awk '{print $1}')"
if [[ -z "$want_sum" || "$want_sum" != "$got_sum" ]]; then
  die "SHA-256 passt nicht (${V2_FILE}): erwartet '${want_sum:-<fehlt>}', erhalten '${got_sum}'. Nichts installiert."
fi
install -m 0755 "$TMPD/v2" "${BIN_DIR}/v2.new"
mv -f "${BIN_DIR}/v2.new" "${BIN_DIR}/v2"
V2_VER_OUT="$("${BIN_DIR}/v2" --version 2>/dev/null || true)"
[[ "$V2_VER_OUT" == v2\ version\ * ]] || die "v2 startet nicht korrekt: '${V2_VER_OUT}'"
ok "${V2_VER_OUT} nach ${BIN_DIR}/v2 (SHA-256 ${got_sum:0:12}…)"

# 4/7 ttyd (statisches Web-Terminal)
say "4/7 ttyd ${TTYD_VERSION} (Web-Terminal)"
need_ttyd=1
if [[ -x "${BIN_DIR}/ttyd" ]] && "${BIN_DIR}/ttyd" -v 2>/dev/null | grep -q "$TTYD_VERSION"; then
  need_ttyd=0
fi
if (( need_ttyd )); then
  TTYD_BASE="https://github.com/tsl0922/ttyd/releases/download/${TTYD_VERSION}"
  curl -fsSL --retry 3 -o "$TMPD/ttyd" "${TTYD_BASE}/ttyd.${TTYD_ARCH}"
  curl -fsSL --retry 3 -o "$TMPD/ttyd-SHA256SUMS" "${TTYD_BASE}/SHA256SUMS"
  want_sum="$(awk -v f="ttyd.${TTYD_ARCH}" '$2 == f {print $1}' "$TMPD/ttyd-SHA256SUMS")"
  got_sum="$(sha256sum "$TMPD/ttyd" | awk '{print $1}')"
  if [[ -z "$want_sum" || "$want_sum" != "$got_sum" ]]; then
    die "SHA-256 passt nicht (ttyd.${TTYD_ARCH})."
  fi
  install -m 0755 "$TMPD/ttyd" "${BIN_DIR}/ttyd"
  ok "ttyd ${TTYD_VERSION} installiert"
else
  ok "ttyd ${TTYD_VERSION} bereits vorhanden"
fi

# 5/7 optional Claude Code + Demo-Projekt
say "5/7 Projekt und Agent-Hilfen"
if [[ "$WITH_CLAUDE" == "1" ]]; then
  if ! as_user 'test -x "$HOME/.local/bin/claude"'; then
    say "  Claude Code CLI für ${CT_USER} installieren (offizieller Native-Installer) …"
    as_user 'curl -fsSL https://claude.ai/install.sh | bash' >/dev/null \
      || die "Claude-Code-CLI konnte nicht installiert werden."
  fi
  if ! grep -qF '.local/bin' "${CT_USER_HOME}/.bashrc" 2>/dev/null; then
    printf '\nexport PATH="$HOME/.local/bin:$PATH"\n' >> "${CT_USER_HOME}/.bashrc"
    chown "${CT_USER}:${CT_USER}" "${CT_USER_HOME}/.bashrc"
  fi
  CLAUDE_VER="$(as_user '"$HOME/.local/bin/claude" --version 2>/dev/null | head -n1' || true)"
  ok "Claude Code CLI installiert (${CLAUDE_VER:-Version unbekannt})"
fi

PROJECT_DIR="${PROJECTS_ROOT}/${PROJECT_NAME}"
if [[ "$MODE" == "install" ]]; then
  say "  Demo-Projekt unter ${PROJECT_DIR} anlegen (v2 init + Testvideo + v2 save) …"
  mkdir -p "$PROJECT_DIR"
  chown "${CT_USER}:${CT_USER}" "$PROJECT_DIR"
  DEMO_FFMPEG="ffmpeg -v error -f lavfi -i testsrc=duration=2:size=320x180:rate=15 -f lavfi -i sine=frequency=440:duration=2 -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest -y out/final.mp4"
  as_user "cd '${PROJECT_DIR}' && '${BIN_DIR}/v2' init"
  if [[ ! -f "${PROJECT_DIR}/out/final.mp4" ]]; then
    as_user "cd '${PROJECT_DIR}' && ${DEMO_FFMPEG}"
  fi
  if ! as_user "cd '${PROJECT_DIR}' && '${BIN_DIR}/v2' log" 2>/dev/null | grep -q '^v1'; then
    as_user "cd '${PROJECT_DIR}' && '${BIN_DIR}/v2' save -m 'Demo: erstes Beispielvideo' --prompt 'Erzeuge ein Beispielvideo' --change 'whole video: Testbild mit Ton' --assemble '${DEMO_FFMPEG}' --model demo"
  fi
  chown -R "${CT_USER}:${CT_USER}" "$PROJECT_DIR"
  ok "Demo-Projekt bereit: ${PROJECT_DIR} (v1 gespeichert)"
else
  ok "Projekt und Konfiguration bleiben erhalten (Update-Modus)"
fi

# 6/7 Konfiguration, systemd-Units, nginx-Proxy
say "6/7 Konfiguration, systemd-Dienste und nginx-Proxy"
mkdir -p "$CONFIG_DIR" "$SYSTEMD_DIR" "$NGINX_AVAILABLE_DIR" "$NGINX_ENABLED_DIR"

if [[ ! -f "${CONFIG_DIR}/v2-diff.env" ]]; then
  cat > "${CONFIG_DIR}/v2-diff.env" <<ENV1
# Projekt für die v2-diff-Oberfläche (Ordner mit .v2/)
V2_PROJECT_DIR=${PROJECT_DIR}
# Interner Port von "v2 diff" (bindet nur 127.0.0.1); davor steht nginx auf :${APP_PORT}
V2_DIFF_PORT=${DIFF_PORT}
ENV1
  chmod 600 "${CONFIG_DIR}/v2-diff.env"
  ok "Konfiguration neu: ${CONFIG_DIR}/v2-diff.env (Projekt ${PROJECT_DIR})"
else
  ok "Konfiguration erhalten: ${CONFIG_DIR}/v2-diff.env"
fi

if [[ ! -f "${CONFIG_DIR}/terminal.env" ]]; then
  PW="$(head -c 512 /dev/urandom | LC_ALL=C tr -dc 'A-Za-z0-9')"
  PW="${PW:0:20}"
  cat > "${CONFIG_DIR}/terminal.env" <<ENV2
TTYD_USER=${CT_USER}
TTYD_PASSWORD=${PW}
ENV2
  chmod 600 "${CONFIG_DIR}/terminal.env"
  ok "Web-Terminal-Login erzeugt (${CONFIG_DIR}/terminal.env, Modus 600)"
else
  ok "Web-Terminal-Login erhalten: ${CONFIG_DIR}/terminal.env"
fi

cat > "${SYSTEMD_DIR}/v2-diff.service" <<UNIT1
[Unit]
Description=v2 diff – Versions-Oberfläche (${UPSTREAM_URL:-https://github.com/agentnativeinc/v2})
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${CT_USER}
Group=${CT_USER}
EnvironmentFile=${CONFIG_DIR}/v2-diff.env
ExecStart=/bin/sh -c 'cd "\$V2_PROJECT_DIR" && exec ${BIN_DIR}/v2 diff --no-open --port "\$V2_DIFF_PORT"'
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT1

cat > "${SYSTEMD_DIR}/v2-terminal.service" <<UNIT2
[Unit]
Description=v2 Web-Terminal (ttyd) – v2 CLI + tmux als Benutzer ${CT_USER}
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=${CT_USER}
Group=${CT_USER}
EnvironmentFile=${CONFIG_DIR}/terminal.env
Environment=PATH=${CT_USER_HOME}/.local/bin:${BIN_DIR}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
WorkingDirectory=${PROJECTS_ROOT}
ExecStart=/bin/sh -c 'exec ${BIN_DIR}/ttyd --port ${TTYD_PORT} --interface 0.0.0.0 --writable --credential "\${TTYD_USER}:\${TTYD_PASSWORD}" tmux new -A -s v2'
Restart=always
RestartSec=3

[Install]
WantedBy=multi-user.target
UNIT2

cat > "${NGINX_AVAILABLE_DIR}/v2" <<NGINX
# v2-Diff-UI: nginx setzt Host/Origin auf 127.0.0.1 um, weil "v2 diff"
# nur auf 127.0.0.1 lauscht und nur Host 127.0.0.1/localhost akzeptiert.
server {
    listen ${APP_PORT} default_server;
    server_name _;

    # Health-Check: fragt die v2-API ab (200 + Versions-JSON, wenn alles läuft)
    location = /health {
        proxy_pass http://127.0.0.1:${DIFF_PORT}/api/versions;
        proxy_set_header Host 127.0.0.1:${DIFF_PORT};
        proxy_set_header Origin "";
        proxy_set_header Sec-Fetch-Site "";
        proxy_connect_timeout 5s;
        proxy_read_timeout 10s;
    }

    location / {
        proxy_pass http://127.0.0.1:${DIFF_PORT};
        proxy_http_version 1.1;
        proxy_set_header Host 127.0.0.1:${DIFF_PORT};
        proxy_set_header Origin "";
        proxy_set_header Sec-Fetch-Site "";
        proxy_buffering off;
        proxy_request_buffering off;
        proxy_read_timeout 300s;
    }
}
NGINX
ln -sfn "${NGINX_AVAILABLE_DIR}/v2" "${NGINX_ENABLED_DIR}/v2"
rm -f "${NGINX_ENABLED_DIR}/default"
nginx -t || die "nginx-Konfiguration ist ungültig (nginx -t)."
ok "nginx-Konfiguration gültig (Port ${APP_PORT} → 127.0.0.1:${DIFF_PORT})"

# 7/7 Dienste starten + Gegenprobe
say "7/7 Dienste aktivieren, starten und prüfen"
systemctl daemon-reload
systemctl enable -q v2-diff v2-terminal nginx
systemctl restart nginx
systemctl restart v2-diff v2-terminal
for svc in nginx v2-diff v2-terminal; do
  if ! systemctl is-active --quiet "$svc"; then
    systemctl status "$svc" --no-pager -l 2>/dev/null || true
    journalctl -u "$svc" -n 40 --no-pager 2>/dev/null || true
    die "Dienst ${svc} ist nicht aktiv (siehe Ausgabe oben)."
  fi
done

wait_code_in 200 "http://127.0.0.1:${DIFF_PORT}/api/versions" -H "Host: 127.0.0.1:${DIFF_PORT}" \
  || die "v2 diff antwortet lokal nicht (Port ${DIFF_PORT})."
wait_code_in 200 "http://127.0.0.1:${APP_PORT}/health" \
  || die "nginx-Proxy /health antwortet nicht (Port ${APP_PORT})."
wait_code_in 401 "http://127.0.0.1:${TTYD_PORT}/" \
  || die "ttyd antwortet nicht mit HTTP 401 (Basic-Auth aktiv?) auf Port ${TTYD_PORT}."
TTYD_USER_VALUE="$(sed -n 's/^TTYD_USER=//p' "${CONFIG_DIR}/terminal.env" | head -n1 || true)"
TTYD_PASS_VALUE="$(sed -n 's/^TTYD_PASSWORD=//p' "${CONFIG_DIR}/terminal.env" | head -n1 || true)"
wait_code_in 200 "http://127.0.0.1:${TTYD_PORT}/" -u "${TTYD_USER_VALUE}:${TTYD_PASS_VALUE}" \
  || die "ttyd-Login funktioniert nicht (Basic-Auth)."

ok "Container-Setup abgeschlossen"
INNEREOF
}

run_inner() {
  local mode=$1
  CURRENT_STAGE="Container-Setup (${mode})"
  msg_info "Übertrage Setup-Script in den Container und führe es aus …"
  TMP_INNER="$(mktemp)"
  INNER_OUT="$(mktemp)"
  inner_script > "$TMP_INNER"
  bash -n "$TMP_INNER" || die "Generiertes Inner-Script hat einen Syntaxfehler."
  pct push "$CT_ID" "$TMP_INNER" "$INNER_SCRIPT_PATH" >/dev/null
  pct exec "$CT_ID" -- env \
    INNER_MODE="$mode" \
    INNER_APP_PORT="$APP_PORT" \
    INNER_TTYD_PORT="$TTYD_PORT" \
    INNER_DIFF_PORT="$DIFF_PORT" \
    INNER_CT_USER="$CT_USER" \
    INNER_CT_USER_HOME="$CT_USER_HOME" \
    INNER_PROJECTS_ROOT="$PROJECTS_ROOT" \
    INNER_PROJECT_NAME="$PROJECT_NAME" \
    INNER_CONFIG_DIR="$CONFIG_DIR" \
    INNER_BIN_DIR="$BIN_DIR" \
    INNER_SYSTEMD_DIR="$SYSTEMD_DIR" \
    INNER_NGINX_AVAILABLE_DIR="$NGINX_AVAILABLE_DIR" \
    INNER_NGINX_ENABLED_DIR="$NGINX_ENABLED_DIR" \
    INNER_TTYD_VERSION="$TTYD_VERSION" \
    INNER_V2_VERSION="$V2_VERSION" \
    INNER_WITH_CLAUDE="$WITH_CLAUDE" \
    INNER_TZ="$TZ_VALUE" \
    INNER_WAIT_RETRIES="$V2_WAIT_RETRIES" \
    INNER_WAIT_SLEEP="$V2_WAIT_SLEEP" \
    bash "$INNER_SCRIPT_PATH" 2>&1 | tee "$INNER_OUT"
  rm -f "$TMP_INNER"
  TMP_INNER=""
}

# ── Verifikation vom Host ───────────────────────────────────────────────────
verify_remote() {
  CURRENT_STAGE="Verifikation"
  wait_code 200 "http://${CT_IP}:${APP_PORT}/health" \
    || die "Health-Check fehlgeschlagen (http://${CT_IP}:${APP_PORT}/health, letzter HTTP-Code: ${LAST_CODE:-000})."
  if ! curl -fsS --max-time 10 "http://${CT_IP}:${APP_PORT}/health" 2>/dev/null | grep -q '"versions"'; then
    die "v2-diff-API antwortet nicht mit Versions-JSON über nginx (Port ${APP_PORT})."
  fi
  msg_ok "Health-Check OK: http://${CT_IP}:${APP_PORT}/health"
  wait_code 200 "http://${CT_IP}:${APP_PORT}/" \
    || die "Diff-Oberfläche antwortet nicht (http://${CT_IP}:${APP_PORT}/, letzter HTTP-Code: ${LAST_CODE:-000})."
  msg_ok "Diff-Oberfläche erreichbar: http://${CT_IP}:${APP_PORT}/"
  wait_code 401 "http://${CT_IP}:${TTYD_PORT}/" \
    || die "Web-Terminal antwortet nicht mit HTTP 401 (Basic-Auth aktiv?) auf Port ${TTYD_PORT}."
  msg_ok "Web-Terminal erreichbar (Basic-Auth aktiv): http://${CT_IP}:${TTYD_PORT}/"

  local svc
  for svc in nginx v2-diff v2-terminal; do
    if ! pct exec "$CT_ID" -- systemctl is-active --quiet "$svc"; then
      die "Service ${svc} ist nicht aktiv (pct exec ${CT_ID} -- systemctl status ${svc})."
    fi
  done
  msg_ok "Dienste aktiv: nginx, v2-diff, v2-terminal"
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
read_ct_env_value() { # <datei> <schluessel>
  pct exec "$CT_ID" -- sh -c "sed -n 's/^$2=//p' '$1' 2>/dev/null | head -n1" 2>/dev/null || true
}

print_summary() {
  local action=${1:-install}
  local project_dir ttyd_user ttyd_pw
  project_dir="$(read_ct_env_value "${CONFIG_DIR}/v2-diff.env" V2_PROJECT_DIR)"
  [[ -n "$project_dir" ]] || project_dir="${PROJECTS_ROOT}/${PROJECT_NAME}"
  ttyd_user="$(read_ct_env_value "${CONFIG_DIR}/terminal.env" TTYD_USER)"
  ttyd_pw="$(read_ct_env_value "${CONFIG_DIR}/terminal.env" TTYD_PASSWORD)"
  ttyd_user="${ttyd_user:-$CT_USER}"

  printf '\n'
  if [[ "$action" == "update" ]]; then
    msg_ok "${APP_NAME} wurde aktualisiert."
  else
    msg_ok "${APP_NAME} wurde erfolgreich installiert."
  fi
  printf '  Diff-UI    : %shttp://%s:%s/%s  (nginx → 127.0.0.1:%s)\n' "$GN" "$CT_IP" "$APP_PORT" "$CL" "$DIFF_PORT"
  printf '  Terminal   : %shttp://%s:%s/%s  Login: %s / %s\n' "$GN" "$CT_IP" "$TTYD_PORT" "$CL" "$ttyd_user" "${ttyd_pw:-<unbekannt>}"
  printf '  Projekt    : %s\n' "$project_dir"
  printf '  Hostname   : %s   CTID: %s\n' "$CT_HOSTNAME" "$CT_ID"
  if [[ "$action" == "install" ]]; then
    printf '  Ressourcen : %s vCPU, %s MB RAM, %s GB Disk (%s)\n' "$CPU" "$RAM" "$DISK" "$STORAGE"
    if [[ -n "$CT_PASSWORD" ]]; then
      printf '  Root-PW    : %s (einmalig angezeigt – ändern: pct enter %s → passwd)\n' "$CT_PASSWORD" "$CT_ID"
    fi
    printf '  Demo       : Projekt enthält ein Testvideo (v1). Eigenes Projekt: %s/v2-diff.env anpassen + systemctl restart v2-diff\n' "$CONFIG_DIR"
  fi
  printf '  Update     : %s --update\n' "$ONE_LINER"
  printf '  Konsole    : pct enter %s\n' "$CT_ID"
}

# ── Status ──────────────────────────────────────────────────────────────────
status_report() {
  CURRENT_STAGE="Status"
  resolve_existing_ct
  local st ip project_dir ttyd_user ttyd_pw code svc
  st="$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || true)"
  printf '\n'
  msg_ok "${APP_NAME}-Status (CT ${CT_ID}, ${st:-unbekannt})"
  if [[ "$st" != "running" ]]; then
    printf '  Hinweis    : Container läuft nicht – starten: pct start %s\n' "$CT_ID"
    return 0
  fi
  ip="$(get_ct_ip)"
  project_dir="$(read_ct_env_value "${CONFIG_DIR}/v2-diff.env" V2_PROJECT_DIR)"
  ttyd_user="$(read_ct_env_value "${CONFIG_DIR}/terminal.env" TTYD_USER)"
  ttyd_pw="$(read_ct_env_value "${CONFIG_DIR}/terminal.env" TTYD_PASSWORD)"
  ttyd_user="${ttyd_user:-$CT_USER}"
  printf '  IP         : %s\n' "${ip:-<keine>}"
  printf '  Projekt    : %s\n' "${project_dir:-<unbekannt>}"
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://${ip}:${APP_PORT}/health" 2>/dev/null || true)"
  if [[ "$code" == "200" ]]; then
    printf '  Diff-UI    : http://%s:%s/  (Health OK, HTTP 200)\n' "${ip:-?}" "$APP_PORT"
  else
    printf '  Diff-UI    : http://%s:%s/  (Health FEHLER, HTTP %s)\n' "${ip:-?}" "$APP_PORT" "${code:-000}"
  fi
  printf '  Terminal   : http://%s:%s/  Login: %s / %s\n' "${ip:-?}" "$TTYD_PORT" "$ttyd_user" "${ttyd_pw:-<unbekannt>}"
  for svc in v2-diff v2-terminal nginx; do
    if pct exec "$CT_ID" -- systemctl is-active --quiet "$svc"; then
      printf '  Dienst %-11s: active\n' "$svc"
    else
      printf '  Dienst %-11s: NICHT aktiv\n' "$svc"
    fi
  done
  printf '  Update     : %s --update\n' "$ONE_LINER"
  printf '  Konsole    : pct enter %s\n' "$CT_ID"
}

# ── Deinstallieren ──────────────────────────────────────────────────────────
uninstall_ct() {
  CURRENT_STAGE="Deinstallieren"
  resolve_existing_ct
  local answer=""
  if (( FORCE == 1 )); then
    msg_warn "Container ${CT_ID} wird gestoppt und gelöscht (--force)."
  else
    printf 'Container %s (%s) inkl. Projekte wirklich stoppen und löschen? [ja/nein]: ' "$CT_ID" "$CT_HOSTNAME"
    read -r answer || answer=""
    if ! [[ "$answer" =~ ^(ja|JA|Ja|j|J|yes|YES)$ ]]; then
      msg_info "Abgebrochen."
      exit 1
    fi
  fi
  msg_info "Stoppe Container ${CT_ID} …"
  pct stop "$CT_ID" >/dev/null 2>&1 || true
  msg_info "Lösche Container ${CT_ID} …"
  pct destroy "$CT_ID" --purge
  msg_ok "Container ${CT_ID} wurde gelöscht."
}

# ── Hauptablauf ─────────────────────────────────────────────────────────────
main() {
  require_root

  case "$MODE" in
    status)
      status_report
      exit 0
      ;;
    uninstall)
      uninstall_ct
      exit 0
      ;;
    update)
      resolve_existing_ct
      ensure_ct_running
      run_inner update
      verify_remote
      print_summary update
      exit 0
      ;;
  esac

  # Installationsmodus
  local existing
  existing="$(find_ct_id)"
  if [[ -n "$CT_ID" ]]; then
    validate_ctid "$CT_ID" || die "CTID ${CT_ID} ist ungültig oder bereits belegt."
  else
    if [[ -n "$existing" ]]; then
      die "Es gibt bereits einen Container mit Hostname '${CT_HOSTNAME}' (CT ${existing}). Update: ${ONE_LINER} --update  oder neue ID: --ctid N"
    fi
    CT_ID="$(next_free_id)"
  fi

  if interactive; then
    local input
    ask "Container-ID" "$CT_ID" input
    while ! validate_ctid "$input" 2>/dev/null; do
      ask "Container-ID (frei, ab 100)" "$CT_ID" input
    done
    CT_ID="$input"
    ask "CPU-Kerne" "$CPU" CPU
    ask "RAM in MB" "$RAM" RAM
    ask "Disk in GB" "$DISK" DISK
    if ask_yes_no "Unprivileged Container (empfohlen)?" y; then
      UNPRIV=1
    else
      UNPRIV=0
      msg_warn "Privileged Container: mehr Rechte im Host-Kernel – nur bei Bedarf."
    fi
    ask "Statische IP (CIDR, leer = DHCP)" "$STATIC_IP" STATIC_IP
    if [[ -n "$STATIC_IP" ]]; then
      ask "Gateway" "$GATEWAY" GATEWAY
    fi
    ask "Root-Passwort (leer = generieren)" "$CT_PASSWORD" CT_PASSWORD
  fi

  [[ "$CPU" =~ ^[0-9]+$ ]] && (( CPU > 0 )) || die "CPU muss eine positive Zahl sein (ist: '${CPU}')."
  [[ "$RAM" =~ ^[0-9]+$ ]] && (( RAM > 0 )) || die "RAM muss eine positive Zahl sein (ist: '${RAM}')."
  [[ "$DISK" =~ ^[0-9]+$ ]] && (( DISK > 0 )) || die "DISK muss eine positive Zahl sein (ist: '${DISK}')."
  [[ "$UNPRIV" == "0" || "$UNPRIV" == "1" ]] || die "UNPRIV muss 0 oder 1 sein (ist: '${UNPRIV}')."
  if [[ -n "$STATIC_IP" && -z "$GATEWAY" ]]; then
    die "Bei --ip (statische IP) ist --gw (Gateway) nötig, z. B. --gw 192.168.178.1."
  fi
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD="$(gen_password)"

  select_storage
  select_template
  validate_ctid "$CT_ID" || die "CTID ${CT_ID} ist ungültig oder belegt."
  create_container
  wait_for_container
  run_inner install
  verify_remote
  print_summary install
}

main "$@"
