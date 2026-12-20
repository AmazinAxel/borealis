# Mesh preshared keys (`borealis.mesh.presharedKeys`)

WireGuard's handshake is X25519. Someone who records mesh traffic today could decrypt it once a quantum computer
breaks X25519. A preshared key per pair is hashed into every handshake on top of X25519, so that recorded traffic
stays sealed (the ChaCha20-Poly1305 data path already resists quantum attacks). Cost: none on the data path. Only the
handshake hashes the key in, every two minutes per pair.

## Design
- **Seed:** 32 random bytes in `/var/lib/wireguard/psk-seed` (root 0600). It lives only on the trusted desktops that
  enrol hosts (`mesh-psk init` on the first, `mesh-psk copy <desktop>` to a second). Never on the build host, a
  server, the hub, a Pi card, in git or in the Nix store.
- **Pair key:** `sha256("borealis-mesh-psk-<epoch>", seed, both public keys sorted)`. Both ends get the same key.
- **Per host:** a host holds only its own pairs' keys, as `/var/lib/wireguard/psk/<epoch>/<peer>`
  (root:systemd-network 0640, on /persist) that networkd reads as `PresharedKeyFile`. `mesh-psk push` (desktop)
  derives them and writes them as root over ssh (one `sudo` per host whose keys changed; a public checksum,
  `psk-<epoch>.sum`, lets it skip hosts that are current). `mesh-provision` writes them onto a new host's card or
  extra-files dir before it boots. `mesh-enroll` pushes the new pairs to every host before its redeploy. `mesh-phone`
  puts the phone's key in its QR code and pushes the hub's copy.
- **What a stolen host gives away:** only traffic it was an end of. The hub, playbox, a lost Pi card or alecpc's
  unencrypted /persist hold their own pairs, not laptop↔alecpc. Two untrusted hosts (the hub and playbox, say) share
  one key, their own pair's, and learn nothing about any other pair.
- **Not covered:** the hub decrypts what it relays over wg1 (it is a router at the IP layer), so relayed traffic is only
  as safe as the hub against someone who takes it over. ssh, nix copies and https inside the mesh are encrypted end to
  end on their own (OpenSSH's default key exchange is post-quantum: mlkem768x25519 / sntrup761x25519).
- **Fails closed:** a peer whose key file is missing is left out of networkd's netdev, so that link stays down instead
  of falling back to X25519 only.
- **The gossip secret** (wgautomesh endpoints) is separate and still on every host. It no longer seeds any key: a
  stolen copy lets someone gossip wrong endpoints (traffic falls back to the relay), nothing more.
- **Epochs:** the epoch is part of each key and of its path. A new epoch's keys can be pushed while the old ones are
  in use; the deploy that switches the epoch switches paths. The installer keeps the previous epoch, so rolling back to
  the last generation still finds its keys.
- **Speed:** zero at runtime. networkd waits for the `/var/lib/wireguard` bind mount (instant). Enrolling asks one
  more sudo password per changed host (the push), on top of nde's.

## Commands (desktops that enrol)
- `mesh-psk init`: make the seed here (refuses if one exists).
- `mesh-psk copy <desktop>`: give another trusted desktop the seed (refuses the build host, the hub, servers).
- `mesh-psk push [-e epoch] [host...]`: write every host's pair keys, or the named ones. Default epoch: this config's.
- `mesh-psk write [-e epoch] <host> <root>`: the same onto a mounted /persist.

## Rollout (turning them on)
A pair with the key on one end only can't handshake. A host that switches first loses its links to the rest
mid-deploy, and the build host copies closures over the mesh, so never turn them on (or change the epoch) with a
`switch`. Copy everywhere first, then activate everywhere at once with `boot` and a reboot:
1. Deploy this borealis everywhere with `presharedKeys` still unset (no change on the wire), so desktops get `mesh-psk`.
2. First desktop: `mesh-psk init`. Optionally `mesh-psk copy <second desktop>`.
3. `mesh-psk push` (every host online). Nothing changes on the wire yet: no running config reads the files.
4. Set `borealis.mesh.presharedKeys = 1;`.
5. `nde -a -r`: one build, every copy finishes before any activation, then `boot` + reboot on every host.
   Or activate over a path outside the mesh (LAN or the provider's ssh), never one mesh `switch` after another.
6. `mesh-phone <phone>` for each phone (new QR with its key).
7. Check: `sudo wg show all preshared-keys` on a host: a key per peer, never `(none)`.

## Rotating every key (new epoch)
After losing a desktop that held the seed, or any time: on a desktop, if the seed itself may be out, `sudo rm
/var/lib/wireguard/psk-seed; mesh-psk init` (and `mesh-psk copy` again). Then `mesh-psk push -e <N+1>`, set
`presharedKeys = <N+1>`, `nde -a -r`, `mesh-phone` again.

A lost or hacked host that never held the seed needs no rotation: `mesh-revoke` it. Its pairs die with its public
key, and no other pair's key was on it.

## Adding a host
As before: `mesh-provision` (card / extra-files, keys written there) or `mesh-enroll <host>`. Both push the new pairs
to every other host before their `nde -s`, which adds the peer (a new peer's key loads with the deploy that adds it).

## A host that missed the rollout
It still runs without keys and the rest refuse it. On a trusted desktop on the same LAN:
`sudo wg set wg0 peer <its public key> preshared-key /dev/null` (this desktop talks to it without a key for now).
nde copies the closure from the build host over the mesh, so run the same `wg set` on the build host too.
Then `mesh-psk push <host>`, `nde -r <host>`, and `sudo systemctl restart systemd-networkd` on this desktop and the
build host to load their keys back.
A server off the LAN: deploy it over its out-of-mesh path (provider console or Cloudflare Access ssh).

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
