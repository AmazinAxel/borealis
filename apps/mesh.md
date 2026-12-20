# Mesh

The `mesh` module links your hosts and phones over WireGuard:

- Hosts on the same network connect directly and find each other on their own.
- Everything else goes through a **hub**, one host reachable from anywhere (a public address or a UDP tunnel).
- Laptops and desktops can send all their traffic out through the hub as a VPN: the shield button in Flurry's Wi-Fi menu (**V**).
- ssh and mesh-only services (the [build host's](/docs/borealis/options#borealis-buildhost) cache, [Valent](/docs/borealis/valent)) are reachable over the mesh only.

## Setup

Put the same mesh config in every host (a shared file in your flake works well):

```nix
borealis.mesh = {
  hub = "server";                  # reachable from anywhere
  externalInterface = "eth0";      # the hub's internet interface, for the VPN
  keysFile = ./mesh-keys.json;     # filled in by the mesh-* commands
  peers = {
    server  = { id = 1; endpoint = "203.0.113.7"; };
    desktop = { id = 2; trusted = true; };
    laptop  = { id = 3; trusted = true; };
    pi      = { id = 4; openPorts = [ 8080 ]; };
    phone   = { id = 5; mobile = true; trusted = true; };
  };
};
```

| Peer option | Default | Meaning |
| --- | --- | --- |
| `id` | required | A number from 1 to 254, unique in the mesh |
| `trusted` | `false` | May connect to other hosts (ssh in, use the VPN). Untrusted hosts like servers can only answer, and reach `openPorts` |
| `openPorts` | `[ ]` | TCP ports on this host that any peer may open |
| `endpoint` | `null` | Hub only: its public address or hostname |
| `endpoints.{mesh,hub,exit}` | endpoint + default port | Hub only: set these instead of `endpoint` when it sits behind a UDP tunnel (set `hub` and `exit`, leave `mesh` unset) |
| `mobile` | `false` | A phone using the WireGuard app |

| Mesh option | Default | Meaning |
| --- | --- | --- |
| `hub` | required | The peer reachable from anywhere |
| `externalInterface` | `null` | The hub's internet interface, where VPN traffic leaves. Required on the hub |
| `keysFile` | `null` | Set to `./mesh-keys.json` at your flake root; the commands below keep it up to date |
| `trustRelay` | `true` | Trusted hosts may ssh in through the hub. Turning it off means a compromised hub can't reach your sshd, but you can only ssh to hosts you have a direct link to (same network) |
| `presharedKeys` | `null` | Quantum-resistant keys, see [below](#preshared-keys) |

## Adding hosts

Add the host to `peers`, then from a desktop:

- `mesh-enroll [host...]`: for hosts that are already running. Records their keys and redeploys the mesh.
- `mesh-provision <host> <root>`: for a new host before its first boot. Pass its mounted `/persist` (for example the SD card); it joins the mesh as soon as it boots.

Commit `mesh-keys.json` afterward.

## Phones

1. Add the phone to `peers` with `mobile = true` and deploy.
2. Run `mesh-phone <phone>`: a QR code appears.
3. Scan it in the WireGuard app and press Enter. The hub is redeployed with the phone's key.

The private key never touches disk and is cleared from the terminal afterward. Run `mesh-phone` again to replace a phone's key.

## Removing a host

`mesh-revoke <host>...` drops a lost or retired host's key and redeploys everyone else. Then remove it from `peers`. If it was a host (not a phone), also follow the printed steps to replace the shared gossip secret.

## Preshared keys

Someone recording mesh traffic today might decrypt it once quantum computers can break WireGuard's key exchange. Preshared keys add a second key per pair of hosts that protects against this, at no speed cost. Each host only holds the keys for its own links, and the master seed stays on your trusted desktops.

| Command | Does |
| --- | --- |
| `mesh-psk init` | Create the seed on this desktop |
| `mesh-psk copy <desktop>` | Give another trusted desktop the seed |
| `mesh-psk push [-e epoch] [host...]` | Send every host (or the named ones) its keys |
| `mesh-psk write [-e epoch] <host> <root>` | Write a host's keys onto its mounted `/persist` |

`mesh-enroll`, `mesh-provision` and `mesh-phone` handle the keys for new hosts on their own.

### Turning them on

Two hosts only connect when both have the key, so every host has to switch at the same time. Never turn them on with a `switch` deploy: the first host to switch would lose its links mid-deploy.

1. Deploy with `presharedKeys` still unset, so your desktops get `mesh-psk`.
2. On a desktop: `mesh-psk init`, and optionally `mesh-psk copy <second desktop>`.
3. `mesh-psk push` with every host online. Nothing changes yet.
4. Set `borealis.mesh.presharedKeys = 1;`.
5. `nde -a -r`: every host gets the new config first, then all reboot into it together.
6. `mesh-phone <phone>` for each phone.
7. Check with `sudo wg show all preshared-keys`: every peer has a key, never `(none)`.

### Replacing every key

After losing a desktop that held the seed (or any time): if the seed may be compromised, run `sudo rm /var/lib/wireguard/psk-seed; mesh-psk init` and `mesh-psk copy` again. Then `mesh-psk push -e 2` (one more than the current number), set `presharedKeys = 2`, run `nde -a -r`, and `mesh-phone` each phone.

A lost host that never held the seed only needs `mesh-revoke`: it only had its own links' keys, and they stop working with it.

# Rosenpass on top (`borealis.mesh.rosenpass`)

The static pair keys above stop someone who records traffic today from reading it later with a quantum computer, as
long as the seed that derives them stays secret. Rosenpass removes that last condition: every two minutes each pair
runs a post-quantum key exchange (Classic McEliece + ML-KEM) and the result becomes the pair's WireGuard preshared
key. Recorded traffic then stays sealed even against someone who later steals the seed, a host's disk or every key in
the mesh (forward secrecy). Speed: none on the data path; one exchange of about 1 KB per pair every two minutes.

## Design
- **Keys:** each host makes its own Rosenpass key pair on the first deploy with `rosenpass = true`
  (`mesh-rosenpass-key.service`: `/var/lib/wireguard/rosenpass/secret`, root 0600, and `public`, 524 KB, 0644, on
  /persist). The public keys go in the flake (`rosenpassKeys = ./rosenpass-keys`, `<host>.pk`, via `mesh-rp collect`).
  No seed, nothing shared: a stolen host gives away only its own identity, and no recorded traffic.
- **Mixed, not replaced:** the pair's static key goes into every exchange (Rosenpass's preshared key), so the result is
  never weaker than the static key alone, even if Rosenpass itself had a flaw.
- **Which pairs:** a pair runs it once both hosts' public keys are in the flake. The hub with every host, a trusted
  host with every host. Never two untrusted hosts (they can't reach each other anyway) or a phone (the stock WireGuard
  app has no Rosenpass): those keep the static key.
- **Path:** inside the mesh, to the peer's relay address on UDP 51823 (wg0 while direct, else through the hub). No new
  port on the internet or the LAN, no new playit tunnel. Hosts open the exchange toward the hub, trusted hosts toward
  everyone; the hub and untrusted hosts only answer (mesh-trust lets them reply, not start).
- **Never strands a host:** `mesh-rosenpass` (rosenpass plus `apps/mesh-rosenpass.sh`) sets every mesh peer's key:
  the pair's Rosenpass key while one is fresh, the static key otherwise. Fresh means made within 3 minutes by the boot
  clock, so a laptop waking from sleep drops to the static key at once, as its peers did while it slept. Rosenpass's own
  behaviour (a random key after 3 minutes without an exchange, which would kill the link and, inside the mesh, the next
  exchange too) is overridden. A host that is offline, not yet deployed, or without Rosenpass simply keeps the static
  keys with everyone, which still handshake.
- **Short hiccups, never a stuck link:** when one end loses its Rosenpass key while the other still holds it, the pair
  can't handshake until the other end's key ages out: at most about 3 minutes. That happens after one host reboots
  (its peers held the pair's key) and when `mesh-rosenpass` restarts with its peers still fresh (a deploy that changes
  Rosenpass peers or keys). A whole-mesh `nde -a -r` reboots everyone together, so no pair waits. A deploy that
  recreates a mesh interface doesn't count: the service puts the current key back within 5 seconds.
- **Hardening:** runs as a dynamic user with only CAP_NET_ADMIN (for `wg set`) and the systemd-network group (reads
  the static keys), secret key passed as a credential, Rosenpass keys only in its 0700 runtime directory (RAM).

## Commands
- `mesh-rp collect [host...]` (a desktop or the build host): copy each host's public key into
  `rosenpass-keys/` on the build host's checkout (git add -N), then commit and `nde -a`.
- `mesh-rp status`: this host's peers, `pq` (fresh Rosenpass key), `static` (fallback) or `unknown` (just started,
  settles within 3 minutes), and the service's recent log.

## Rollout
Needs the static keys on first (above). Every step is a plain switch: a pair changes keys only when both ends have
both public keys, and then both change in the same exchange.
1. Set `borealis.mesh.rosenpass = true;` and `rosenpassKeys = ./rosenpass-keys;` (the directory in git, empty but for
   a README), `nde -a`. Each host makes its key pair; nothing changes on the wire.
2. `mesh-rp collect`, commit `rosenpass-keys/` on the build host, `nde -a`. Pairs start exchanging as each host
   switches. A host that was offline keeps the static keys until you collect and deploy it.
3. Check: `mesh-rp status` on a few hosts shows `pq` for each peer that has a key.

Turning it off: `rosenpass = false`, then `nde -a -r` (reboot everyone together, so no pair is left holding a Rosenpass
key that its other end dropped).

A new host: `mesh-provision`/`mesh-enroll` as usual; it makes its key on first boot. Then `mesh-rp collect <host>`,
commit, `nde -a`. A lost host: `mesh-revoke` also deletes its `.pk`; nothing to rotate. New epoch of the static keys:
as above; Rosenpass restarts with the new keys on the same reboot.
### A host that missed the rollout

It still runs without keys, so the others refuse it. From a trusted desktop on the same network:

1. `sudo wg set wg0 peer <its public key> preshared-key /dev/null`, here and on the build host.
2. `mesh-psk push <host>`, then `nde -r <host>`.
3. `sudo systemctl restart systemd-networkd` here and on the build host.

For a server off your network, deploy it through a connection outside the mesh (the provider's console, for example).

