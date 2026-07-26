#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#  Stornyx — disk preparation
#  Run this ON THE SERVER (Raspberry Pi / Armbian), not on your laptop.
#
#      ./scripts/prepare-disk.sh list
#      ./scripts/prepare-disk.sh attach /dev/sda1     # use existing filesystem
#      ./scripts/prepare-disk.sh format /dev/sda      # DESTRUCTIVE
#
#  attach and format write an fstab entry with `nofail`. Without it, a USB
#  disk that is slow to spin up will fail the boot sequence and lock you out
#  of SSH — recoverable only with a monitor and keyboard attached.
# ═══════════════════════════════════════════════════════════════════════════
set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(dirname "$SCRIPT_DIR")"

# shellcheck disable=SC1091
[[ -f "$ROOT_DIR/.env" ]] && source "$ROOT_DIR/.env"

MOUNT_POINT="${STORNYX_DATA:-/srv/stornyx/data}"
OWNER_UID="${STORNYX_UID:-1000}"
OWNER_GID="${STORNYX_GID:-1000}"

readonly C_RED=$'\033[0;31m' C_GRN=$'\033[0;32m' C_YEL=$'\033[0;33m'
readonly C_BLU=$'\033[0;34m' C_DIM=$'\033[2m'  C_OFF=$'\033[0m'

info() { printf '%s==>%s %s\n'  "$C_BLU" "$C_OFF" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_YEL" "$C_OFF" "$*" >&2; }
die()  { printf '%sERR%s  %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

need_root() {
  [[ $EUID -eq 0 ]] || die "requires root. Run: sudo $0 $*"
}

need_linux() {
  [[ "$(uname -s)" == "Linux" ]] || die "this script targets a Linux server, not $(uname -s)."
}

# ── Every disk except the one holding the root filesystem ─────────────────
root_disk() {
  local src
  src="$(findmnt -no SOURCE / 2>/dev/null || true)"
  [[ -n "$src" ]] && lsblk -no PKNAME "$src" 2>/dev/null | head -n1
}

cmd_list() {
  need_linux
  local rootdisk; rootdisk="$(root_disk || true)"

  info "Detected disks"
  echo
  lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINT,MODEL
  echo
  [[ -n "$rootdisk" ]] && warn "/dev/$rootdisk holds the root filesystem — do NOT format it."
  echo
  printf '%sNext:%s\n' "$C_DIM" "$C_OFF"
  printf '  disk already holds data → sudo %s attach /dev/sdX1\n' "$0"
  printf '  new or erasable disk    → sudo %s format /dev/sdX\n' "$0"
}

# ── USB connection sanity check ───────────────────────────────────────────
usb_sanity_check() {
  local dev="$1" base
  base="$(lsblk -no PKNAME "$dev" 2>/dev/null | head -n1 || true)"
  [[ -z "$base" ]] && base="$(basename "$dev")"

  if readlink -f "/sys/block/$base" 2>/dev/null | grep -q usb; then
    warn "This disk is attached over USB. The two most common causes of corruption:"
    warn "  1. Insufficient power — use an enclosure or dock with its own supply."
    warn "     Do not draw power from the board's USB port."
    warn "  2. A problematic chipset (certain JMicron/ASMedia) in UAS mode."
    warn "     The symptom is the disk vanishing during large transfers. Check with:"
    warn "        dmesg | grep -iE 'uas|reset high-speed|I/O error'"
    echo
  fi
}

# ── Write the fstab entry (idempotent) and mount ──────────────────────────
write_fstab_and_mount() {
  local part="$1" fstype="$2" uuid opts

  uuid="$(blkid -s UUID -o value "$part")" || die "cannot read the UUID of $part"
  [[ -n "$uuid" ]] || die "empty UUID for $part"

  case "$fstype" in
    btrfs) opts="defaults,noatime,nofail,compress=zstd:3,x-systemd.device-timeout=15" ;;
    *)     opts="defaults,noatime,nofail,x-systemd.device-timeout=15" ;;
  esac

  mkdir -p "$MOUNT_POINT"

  if grep -qsE "^[^#]*[[:space:]]${MOUNT_POINT}[[:space:]]" /etc/fstab; then
    warn "$MOUNT_POINT is already in /etc/fstab — leaving it as is."
    warn "Check it manually if the UUID has changed:"
    printf '   %s\n' "$(grep -E "[[:space:]]${MOUNT_POINT}[[:space:]]" /etc/fstab)"
  else
    cp /etc/fstab "/etc/fstab.stornyx.bak.$(date +%Y%m%d%H%M%S)"
    printf '\n# Stornyx data volume\nUUID=%s  %s  %s  %s  0  2\n' \
      "$uuid" "$MOUNT_POINT" "$fstype" "$opts" >> /etc/fstab
    ok "fstab entry added (UUID=$uuid, opts=$opts)"
    ok "previous fstab saved as /etc/fstab.stornyx.bak.*"
  fi

  systemctl daemon-reload 2>/dev/null || true
  mountpoint -q "$MOUNT_POINT" || mount "$MOUNT_POINT" || die "failed to mount $MOUNT_POINT"
  ok "mounted at $MOUNT_POINT"

  # Directory layout used by the stack.
  mkdir -p "$MOUNT_POINT"/{documents,photos,media,archive,timemachine,.recycle}
  chown -R "$OWNER_UID:$OWNER_GID" "$MOUNT_POINT"
  chmod 0775 "$MOUNT_POINT"
  ok "directory layout created, owned by $OWNER_UID:$OWNER_GID"

  echo
  df -h "$MOUNT_POINT"
}

cmd_attach() {
  need_linux; need_root attach "$@"
  local part="${1:-}"
  [[ -n "$part" ]] || die "specify the partition, e.g. /dev/sda1"
  [[ -b "$part" ]] || die "$part is not a block device"

  local fstype parent
  fstype="$(blkid -s TYPE -o value "$part" 2>/dev/null || true)"
  if [[ -z "$fstype" ]]; then
    parent="$(lsblk -no PKNAME "$part" 2>/dev/null | head -n1 || true)"
    [[ -n "$parent" ]] && parent="/dev/$parent" || parent="/dev/sdX"
    die "$part has no filesystem. Use: $0 format $parent"
  fi

  info "Attaching $part ($fstype) at $MOUNT_POINT"
  usb_sanity_check "$part"
  write_fstab_and_mount "$part" "$fstype"
}

cmd_format() {
  need_linux; need_root format "$@"
  local disk="${1:-}" fstype="${2:-ext4}"
  [[ -n "$disk" ]] || die "specify the disk, e.g. /dev/sda"
  [[ -b "$disk" ]] || die "$disk is not a block device"

  case "$fstype" in ext4|btrfs) ;; *) die "filesystem must be ext4 or btrfs" ;; esac

  # Guard: never touch the root disk.
  local rootdisk; rootdisk="$(root_disk || true)"
  if [[ -n "$rootdisk" && "$disk" == "/dev/$rootdisk" ]]; then
    die "$disk holds the root filesystem. Refusing."
  fi

  # Guard: never format anything currently mounted.
  if lsblk -no MOUNTPOINT "$disk" | grep -q .; then
    echo; lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINT "$disk"; echo
    die "a partition on $disk is currently mounted. Unmount it first."
  fi

  echo
  lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINT,MODEL "$disk"
  echo
  printf '%s' "$C_RED"
  cat <<EOF
  ╔═══════════════════════════════════════════════════════════════╗
  ║  ALL DATA ON $disk WILL BE PERMANENTLY ERASED.
  ║  There is no undo. There is no recycle bin.
  ╚═══════════════════════════════════════════════════════════════╝
EOF
  printf '%s' "$C_OFF"
  printf 'Type the full device path to confirm (%s): ' "$disk"
  local answer; read -r answer
  [[ "$answer" == "$disk" ]] || die "cancelled."

  usb_sanity_check "$disk"

  info "Creating a GPT partition table"
  wipefs -a "$disk" >/dev/null
  sgdisk --zap-all "$disk" >/dev/null 2>&1 || true
  parted -s "$disk" mklabel gpt
  parted -s -a optimal "$disk" mkpart primary 0% 100%
  partprobe "$disk"; sleep 2

  # p1 for nvme and mmc devices, 1 for sd*.
  local part="${disk}1"
  [[ -b "$part" ]] || part="${disk}p1"
  [[ -b "$part" ]] || die "the partition did not appear after partprobe"

  info "Formatting $part as $fstype"
  case "$fstype" in
    ext4)
      # -m 1 reserves 1% for root instead of the 5% default. On a 4 TB disk
      # that reclaims roughly 160 GB which serves no purpose on a data volume.
      mkfs.ext4 -F -m 1 -L stornyx "$part"
      ;;
    btrfs)
      mkfs.btrfs -f -L stornyx "$part"
      ;;
  esac
  ok "filesystem created"

  write_fstab_and_mount "$part" "$fstype"

  if [[ "$fstype" == "btrfs" ]]; then
    echo
    info "btrfs is in place — snapshots can serve as a safety net:"
    printf '   btrfs subvolume snapshot -r %s %s/.snapshots/$(date +%%F)\n' "$MOUNT_POINT" "$MOUNT_POINT"
    warn "Snapshots are NOT backups — still run scripts/backup.sh to another disk."
  fi
}

case "${1:-}" in
  list)   shift; cmd_list "$@" ;;
  attach) shift; cmd_attach "$@" ;;
  format) shift; cmd_format "$@" ;;
  *)
    cat <<EOF
Stornyx — disk preparation

  $0 list                    show available disks
  $0 attach /dev/sda1        use an existing filesystem (non-destructive)
  $0 format /dev/sda [ext4|btrfs]
                             create a new filesystem (ERASES ALL DATA)

The mount point comes from STORNYX_DATA in .env (currently: $MOUNT_POINT)
EOF
    exit 1
    ;;
esac
