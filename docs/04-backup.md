# Backup and maintenance

## What is not a backup

- **RAID and mirroring** protect against a disk failing. They do not
  protect against a mistaken `rm -rf`, ransomware, a power loss mid-write,
  or a flood. Deletions replicate to every disk immediately.
- **btrfs snapshots** are excellent for quick undo, but they live on the
  same disk. When the disk dies, the snapshots die with it.
- **The Samba recycle bin** only catches deletions made over SMB, and it
  occupies the same disk.

All three are useful. None of them substitutes for a copy on separate
media.

## The 3-2-1 rule

Three copies, on two kinds of media, one of them offsite.

| Copy | Location | Tool |
|---|---|---|
| 1 — primary | the Stornyx disk | — |
| 2 — local | a second USB drive | `scripts/backup.sh` |
| 3 — offsite | cloud via rclone, or a disk stored elsewhere | `scripts/backup.sh` |

`scripts/backup.sh` refuses to run when the backup repository sits on the
same physical device as the data. That is not excessive caution — a backup
repository on the same disk is an easy mistake to make and one that only
reveals itself when it is already too late.

---

## Local backups

```bash
sudo apt install restic

# .env
RESTIC_REPOSITORY=/mnt/backup/stornyx
RESTIC_PASSWORD=<a long random passphrase>

./scripts/backup.sh init
./scripts/backup.sh run
```

**Store `RESTIC_PASSWORD` in a password manager now.** A lost passphrase
means the backup cannot be opened. There is no recovery mechanism — that is
by design.

## Offsite backups

restic can write through rclone, which makes almost any cloud provider
usable:

```bash
sudo apt install rclone
rclone config          # create a remote, e.g. named "gdrive"

# .env
RESTIC_REPOSITORY=rclone:gdrive:stornyx-backup
```

restic encrypts client-side, so the provider never sees file contents or
file names.

## Automation

```bash
crontab -e
```

```cron
30 3 * * *  /path/to/stornyx/scripts/backup.sh run   >> /var/log/stornyx-backup.log 2>&1
0  4 * * 0  /path/to/stornyx/scripts/backup.sh check >> /var/log/stornyx-backup.log 2>&1
```

Retention is controlled by `RESTIC_KEEP_DAILY`, `_WEEKLY`, and `_MONTHLY`
in `.env`. The 7/4/6 default yields roughly 17 snapshots — enough to reach
back half a year without excessive storage, since restic deduplicates at
the block level.

---

## Restore drills — do not skip these

A backup that has never been restored is not yet proven to be a backup. Run
this at least once a quarter:

```bash
./scripts/backup.sh list
./scripts/backup.sh restore latest /tmp/restore-test

diff -r /tmp/restore-test/$STORNYX_DATA/documents $STORNYX_DATA/documents
rm -rf /tmp/restore-test
```

`backup.sh check` re-reads 5% of the data on each run. That is light enough
for a weekly schedule and sufficient to catch bit rot before it spreads
through the repository.

---

## Routine maintenance

### Recycle bin

The primary share uses the `recycle` VFS module, so deletions over SMB land
in `.recycle/` rather than disappearing. The consequence is that it
consumes disk space and is never pruned automatically.

```bash
# check its size
du -sh "$STORNYX_DATA/.recycle"

# remove anything older than 30 days
find "$STORNYX_DATA/.recycle" -type f -mtime +30 -delete
find "$STORNYX_DATA/.recycle" -type d -empty -delete
```

Worth scheduling monthly.

### Disk health

```bash
sudo apt install smartmontools
sudo smartctl -a /dev/sda | grep -iE 'reallocated|pending|health'
```

A `Reallocated_Sector_Ct` or `Current_Pending_Sector` count that climbs
over time indicates a disk beginning to fail. Replace it before it stops,
not after.

For USB-attached drives, also check for connection problems, whose symptoms
closely resemble a failing disk even when the disk is healthy:

```bash
dmesg | grep -iE 'uas|reset high-speed|I/O error'
```

Repeated `reset high-speed USB device` lines almost always mean
insufficient power or an enclosure chipset that misbehaves in UAS mode —
not a failing drive.

### Updates

```bash
./stornyx update      # pull latest images, recreate, prune old images
```

Every container in this stack is stateless apart from `./data/` (Tailscale
and Caddy state) and `./config/filebrowser/` (the FileBrowser database).
Samba accounts are recreated from `.env` on every start, so there is
nothing to migrate.

Run updates after a successful backup, not before.

### What to monitor

| Item | Frequency | Command |
|---|---|---|
| Free capacity | weekly | `df -h $STORNYX_DATA` |
| SMART attributes | monthly | `smartctl -a /dev/sda` |
| Backup success | weekly | `./scripts/backup.sh list` |
| Repository integrity | weekly, via cron | `./scripts/backup.sh check` |
| Restore drill | quarterly | manual |
| Recycle bin size | monthly | `du -sh $STORNYX_DATA/.recycle` |
