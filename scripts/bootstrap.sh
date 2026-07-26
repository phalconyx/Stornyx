#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#  Stornyx — preflight and bootstrap
#  Run this ON THE SERVER before `docker compose up`.
#
#      ./scripts/bootstrap.sh          check, then prepare directories
#      ./scripts/bootstrap.sh --check  check only, change nothing
#
#  This script never stops host services on its own — it reports conflicts
#  and prints the command that resolves them.
# ═══════════════════════════════════════════════════════════════════════════
set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(dirname "$SCRIPT_DIR")"

CHECK_ONLY=0
[[ "${1:-}" == "--check" ]] && CHECK_ONLY=1

readonly C_RED=$'\033[0;31m' C_GRN=$'\033[0;32m' C_YEL=$'\033[0;33m'
readonly C_BLU=$'\033[0;34m' C_DIM=$'\033[2m'  C_OFF=$'\033[0m'

# Must match STORNYX_PASSWORD in .env.example. If that placeholder is ever
# renamed, change it here too or this guard silently stops working.
readonly DEFAULT_PASSWORD='change-this-password'

FAILURES=0
WARNINGS=0

section() { printf '\n%s── %s %s%s\n' "$C_BLU" "$*" "$(printf '─%.0s' $(seq 1 $((60 - ${#1}))))" "$C_OFF"; }
ok()   { printf '  %s✓%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '  %s!%s %s\n' "$C_YEL" "$C_OFF" "$*"; WARNINGS=$((WARNINGS+1)); }
bad()  { printf '  %s✗%s %s\n' "$C_RED" "$C_OFF" "$*"; FAILURES=$((FAILURES+1)); }
hint() { printf '    %s%s%s\n' "$C_DIM" "$*" "$C_OFF"; }

# ═══ 1. Configuration ══════════════════════════════════════════════════════
section "Configuration"

if [[ ! -f "$ROOT_DIR/.env" ]]; then
  bad ".env not found"
  hint "cp .env.example .env  then edit it"
  exit 1
fi
ok ".env found"

# shellcheck disable=SC1091
set -a; source "$ROOT_DIR/.env"; set +a

STORNYX_DATA="${STORNYX_DATA:-}"
STORNYX_UID="${STORNYX_UID:-1000}"
STORNYX_GID="${STORNYX_GID:-1000}"

[[ -n "${STORNYX_USER:-}" ]] || bad "STORNYX_USER is empty"
[[ -n "$STORNYX_DATA" ]]     || bad "STORNYX_DATA is empty"

if [[ "${STORNYX_PASSWORD:-}" == "$DEFAULT_PASSWORD" || -z "${STORNYX_PASSWORD:-}" ]]; then
  bad "STORNYX_PASSWORD is empty or still the default"
  hint "this is the password you type when mounting SMB — change it first"
else
  ok "credentials set"
fi

# ═══ 2. Docker ═════════════════════════════════════════════════════════════
section "Docker"

if command -v docker >/dev/null 2>&1; then
  ok "docker $(docker --version | awk '{print $3}' | tr -d ,)"
else
  bad "docker is not installed"
  hint "curl -fsSL https://get.docker.com | sh"
fi

if docker compose version >/dev/null 2>&1; then
  ok "compose plugin $(docker compose version --short 2>/dev/null || echo '')"
else
  bad "the 'docker compose' plugin is missing (v1 'docker-compose' is unsupported)"
  hint "apt install docker-compose-plugin"
fi

if docker info >/dev/null 2>&1; then
  ok "docker daemon reachable"
else
  bad "cannot reach the docker daemon"
  hint "sudo usermod -aG docker \$USER  then log out and back in"
fi

case "$(uname -m)" in
  aarch64|arm64) ok "arm64 architecture" ;;
  x86_64|amd64)  ok "amd64 architecture" ;;
  armv7l)        warn "armv7 (32-bit) — every image in this stack supports it, but 64-bit is considerably faster" ;;
  *)             warn "architecture $(uname -m) is untested" ;;
esac

# ═══ 3. Storage — the most important check ═════════════════════════════════
section "Storage"

if [[ ! -d "$STORNYX_DATA" ]]; then
  bad "$STORNYX_DATA does not exist"
  hint "sudo ./scripts/prepare-disk.sh list"
elif ! mountpoint -q "$STORNYX_DATA"; then
  # This is the most damaging silent failure: the disk is not mounted, so
  # every write lands on the boot media until it fills and the system halts.
  bad "$STORNYX_DATA EXISTS but is NOT a mount point — the disk is not attached"
  hint "All data would be written to the SD card or eMMC until it fills up."
  hint "sudo ./scripts/prepare-disk.sh attach /dev/sdX1"
else
  ok "$STORNYX_DATA is a real mount point"
  hint "$(findmnt -no SOURCE,FSTYPE,SIZE,USED,AVAIL --target "$STORNYX_DATA" | tail -n1)"

  if grep -qsE "^[^#]*[[:space:]]${STORNYX_DATA}[[:space:]]" /etc/fstab; then
    if grep -E "[[:space:]]${STORNYX_DATA}[[:space:]]" /etc/fstab | grep -q nofail; then
      ok "fstab entry uses 'nofail'"
    else
      warn "fstab entry lacks 'nofail' — a slow-to-spin-up disk will break boot and cut off SSH"
      hint "add nofail,x-systemd.device-timeout=15 to the mount options"
    fi
  else
    warn "$STORNYX_DATA is not in /etc/fstab — it will not remount after a reboot"
  fi

  avail_kb="$(df -Pk "$STORNYX_DATA" | awk 'NR==2{print $4}')"
  if [[ "${avail_kb:-0}" -lt 5242880 ]]; then
    warn "less than 5 GB free"
  fi
fi

# ═══ 4. Port and host service conflicts ════════════════════════════════════
section "Port conflicts"

# samba and tailscale run on the host network, so they collide directly with
# any host service already bound to the same ports.
check_port() {
  local port="$1" proto="$2" label="$3" line holder

  if ! command -v ss >/dev/null 2>&1; then
    warn "'ss' not found — cannot check port $port/$proto (apt install iproute2)"
    return
  fi

  # Column 4 is Local Address:Port. The header row never matches ":<port>$",
  # so -H is unnecessary — that flag is absent on older iproute2 and its
  # failure would turn this check into a false negative.
  line="$(ss -lnp "-${proto}" 2>/dev/null | awk -v p=":${port}\$" '$4 ~ p {print; exit}')"

  if [[ -z "$line" ]]; then
    ok "port $port/$proto free — $label"
    return
  fi

  # Extract the process name from  users:(("smbd",pid=123,fd=4))
  holder="$(printf '%s' "$line" | grep -oE '\("[^"]+"' | head -n1 | tr -d '("')"
  [[ -z "$holder" ]] && holder="unknown process — rerun with sudo to identify it"
  bad "port $port/$proto ($label) is in use by: $holder"
}

check_port 445  t "SMB"
check_port 5353 u "mDNS / Avahi (macOS and Linux discovery)"
check_port 3702 u "WS-Discovery (Windows 11)"
check_port 5357 t "WSD HTTP (Windows 11)"
[[ "${COMPOSE_PROFILES:-}" == *web* ]] && check_port "${STORNYX_WEB_PORT:-8080}" t "web UI"

for svc in smbd nmbd avahi-daemon wsdd; do
  if systemctl is-active --quiet "$svc" 2>/dev/null; then
    bad "host service '$svc' is running and will conflict with the container"
    hint "sudo systemctl disable --now $svc"
  fi
done

# ═══ 5. Kernel and networking ══════════════════════════════════════════════
if [[ "${COMPOSE_PROFILES:-}" == *remote* ]]; then
  section "Tailscale"

  [[ -e /dev/net/tun ]] && ok "/dev/net/tun present" \
                        || bad "/dev/net/tun missing — subnet routing will not work"

  if [[ "$(cat /proc/sys/net/ipv4/ip_forward 2>/dev/null || echo 0)" == "1" ]]; then
    ok "net.ipv4.ip_forward enabled"
  elif [[ $CHECK_ONLY -eq 1 ]]; then
    warn "net.ipv4.ip_forward disabled — subnet routing will not work"
  elif [[ $EUID -eq 0 ]]; then
    printf 'net.ipv4.ip_forward = 1\nnet.ipv6.conf.all.forwarding = 1\n' \
      > /etc/sysctl.d/99-stornyx-tailscale.conf
    sysctl -p /etc/sysctl.d/99-stornyx-tailscale.conf >/dev/null
    ok "ip_forward enabled (persisted in /etc/sysctl.d/99-stornyx-tailscale.conf)"
  else
    warn "net.ipv4.ip_forward disabled — rerun with sudo to fix it"
  fi

  [[ -n "${TS_AUTHKEY:-}" ]] && ok "TS_AUTHKEY set" \
                             || bad "TS_AUTHKEY is empty but the 'remote' profile is enabled"
fi

# ═══ 6. Prepare directories ════════════════════════════════════════════════
if [[ $CHECK_ONLY -eq 0 && $FAILURES -eq 0 ]]; then
  section "Preparing directories"

  mkdir -p "$ROOT_DIR"/data/{caddy/data,caddy/config,tailscale}
  ok "state directories created"

  if [[ -d "$STORNYX_DATA" ]] && mountpoint -q "$STORNYX_DATA"; then
    mkdir -p "$STORNYX_DATA"/{documents,photos,media,archive,timemachine}
    if [[ $EUID -eq 0 ]]; then
      chown -R "$STORNYX_UID:$STORNYX_GID" "$STORNYX_DATA"
      chown -R "$STORNYX_UID:$STORNYX_GID" "$ROOT_DIR/config/filebrowser"
      ok "ownership set to $STORNYX_UID:$STORNYX_GID"
    else
      owner="$(stat -c '%u:%g' "$STORNYX_DATA")"
      if [[ "$owner" == "$STORNYX_UID:$STORNYX_GID" ]]; then
        ok "ownership already $owner"
      else
        warn "$STORNYX_DATA is owned by $owner, expected $STORNYX_UID:$STORNYX_GID"
        hint "sudo chown -R $STORNYX_UID:$STORNYX_GID $STORNYX_DATA"
      fi
    fi
  fi

  chmod +x "$ROOT_DIR"/scripts/*.sh 2>/dev/null || true
fi

# ═══ Summary ═══════════════════════════════════════════════════════════════
echo
if [[ $FAILURES -gt 0 ]]; then
  printf '%s%d problem(s) must be fixed%s' "$C_RED" "$FAILURES" "$C_OFF"
  [[ $WARNINGS -gt 0 ]] && printf ', %d warning(s)' "$WARNINGS"
  printf '\n'
  exit 1
fi

printf '%sReady to start%s' "$C_GRN" "$C_OFF"
[[ $WARNINGS -gt 0 ]] && printf ' (%d warning(s))' "$WARNINGS"
printf '\n\n  docker compose up -d\n\n'
