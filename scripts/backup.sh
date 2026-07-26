#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════
#  Stornyx — backups with restic
#
#      ./scripts/backup.sh init      create the repository (once)
#      ./scripts/backup.sh run       back up, then prune
#      ./scripts/backup.sh list      show snapshots
#      ./scripts/backup.sh check     verify repository integrity
#      ./scripts/backup.sh restore <snapshot-id> <target-dir>
#
#  btrfs snapshots and RAID are NOT backups — both live on the same disk and
#  are lost with it, whether it fails, is stolen, or meets the wrong rm -rf.
#  A backup has to live on separate media.
# ═══════════════════════════════════════════════════════════════════════════
set -euo pipefail

readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly ROOT_DIR="$(dirname "$SCRIPT_DIR")"

# shellcheck disable=SC1091
[[ -f "$ROOT_DIR/.env" ]] && { set -a; source "$ROOT_DIR/.env"; set +a; }

readonly C_RED=$'\033[0;31m' C_GRN=$'\033[0;32m' C_BLU=$'\033[0;34m' C_OFF=$'\033[0m'
info() { printf '%s==>%s %s\n'  "$C_BLU" "$C_OFF" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$C_GRN" "$C_OFF" "$*"; }
die()  { printf '%sERR%s  %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

command -v restic >/dev/null 2>&1 || die "restic is not installed — sudo apt install restic"

: "${STORNYX_DATA:?STORNYX_DATA is not set in .env}"
: "${RESTIC_REPOSITORY:?RESTIC_REPOSITORY is not set in .env}"
: "${RESTIC_PASSWORD:?RESTIC_PASSWORD is not set in .env}"
export RESTIC_REPOSITORY RESTIC_PASSWORD

# A repository on the same disk as the data is not a backup.
if [[ "$RESTIC_REPOSITORY" != rclone:* && "$RESTIC_REPOSITORY" != s3:* && -d "$RESTIC_REPOSITORY" ]]; then
  src_dev="$(findmnt -no SOURCE --target "$STORNYX_DATA" 2>/dev/null || true)"
  dst_dev="$(findmnt -no SOURCE --target "$RESTIC_REPOSITORY" 2>/dev/null || true)"
  if [[ -n "$src_dev" && "$src_dev" == "$dst_dev" ]]; then
    die "the backup repository is on the same disk as the data ($src_dev). Use another disk."
  fi
fi

# Paths that are unnecessary and/or actively harmful to back up.
readonly EXCLUDES=(
  --exclude "$STORNYX_DATA/.recycle"
  --exclude "$STORNYX_DATA/timemachine"     # sparsebundles carry their own versions
  --exclude "$STORNYX_DATA/**/.DS_Store"
  --exclude "$STORNYX_DATA/**/Thumbs.db"
  --exclude "$STORNYX_DATA/**/@eaDir"
  --exclude "$STORNYX_DATA/**/*.part"
  --exclude "$STORNYX_DATA/**/*.crdownload"
  --exclude-caches
)

cmd_init() {
  info "Creating the repository at $RESTIC_REPOSITORY"
  restic init
  ok "repository ready"
  printf '\n  Store RESTIC_PASSWORD somewhere else as well.\n'
  printf '  A lost password means the backup cannot be opened. There is no recovery.\n\n'
}

cmd_run() {
  info "Backing up $STORNYX_DATA"
  restic backup "$STORNYX_DATA" \
    --tag stornyx \
    --host "${STORNYX_HOSTNAME:-stornyx}" \
    "${EXCLUDES[@]}"
  ok "snapshot created"

  info "Pruning (daily ${RESTIC_KEEP_DAILY:-7} / weekly ${RESTIC_KEEP_WEEKLY:-4} / monthly ${RESTIC_KEEP_MONTHLY:-6})"
  restic forget \
    --tag stornyx \
    --keep-daily   "${RESTIC_KEEP_DAILY:-7}" \
    --keep-weekly  "${RESTIC_KEEP_WEEKLY:-4}" \
    --keep-monthly "${RESTIC_KEEP_MONTHLY:-6}" \
    --prune
  ok "done"
  echo
  restic stats latest 2>/dev/null || true
}

cmd_list()    { restic snapshots --tag stornyx; }

cmd_check() {
  info "Verifying repository integrity"
  # Re-reads 5% of the data each run — light enough to schedule regularly,
  # and enough to catch bit rot before it spreads.
  restic check --read-data-subset=5%
  ok "repository is healthy"
}

cmd_restore() {
  local snap="${1:-}" target="${2:-}"
  [[ -n "$snap" && -n "$target" ]] || die "usage: $0 restore <snapshot-id|latest> <target-dir>"
  mkdir -p "$target"
  info "Restoring $snap into $target"
  restic restore "$snap" --target "$target"
  ok "done — inspect the contents before overwriting anything live"
}

case "${1:-}" in
  init)    cmd_init ;;
  run)     cmd_run ;;
  list)    cmd_list ;;
  check)   cmd_check ;;
  restore) shift; cmd_restore "$@" ;;
  *)
    cat <<EOF
Stornyx — backups

  $0 init                         create the repository (once)
  $0 run                          back up, then prune
  $0 list                         show snapshots
  $0 check                        verify integrity
  $0 restore <snapshot> <target>  restore

Repository : ${RESTIC_REPOSITORY}
Source     : ${STORNYX_DATA}

To schedule (crontab -e):
  30 3 * * *  $ROOT_DIR/scripts/backup.sh run   >> /var/log/stornyx-backup.log 2>&1
  0  4 * * 0  $ROOT_DIR/scripts/backup.sh check >> /var/log/stornyx-backup.log 2>&1
EOF
    exit 1
    ;;
esac
