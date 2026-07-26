# Remote access

Stornyx reaches outside the house through **Tailscale** — a WireGuard-based
mesh network. No router ports are opened, no dynamic DNS is needed, and the
home IP address is never exposed.

The important property is that Tailscale carries **any protocol**, not just
HTTP. SMB works over it, which means the same network drive you use at home
mounts identically from anywhere. That is what a tunnelling service such as
Cloudflare Tunnel cannot do, and it is why no such service is part of this
stack.

---

## Setup

1. Create an auth key at <https://login.tailscale.com/admin/settings/keys>
   and tick **Reusable**. If your tailnet uses device approval, tick
   **Pre-approved** as well.

2. Configure `.env`:

```bash
COMPOSE_PROFILES=web,remote
TS_AUTHKEY=tskey-auth-xxxxx
LAN_SUBNET=192.168.1.0/24        # find yours: ip route | grep -v default
```

3. `./stornyx check && ./stornyx up`

4. **Approve the subnet route.** This is the step most often missed.
   Advertised routes stay inactive until approved manually: admin console →
   **Machines** → `stornyx` → `…` → **Edit route settings** → enable
   `192.168.1.0/24`.

---

## Using it

Install Tailscale on your laptop or phone and sign in to the same tailnet.
Then mount as usual, using the MagicDNS hostname:

```
smb://stornyx           # macOS and iOS
\\stornyx\Stornyx       # Windows
```

The web UI is reachable at `http://stornyx:8080` from any tailnet device.

Because the container runs with `network_mode: host`, the Tailscale node
adopts the host's IP address. SMB, the web UI, and SSH are therefore all
directly reachable — there is nothing to forward or configure per service.

With the subnet route approved, other devices at home — printers, cameras,
the router — are reachable by their LAN addresses too.

---

## Notes

- `TS_ACCEPT_DNS=false` is set deliberately. On a headless server, letting
  MagicDNS overwrite `/etc/resolv.conf` can break host DNS resolution if
  tailscaled misbehaves, taking your SSH access with it.
- Subnet routing requires `ip_forward=1`. `bootstrap.sh` writes this
  persistently to `/etc/sysctl.d/99-stornyx-tailscale.conf` when run with
  sudo.
- Auth keys expire (90 days by default), but an already-registered node
  does not need one again. What does matter is **node key expiry** — disable
  it in the admin console unless you want to re-authenticate every six
  months.
- Tailscale is free for personal use well beyond the scale of a household.

---

## Sharing with people outside the tailnet

Not supported by design. Anyone who needs access installs Tailscale and
joins the tailnet; Tailscale supports sharing individual machines with
another user's account without merging networks.

Exposing the web UI publicly — through Cloudflare Tunnel or any equivalent
— was considered and rejected. It restricts the transfer path to HTTP,
introduces a per-request upload cap on the free tiers, and turns a private
service into an internet-facing one that then requires its own
authentication layer in front. For a household file server none of that
buys anything that a tailnet invitation does not already provide.

---

## Real HTTPS on the LAN (optional)

LAN and tailnet access both use plain HTTP. Both are private networks, so
there is little to gain, but if you want certificates without browser
warnings the path is DNS-01 validation — internal hostnames cannot be
validated over HTTP-01 from outside.

This requires a domain, a DNS provider with an API, and a Caddy image built
with the matching DNS module. With Cloudflare as the DNS provider:

```caddyfile
files.yourdomain {
    tls {
        dns cloudflare {env.CF_API_TOKEN}
    }
    reverse_proxy filebrowser:80
}
```

Point `files.yourdomain` at the server's LAN address through local DNS or a
private A record. Note that this uses Cloudflare only to answer a DNS
challenge — no traffic is proxied through them.

Treat this as a later refinement, not a starting requirement.
