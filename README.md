# 🎬 V2-VideoServer (v2-Proxmox)

**Repository:** [github.com/HatchetMan111/V2-VideoServer](https://github.com/HatchetMan111/V2-VideoServer) · **Upstream:** [agentnativeinc/v2](https://github.com/agentnativeinc/v2) (MIT)

**Version control für Video-Projekte mit Coding-Agenten – als Proxmox-LXC mit Browser-Oberfläche und Web-Terminal.**

v2 speichert jede Version eines Videoprojekts: Code und Text über git, Footage, Musik und Renders in einem eigenen Store. Jede Version lässt sich exakt wiederherstellen. `v2 init` bringt dem Agenten (Claude Code, Codex, Cursor …) bei, nach jeder Änderung eine Version zu speichern; `v2 diff` öffnet alle Versionen im Browser (anschauen, vergleichen, getimte Kommentare); `v2 push` teilt sie auf [v2.video](https://v2.video).

Dieser Installer packt v2 in einen **unprivilegierten Debian-13-LXC** und macht es im LAN nutzbar:

| | |
|---|---|
| **Container** | Debian 13 (Fallback 12), unprivileged, `nesting=1,keyctl=1`, `onboot=1`, systemd |
| **v2** | offizielles Release-Binary von `v2.video` (SHA-256-geprüft), `git` + `ffmpeg` |
| **Diff-UI** | `v2 diff` (eingebettetes React/Vite) als systemd-Service, nginx-Proxy auf **Port 8080** |
| **Web-Terminal** | ttyd 1.7.7 auf **Port 8091** (Basic-Auth, tmux-Session als User `v2`) |
| **Demo-Projekt** | `/srv/v2/projects/demo` mit `v2 init` + ffmpeg-Testvideo + gespeicherter Version `v1` |
| **Optional** | `--with-claude` installiert die Claude Code CLI als User `v2` |
| **Modi** | Install · `--update` · `--status` · `--uninstall` |

> Kein Community-Script vorhanden: `community-scripts/ProxmoxVE` hat kein `ct/v2.sh` (HTTP 404, Stand 2026-12-18). Deshalb dieses eigene Script im Community-Scripts-Stil.

---

## Schnellstart

Auf dem **Proxmox-Host als root** (Proxmox-Shell oder `sudo -i`):

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)"
```

Mit Optionen (direkt hinter dem schließenden Anführungszeichen):

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)" -- --with-claude
```

Das Script fragt im Terminal nach CT-ID, CPU, RAM, Disk, unprivileged, optional statischer IP und Root-Passwort (Enter = Defaults). Nicht-interaktiv:

```bash
CTID=150 CPU=2 RAM=2048 DISK=8 CT_PASSWORD='MeinSicheresPW' \
  bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)" -- --non-interactive
```

**Vorher:** Backup/Snapshot der bestehenden CTs/VMs bzw. der PVE-Konfiguration machen – der Installer legt einen neuen Container an und fasst bestehende nicht an.

---

## Was das Script tut

1. **Prüft** root, `pct`/`pveam`, freie CT-ID (Default: nächste freie ab `pvesh get /cluster/nextid`), belegte IDs in `pct` **und** `qm`; bricht ab, wenn es schon einen CT mit Hostname `v2` gibt (Hinweis auf `--update`).
2. **Wählt Storage** über `pvesm status --content rootdir`: berücksichtigt nur `active`-Storages und prüft, ob **genug freier Platz** für `DISK` vorhanden ist. Thin-Pools (`lvmthin`, `zfspool`, `btrfs`) werden bevorzugt – aber nur, wenn sie genug Platz haben; sonst `dir`/`lvm` mit Warnung. Hat keiner genug Platz, bricht das Script mit klarer Meldung ab, statt einen fast vollen Pool zu überziehen.
3. **Wählt Template**: `debian-13-standard` (Fallback `debian-12-standard`), lädt es per `pveam download local`.
4. **Legt den LXC an**: Hostname `v2`, `--unprivileged`, `--features nesting=1,keyctl=1`, `--onboot 1`, `--start 1`, optional statische IP statt DHCP. Wartet auf Start, IPv4 und funktionierendes DNS (Fallback-Nameserver `1.1.1.1`/`8.8.8.8`, wenn DHCP-DNS nicht antwortet).
5. **Installiert im CT**: `git`, `ffmpeg`, `curl`, `ca-certificates`, `nginx`, `tmux`, `procps`, `iproute2` und den User `v2` (`/home/v2`).
6. **Lädt v2** von `https://v2.video/releases/<latest|tag>/v2-linux-amd64` (bzw. `arm64`), prüft **SHA-256** gegen `checksums.txt` und installiert nach `/usr/local/bin/v2`. Lädt ttyd 1.7.7 (GitHub-Release, SHA-256-geprüft) nach `/usr/local/bin/ttyd`.
7. **Legt das Demo-Projekt** `/srv/v2/projects/demo` an: `v2 init`, ffmpeg-Testvideo (`out/final.mp4`, 2 s Testbild mit Ton), `v2 save -m "Demo: erstes Beispielvideo" …` → Version `v1`.
8. **Schreibt die Dienste**:
   - `/etc/v2/v2-diff.env` → `V2_PROJECT_DIR=/srv/v2/projects/demo`, `V2_DIFF_PORT=18080` (Modus 600)
   - `/etc/v2/terminal.env` → `TTYD_USER=v2`, zufälliges 20-stelliges Passwort (Modus 600)
   - `v2-diff.service` → `v2 diff --no-open --port 18080` (bindet nur `127.0.0.1`, User `v2`)
   - `v2-terminal.service` → ttyd auf `8091` mit Basic-Auth und `tmux new -A -s v2`
   - nginx-Site `/etc/nginx/sites-available/v2` auf Port `8080` als Proxy zur Diff-UI inkl. `/health`
9. **Verifiziert** vom Host: `systemctl is-active` für `nginx`, `v2-diff`, `v2-terminal`; `GET :8080/health` → 200 mit Versions-JSON; `GET :8080/` → 200; `GET :8091/` → 401 (Basic-Auth aktiv); ttyd-Login → 200.
10. **Zeigt die Zusammenfassung** mit Diff-UI-URL, Terminal-URL + Login, Projektpfad, CTID, Ressourcen, Root-Passwort (einmalig) und Update-Befehl.

### Architektur / Ports

```
Browser ──► :8080  nginx ──► 127.0.0.1:18080  v2 diff --no-open   (React/Vite-Seite + API + Video-Streaming)
Browser ──► :8091  ttyd  ──►  bash/tmux als User v2               (v2 CLI, optional claude)
```

`v2 diff` bindet aus Sicherheitsgründen **nur an 127.0.0.1** und lehnt Anfragen mit fremdem `Host` sowie Cross-Origin-POSTs ab (`403`). Der nginx-Proxy setzt deshalb `Host: 127.0.0.1:18080` und entfernt `Origin`/`Sec-Fetch-Site`, damit die Oberfläche (inkl. Kommentare) aus dem LAN funktioniert. `/health` wird auf `/api/versions` des Backends gemappt – ein 200 beweist, dass nginx **und** `v2 diff` **und** das Projekt laufen.

---

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| Demo / kleine Projekte, wenig Footage | 1 | 1024 MB | 6–8 GB |
| **Standard (Default): ffmpeg-Probing, nginx, ttyd, Demo-Projekt** | **2** | **2048 MB** | **8 GB** |
| Große Footage/Screenshots, mehrere Renders, Agent im CT | 2–4 | 4096 MB | 40 GB+ |

Disk ist der kritische Faktor: v2 speichert **jede** Version von Renders und Footage im `.v2/objects`-Store. Rechne mit „Anzahl Versionen × Render-Größe“. Disk lässt sich später vergrößern:

```bash
pct resize <CTID> rootfs +20G
# im CT: growpart /dev/... bzw. bei lvmthin direkt: pct exec <CTID> -- resize2fs /dev/...
```

---

## Optionen

| Option | Wirkung |
|---|---|
| *(ohne)* | Neuinstallation |
| `--update` | Bestehenden v2-CT aktualisieren: v2-Binary neu laden (SHA-256), Units/nginx neu schreiben, Dienste neu starten. `v2-diff.env`, `terminal.env` (Passwort) und Projekte bleiben erhalten. |
| `--status` | CT-Status, IP, Projekt, Health-Check, ttyd-Login, Dienstzustände |
| `--uninstall` | CT stoppen und löschen (`pct destroy --purge`); Abfrage `ja/nein`, mit `--force` ohne |
| `--ctid N` | Bestimmte Container-ID |
| `--bridge BR` | Proxmox-Bridge (Default `vmbr0`) |
| `--ip IP/24` + `--gw GW` | Statische IPv4 statt DHCP |
| `--with-claude` | Claude Code CLI als User `v2` installieren (offizieller Native-Installer; Login danach im Terminal) |
| `--v2-version TAG` | v2-Version pinnen (Default `latest`, z. B. `v0.12.6`) |
| `--non-interactive` | Keine Rückfragen; Defaults + Env-Variablen (`CPU`, `RAM`, `DISK`, `SWAP`, `UNPRIV`, `BRIDGE`, `STATIC_IP`, `GATEWAY`, `STORAGE`, `CT_PASSWORD`, `APP_PORT`, `TTYD_PORT`, `V2_VERSION`, `WITH_CLAUDE`) |
| `--force` | Bestätigung bei `--uninstall` überspringen |
| `--debug` | `set -x`-Trace |

---

## Schritt für Schritt nach dem Paste

1. **Abfragen** (interaktiv): CT-ID (Default nächste freie), CPU, RAM, Disk, unprivileged (`j`, Default), statische IP (leer = DHCP), Root-Passwort (leer = generieren). In der Proxmox-Shell sind die Defaults mit Enter bestätigt.
2. **Storage + Template**: Storage mit genug freiem Platz wird automatisch gewählt (Thin-Pool bevorzugt, sonst `dir`/`lvm` mit Warnung), Debian-13-Template heruntergeladen (kurz).
3. **Container** wird angelegt und gestartet; IP und DNS werden abgewartet.
4. **Installation im CT**: Pakete, User `v2`, v2-Binary (Download ~10 MB, SHA-256), ttyd (~1 MB), Demo-Projekt mit Testvideo.
5. **Dienste** werden aktiviert, gestartet und vom Host geprüft. Bei einem Fehler bleiben CT und Logs zur Diagnose stehen; das Script zeigt die volle Fehlerkette (Exit-Code, Zeile, Befehl, Phase, letzte Container-Ausgabe, `journalctl`-Auszug).
6. **Summary**: Im Browser öffnen:
   - **Diff-UI:** `http://<CT-IP>:8080/` → Demo-Projekt mit Version `v1` (abspielbar, Poster, Audio-Peaks, Versionsvergleich, Kommentare)
   - **Web-Terminal:** `http://<CT-IP>:8091/` → Login `v2` / generiertes Passwort (steht in der Summary)

---

## Arbeiten mit dem Container

### Demo-Projekt ansehen

`http://<CT-IP>:8080/` zeigt die eingebettete v2-Oberfläche für `/srv/v2/projects/demo`. Version `v1` enthält das 2-Sekunden-Testvideo; die Oberfläche funktioniert komplett (Streaming über nginx, Kommentar-API).

### Terminal

Im Browser `http://<CT-IP>:8091/` öffnen (User `v2`, Passwort aus der Summary) oder direkt am Host:

```bash
pct enter <CTID>
su - v2
```

Im Terminal (tmux-Session `v2`, startet in `/srv/v2/projects`):

```bash
cd /srv/v2/projects/mein-video    # Ordner muss leer sein oder neu angelegt werden
v2 init                            # Git + .v2 + AGENTS.md/CLAUDE.md für den Agenten
v2 log                             # Versionen auflisten
v2 save -m "Erster Schnitt" --prompt "Schneide den Intro-Clip"   # Version speichern
v2 diff --no-open --port 18081     # weitere Diff-Instanz (nur im CT/über ttyd erreichbar)
v2 restore v1                      # v1 exakt zurückholen (wird als neue Version gespeichert)
v2 push                            # Upload nach v2.video (Login nötig)
```

> Hinweis: Ein Projektordner muss unterhalb von `/srv/v2/projects/` liegen (nicht in `/`, `/home`, `/tmp`); `v2 init` verweigert diese weiten Ordner absichtlich.

### Projekt wechseln (Diff-UI)

Die nginx-Proxy-Instanz zeigt genau ein Projekt. Um ein anderes Projekt zu zeigen:

```bash
# im CT als root (pct enter <CTID>)
sed -i 's|^V2_PROJECT_DIR=.*|V2_PROJECT_DIR=/srv/v2/projects/mein-video|' /etc/v2/v2-diff.env
systemctl restart v2-diff
curl -fsS http://127.0.0.1:8080/health
```

### Footage ins Projekt bringen

Von der Proxmox-Shell aus (einfachster Weg, ohne SSH im CT):

```bash
pct push <CTID> /pfad/auf/host/video.mp4 /srv/v2/projects/demo/assets/imported/video.mp4
pct exec <CTID> -- chown v2:v2 /srv/v2/projects/demo/assets/imported/video.mp4
```

Oder direkt im Projektordner mit `v2 import <datei>` bzw. per `ffmpeg`/Agent im Terminal erzeugen.

### Auf v2.video veröffentlichen (optional)

Im Terminal (als User `v2`):

```bash
cd /srv/v2/projects/mein-video
v2 login    # druckt URL + Code, beides im Browser bestätigen (Code 10 Minuten gültig)
v2 push     # lädt alle Versionen privat hoch und druckt den Link
```

Der Login wartet bis zu 10 Minuten auf die Freigabe; im ttyd-Webterminal lässt er sich offen stehen lassen.

### Optional: Claude Code (`--with-claude`)

Mit `--with-claude` (oder `WITH_CLAUDE=1`) installiert der Installer die Claude Code CLI (offizieller Native-Installer `claude.ai/install.sh`) als User `v2` nach `/home/v2/.local/bin/claude` und ergänzt `PATH` in `~/.bashrc`. Im Web-Terminal:

```bash
claude        # einmalig anmelden (Browser-Login/Code)
cd /srv/v2/projects/mein-video
claude        # Agent arbeitet im Projekt; AGENTS.md lehrt ihn v2 save/diff/comments
```

`v2 init` hat die v2-Skill für Claude Code/Codex bereits in `/home/v2/.claude/skills/v2/` bzw. `~/.codex/skills/v2/` hinterlegt (macht `v2` beim ersten Lauf selbst).

---

## Update, Status, Deinstallation

```bash
# Update (Binary neu laden + Units/nginx auffrischen; Projekte & Passwörter bleiben)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)" -- --update

# Status
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)" -- --status

# Komplett löschen (inkl. Projekte/Versionen im CT)
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/V2-VideoServer/main/install/v2.sh)" -- --uninstall

# Manuell (ohne Script)
pct stop <CTID> && pct destroy <CTID> --purge
```

Der Installer merkt sich keinen Zustand auf dem Host außer dem CT selbst; wiederverwendbare Dateien liegen alle im CT (`/etc/v2/`, `/etc/systemd/system/v2-*.service`, `/etc/nginx/sites-available/v2`, `/usr/local/bin/v2`, `/usr/local/bin/ttyd`, `/srv/v2/projects`).

> `v2 update` im CT (als root) funktioniert ebenfalls (lädt vom signierten v2.video-Release), das Installer-`--update` ist aber sauberer: es prüft zusätzlich die SHA-256 und schreibt Unit/nginx-Konfiguration neu.

---

## Sicherheit

- **Nur LAN/VPN:** Ports `8080` (Diff-UI) und `8091` (Terminal) nicht ins Internet weiterleiten. Die Diff-UI hat **keine eigene Anmeldung** – sie ist für vertrauenswürdige LANs gedacht.
- **Terminal:** ttyd erzwingt Basic-Auth (`v2` + Zufallspasswort, 20 Zeichen alnum), läuft aber über HTTP. Passwort steht in `/etc/v2/terminal.env` (Modus 600 im CT, in der Installations-Summary einmalig sichtbar).
- **Root-Passwort:** wird zufällig generiert, falls nicht gesetzt, einmal in der Summary gezeigt – danach mit `passwd` im CT ändern.
- **Unprivileged** ist Default; `nesting=1,keyctl=1` werden für Coding-Agenten/Tooling gesetzt.
- **Unterstützte Architekturen:** `amd64` und `arm64` (v2-Release, ttyd). LXC-Template ist das passende Debian-Template.
- `v2 push` lädt bewusst zu **v2.video** (Cloud-Dienst von agentnativeinc) hoch – nur ausführen, wenn das gewollt ist; ohne `v2 login`/`v2 push` bleibt alles lokal.

---

## Stolpersteine & Fehlerbehebung

| Thema | Ursache / Lösung |
|---|---|
| Diff-UI im LAN nicht erreichbar, obwohl `v2 diff` läuft | `v2 diff` bindet nur `127.0.0.1` und lehnt fremde Host-Header/Cross-Origin-POSTs mit 403 ab. Immer über nginx (`:8080`) gehen; bei manuellen Instanzen im ttyd/CT bleiben (`curl -H 'Host: 127.0.0.1:<port>'`). |
| `v2 diff` über Custom-Port im ttyd von außen nicht erreichbar | Gewollt (Loopback). Für LAN-Zugriff `V2_PROJECT_DIR` in `/etc/v2/v2-diff.env` ändern und `systemctl restart v2-diff`. |
| Health-Check `:8080/health` schlägt fehl | `pct exec <CTID> -- systemctl status v2-diff nginx` und `journalctl -u v2-diff -n 50`; meist Projektordner gelöscht oder `.v2/` fehlt → `V2_PROJECT_DIR` prüfen. |
| Demo-Projekt weg / eigenes Projekt | Der Installer legt `/srv/v2/projects/demo` nur bei Neuinstallation an; `--update` lässt Projekte unangetastet, der Diff-Dienst liest immer `V2_PROJECT_DIR`. |
| `v2 init` verweigert den Ordner | `v2 init` lehnt `/`, `/home`, `~`, Desktop, Documents, Downloads, `/tmp` ab. Einen eigenen Unterordner anlegen: `mkdir -p /srv/v2/projects/mein-video && cd $_ && v2 init`. |
| Speicher voll | Jede Version speichert Renders/Footage im `.v2/objects`-Store. `pct resize <CTID> rootfs +20G`, danach Dateisystem im CT erweitern; alte Versionen bleiben absichtlich erhalten. `v2 log` zeigt die Versionen, `v2 restore vN` holt jede zurück. |
| „Kein Storage hat genug Platz für … GB“ | Der Installer prüft den freien Platz aller aktiven `rootdir`-Storages. Entweder `DISK` kleiner setzen (z. B. `DISK=6`), Platz auf dem Pool schaffen oder bewusst `STORAGE=<name>` vorgeben (dann nur Warnung). Fast volle Thin-Pools werden nicht mehr automatisch überzogen; bei zu vollem Thin-Pool fällt das Script auf ein aktives `dir`-Storage mit genug Platz zurück. |
| `v2`/`claude` im ttyd nicht gefunden | `/usr/local/bin` ist Standard-PATH; `claude` liegt in `/home/v2/.local/bin` und wird über `/home/v2/.bashrc` ergänzt (bei `--with-claude`). Nach Installation einmal neu anmelden bzw. `exec bash -l`. |
| `v2 login` bleibt hängen / Code abgelaufen | Login druckt URL + Code, wartet max. 10 Minuten. Im Browser bestätigen; danach `v2 push`. Bei Abbruch einfach erneut `v2 login`. |
| `v2 update` als User `v2` scheitert | `/usr/local/bin/v2` ist root-eigen; Update über das Installer-`--update` vom Host oder `pct exec <CTID> -- v2 update` als root. |
| DNS/apt im CT spinnt (frische Templates) | Der Installer prüft DNS (`getent hosts deb.debian.org`) und schreibt bei Bedarf Fallback-Nameserver (`1.1.1.1`, `8.8.8.8`). |
| ttyd-Passwort vergessen | Aus der Host-Shell: `pct exec <CTID> -- sed -n 's/^TTYD_PASSWORD=//p' /etc/v2/terminal.env`; oder `--update` hilft nicht (Passwort bleibt erhalten) – Datei löschen und `--update` neu erzeugen lassen. |
| nginx-Konfigurationsfehler | `pct exec <CTID> -- nginx -t` und `journalctl -u nginx -n 50`; die Site liegt unter `/etc/nginx/sites-available/v2`. |

---

## Tests

Der Mock-Harness läuft ohne Proxmox-Host und ohne root (nutzt `unshare -rm` als Fake-root und Mocks für `pct`, `pveam`, `curl`, `apt-get`, `systemctl`, `su`, `nginx`, `ffmpeg`, `v2`/`ttyd`-Fixtures):

```bash
bash tests/run-harness.sh
```

Abgedeckt: Install happy path (Auto-ID, Thin-Storage, Flags, Dateien, Summary), `--ctid`, statische IP mit/ohne Gateway, doppelter Hostname, belegte ID, fehlendes `pct`, SHA-256-Mismatch, apt-Fehlerkette, Health-/nginx-/Dienst-/ttyd-Auth-Fehler, Template-Fallback 13→12, leere Template-Liste, Storage-Auswahl (Thin-Pool bevorzugt, zu voller Thin-Pool → `dir`-Fallback, kein Storage mit genug Platz → Abbruch, inaktive Storages ignoriert), Env-Overrides, `--with-claude`, DNS-Fallback, Versions-Pin, unbekannte Option, Update (erhält Config/Passwort, startet gestoppten CT), Update ohne CT/unbekannte ID, Status, Uninstall (`JA`/`nein`/EOF/`--force`), `bash -c "$0"`-Fallback, `-- --flag`-Trenner und `--help`.

Zusätzlich geprüft: `bash -n install/v2.sh`, `shellcheck -S warning install/v2.sh` (clean).

**Live-Test auf Proxmox VE 9.1.1 (2026-12-18, ProxSmartHome):** Installer per One-Liner auf einem x86_64-Host ausgeführt → CT 125 (`v2`, IP `10.120.1.65`, Debian 13, unprivileged, `features nesting=1,keyctl=1`, `onboot=1`); Demo-Projekt mit Version `v1`; `/health` 200 mit Versions-JSON, `/` 200, Video-Range 206, Poster/Peaks 200, Kommentar-POST über nginx inkl. `Origin`-Header 200; ttyd 401 ohne / 200 mit Basic-Auth; `pct reboot` → Dienste und Endpunkte wieder aktiv; `--update` und `--status` laufen durch und erhalten Projekt + Passwort.

Live gefundene und gefixte Punkte:
- `pveam available` listet auf x86_64 auch **arm64**-Templates → `sort -V | tail -1` wählte arm64, CT startete nicht. Template-Auswahl filtert jetzt nach Host-Architektur (`amd64`/`arm64`).
- Storage-Auswahl prüft freien Platz aktiver `rootdir`-Storages: zu voller Thin-Pool → `dir`-Fallback mit Warnung; keiner mit genug Platz → klarer Abbruch (Default-Disk deshalb 8 GB; bei sehr vollem Host `DISK=4` o. ä. setzen).
- `find_ct_id` sucht Hostnamen schnell über `/etc/pve/lxc/*.conf` statt `pct config` für jeden CT (auf vollem Host ~60 s → <1 s).

---

## Lizenzhinweise

- Upstream **v2**: [agentnativeinc/v2](https://github.com/agentnativeinc/v2) – MIT-Lizenz.
- **ttyd**: [tsl0922/ttyd](https://github.com/tsl0922/ttyd) – MIT-Lizenz (Binary-Release 1.7.7, SHA-256-geprüft).
- Dieses Installer-Script: frei verwendbar im Stil der Proxmox-Community-Scripts.
