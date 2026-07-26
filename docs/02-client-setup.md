# Connecting devices

The server is named `stornyx` (per `STORNYX_HOSTNAME`) and its primary
share is **Stornyx**. Sign in with the `STORNYX_USER` and
`STORNYX_PASSWORD` values from `.env`.

If `stornyx.local` does not resolve, substitute the server's IP address.
Find it with `hostname -I` on the server.

---

## Windows 10 and 11

The server announces itself under **File Explorer → Network** via
WS-Discovery. If it does not appear, map it manually:

1. File Explorer → right-click **This PC** → **Map network drive**
2. Folder: `\\stornyx\Stornyx`
3. Tick **Reconnect at sign-in** and **Connect using different credentials**
4. Enter `STORNYX_USER` and `STORNYX_PASSWORD`

Or from a terminal:

```powershell
net use S: \\stornyx\Stornyx /user:phalconyx /persistent:yes
```

**If the server never appears under Network,** the responsible component is
the *Function Discovery Resource Publication* service. Ensure it is running:

```powershell
Get-Service FDResPub, fdPHost | Set-Service -StartupType Automatic -PassThru | Start-Service
```

Do not enable SMB1 to fix discovery. SMB1 carries known, exploited
vulnerabilities and is precisely why Microsoft removed it — WSD is its
replacement, and it is what this stack uses.

---

## macOS

The server appears in the Finder sidebar automatically via Bonjour. To
connect manually:

1. Finder → **Go → Connect to Server** (`⌘K`)
2. `smb://stornyx.local`
3. Select the **Stornyx** share and save the password to your Keychain

To mount automatically at login: **System Settings → General → Login
Items**, then add the mounted volume.

### Time Machine

The **TimeMachine** share is already advertised as a valid backup target.

1. Finder → `⌘K` → `smb://stornyx.local` → mount the **TimeMachine** share
2. **System Settings → General → Time Machine → Add Backup Disk**
3. Select TimeMachine

The quota is set through `TIMEMACHINE_MAX_SIZE` in `.env`. Without a quota,
Time Machine will grow until it consumes the entire disk.

The TimeMachine share is deliberately excluded from restic backups. It
contains sparsebundles that already carry their own version history;
backing them up duplicates data without adding recoverability.

---

## Linux

For one-off access, use your file manager: `smb://stornyx.local/Stornyx`
in GNOME Files, Dolphin, or Thunar.

For a permanent mount, keep credentials in a separate file rather than in
the world-readable `/etc/fstab`:

```bash
sudo apt install cifs-utils

sudo tee /etc/samba/stornyx.cred >/dev/null <<'EOF'
username=phalconyx
password=your-password
EOF
sudo chmod 600 /etc/samba/stornyx.cred

sudo mkdir -p /mnt/stornyx
```

Then add to `/etc/fstab`:

```
//stornyx.local/Stornyx  /mnt/stornyx  cifs  credentials=/etc/samba/stornyx.cred,uid=1000,gid=1000,iocharset=utf8,vers=3.1.1,nofail,_netdev,x-systemd.automount  0  0
```

`x-systemd.automount` defers mounting until the directory is first
accessed, rather than at boot. This matters: without it, booting hangs
whenever the server happens to be offline.

---

## iOS and iPadOS

SMB support is built in since iOS 13; no third-party app is required.

1. Open the **Files** app
2. **Browse** tab → `…` in the top right → **Connect to Server**
3. `smb://stornyx.local` (or the IP address)
4. Choose **Registered User** and enter the credentials

The server stays in the Files sidebar and can be used directly as a save
destination from other apps.

---

## Android

Android 13 and later include SMB support in the stock Files app, though
implementations vary by vendor. These work consistently:

- **CX File Explorer** (free) → `+` → Remote → SMB
- **Solid Explorer** (paid) → most reliable for large transfers
- **Material Files** (open source)

Enter host `stornyx.local` or the IP address, share `Stornyx`, then the
credentials.

If the hostname fails to resolve, use the IP address — many Android builds
do not run an mDNS resolver.

---

## Diagnostics

```bash
# On the server — is Samba running?
docker compose ps
docker compose logs samba --tail=50

# Who is currently connected
./stornyx smbstatus

# From a Linux or macOS client — are the shares visible?
smbclient -L stornyx.local -U phalconyx

# Is mDNS working?
avahi-browse -at | grep -i stornyx     # Linux
dns-sd -B _smb._tcp                    # macOS
```

| Symptom | Most likely cause |
|---|---|
| Absent from Windows Network | `wsdd2` not running, or Samba not on the host network |
| Absent from Finder sidebar | host `avahi-daemon` conflicting with the container on port 5353 |
| Hostname does not resolve | mDNS does not cross VLANs or subnets — use the IP address |
| Connects but cannot write | ownership of `$STORNYX_DATA` differs from `STORNYX_UID:STORNYX_GID` |
| Transfers drop mid-copy | insufficient USB power — check `dmesg \| grep -i reset` |
