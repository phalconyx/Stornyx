# Stornyx

A self-hosted home storage server built on Docker Compose. One disk, one
source of truth, exposed as an ordinary folder on Windows, macOS, Linux,
iOS, and Android — no proprietary client required.

Runs unmodified on Raspberry Pi, Armbian SBCs, and x86 mini PCs. Every
image in the stack is multi-architecture.

---

## Overview

Stornyx turns a small always-on machine and an attached disk into network
storage that behaves like a native folder on every device you own. It uses
one protocol, reachable over two networks:

- **SMB over LAN** — the primary path. Full throughput, zero bytes consumed
  on the client, native support on every major operating system.
- **Tailscale** — the same SMB shares from anywhere, over an encrypted mesh
  network. No router ports opened, no dynamic DNS, nothing exposed publicly.

### Design principles

**Files stay files.** No database owns your data, no vendor-specific chunk
format. Delete this entire stack tomorrow and the disk still mounts on any
computer and reads normally. This is why Seafile was rejected despite
having the fastest sync — it stores data as opaque blocks rather than
files, which would make the same directory unreadable to Samba, `rsync`,
and `restic` alike.

**Zero bytes on the client.** Access is a network mount, not a full-copy
sync. A 256 GB laptop can browse a 4 TB archive without reserving a single
byte for it.

**Nothing is exposed to the internet.** There is no public endpoint, no
port forwarded on the router, and therefore no authentication layer to get
wrong. Access requires being on the LAN or on the tailnet.

**Every optional component is actually optional.** The core is Samba alone.
The web UI and remote access are Compose profiles you enable when you need
them, not dependencies you inherit on day one.

---

## Architecture

```
                  ┌──────────────────────────────────────────┐
   LAN ───────────►  SMB :445    folder in Explorer/Finder    │
                  │  web  :8080  browser access               │
                  │                                           │
   Tailnet ───────►  same two, from anywhere. Nothing public. │
                  └────────────────────┬─────────────────────-┘
                                       │
                          ┌────────────▼──────────────┐
                          │   $STORNYX_DATA           │
                          │   /srv/stornyx/data       │
                          │   single disk, ext4/btrfs │
                          └───────────────────────────┘
```

| Service | Profile | Role |
|---|---|---|
| `samba` | *always on* | SMB shares, mDNS + WS-Discovery announcement |
| `caddy` | `web` | reverse proxy, single HTTP entry point |
| `filebrowser` | `web` | browser-based file management |
| `tailscale` | `remote` | encrypted remote access, subnet router |

Profiles are enabled through `COMPOSE_PROFILES` in `.env`, for example
`COMPOSE_PROFILES=web,remote`.

---

## Requirements

| | |
|---|---|
| Operating system | 64-bit Linux — Raspberry Pi OS, Armbian, Debian, or Ubuntu |
| Architecture | `arm64`, `amd64`, or `armv7` |
| Docker | Engine 20.10+ with the Compose v2 plugin |
| Storage | A dedicated disk, separate from the boot media |
| Memory | 512 MB is sufficient for the core; 1 GB with the `web` profile |

A powered enclosure is strongly recommended for USB-attached drives.
Under-powered disks are the single most common cause of data corruption on
SBC-based storage servers.

---

## Installation

All commands run **on the server**, not on your workstation.

### 1. Install dependencies

```bash
sudo apt update
sudo apt install -y docker.io docker-compose-plugin restic
sudo usermod -aG docker "$USER"
```

Log out and back in for the group change to take effect.

### 2. Configure

```bash
git clone <repository-url> stornyx && cd stornyx
cp .env.example .env
nano .env
```

At minimum, set `STORNYX_USER`, `STORNYX_PASSWORD`, and `LAN_SUBNET`.

### 3. Prepare the disk

```bash
sudo ./scripts/prepare-disk.sh list
```

Then either adopt an existing filesystem, or create a new one:

```bash
sudo ./scripts/prepare-disk.sh attach /dev/sda1          # non-destructive
sudo ./scripts/prepare-disk.sh format /dev/sda ext4      # ERASES THE DISK
```

`format` refuses to touch the root disk or any mounted partition, and
requires you to retype the full device path before proceeding. Both modes
write an `/etc/fstab` entry with `nofail`, which prevents a slow-to-spin-up
USB disk from breaking the boot sequence and locking you out over SSH.

### 4. Start

```bash
./stornyx check     # preflight: mount point, port conflicts, host services
./stornyx up
```

The server then announces itself automatically as **stornyx** in the macOS
Finder sidebar and under Network in Windows File Explorer. Per-platform
mount instructions are in [docs/02-client-setup.md](docs/02-client-setup.md).

### 5. Optional — install the CLI globally

```bash
sudo ./stornyx install
stornyx status      # now works from any directory
```

---

## Usage

```
./stornyx check              preflight checks, changes nothing
./stornyx up                 preflight, then start the stack
./stornyx down               stop the stack, leaving data untouched
./stornyx restart [service]  restart everything, or one service
./stornyx status             container status

./stornyx logs [service]     follow logs; omit the service for all
./stornyx smbstatus          active SMB connections
./stornyx shell [service]    open a shell in a container

./stornyx update             pull, recreate, prune old images
./stornyx disks              list available disks
./stornyx backup <command>   run | list | check | init | restore

./stornyx install            symlink into /usr/local/bin
./stornyx help               full command reference
```

The CLI is dependency-free Bash. A thin `Makefile` is included for those
who prefer `make up` — it only forwards to `./stornyx`, so the two can
never drift apart. Note that `make` is not installed by default on
Raspberry Pi OS Lite or minimal Armbian images, which is why the CLI does
not depend on it.

---

## Configuration reference

All configuration lives in `.env`.

### Core

| Variable | Default | Description |
|---|---|---|
| `STORNYX_HOSTNAME` | `stornyx` | Name advertised on the network |
| `STORNYX_DATA` | `/srv/stornyx/data` | Host mount point of the data disk |
| `STORNYX_USER` | — | SMB username |
| `STORNYX_PASSWORD` | — | SMB password |
| `STORNYX_UID` / `STORNYX_GID` | `1000` | Must match ownership of `STORNYX_DATA` |
| `COMPOSE_PROFILES` | `web` | Optional services to enable |
| `TZ` | `Asia/Jakarta` | Container timezone |

### Per-profile

| Variable | Profile | Description |
|---|---|---|
| `STORNYX_WEB_PORT` | `web` | Host port for the web UI |
| `TS_AUTHKEY` | `remote` | Tailscale auth key |
| `LAN_SUBNET` | `remote` | Subnet to advertise, e.g. `192.168.1.0/24` |
| `TIMEMACHINE_MAX_SIZE` | — | Quota for the macOS Time Machine share |
| `RESTIC_REPOSITORY` | — | Backup destination, local path or `rclone:` remote |
| `RESTIC_PASSWORD` | — | Backup encryption passphrase |

---

## Operational notes

These are the constraints most likely to surprise you. Each is a property
of the underlying technology, not a limitation of this project.

**Remote access requires Tailscale on the client.** There is no public
endpoint by design. Anyone who needs access joins the tailnet — Tailscale
can share a single machine with another account without merging networks.
The alternative, exposing the web UI through a tunnelling service, would
restrict transfers to HTTP and turn a private service into an
internet-facing one needing its own authentication layer. See
[docs/03-remote-access.md](docs/03-remote-access.md).

**Samba requires `network_mode: host`.** Service discovery relies on
multicast — mDNS on port 5353 and WS-Discovery on 3702 — which does not
traverse Docker bridge networks. The consequence is that a host already
running `smbd`, `avahi-daemon`, or `wsdd` will conflict with the container.
`./stornyx check` detects this before you hit it.

**An unmounted data disk is the most dangerous failure mode.** If
`$STORNYX_DATA` exists as a plain directory but the disk failed to mount,
every write silently lands on the boot media until it fills and the system
halts. The preflight check verifies this on every run.

**The recycle bin is enabled and needs pruning.** SMB clients bypass the
local Trash, so network deletions are normally immediate and unrecoverable.
The main share uses the `recycle` VFS module, so deletions land in
`.recycle/` instead — which does consume disk space and is never cleaned
automatically. See [docs/04-backup.md](docs/04-backup.md).

**RAID and snapshots are not backups.** Both live on the same disk and
share its fate. `scripts/backup.sh` refuses to run when the backup
repository resides on the same physical device as the data.

---

## Documentation

| Document | Contents |
|---|---|
| [docs/01-architecture.md](docs/01-architecture.md) | Protocol selection, why not Syncthing or Seafile, upgrade paths |
| [docs/02-client-setup.md](docs/02-client-setup.md) | Mounting on Windows, macOS, Linux, iOS, Android |
| [docs/03-remote-access.md](docs/03-remote-access.md) | Tailscale setup, subnet routing, optional LAN HTTPS |
| [docs/04-backup.md](docs/04-backup.md) | 3-2-1 strategy, restic, restore drills, maintenance |

---

## Project layout

```
stornyx/
├── stornyx                    CLI entry point
├── docker-compose.yml         service definitions and profiles
├── .env.example               configuration template
├── Makefile                   optional wrapper around ./stornyx
├── LICENSE                    MIT
├── config/
│   ├── caddy/Caddyfile
│   └── filebrowser/config.yaml
├── scripts/
│   ├── prepare-disk.sh        list / attach / format
│   ├── bootstrap.sh           preflight checks and directory setup
│   └── backup.sh              restic wrapper
└── docs/
```

---

## Scope

Stornyx is complete for what it sets out to do: expose a single disk as
native network storage on every device, reachable from home and remotely,
with encrypted backups. The following are deliberately excluded rather
than pending.

**Full-copy sync clients.** Syncthing and Dropbox-style clients replicate
the entire dataset onto every device, which defeats the purpose of central
storage as soon as the archive outgrows a laptop SSD. SMB already delivers
the folder experience at zero cost on the client.

**Nextcloud.** It is the only practical way to get OneDrive-style on-demand
placeholder files, and it ships first-party mobile apps. It also brings
PHP-FPM, MariaDB, and Redis onto a low-power board, and maintains its own
file index that does not observe writes made over SMB — meaning files
added through Samba stay invisible until `occ files:scan` runs. That
trade-off is worth making deliberately, not by default. The full analysis
is in [docs/01-architecture.md](docs/01-architecture.md).

**Multi-disk pooling and parity.** `mergerfs` and SnapRAID solve a real
problem, but not one a single-disk deployment has. Adding them later
requires no change to the rest of the stack, since every service reads
from one directory.

**Public sharing.** No tunnelling service, no public hostname, no port
forwarding. Exposing the web UI to the internet would cap transfers at HTTP
speeds and sizes, and would require an authentication layer in front of it
to stay safe. Someone who needs access joins the tailnet instead — one path
to secure rather than two.

**RAID.** It protects against a disk failing, not against deletion,
ransomware, or a failed write. Backups cover more failure modes for less
complexity.

---

## License

[MIT](LICENSE)
