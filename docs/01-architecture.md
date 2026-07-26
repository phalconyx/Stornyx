# Architecture and design decisions

## The question is not "which protocol" but "which access model"

Two models are routinely confused:

| | Network mount | Sync client |
|---|---|---|
| Examples | SMB, NFS, WebDAV | Dropbox, Syncthing |
| Space used on client | 0 bytes | the full dataset |
| Offline | folder is empty or gone | still readable |
| Latency | noticeable over WAN | instant, reads are local |
| Edit conflicts | prevented by server locking | require resolution |

There is a third model, the one modern OneDrive and Google Drive actually
use: **placeholders, or files on-demand**. The folder appears fully
populated, but each file is metadata only until you open it. That is what
keeps OneDrive from filling a laptop — not sync in the conventional sense.

Stornyx chooses the **network mount** model as its foundation. The reason
is simple: it delivers zero bytes on the client without requiring any
special software, and its one real weakness — the need for connectivity —
disappears once the `remote` profile is enabled.

## Why SMB rather than NFS or WebDAV

| Protocol | Windows | macOS | Linux | iOS | Android |
|---|---|---|---|---|---|
| **SMB** | native | native in Finder | native | native in Files | native on 13+ |
| NFS | Pro/Enterprise only | available | native | unsupported | unsupported |
| WebDAV | poor built-in client | available | available | native in Files | available |

SMB is the only option with native support everywhere. NFS can still be
added later for Linux or Proxmox hosts that would benefit from a
lower-overhead mount, but it cannot serve as the primary protocol because
iOS and Android have no support for it whatsoever.

WebDAV is the usual fallback when a transport only carries HTTP. Stornyx
has no such constraint — Tailscale carries SMB directly — so WebDAV earns
no place here.

## Why not Syncthing

Syncthing keeps a **complete copy on every device**. For an archive larger
than a laptop SSD this fails immediately, and it offers no concept of
placeholders or per-file selective download.

Syncthing remains a good tool for a different problem: a single small
working directory that must be available offline and kept in step across
two or three machines. Should that need arise, it can be added as its own
profile pointing at one subdirectory — never at the whole of
`$STORNYX_DATA`.

## Why not Seafile

Seafile has the fastest sync of the options considered — block-level, much
like Dropbox. It also stores data on disk as chunks rather than files,
which has three consequences:

- Samba cannot serve the same directory
- `rsync`, `restic`, and `cp` see nothing they can interpret
- if the server dies permanently, the data can only be opened by Seafile

For network storage that is a poor trade. "Files stay files" is worth more
than faster sync.

## Why Caddy when it proxies a single service

Two concrete reasons:

1. **FileBrowser publishes no port.** Only Caddy can reach it, so no
   application port is exposed on the LAN.
2. Compression and security headers are configured in one place rather
   than per application, and stay consistent as services are added.

This is the thinnest justification in the stack, and worth stating plainly:
with a single application behind it, Caddy is an extension point being paid
for in advance — roughly 15 MB of memory. Removing it and publishing
FileBrowser's port directly is a legitimate simplification if you are
confident Stornyx will never host a second service.

Caddy was chosen over nginx primarily because nginx resolves upstream
container names once at startup. When a container is recreated — which
`./stornyx update` does routinely — nginx continues sending traffic to the
old IP address and returns 502 until it is reloaded. Avoiding that requires
an explicit `resolver` directive and a variable in `proxy_pass`. Caddy
re-resolves per connection, so container restarts simply work.

## What each access path is for

| Situation | Path | Rationale |
|---|---|---|
| Video editing or large archives, at home | SMB over LAN | full throughput, nothing stored on the client |
| Mac backups | Time Machine share | native and automatic |
| Away from home, full access needed | Tailscale, then SMB | behaves like the LAN, no size limits |
| Quick file access from a phone | web UI | no mount configuration required |
| Giving someone else access | a tailnet invitation | one path to secure instead of two |

## If you later want the OneDrive experience

What produces on-demand placeholders in a file explorer is the **Nextcloud
desktop client** with Virtual Files enabled. On Windows it uses the same
Cloud Files API that backs OneDrive Files On-Demand; on macOS it uses the
File Provider extension. The folder appears fully populated, the disk stays
empty, and individual folders can be pinned for offline availability. This
answers the disk-capacity concern without giving up the ordinary-folder
experience.

The cost is not trivial, and is worth understanding before installing it:

- **Heavy for an SBC.** PHP-FPM, MariaDB, and Redis together are noticeable
  on a 2 GB board.
- **Nextcloud does not observe files written over SMB.** It maintains its
  own index, so files arriving through Samba stay invisible until
  `occ files:scan` runs. This is a consequence of its design, not a defect.
  The mitigation is to register `$STORNYX_DATA` as *External Storage
  (Local)* rather than as the primary data directory, and to schedule scans
  through cron.
- Large uploads require tuning PHP's `upload_max_filesize`, `memory_limit`,
  and opcache settings.

For those reasons Nextcloud is deliberately excluded from the core stack.
It is worth adding if the need for placeholders or first-party mobile apps
genuinely materialises — not before.
