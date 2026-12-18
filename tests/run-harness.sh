#!/usr/bin/env bash
# Mock-Harness für install/v2.sh – läuft ohne Proxmox-Host und ohne root.
# Mocks (pct, pveam, curl, apt-get, systemctl, su …) liegen in tests/mocks/.
# Jeder Case bekommt eine eigene Sandbox unter tests/.work/case-*; alle
# Schreibpfade des Installers werden per Env in die Sandbox umgelenkt.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export ROOT
INSTALLER="$ROOT/install/v2.sh"
export INSTALLER
WORK="$ROOT/tests/.work"
PASSED=0; FAILED=0

unset -f grep 2>/dev/null || true   # Profil exportiert ugrep-Funktion (bekannte Grube)
chmod +x "$ROOT/tests/mocks/"* 2>/dev/null || true

# Installer prüft EUID=0 → Harness im unprivilegierten User-Namespace als root laufen lassen
if [[ "$(id -u)" -ne 0 ]]; then
  command -v unshare >/dev/null || { echo "unshare fehlt und Harness läuft nicht als root"; exit 1; }
  exec unshare -rm bash "$0" "$@"
fi

mkdir -p "$WORK"

# ── Assertions ─────────────────────────────────────────────────────────────
expect_contains() { # $1 name, $2 haystack, $3 needle
  if grep -qF -- "$3" <<<"$2"; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – erwartet: $3"; echo "    ── Output: $(head -c 500 <<<"$2" | tr '\n' '│')"; fi
}
expect_file() { # $1 name, $2 Pfad
  if [[ -e "$2" ]]; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – fehlt: $2"; fi
}
expect_no_file() { # $1 name, $2 Pfad
  if [[ ! -e "$2" ]]; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – sollte fehlen: $2"; fi
}
expect_exec() { # $1 name, $2 Pfad
  if [[ -x "$2" ]]; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – nicht ausführbar: $2"; fi
}
expect_calls() { # $1 name, $2 needle in calls.log
  if grep -qF -- "$2" "$SB/state/calls.log" 2>/dev/null; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – calls.log ohne: $2"; fi
}
expect_no_calls() { # $1 name, $2 needle in calls.log
  if ! grep -qF -- "$2" "$SB/state/calls.log" 2>/dev/null; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – calls.log enthält unerwartet: $2"; fi
}
expect_rc() { # $1 name, $2 erwartet (0|nz), $3 tatsächlich
  if { [[ "$3" == "0" && "$2" == "0" ]] || [[ "$3" != "0" && "$2" == "nz" ]]; }; then PASSED=$((PASSED+1)); echo "  PASS: $1"
  else FAILED=$((FAILED+1)); echo "  FAIL: $1 – rc=$3, erwartet $2"; fi
}
export -f expect_contains expect_file expect_no_file expect_exec expect_calls expect_no_calls expect_rc

# ── Sandbox ────────────────────────────────────────────────────────────────
sandbox_up() {
  local sb=$1
  mkdir -p "$sb"/{state,fixtures,bin}
  mkdir -p "$sb/ctfs"/{home-v2,projects,etc-v2,systemd,nginx-avail,nginx-en,usr-local-bin,resolv}
  local m
  for m in "$ROOT/tests/mocks/"*; do
    case "$(basename "$m")" in
      fixture-*) continue ;;
    esac
    ln -sf "$m" "$sb/bin/$(basename "$m")"
  done
  cp "$ROOT/tests/mocks/fixture-v2" "$sb/fixtures/v2-bin"; chmod 755 "$sb/fixtures/v2-bin"
  cp "$ROOT/tests/mocks/fixture-ttyd" "$sb/fixtures/ttyd-bin"; chmod 755 "$sb/fixtures/ttyd-bin"
  cp "$ROOT/tests/mocks/fixture-claude-install" "$sb/fixtures/install-claude.sh"; chmod 755 "$sb/fixtures/install-claude.sh"
  local v2sum tsum
  v2sum="$(sha256sum "$sb/fixtures/v2-bin" | awk '{print $1}')"
  printf '%s  v2-linux-amd64\n%s  v2-linux-arm64\n' "$v2sum" "$v2sum" > "$sb/fixtures/checksums.txt"
  tsum="$(sha256sum "$sb/fixtures/ttyd-bin" | awk '{print $1}')"
  printf '%s  ttyd.x86_64\n%s  ttyd.aarch64\n' "$tsum" "$tsum" > "$sb/fixtures/ttyd-sums.txt"
  printf 'VMID       Status     Lock         Name\n100 running gamma\n101 running alpha\n205 running beta\n' > "$sb/state/ct-list.txt"
  printf 'nameserver 1.2.3.4\n' > "$sb/ctfs/resolv.conf"
}
export -f sandbox_up

seed_ct() { # $1 VMID $2 Status $3 Hostname [env]
  printf 'VMID       Status     Lock         Name\n100 running gamma\n%s %s %s\n205 running beta\n' "$1" "$2" "$3" > "$SB/state/ct-list.txt"
  if [[ "${4:-}" == "env" ]]; then
    printf 'V2_PROJECT_DIR=/srv/v2/projects/mein-video\nV2_DIFF_PORT=18080\n' > "$CONFIG_DIR/v2-diff.env"
    chmod 600 "$CONFIG_DIR/v2-diff.env"
    printf 'TTYD_USER=v2\nTTYD_PASSWORD=OldPass1234567890\n' > "$CONFIG_DIR/terminal.env"
    chmod 600 "$CONFIG_DIR/terminal.env"
    mkdir -p "$PROJECTS_ROOT/mein-video/.v2"
    printf '#!/bin/sh\necho old-v2\n' > "$BIN_DIR/v2"
    chmod 755 "$BIN_DIR/v2"
    printf '[Unit]\nDescription=old\n' > "$SYSTEMD_DIR/v2-diff.service"
  fi
}
export -f seed_ct

reset_env() {
  unset CPU RAM DISK SWAP UNPRIV BRIDGE STORAGE STATIC_IP GATEWAY CT_PASSWORD \
    APP_PORT TTYD_PORT DIFF_PORT V2_VERSION WITH_CLAUDE PROJECT_NAME PROJECTS_ROOT \
    CONFIG_DIR BIN_DIR SYSTEMD_DIR NGINX_AVAILABLE_DIR NGINX_ENABLED_DIR RESOLV_FILE \
    INNER_SCRIPT_PATH CT_HOSTNAME CT_USER_HOME NON_INTERACTIVE TZ_VALUE TTYD_VERSION \
    DNS_FAIL_N FAIL_HEALTH FAIL_HEALTH_INNER FAIL_APT FAIL_SYSTEMCTL FAIL_SERVICE FAIL_NGINX BAD_V2_SUM \
    PVEAM_EMPTY PVEAM_NO13 DNS_WAIT_SLEEP V2_WAIT_RETRIES V2_WAIT_SLEEP FAIL_TTYD_AUTH \
    FAIL_DIFF PVESM_THIN_FULL PVESM_NONE_FIT 2>/dev/null || true
  return 0
}

run_case() { # $1 Name, $2 Invoker, $3 Seed-Snippet (optional), $4 Env-Präfix (optional)
  local name="$1" invoker="$2" seed="${3:-}" envpre="${4:-}"
  echo "── $name"
  reset_env
  SB="$(mktemp -d "$WORK/case-XXXXXX")"
  sandbox_up "$SB"
  export SB SB_STATE="$SB/state" SB_FIXTURES="$SB/fixtures"
  export HOME="$SB/ctfs/home-v2"
  export CONFIG_DIR="$SB/ctfs/etc-v2"
  export BIN_DIR="$SB/ctfs/usr-local-bin"
  export SYSTEMD_DIR="$SB/ctfs/systemd"
  export NGINX_AVAILABLE_DIR="$SB/ctfs/nginx-avail"
  export NGINX_ENABLED_DIR="$SB/ctfs/nginx-en"
  export PROJECTS_ROOT="$SB/ctfs/projects"
  export CT_USER_HOME="$SB/ctfs/home-v2"
  export INNER_SCRIPT_PATH="$SB/ctfs/inner.sh"
  export RESOLV_FILE="$SB/ctfs/resolv.conf"
  export V2_WAIT_RETRIES=2 V2_WAIT_SLEEP=0.01 DNS_WAIT_SLEEP=0.01
  export PATH="$SB/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
  if [[ -n "$seed" ]]; then eval "$seed"; fi
  local out rc=0
  out="$(mktemp)"
  if [[ -n "${CASE_STDIN:-}" ]]; then
    ( eval "$envpre $invoker" ) >"$out" 2>&1 <<<"$CASE_STDIN" || rc=$?
  else
    ( eval "$envpre $invoker" ) >"$out" 2>&1 </dev/null || rc=$?
  fi
  OUT="$(cat "$out")"; RC=$rc
  rm -f "$out"
  CASE_STDIN=""
  if [[ "${HARNESS_DEBUG_OUT:-0}" == "1" ]]; then
    echo "  ┌─ rc=$RC"; tail -n 30 <<<"$OUT" | sed 's/^/  │ /'
  fi
}

report() {
  echo
  echo "═══ Ergebnis: $PASSED Assertions PASS, $FAILED FAIL ═══"
  if [[ "${HARNESS_KEEP:-0}" == "1" ]]; then
    echo "Sandboxes behalten unter: $WORK"
  else
    rm -rf "$WORK"/case-* 2>/dev/null
  fi
  [[ $FAILED -eq 0 ]]
}

# ══════════════════════════ CASES ══════════════════════════════════════════

run_case "install_happy (Auto-ID 102, Thin-Storage, Summary, Dateien)" 'bash "$INSTALLER"'
expect_rc "rc=0" 0 "$RC"
expect_contains "Summary Diff-UI" "$OUT" "http://10.0.0.42:8080/"
expect_contains "Summary Terminal" "$OUT" "http://10.0.0.42:8091/"
expect_contains "Summary CTID" "$OUT" "CTID: 102"
expect_contains "Summary Root-PW" "$OUT" "Root-PW"
expect_contains "Summary Projekt" "$OUT" "$PROJECTS_ROOT/demo"
expect_calls "CT 102 erstellt (Auto-ID)" "create 102"
expect_contains "Thin-Pool bevorzugt (local-lvm)" "$(cat "$SB/state/create-args.txt")" "--rootfs local-lvm:8"
expect_contains "unprivileged 1" "$(cat "$SB/state/create-args.txt")" "--unprivileged 1"
expect_contains "features nesting+keyctl" "$(cat "$SB/state/create-args.txt")" "--features nesting=1,keyctl=1"
expect_contains "onboot 1" "$(cat "$SB/state/create-args.txt")" "--onboot 1"
expect_contains "start 1" "$(cat "$SB/state/create-args.txt")" "--start 1"
expect_contains "hostname v2" "$(cat "$SB/state/create-args.txt")" "--hostname v2"
expect_contains "net0 dhcp" "$(cat "$SB/state/create-args.txt")" "--net0 name=eth0,bridge=vmbr0,ip=dhcp"
expect_contains "Root-Passwort gesetzt" "$(cat "$SB/state/create-args.txt")" "--password"
expect_calls "Debian-13-Template geladen (amd64, nicht arm64)" "download local debian-13-standard_13.6-1_amd64.tar.zst"
expect_calls "User v2 angelegt" "useradd -m -U -s /bin/bash -d $CT_USER_HOME v2"
expect_calls "v2-Release geladen" "v2.video/releases/latest/v2-linux-amd64"
expect_calls "Checksums geladen" "v2.video/releases/latest/checksums.txt"
expect_calls "ttyd 1.7.7 geladen" "ttyd/releases/download/1.7.7/ttyd.x86_64"
expect_calls "Inner-Script gepusht" "pct push 102"
expect_calls "Inner install lief" "exec 102 env INNER_MODE=install"
expect_calls "apt-Pakete installiert" "apt-get install -y -qq --no-install-recommends"
expect_calls "v2 init lief" "v2 init"
expect_calls "v2 save lief" "v2 save -m Demo: erstes Beispielvideo"
expect_calls "nginx -t" "nginx -t"
expect_calls "systemctl restart nginx" "systemctl restart nginx"
expect_calls "systemctl restart v2-diff v2-terminal" "systemctl restart v2-diff v2-terminal"
expect_no_calls "Claude nicht installiert (ohne Flag)" "claude.ai/install.sh"
expect_file "v2-Binary" "$BIN_DIR/v2"
expect_exec "v2-Binary ausführbar" "$BIN_DIR/v2"
expect_file "ttyd-Binary" "$BIN_DIR/ttyd"
expect_exec "ttyd-Binary ausführbar" "$BIN_DIR/ttyd"
expect_file "v2-diff.env" "$CONFIG_DIR/v2-diff.env"
expect_contains "env: Projektpfad" "$(cat "$CONFIG_DIR/v2-diff.env")" "V2_PROJECT_DIR=$PROJECTS_ROOT/demo"
expect_contains "env: interner Port" "$(cat "$CONFIG_DIR/v2-diff.env")" "V2_DIFF_PORT=18080"
expect_file "terminal.env" "$CONFIG_DIR/terminal.env"
expect_contains "env: ttyd-User" "$(cat "$CONFIG_DIR/terminal.env")" "TTYD_USER=v2"
PW="$(sed -n 's/^TTYD_PASSWORD=//p' "$CONFIG_DIR/terminal.env")"
if [[ "$PW" =~ ^[A-Za-z0-9]{20}$ ]]; then PASSED=$((PASSED+1)); echo "  PASS: ttyd-Passwort 20 alnum"
else FAILED=$((FAILED+1)); echo "  FAIL: ttyd-Passwort='$PW'"; fi
expect_contains "Summary druckt ttyd-Login" "$OUT" "Login: v2 / $PW"
expect_file "Unit v2-diff.service" "$SYSTEMD_DIR/v2-diff.service"
expect_contains "Unit: EnvironmentFile" "$(cat "$SYSTEMD_DIR/v2-diff.service")" "EnvironmentFile=$CONFIG_DIR/v2-diff.env"
expect_contains "Unit: v2 diff Befehl" "$(cat "$SYSTEMD_DIR/v2-diff.service")" "v2 diff --no-open --port"
expect_contains "Unit: User v2" "$(cat "$SYSTEMD_DIR/v2-diff.service")" "User=v2"
expect_file "Unit v2-terminal.service" "$SYSTEMD_DIR/v2-terminal.service"
expect_contains "Unit: ttyd Port" "$(cat "$SYSTEMD_DIR/v2-terminal.service")" "ttyd --port 8091"
expect_contains "Unit: ttyd Credential" "$(cat "$SYSTEMD_DIR/v2-terminal.service")" "--credential"
expect_contains "Unit: tmux Session" "$(cat "$SYSTEMD_DIR/v2-terminal.service")" "tmux new -A -s v2"
expect_file "nginx-Conf" "$NGINX_AVAILABLE_DIR/v2"
expect_contains "nginx: listen 8080" "$(cat "$NGINX_AVAILABLE_DIR/v2")" "listen 8080 default_server;"
expect_contains "nginx: health proxy" "$(cat "$NGINX_AVAILABLE_DIR/v2")" "proxy_pass http://127.0.0.1:18080/api/versions;"
expect_contains "nginx: Host-Rewrite" "$(cat "$NGINX_AVAILABLE_DIR/v2")" "proxy_set_header Host 127.0.0.1:18080;"
expect_contains "nginx: Origin leeren" "$(cat "$NGINX_AVAILABLE_DIR/v2")" 'proxy_set_header Origin "";'
expect_contains "nginx: Sec-Fetch-Site leeren" "$(cat "$NGINX_AVAILABLE_DIR/v2")" 'proxy_set_header Sec-Fetch-Site "";'
expect_file "nginx-Symlink enabled" "$NGINX_ENABLED_DIR/v2"
expect_file "Demo-Projekt .v2/commit.json" "$PROJECTS_ROOT/demo/.v2/commit.json"
expect_file "Demo-Projekt out/final.mp4" "$PROJECTS_ROOT/demo/out/final.mp4"
expect_contains "Verifikation Health OK" "$OUT" "Health-Check OK"

run_case "install_--ctid_explicit" 'bash "$INSTALLER" --ctid 150'
expect_rc "rc=0" 0 "$RC"
expect_calls "CT 150 erstellt" "create 150"
expect_contains "Summary CTID 150" "$OUT" "CTID: 150"

run_case "install_--ip_ohne_--gw_stirbt" 'bash "$INSTALLER" --ctid 151 --ip 10.0.0.9/24'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler --gw" "$OUT" "--gw"
expect_no_calls "kein create" "create 151"

run_case "install_--ip_mit_--gw" 'bash "$INSTALLER" --ctid 151 --ip 10.0.0.9/24 --gw 10.0.0.1'
expect_rc "rc=0" 0 "$RC"
expect_contains "net0 statisch" "$(cat "$SB/state/create-args.txt")" "ip=10.0.0.9/24,gw=10.0.0.1"

run_case "install_dup_hostname_stirbt" 'bash "$INSTALLER"' 'seed_ct 102 running v2'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler mit Update-Hinweis" "$OUT" "bereits einen Container mit Hostname"
expect_no_calls "kein create" "create 1"

run_case "install_ctid_taken_stirbt" 'bash "$INSTALLER" --ctid 101'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler belegt" "$OUT" "bereits belegt"
expect_no_calls "kein create 101" "create 101"

run_case "install_ohne_pct_stirbt" 'bash "$INSTALLER"' '' 'PATH="/usr/bin:/bin"'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler pct" "$OUT" "pct nicht gefunden"

run_case "install_checksum_mismatch_stirbt" 'bash "$INSTALLER"' '' 'BAD_V2_SUM=1'
expect_rc "rc nz" nz "$RC"
expect_contains "SHA-256-Fehler" "$OUT" "SHA-256 passt nicht"
expect_no_file "kein v2-Binary installiert" "$BIN_DIR/v2"

run_case "install_apt_fail_zeigt_Fehlerkette" 'bash "$INSTALLER"' '' 'FAIL_APT=1'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehlerkette-Überschrift" "$OUT" "FEHLER"
expect_contains "Inner-Fehlerzeile" "$OUT" "FEHLER: apt-get fehlgeschlagen"
expect_contains "Äußere Fehlerkette mit Zeile" "$OUT" "Zeile     :"

run_case "install_health_fail_stirbt" 'bash "$INSTALLER"' '' 'FAIL_HEALTH=1'
expect_rc "rc nz" nz "$RC"
expect_contains "Health-Fehler (Host-Check)" "$OUT" "Health-Check fehlgeschlagen"

run_case "install_health_fail_innen_stirbt" 'bash "$INSTALLER"' '' 'FAIL_HEALTH_INNER=1'
expect_rc "rc nz" nz "$RC"
expect_contains "Health-Fehler (nginx-Proxy im CT)" "$OUT" "nginx-Proxy /health antwortet nicht"

run_case "install_nginx_config_fail_stirbt" 'bash "$INSTALLER"' '' 'FAIL_NGINX=1'
expect_rc "rc nz" nz "$RC"
expect_contains "nginx -t Fehler" "$OUT" "nginx-Konfiguration ist ungültig"

run_case "install_service_inactive_stirbt" 'bash "$INSTALLER"' '' 'FAIL_SERVICE=v2-diff'
expect_rc "rc nz" nz "$RC"
expect_contains "Dienst-Fehler" "$OUT" "Dienst v2-diff ist nicht aktiv"

run_case "install_ttyd_auth_fail_stirbt" 'bash "$INSTALLER"' '' 'FAIL_TTYD_AUTH=1'
expect_rc "rc nz" nz "$RC"
expect_contains "ttyd-Auth-Fehler" "$OUT" "ttyd-Login funktioniert nicht"

run_case "install_template_fallback_debian12" 'bash "$INSTALLER"' '' 'PVEAM_NO13=1'
expect_rc "rc=0" 0 "$RC"
expect_calls "Debian-12-Template gewählt (amd64)" "download local debian-12-standard_12.7-1_amd64.tar.zst"

run_case "install_kein_template_stirbt" 'bash "$INSTALLER"' '' 'PVEAM_EMPTY=1'
expect_rc "rc nz" nz "$RC"
expect_contains "Template-Fehler" "$OUT" "Kein debian-13/debian-12-standard Template für amd64 verfügbar"

run_case "install_thin_zu_voll_nutzt_dir_storage" 'bash "$INSTALLER"' '' 'PVESM_THIN_FULL=1'
expect_rc "rc=0" 0 "$RC"
expect_contains "Warnung Thin-Pool zu voll" "$OUT" "Thin-Pool(s) zu voll"
expect_contains "Fallback auf local:8" "$(cat "$SB/state/create-args.txt")" "--rootfs local:8"

run_case "install_kein_storage_mit_platz_stirbt" 'bash "$INSTALLER"' '' 'PVESM_NONE_FIT=1'
expect_rc "rc nz" nz "$RC"
expect_contains "Platz-Fehler" "$OUT" "Kein Storage hat genug Platz für 8 GB"
expect_no_calls "kein create" "create 102"

run_case "install_env_overrides_CPU_RAM_DISK_STORAGE" 'CPU=4 RAM=4096 DISK=40 STORAGE=local bash "$INSTALLER"'
expect_rc "rc=0" 0 "$RC"
expect_contains "override cores" "$(cat "$SB/state/create-args.txt")" "--cores 4"
expect_contains "override memory" "$(cat "$SB/state/create-args.txt")" "--memory 4096"
expect_contains "override rootfs local:40" "$(cat "$SB/state/create-args.txt")" "--rootfs local:40"
expect_contains "Warnung zu wenig Platz (vorgegeben)" "$OUT" "nur 34 GB frei"

run_case "install_--with-claude" 'bash "$INSTALLER" --with-claude'
expect_rc "rc=0" 0 "$RC"
expect_calls "Claude-Installer geladen" "claude.ai/install.sh"
expect_calls "Claude-Installer lief" "claude-installer-ok"
expect_file "claude-Binary" "$CT_USER_HOME/.local/bin/claude"
expect_exec "claude-Binary ausführbar" "$CT_USER_HOME/.local/bin/claude"
expect_contains "PATH in .bashrc" "$(cat "$CT_USER_HOME/.bashrc")" ".local/bin"
expect_contains "Summary Claude" "$OUT" "Claude Code CLI installiert"

run_case "install_dns_fallback_wird_geschrieben" 'bash "$INSTALLER"' '' 'DNS_FAIL_N=6'
expect_rc "rc=0" 0 "$RC"
expect_contains "Fallback-Warnung" "$OUT" "Fallback-Nameserver"
expect_contains "DNS danach ok" "$OUT" "Fallback-Nameserver aktiv"
expect_contains "Resolv-Datei umgeschrieben" "$(cat "$RESOLV_FILE")" "nameserver 1.1.1.1"

run_case "install_v2_version_pin" 'V2_VERSION=v0.12.6 bash "$INSTALLER"'
expect_rc "rc=0" 0 "$RC"
expect_calls "gepinnte Version geladen" "v2.video/releases/v0.12.6/v2-linux-amd64"

run_case "install_unbekannte_option_stirbt" 'bash "$INSTALLER" --gibtsnicht'
expect_rc "rc nz" nz "$RC"
expect_contains "unbekannte Option" "$OUT" "Unbekannte Option"

run_case "update_happy_env_erhalten" 'bash "$INSTALLER" --update' 'seed_ct 102 running v2 env'
expect_rc "rc=0" 0 "$RC"
expect_calls "Update gefunden" "exec 102 env INNER_MODE=update"
expect_contains "ttyd-Passwort erhalten" "$(cat "$CONFIG_DIR/terminal.env")" "TTYD_PASSWORD=OldPass1234567890"
expect_contains "Projekt erhalten" "$(cat "$CONFIG_DIR/v2-diff.env")" "V2_PROJECT_DIR=/srv/v2/projects/mein-video"
expect_contains "Summary Projekt" "$OUT" "mein-video"
expect_contains "Summary ttyd-Login" "$OUT" "v2 / OldPass1234567890"
expect_contains "Update-Summary" "$OUT" "wurde aktualisiert"
expect_no_calls "kein v2 init beim Update" "v2 init"
expect_calls "restart nach Update" "systemctl restart v2-diff v2-terminal"

run_case "update_startet_gestoppten_CT" 'bash "$INSTALLER" --update' 'seed_ct 102 stopped v2 env'
expect_rc "rc=0" 0 "$RC"
expect_calls "pct start" "start 102"

run_case "update_ohne_CT_stirbt" 'bash "$INSTALLER" --update'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler kein CT" "$OUT" "Kein Container mit Hostname 'v2' gefunden"
expect_contains "Hinweis --ctid" "$OUT" "--ctid"

run_case "update_--ctid_unbekannt_stirbt" 'bash "$INSTALLER" --update --ctid 999'
expect_rc "rc nz" nz "$RC"
expect_contains "Fehler existiert nicht" "$OUT" "existiert nicht"

run_case "status_zeigt_IP_Passwort_Dienste" 'bash "$INSTALLER" --status' 'seed_ct 102 running v2 env'
expect_rc "rc=0" 0 "$RC"
expect_contains "Status-Header" "$OUT" "v2-Status (CT 102"
expect_contains "Status IP" "$OUT" "IP         : 10.0.0.42"
expect_contains "Status Projekt" "$OUT" "mein-video"
expect_contains "Status Health OK" "$OUT" "Health OK"
expect_contains "Status Passwort" "$OUT" "OldPass1234567890"
expect_contains "Status Dienst" "$OUT" "Dienst v2-diff"
expect_contains "Status active" "$OUT" "active"

CASE_STDIN=$'JA\n'
run_case "uninstall_mit_JA" 'bash "$INSTALLER" --uninstall' 'seed_ct 102 running v2'
expect_rc "rc=0" 0 "$RC"
expect_calls "destroy mit purge" "destroy 102 --purge"
expect_contains "gelöscht" "$OUT" "wurde gelöscht"

CASE_STDIN=$'nein\n'
run_case "uninstall_mit_nein_bricht_ab" 'bash "$INSTALLER" --uninstall' 'seed_ct 102 running v2'
expect_rc "rc nz" nz "$RC"
expect_contains "Abbruch" "$OUT" "Abgebrochen"
expect_no_calls "kein destroy" "destroy 102"

run_case "uninstall_EOF_bricht_ab" 'bash "$INSTALLER" --uninstall' 'seed_ct 102 running v2'
expect_rc "rc nz" nz "$RC"
expect_contains "Abbruch bei EOF" "$OUT" "Abgebrochen"
expect_no_calls "kein destroy" "destroy 102"

run_case "uninstall_--force_ohne_Prompt" 'bash "$INSTALLER" --uninstall --force' 'seed_ct 102 running v2'
expect_rc "rc=0" 0 "$RC"
expect_calls "destroy ohne Prompt" "destroy 102 --purge"

run_case "grube_bash-c-0-Fallback_--status" 'bash -c "$(cat "$INSTALLER")" --status' 'seed_ct 102 running v2 env'
expect_rc "rc=0" 0 "$RC"
expect_contains "Status trotz \$0=--status" "$OUT" "v2-Status"

run_case "bash-c_mit_--_Trenner_--status" 'bash -c "$(cat "$INSTALLER")" -- --status' 'seed_ct 102 running v2 env'
expect_rc "rc=0" 0 "$RC"
expect_contains "Status mit -- Trenner" "$OUT" "v2-Status"

run_case "--help_zeigt_Optionen" 'bash "$INSTALLER" --help'
expect_rc "rc=0" 0 "$RC"
expect_contains "Hilfe Optionen" "$OUT" "Optionen"
expect_contains "Hilfe --update" "$OUT" "--update"
expect_contains "Hilfe --with-claude" "$OUT" "--with-claude"

report
