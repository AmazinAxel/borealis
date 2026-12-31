{ borealis, lib, config, pkgs, ... }: let
  # Kernel WireGuard mesh, one key per host:
  #   wg0: direct links between NixOS hosts; wgautomesh finds the ones on the same LAN by asking over wg1
  #   wg1: every host and phone through the hub. `<host>` (its wg1 address) goes over wg0 while a direct link is up
  #   wgr: a second tunnel inside wg1 for everything else between two hosts (sealRelay): the hub passes on what only the
  #        other host can open, and can't pose as it
  #   wgx: exit node (wg-exit.service, flurry's VPN button)
  # New host: add peers.<host>.id, then `mesh-provision` before first boot or `mesh-enroll` once it runs.
  # presharedKeys: a per-pair preshared key on top of X25519, so recorded traffic stays sealed against a future quantum
  # computer; free at runtime. Bumping the epoch alone does NOT rotate against a leaked seed (keys derive from seed +
  # epoch): after a seed leak make a new seed (mesh-psk init) and bump the epoch. The seed lives only on the enrolling desktops (/var/lib/wireguard/psk-seed) and
  # `mesh-psk push` gives each host only its own pairs' keys (/persist, never the store or git). Rollout: apps/mesh.md in borealis-site
  # rosenpass: on top of those, a Rosenpass exchange per pair every two minutes replaces the pair's key with a fresh
  # post-quantum one (the static key mixed in), so even a stolen seed can't open recorded traffic. It runs inside the
  # mesh and falls back to the static key when it can't exchange, so it never takes a link down (rosenpassStrict: the sealed relay, wgr, goes down; the other links keep it)
  cfg = config.borealis.mesh;
  name = config.networking.hostName;
  # keys applied here, not as option definitions: a key without a peers entry is ignored instead of breaking eval
  keysJson = if cfg.keysFile != null then lib.importJSON cfg.keysFile else { };
  peers = lib.mapAttrs (n: p: p // { pubkey = if p.pubkey != null then p.pubkey else keysJson.${n} or null; }) cfg.peers;
  me = peers.${name};
  isHub = name == cfg.hub;
  hub = peers.${cfg.hub};
  keyed = lib.filterAttrs (_: p: p.pubkey != null) peers;
  others = lib.filterAttrs (n: _: n != name) keyed;
  hosts = lib.filterAttrs (_: p: !p.mobile) keyed;
  otherHosts = lib.filterAttrs (n: _: n != name) hosts;
  trusted = lib.filterAttrs (_: p: p.trusted) keyed;
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  dir = "/var/lib/wireguard";
  key = "${dir}/key";
  seed = "${dir}/psk-seed"; # root 0600, enrolling desktops only (mesh-psk init/copy)
  pskDir = "${dir}/psk/${toString cfg.presharedKeys}"; # one file per peer, pushed by mesh-psk (root:systemd-network 0640)
  psk = n: lib.optionalAttrs (cfg.presharedKeys != null) { PresharedKeyFile = "${pskDir}/${n}"; };
  gid = toString config.ids.gids.systemd-network; # static: also right on a card or an extra-files dir
  # Rosenpass: each host's own key pair in ${dir}/rosenpass (made on the host, secret root 0600), every host's public
  # key (524 KB) in cfg.rosenpassKeys as <host>.pk (mesh-rp collect). A pair runs it once both ends' public keys are in
  # the flake: the hub with every host, a trusted host with every host, never two untrusted ones (they can't reach
  # each other) or a phone (stock WireGuard app). Its packets go to the peer's relay address inside the mesh (wg0
  # while direct, else through the hub), so no new port faces the internet
  rpOn = cfg.rosenpass && cfg.presharedKeys != null;
  rpPort = 51823;
  # its messages, UDP length . type byte (msgs.rs): EmptyData, InitConf, InitHello, RespHello. Another version may change
  # them, and dropping good ones would quietly leave every pair on its static key: checked only for this one
  rpMessages = "{ 72 . 0x84, 184 . 0x83, 1100 . 0x81, 1140 . 0x82 }";
  rpKnown = pkgs.rosenpass.version == "0.2.3";
  rpDir = "${dir}/rosenpass";
  rpCred = "/run/credentials/mesh-rosenpass.service"; # LoadCredential: secret, public, psk_<peer> (snapshotted at start)
  # oneshots that only write under ${dir}
  oneshotSandbox = {
    ProtectSystem = "strict"; ReadWritePaths = [ "-${dir}" ]; ProtectHome = true; PrivateTmp = true; PrivateDevices = true; PrivateNetwork = true;
    ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true; ProtectClock = true;
    ProtectHostname = true; ProtectProc = "invisible"; RestrictAddressFamilies = [ "AF_UNIX" ]; RestrictNamespaces = true; RestrictRealtime = true;
    RestrictSUIDSGID = true; LockPersonality = true; MemoryDenyWriteExecute = true; NoNewPrivileges = true; SystemCallArchitectures = "native";
    SystemCallFilter = [ "@system-service" "@memlock" ]; SystemCallErrorNumber = "EPERM";
  };
  rpKey = n: let f = cfg.rosenpassKeys + "/${n}.pk"; in if cfg.rosenpassKeys != null && builtins.pathExists f then f else null;
  rpPeers = lib.optionalAttrs (rpOn && rpKey name != null)
    (lib.filterAttrs (n: p: rpKey n != null && (isHub || n == cfg.hub || me.trusted || p.trusted)) otherHosts);
  # who opens the exchange: hosts toward the hub, trusted hosts toward untrusted ones, the lower id of two trusted hosts.
  # Exactly one side of a pair: two exchanges at once leave each end with a different key, again at every rekey
  rpEndpoint = n: let p = peers.${n}; in
    if !isHub && (n == cfg.hub || (me.trusted && (!p.trusted || me.id < p.id))) then "${ip4 1 p}:${toString rpPort}" else null;
  wgKeyRe = "[A-Za-z0-9+/]{42}[AEIMQUYcgkosw048]="; # 32 bytes, canonical base64
  shared = vs: lib.attrNames (lib.filterAttrs (n: v: lib.any (m: m != n && vs.${m} == v) (lib.attrNames vs)) vs); # names whose value another has too
  # every WireGuard peer this host has, with its devices: mesh-rosenpass keeps each one's preshared key right
  wgPeers = lib.zipAttrs ([ (lib.mapAttrs (_: _: "wg0") otherHosts) (lib.mapAttrs (_: _: "wgr") sealPeers) ]
    ++ [ (if isHub then lib.mapAttrs (_: _: "wg1") others else { ${cfg.hub} = "wg1"; }) ]
    ++ [ (if isHub then lib.mapAttrs (_: _: "wgx") (lib.filterAttrs (n: p: p.trusted && !p.mobile) others)
          else lib.optionalAttrs me.trusted { ${cfg.hub} = "wgx"; }) ]);
  rpTable = pkgs.writeText "mesh-rosenpass-peers" (lib.concatStrings (lib.mapAttrsToList (n: ds: let ep = if rpPeers ? ${n} then rpEndpoint n else null; in
    "${n} ${keyed.${n}.pubkey} ${rpCred}/psk_${n} ${if rpPeers ? ${n} then "${rpKey n}" else "-"} ${if ep == null then "-" else ep} ${toString ds}\n") (lib.filterAttrs (n: _: keyed ? ${n}) wgPeers)));
  # the script adds the peers from rpTable: rosenpass exits on one it can't load
  rpConfig = (pkgs.formats.toml { }).generate "mesh-rosenpass.toml" {
    public_key = "${rpCred}/public";
    secret_key = "${rpCred}/secret";
    listen = [ "${ip4 1 me}:${toString rpPort}" ];
    verbosity = "Quiet";
  };
  # mesh-psk-bundle <seed file> <epoch> <own pubkey> < "peer pubkey" lines: "peer key" lines, each pair's preshared key
  # (same on both ends: keys sorted, C collation). Runs as root on a desktop: the seed never leaves it
  pskBundle = pkgs.writeShellScript "mesh-psk-bundle" ''
    set -eu
    export LC_ALL=C PATH=${pkgs.coreutils}/bin
    seed=$(head -n1 "$1")
    [ -n "$seed" ] || { echo "mesh-psk: empty seed $1" >&2; exit 1; }
    while read -r n pub; do
      { read -r a; read -r b; } < <(printf '%s\n' "$3" "$pub" | sort)
      printf '%s ' "$n"
      printf 'borealis-mesh-psk-%s\n%s\n%s\n%s\n' "$2" "$seed" "$a" "$b" | sha256sum | cut -c1-64 | tr a-f A-F | basenc --base16 -d | base64
    done
  '';
  # mesh-psk-install <epoch> <bundle file|-> [root]: as root on the target, from a bundle above. Writes
  # <root>${dir}/psk/<epoch>/<peer> (atomic), drops peers not in the bundle and epochs older than the previous one
  # (a rollback to the last generation still finds its keys), and a public checksum so mesh-psk push skips hosts that
  # are current. POSIX sh and core utilities only: mesh-psk push sends it inline (`sudo sh -c`), so a target needs
  # nothing installed first. Never restarts networkd: new peers' keys load with the deploy that adds them, a new epoch
  # with the reboot (mesh.md)
  pskInstall = pkgs.writeText "mesh-psk-install" ''
    set -eu
    umask 027
    e=$1; in=$2; d=''${3-}${dir}
    case $e in ""|0*|*[!0-9]*) echo "mesh-psk-install: bad epoch" >&2; exit 1 ;; esac
    [ "$in" = - ] && in=/dev/stdin
    [ -d "$d" ] || (umask 022; mkdir -p "''${d%/*}") # a fresh card or extra-files dir: plain parents
    install -d -m 0751 -g ${gid} "$d"
    install -d -m 0750 -g ${gid} "$d/psk" "$d/psk/$e"
    keep=" "; changed=; all=
    while read -r n k; do
      case $n in ""|-*|*[!a-z0-9-]*) echo "mesh-psk-install: bad peer name" >&2; exit 1 ;; esac
      case $k in *[!A-Za-z0-9+/=]*) echo "mesh-psk-install: bad key for $n" >&2; exit 1 ;; esac
      [ "''${#k}" = 44 ] || { echo "mesh-psk-install: bad key for $n" >&2; exit 1; }
      f=$d/psk/$e/$n
      if [ "$(cat "$f" 2>/dev/null || true)" != "$k" ]; then
        printf '%s\n' "$k" > "$f.new"; chgrp ${gid} "$f.new"; mv -f "$f.new" "$f"; changed="$changed $n"
      fi
      keep="$keep$n "; all="$all$n $k
    "
    done < "$in"
    [ "$in" = /dev/stdin ] || rm -f -- "$in" # the copy in the user's runtime dir
    for f in "$d/psk/$e"/*; do
      [ -e "$f" ] || continue
      case $keep in *" ''${f##*/} "*) ;; *) rm -f -- "$f"; changed="$changed -''${f##*/}" ;; esac
    done
    for o in "$d/psk"/*; do
      b=''${o##*/}
      case $b in ""|*[!0-9]*) continue ;; esac
      [ "$b" -ge $((e - 1)) ] || { rm -rf -- "$o" "$d/psk-$b.sum"; }
    done
    printf '%s' "$all" | sha256sum | cut -c1-64 > "$d/psk-$e.sum.new"; chmod 640 "$d/psk-$e.sum.new"; chgrp ${gid} "$d/psk-$e.sum.new"; mv -f "$d/psk-$e.sum.new" "$d/psk-$e.sum"
    echo "''${changed:- unchanged}"
  '';
  networkctl = "${config.systemd.package}/bin/networkctl";
  nft = "${pkgs.nftables}/bin/nft";
  exitDns = let d = config.services.resolved.settings.Resolve.DNS or [ ]; in if builtins.isList d then d else lib.splitString " " d;
  # exit client kill switch (wg-exit): idempotent load (declare, delete, define)
  killswitch = pkgs.writeText "mesh-exit-killswitch.nft" ''
    table inet mesh-exit-killswitch
    delete table inet mesh-exit-killswitch
    table inet mesh-exit-killswitch {
      chain output {
        type filter hook output priority filter; policy accept;
        oifname { "lo", "wgx", "wg0", "wg1", "wgr" } accept
        meta mark ${toString mark} accept
        udp sport 68 udp dport 67 accept
        udp sport 546 udp dport 547 accept
        ip daddr { 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 224.0.0.0/4, 255.255.255.255 } accept
        ip6 daddr { fe80::/10, ff00::/8 } accept
        reject
      }
    }
  '';
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  # sealed relay: a peer's wgr is reached at its relay address, so its packets are ordinary traffic inside wg1. Only pairs
  # that may talk at all, and none with the hub itself (its wg1 is already the whole way)
  sealPort = 51824;
  sealReady = cfg.sealRelay != "off";
  sealOn = cfg.sealRelay == "on";
  sealPeers = lib.optionalAttrs (sealReady && !isHub) (lib.filterAttrs (n: p: n != cfg.hub && (me.trusted || p.trusted)) otherHosts);
  mtu = n: if n == "wgr" then (if tunnelled then "1220" else "1360") else if n != "wg0" && tunnelled then "1280" else null; # wgr: 60 less than the wg1 around it
  netdev = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; } // lib.optionalAttrs (mtu n != null) { MTUBytes = mtu n; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  # hub behind a UDP tunnel (playit): 1280 fits inside any tunnel's wrapping, oversized packets stalled transfers
  tunnelled = hub.endpoint == null && hub.endpoints.mesh == null;
  addrs = net: p: subnet: [ "${ip4 net p}/${if subnet then "24" else "32"}" "${ip6 net p}/${if subnet then "64" else "128"}" ];
  # keepalive holds the NAT open for the relay; the exit only carries replies
  toHub = ep: keepalive: allowed: lib.optional (hub.pubkey != null && ep != null)
    ({ PublicKey = hub.pubkey; Endpoint = ep; AllowedIPs = allowed; } // psk cfg.hub // lib.optionalAttrs keepalive { PersistentKeepalive = 25; });
  fromHub = net: peers: lib.mapAttrsToList (n: p: { PublicKey = p.pubkey; AllowedIPs = addrs net p false; } // psk n) peers;
  link = n: extra: { matchConfig.Name = n; linkConfig.RequiredForOnline = "no"; } // extra;
  # the bare wg binary: wireguard-tools' wrapper pulls in iptables, iproute2, openresolv and procps (110 MiB)
  wgBin = pkgs.runCommand "wg-${pkgs.wireguard-tools.version}" { disallowedReferences = [ pkgs.wireguard-tools ]; } "install -Dm555 ${pkgs.wireguard-tools}/bin/.wg-wrapped $out/bin/wg";
  # wgautomesh, patched: each peer's relay address (10.77.1.N) routes over wg0 (table 77) while its link is up, so one
  # name per host works at home and away. No LAN broadcast and no port open outside the mesh: on every new default route
  # a host tells the others, over the relay, which network it is on (hash of the gateway's MAC) and its address there.
  # Two on the same one try a WireGuard handshake, which only the real peer can answer; one that left is moved to the
  # relay on both ends at once, and nothing is sent to a LAN address on another network. Links that worked are
  # remembered per network (persisted), so they come back with the hub down
  wgautomeshOverlay = _: prev: { wgautomesh = prev.wgautomesh.overrideAttrs (old: { patches = (old.patches or [ ]) ++ [ ./wgautomesh.patch ]; }); };
  set = xs: "{ ${lib.concatStringsSep ", " xs} }";
  # trusted sources over wg0 (pinned to their keys) and wg1 (only the hub could forge these)
  trusted4 = lib.concatLists (lib.mapAttrsToList (_: p: [ (ip4 0 p) (ip4 1 p) ]) trusted);
  trusted6 = lib.mapAttrsToList (_: p: ip6 1 p) trusted;
  # by interface for mesh-trust: on a host's wg1 only the hub's key vouches for a source, so the hub could forge any
  # trusted relay address there. What a phone (wg1 is all it has) and, until sealRelay is on, a host reach there: sshd,
  # whose key login is the second gate. On the hub each wg1 peer is pinned like wg0, so a phone keeps every port there
  trustedPhones = lib.filterAttrs (_: p: p.mobile) trusted;
  trustedHosts = lib.filterAttrs (_: p: !p.mobile) trusted;
  sshPorts = lib.optionals config.services.openssh.enable config.services.openssh.ports;
  # trusted peers with a port list get those (and ping, Rosenpass) instead of every port
  free = lib.filterAttrs (_: p: p.ports == null) trusted;
  limited = lib.filterAttrs (_: p: p.ports != null) trusted;
  free4 = lib.concatLists (lib.mapAttrsToList (_: p: [ (ip4 0 p) (ip4 1 p) ]) free);
  free6 = lib.mapAttrsToList (_: p: ip6 1 p) free;
  limitedRules = sel: iif: v6: lib.concatStrings (lib.mapAttrsToList (_: p: ''
    ${iif} ip saddr { ${ip4 0 p}, ${ip4 1 p} } tcp dport ${tcpSet p.ports} accept
    ${iif} ip saddr { ${ip4 0 p}, ${ip4 1 p} } icmp type echo-request accept
    ${lib.optionalString (rpOn && !p.mobile) "${iif} ip saddr { ${ip4 0 p}, ${ip4 1 p} } udp dport ${toString rpPort} accept"}
    ${lib.optionalString v6 "${iif} ip6 saddr ${ip6 1 p} tcp dport ${tcpSet p.ports} accept"}
  '') sel);
  phones = lib.filterAttrs (_: p: p.mobile) keyed;
  pinned = if isHub then "iifname { \"wg0\", \"wg1\" }" else "iifname { \"wg0\", \"wgr\" }"; # interfaces where WireGuard ties an address to its host's key
  gossipPort = toString config.services.wgautomesh.settings.gossip_port;
  # each gossip message costs a few forks under wgautomesh's one lock. On the hub, which passes on every relayed one (the
  # handheld's kernel has no nft limit)
  gossipRate = lib.optionalString isHub ''iifname { "wg0", "wg1" } udp dport ${gossipPort} update @gossip-rate { ip saddr limit rate over 10/second burst 60 packets } drop'';
  relayRules = sel: ports: let ps = lib.optionalString (ports != null) " tcp dport ${tcpSet ports}"; in lib.optionalString (sel != { }) ''
    iifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) sel)}${ps} accept
    iifname "wg1" ip6 saddr ${set (lib.mapAttrsToList (_: ip6 1) sel)}${ps} accept
  '';
  tcpSet = ports: set (map toString ports);
  moshPorts = { from = 60001; to = 60100; }; # mosh-server takes the first free one from 60001
  # server only: the mosh client is a perl script (banned on headless). Copied on x86_64, no emulation (as xfs-slim)
  moshServer = let native = if pkgs.stdenv.buildPlatform.system == "x86_64-linux" then pkgs else borealis.nixpkgs.legacyPackages.x86_64-linux; in
    native.runCommand "mosh-server-${pkgs.mosh.version}" { disallowedReferences = [ pkgs.mosh ]; } "install -Dm555 -t $out/bin ${pkgs.mosh}/bin/mosh-server";
in {
  options.borealis.mesh = with lib; {
    hub = mkOption { type = types.str; }; # peer reachable from anywhere (public address or UDP tunnel): relay, exit node
    moshServer = mkOption { type = types.bool; default = false; }; # mosh-server, its UDP ports open to trusted peers without a port list (on wg0 and wgr they reach every port anyway)
    phoneDns = mkOption { type = types.listOf types.str; default = [ ]; }; # mesh-phone's DNS line: resolvers, then search domains (all the phone's DNS while the tunnel is up)
    externalInterface = mkOption { type = types.nullOr types.str; default = null; }; # hub's uplink for exit NAT
    keysFile = mkOption { type = types.nullOr types.path; default = null; }; # { host = pubkey; } written by mesh-enroll: set ./mesh-keys.json at the flake root
    # null: off. A number (the epoch) turns them on: `mesh-psk push` the keys first, then every host at once with boot +
    # reboot (a pair with a key on one end only can't handshake). Bump it to rotate every pair's key (mesh.md)
    presharedKeys = mkOption { type = types.nullOr types.ints.positive; default = null; };
    # Rosenpass on top of the preshared keys (needs them): a fresh post-quantum key per pair every two minutes, the
    # static key as the fallback (mesh.md). Hosts make their own key pair on the first deploy with this on
    rosenpass = mkOption { type = types.bool; default = false; };
    # strict: a pair without a fresh post-quantum key gets a random preshared key only one end knows on wgr (the sealed
    # relay goes down) instead of the static fallback, so traffic crossing the internet and the hub never runs on the
    # static key alone. wg0, wg1 and wgx keep the static fallback: the exchange that brings the key back crosses them, and
    # cutting them could leave a host unreachable (mesh-rosenpass.sh, apply). Needs sealRelay = "on".
    # What it costs: a pair reached only over the relay (away from home, a VPS) is down while Rosenpass can't exchange,
    # a broken Rosenpass included; on a LAN wg0 carries on. Tested Dec 26 with a laptop's exchanges blocked for 6 min:
    # reachable over wg0 the whole time, the relay sealed again within seconds after. (The first try lost the laptop:
    # wgautomesh had announced port 0, so it had no direct link and everything ran over the cut wgr; fixed in the patch)
    rosenpassStrict = mkOption { type = types.bool; default = false; };
    rosenpassKeys = mkOption { type = types.nullOr types.path; default = null; }; # <host>.pk files written by mesh-rp collect: set ./rosenpass-keys at the flake root
    # wgr. Two deploys, each on every host: "ready" makes it and accepts it but still sends plainly, so hosts can go in any
    # order. Then "on", trusted hosts first: sends sealed, and takes nothing else from a host on wg1 (mesh.md)
    sealRelay = mkOption { type = types.enum [ "off" "ready" "on" ]; default = "off"; };
    peers = mkOption {
      type = types.attrsOf (types.submodule ({ config, ... }: {
        options = {
          id = mkOption { type = types.ints.between 1 254; }; # 10.77.{0,1,2}.id, fd77:{1,2}::id
          pubkey = mkOption { type = types.nullOr types.str; default = null; }; # null until the host generated its key
          endpoint = mkOption { type = types.nullOr types.str; default = null; }; # hub only: public host or ip ([v6])
          mobile = mkOption { type = types.bool; default = false; }; # phone: stock wireguard app, hub only
          # may open connections to other peers. Untrusted peers (servers, the hub) only answer, gossip, and reach openPorts
          trusted = mkOption { type = types.bool; default = false; };
          ports = mkOption { type = types.nullOr (types.listOf types.port); default = null; }; # a trusted peer's TCP ports on the others; null: every port they open on the mesh
          roams = mkOption { type = types.bool; default = false; }; # moves between networks: untrusted hosts, the hub too, aren't told which one it is on unless they share it
          lan = mkOption { type = types.bool; default = true; }; # false: never on a home network (a VPS), so nobody tells it which one they are on
          openPorts = mkOption { type = types.listOf types.port; default = [ ]; }; # TCP any peer may open on this host
          # hub only: "host:port" per interface, default endpoint + listen port. Behind a UDP tunnel set hub and
          # exit to it and leave mesh null (wg0 would gossip the tunnel's local address)
          endpoints = genAttrs [ "mesh" "hub" "exit" ] (n: mkOption { type = types.nullOr types.str; default = null; });
        };
        config.endpoints = mkIf (config.endpoint != null) (mapAttrs (_: p: mkDefault "${config.endpoint}:${toString p}") port);
      }));
    };
  };

  config = lib.mkMerge [ (lib.mkIf (config.borealis.buildHost != null) {
    # every host substitutes from the build host's harmonia, untrusted servers too
    borealis.mesh.peers.${config.borealis.buildHost}.openPorts = [ 5000 ];
  }) {
    assertions = [
      { assertion = cfg.peers ? ${name} && !me.mobile; message = "borealis.mesh.peers.${name} missing or mobile"; }
      { assertion = hub.pubkey != null -> hub.endpoints.hub != null; message = "borealis.mesh.peers.${cfg.hub}: endpoint or endpoints.hub unset"; } # keyless hub: nobody peers with it yet
      { assertion = isHub -> cfg.externalInterface != null; message = "borealis.mesh.externalInterface unset on the hub"; }
      { assertion = cfg.rosenpass -> cfg.presharedKeys != null; message = "borealis.mesh.rosenpass needs presharedKeys: it mixes them in and falls back to them"; }
      { assertion = cfg.rosenpassStrict -> (cfg.rosenpass && cfg.sealRelay == "on"); message = "borealis.mesh.rosenpassStrict needs rosenpass and sealRelay = \"on\": it cuts only the sealed relay (wgr)"; }
      (let bad = lib.attrNames (lib.filterAttrs (_: p: builtins.match wgKeyRe p.pubkey == null) keyed); in
        { assertion = bad == [ ]; message = "borealis.mesh: not a WireGuard public key: ${toString bad}"; })
      (let dup = shared (lib.mapAttrs (_: p: p.pubkey) keyed); in
        { assertion = dup == [ ]; message = "borealis.mesh: same WireGuard public key on ${toString dup}: one of them posed as the other"; })
      (let dup = shared (lib.mapAttrs (n: _: builtins.hashFile "sha256" (rpKey n)) (lib.filterAttrs (n: _: rpOn && rpKey n != null) hosts)); in
        { assertion = dup == [ ]; message = "borealis.mesh.rosenpassKeys: same key for ${toString dup}: one of them posed as the other"; })
    ];

    warnings = lib.optional (rpOn && !rpKnown) "borealis.mesh: rosenpass ${pkgs.rosenpass.version}: check rpMessages (apps/mesh.nix) against its msgs.rs, the filter for malformed packets is partly off until then";

    systemd.services.wireguard-key = {
      wantedBy = [ "multi-user.target" ];
      # after networkd, not before: ordering it first deadlocked the reload. networkd skips keyless netdevs until then
      after = [ "systemd-networkd.service" ];
      unitConfig.RequiresMountsFor = [ dir ];
      unitConfig.ConditionPathExists = "!${key}";
      path = [ wgBin ];
      serviceConfig = oneshotSandbox // {
        Type = "oneshot";
        CapabilityBoundingSet = [ "CAP_CHOWN" ]; # chgrp systemd-network
        ExecStartPost = "+-${networkctl} reload"; # unsandboxed (D-Bus). First switch: networkd already skipped the keyless netdevs
      };
      script = ''
        umask 027
        mkdir -p ${dir}
        chgrp systemd-network ${dir} # networkd reads the key as systemd-network
        wg genkey > ${key}.new
        wg pubkey < ${key}.new > ${key}.pub
        chmod 751 ${dir}; chmod 644 ${key}.pub # public: mesh-enroll reads it and checks for the gossip file without sudo
        chgrp systemd-network ${key}.new
        mv ${key}.new ${key}
      '';
    };
    environment.persistence."/persist".directories = [
      { directory = dir; group = "systemd-network"; mode = "0751"; }
      # wgautomesh's known LAN links, written only when one changes; DynamicUser refuses a /var/lib/private that isn't 0700
      { directory = "/var/lib/private/wgautomesh"; mode = "0700"; defaultPerms = { user = "root"; group = "root"; mode = "0700"; }; }
    ];
    # a client that is gone for good never tells mosh-server, which then kept its port and shell forever: a week
    environment.variables = lib.mkIf cfg.moshServer { MOSH_SERVER_NETWORK_TMOUT = "604800"; };
    environment.systemPackages = [ wgBin ] ++ lib.optional cfg.moshServer moshServer; # `sudo wg show`, the runbooks' `wg set`

    # preshared keys: ${pskDir}/<peer>, pushed by mesh-psk from a desktop (no unit here makes them: a host never sees
    # the seed). networkd reads them with the private key; this bind mount (impermanence) has to be up first. A peer
    # whose file is missing is left out of its netdev: fails closed
    systemd.services.systemd-networkd = lib.mkIf (cfg.presharedKeys != null) rec {
      wants = [ "var-lib-wireguard.mount" ];
      after = wants;
    };
    systemd.tmpfiles.rules = [ "z ${dir} 0751 - systemd-network -" "z ${key}.pub 0644 - - -" ]; # hosts keyed before 0751

    # Rosenpass key pair, made once on the host (McEliece key generation: seconds on a Pi). public 0644: mesh-rp collect
    # reads it without sudo
    systemd.services.mesh-rosenpass-key = lib.mkIf rpOn {
      wantedBy = [ "multi-user.target" ];
      before = [ "mesh-rosenpass.service" ];
      unitConfig.RequiresMountsFor = [ dir ];
      unitConfig.ConditionPathExists = "!${rpDir}/secret";
      serviceConfig = oneshotSandbox // { Type = "oneshot"; CapabilityBoundingSet = [ "" ]; };
      script = ''
        umask 077
        mkdir -p ${rpDir}
        rm -f ${rpDir}/secret.new ${rpDir}/public.new
        ${pkgs.rosenpass}/bin/rosenpass gen-keys -s ${rpDir}/secret.new -p ${rpDir}/public.new
        chmod 755 ${rpDir}; chmod 644 ${rpDir}/public.new
        mv -f ${rpDir}/public.new ${rpDir}/public
        mv -f ${rpDir}/secret.new ${rpDir}/secret # last: the condition above
      '';
    };
    # rosenpass plus apps/mesh-rosenpass.sh, which sets every mesh peer's preshared key: the pair's Rosenpass key while
    # one is fresh (3 min by the boot clock), the static key otherwise. Runs only with someone to exchange with
    systemd.services.mesh-rosenpass = lib.mkIf (rpPeers != { }) rec {
      description = "Rosenpass: post-quantum preshared keys for the mesh";
      wantedBy = [ "multi-user.target" "systemd-networkd.service" ];
      partOf = [ "systemd-networkd.service" ]; # its start puts the static keys back on every device
      wants = [ "mesh-rosenpass-key.service" "sys-subsystem-net-devices-wg1.device" ]; # wg1: its address is what rosenpass listens on (a restart every 5 s until then costs a Pi seconds of CPU at boot)
      after = wants ++ [ "systemd-networkd.service" ];
      unitConfig.RequiresMountsFor = [ dir ];
      unitConfig.ConditionPathExists = "${rpDir}/secret";
      stopIfChanged = false; # a deploy restarts it (stop + start would drop the runtime directory)
      path = [ pkgs.rosenpass wgBin pkgs.coreutils pkgs.iproute2 pkgs.util-linux ]; # ip monitor: link events; util-linux: setpriv drops rosenpass's capabilities
      serviceConfig = {
        ExecStart = "${pkgs.writeShellScript "mesh-rosenpass" (builtins.readFile ./mesh-rosenpass.sh)} ${rpConfig} ${rpTable} /run/mesh-rosenpass 180 ${if cfg.rosenpassStrict then "1" else "0"}";
        Restart = "always";
        RestartSec = 5; # also covers wg1 up but without its address yet
        DynamicUser = true;
        RuntimeDirectory = "mesh-rosenpass";
        RuntimeDirectoryMode = "0700";
        RuntimeDirectoryPreserve = "restart"; # .since: a restart loop still falls back to the static key
        LoadCredential = [ "secret:${rpDir}/secret" "public:${rpDir}/public" "psk:${pskDir}" ]; # static keys as psk_<peer>: no systemd-network group
        NoNewPrivileges = true;
        IPAddressDeny = "any";
        IPAddressAllow = [ "10.77.1.0/24" ]; # exchanges run over relay addresses only
        AmbientCapabilities = [ "CAP_NET_ADMIN" ]; # wg set in the loop only: rosenpass itself runs under setpriv with none
        CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectProc = "invisible"; # not ProcSubset=pid: the stale deadline reads /proc/uptime
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_NETLINK" "AF_UNIX" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" "@memlock" ]; # libsodium locks its secrets in memory
        SystemCallErrorNumber = "EPERM";
        UMask = "0077";
      };
    };

    # Rosenpass's own clock stands still in a suspend: after one the next exchange came up to 2 min later, and until then every
    # sealed relay link was down with rosenpassStrict. Started again it exchanges at once
    powerManagement.resumeCommands = lib.mkIf (rpPeers != { }) "${config.systemd.package}/bin/systemctl --no-block try-restart mesh-rosenpass.service || true";

    systemd.network = {
      netdevs = {
        "50-wg0" = netdev "wg0" { ListenPort = port.mesh; } // {
          # AllowedIPs here, not from wgautomesh: it skips peers with a fresh handshake, so ones lost on a networkd restart never came back
          wireguardPeers = lib.mapAttrsToList (n: p: { PublicKey = p.pubkey; AllowedIPs = [ "${ip4 0 p}/32" "${ip4 1 p}/32" ]; } // psk n) otherHosts;
        };
        "50-wg1" = netdev "wg1" ({ RouteTable = "off"; } // lib.optionalAttrs isHub { ListenPort = port.hub; }) // {
          wireguardPeers = if isHub then fromHub 1 others else toHub hub.endpoints.hub true [ "10.77.1.0/24" "fd77:1::/64" ]; # relayed sources only: the hub cannot pose as a wg0 address
        };
        "50-wgr" = lib.mkIf (sealPeers != { }) (netdev "wgr" { ListenPort = sealPort; } // {
          wireguardPeers = lib.mapAttrsToList (n: p: { PublicKey = p.pubkey; Endpoint = "${ip4 1 p}:${toString sealPort}"; AllowedIPs = [ "${ip4 1 p}/32" ]; } // psk n) sealPeers;
        });
        "50-wgx" = netdev "wgx" (if isHub then { ListenPort = port.exit; } else { RouteTable = mark; }) // {
          wireguardPeers = if isHub then fromHub 2 (lib.filterAttrs (n: _: n != name) (lib.filterAttrs (_: p: !p.mobile) trusted)) else lib.optionals me.trusted (toHub hub.endpoints.exit false [ "0.0.0.0/0" "::/0" ]); # trusted only: a hacked server never egresses as your home IP
        };
      };
      networks = {
        "50-wg0" = link "wg0" { address = [ "${ip4 0 me}/24" ]; routingPolicyRules = [{ Table = 77; IncomingInterface = "lo"; Priority = 30000; }]; }; # wgautomesh's direct routes, local traffic only
        "50-wg1" = link "wg1" { address = addrs 1 me true; };
        "50-wgr" = lib.mkIf (sealPeers != { }) (link "wgr" ({
          address = [ "${ip4 1 me}/32" ]; # the same one as on wg1: open connections survive a move between links
          networkConfig.LinkLocalAddressing = "no";
        } // lib.optionalAttrs sealOn {
          # after table 77 (direct links). The way back to plain wg1 is shut when wgr is gone
          routes = lib.concatLists (lib.mapAttrsToList (_: p: [
            { Destination = "${ip4 1 p}/32"; Table = 78; }
            { Destination = "${ip4 1 p}/32"; Table = 78; Type = "unreachable"; Metric = 4096; }
          ]) sealPeers);
          routingPolicyRules = [
            { FirewallMark = mark; Table = "main"; IncomingInterface = "lo"; Priority = 30001; } # the tunnels' own packets
            # Rosenpass seals itself, and sets the key this tunnel needs: inside it a pair with two different keys would stay cut
            { IPProtocol = "udp"; DestinationPort = rpPort; Table = "main"; IncomingInterface = "lo"; Priority = 30001; }
            { Table = 78; IncomingInterface = "lo"; Priority = 30002; }
          ];
        }));
        "50-wgx" = link "wgx" (if isHub then {
          address = addrs 2 me true;
        } else {
          address = addrs 2 me false;
          # DNS through the exit while it's up: the global servers, as this link's catch-all
          networkConfig = { DNS = exitDns; Domains = "~."; DNSDefaultRoute = true; };
          linkConfig = { RequiredForOnline = "no"; ActivationPolicy = "manual"; };
          routingPolicyRules = [ # wg-quick's: main table except its default route, then everything else (minus wireguard's own udp) via wgx
            { Table = "main"; SuppressPrefixLength = 0; Family = "both"; Priority = 31000; }
            { FirewallMark = mark; InvertRule = true; Table = mark; Family = "both"; Priority = 31001; }
          ];
        });
      };
    };

    # exit node toggle for the user (flurry's VPN button): the unit holds wgx up while it runs
    systemd.services.wg-exit = lib.mkIf (!isHub && me.trusted) {
      description = "All traffic through the mesh hub";
      # kill switch: while active only the tunnels, wireguard's own udp, DHCP and LAN addresses leave; it follows nftables reloads
      after = [ "systemd-networkd.service" "nftables.service" ];
      partOf = [ "nftables.service" ];
      unitConfig.ReloadPropagatedFrom = [ "nftables.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStartPre = "${nft} -f ${killswitch}"; # first: nothing leaks while wgx comes up
        ExecStart = "${networkctl} up wgx";
        ExecReload = "${nft} -f ${killswitch}"; # nftables reloads may flush the ruleset
        ExecStop = "${networkctl} down wgx";
        ExecStopPost = "-${nft} delete table inet mesh-exit-killswitch";
        # sandbox: D-Bus to networkd, netlink for nft
        ProtectSystem = "strict"; ProtectHome = true; PrivateTmp = true; PrivateDevices = true; ProtectKernelTunables = true;
        ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true; ProtectClock = true; ProtectHostname = true;
        ProtectProc = "invisible"; RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" ]; RestrictNamespaces = true; RestrictRealtime = true;
        RestrictSUIDSGID = true; LockPersonality = true; MemoryDenyWriteExecute = true; NoNewPrivileges = true; SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ]; SystemCallErrorNumber = "EPERM"; CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
      };
    };
    security.polkit.extraConfig = lib.mkIf (!isHub && me.trusted && config.security.polkit.enable) ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" && action.lookup("unit") == "wg-exit.service" &&
            ["start", "stop"].includes(action.lookup("verb")) &&
            subject.user == "${config.borealis.user}" && subject.local && subject.active) { // over ssh: with the password
          return polkit.Result.YES;
        }
      });
    '';

    # exit users only: wireguard's unmarked replies fail a strict check through wgx
    networking.firewall.checkReversePath = lib.mkIf (!isHub && me.trusted) "loose";
    # WireGuard already pins wg0 sources to their keys, and relay addresses arrive there while a direct link is up
    networking.firewall.extraReversePathFilterRules = ''iifname { "wg0", "wgr" } accept'';

    nixpkgs.overlays = [ wgautomeshOverlay ];
    services.wgautomesh = {
      enable = true;
      logLevel = "warn"; # info logs every endpoint attempt
      # the secret comes in as a credential instead
      enableGossipEncryption = false;
      openFirewall = false; # gossip runs inside the mesh only
      settings = {
        interface = "wg0";
        gossip_secret_file = "/run/credentials/wgautomesh.service/gossip_secret";
        lan_discovery = false; # upstream's broadcasts; the patch asks over the relay
        hub = lib.mkIf (!isHub) (ip4 1 hub); # patched in, like relay_octet
        # patched in: untrusted hosts are neither believed nor told where other hosts are, and one that roams doesn't tell
        # them which network it is on
        untrusted = lib.mapAttrsToList (_: p: p.pubkey) (lib.filterAttrs (_: p: !p.trusted) otherHosts);
        inherit (me) roams;
        relay_octet = 1; # patched in (above): 10.77.0.N -> relay 10.77.1.N, routed direct while connected
        peers = lib.mapAttrsToList (n: p: {
          inherit (p) pubkey;
          address = ip4 0 p;
          endpoint = if n == cfg.hub then hub.endpoints.mesh else null;
        }) hosts;
      };
    };
    systemd.services.wgautomesh = rec { # runs while wg0 exists
      wantedBy = [ "sys-subsystem-net-devices-wg0.device" ];
      bindsTo = wantedBy;
      after = wantedBy;
      path = lib.mkForce [ wgBin pkgs.iproute2 ];
      # parses gossip from every peer with CAP_NET_ADMIN
      serviceConfig = {
        LoadCredential = [ "gossip_secret:${dir}/gossip" ];
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectProc = "invisible";
        # not ProcSubset=pid: it hides /proc/self/net/{route,arp}, which tell which network this is
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        ProtectHostname = true;
        RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_NETLINK" "AF_UNIX" ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        SystemCallArchitectures = "native";
        SystemCallFilter = [ "@system-service" ];
        SystemCallErrorNumber = "EPERM"; # a call outside the filter fails instead of killing it into a restart loop
        UMask = "0077";
      };
      unitConfig.ConditionPathExists = "${dir}/gossip"; # no secret yet (bootstrap): skip instead of a restart loop every 30s; restart wgautomesh once it exists
    };

    networking.nat = lib.mkIf isHub {
      enable = true;
      enableIPv6 = true;
      externalInterface = cfg.externalInterface;
      internalInterfaces = [ "wgx" ]; # exit only: wg1 relays inside the mesh, never out
    };
    # forwarding is on for the NAT, so only relay and exit traffic may be forwarded
    networking.firewall.filterForward = isHub;
    networking.firewall.extraForwardRules = lib.mkIf isHub (lib.concatStringsSep "\n" ([
      # exit: never into the hub's LAN, loopback, CGNAT, link-local or cloud metadata
      ''iifname "wgx" ip daddr { 0.0.0.0/8, 10.0.0.0/8, 100.64.0.0/10, 127.0.0.0/8, 169.254.0.0/16, 172.16.0.0/12, 192.0.0.0/24, 192.168.0.0/16, 198.18.0.0/15, 224.0.0.0/3 } drop''
      ''iifname "wgx" ip6 daddr { ::/127, ::ffff:0:0/96, 100::/64, fc00::/7, fe80::/10, ff00::/8 } drop''
      ''iifname "wgx" meta nfproto ipv6 rt ip6 nexthop != fe80::/10 drop'' # nor to a public IPv6 address in that LAN: those are on-link, the internet goes through the router's link-local address
      ''iifname "wgx" oifname "${cfg.externalInterface}" accept'' # exit: out to the internet only, never into the mesh
      ''iifname "wg1" oifname "wg1" ip daddr ${set (lib.mapAttrsToList (_: ip4 1) trustedHosts)} udp dport ${gossipPort} accept'' # same network? (encrypted with the gossip secret). Untrusted hosts only with trusted ones
      ''iifname "wg1" oifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) trustedHosts)} udp dport ${gossipPort} accept''
    ] ++ lib.optionals (sealReady && trustedHosts != { }) [
      ''iifname "wg1" oifname "wg1" ip daddr ${set (lib.mapAttrsToList (_: ip4 1) trustedHosts)} udp dport ${toString sealPort} accept''
      ''iifname "wg1" oifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) trustedHosts)} udp dport ${toString sealPort} accept''
    ] ++ lib.optionals (free != { }) [
      ''iifname "wg1" oifname "wg1" ip saddr ${set free4} accept''
      ''iifname "wg1" oifname "wg1" ip6 saddr ${set free6} accept''
    ] ++ [ (limitedRules limited "iifname \"wg1\" oifname \"wg1\"" true) ] ++ lib.concatLists (lib.mapAttrsToList (_: p: lib.optionals (p.openPorts != [ ]) [
      ''iifname "wg1" oifname "wg1" ip daddr ${ip4 1 p} tcp dport ${tcpSet p.openPorts} accept''
      ''iifname "wg1" oifname "wg1" ip6 daddr ${ip6 1 p} tcp dport ${tcpSet p.openPorts} accept''
    ]) hosts)));
    # new connections over the mesh only from trusted peers, bar gossip and openPorts. Its own table runs before the
    # NixOS firewall, so ports opened on borealis.meshInterfaces stay trusted-only
    networking.nftables.tables.mesh-trust = {
      family = "inet";
      content = ''
        chain rosenpass { # before any accept, conntrack's too: a replayed flow is established
          udp sport 0 drop # can't be answered
          ${lib.optionalString rpKnown "udp length < 72 drop\nudp length . @th,64,8 != ${rpMessages} drop"} # an empty one has no byte to compare: never matches
          ${lib.optionalString (isHub && rpPeers != { }) (lib.concatMapStrings (p: ''ip saddr ${ip4 1 p} limit rate 5/second burst 20 packets accept
          '') (lib.attrValues rpPeers) + "drop # each packet costs the Pi ~10 ms: only Rosenpass peers, a handshake is 2 packets every 2 min")}
        }
        ${lib.optionalString (sealPeers != { } && sealOn) ''
          chain relayed { # wg1: the hub could write any of this, so a host's packets come sealed (wgr). Itself and phones: the rules below
            ip saddr ${set (lib.mapAttrsToList (_: ip4 1) sealPeers)} udp dport ${toString sealPort} accept
            ip saddr { ${ip4 1 hub}${lib.concatMapStrings (p: ", ${ip4 1 p}") (lib.attrValues phones)} } return
            ${lib.optionalString (phones != { }) "ip6 saddr ${set (lib.mapAttrsToList (_: ip6 1) phones)} return"}
            ${lib.optionalString rpOn "udp dport ${toString rpPort} return"}
            ${lib.optionalString (sshPorts != [ ]) "ct state established tcp dport ${tcpSet sshPorts} accept\nct state established tcp sport ${tcpSet sshPorts} accept"} # a host that isn't "on" yet. ssh seals itself
            ${lib.optionalString (me.openPorts != [ ]) "tcp dport ${tcpSet me.openPorts} accept"}
            drop
          }
        ''}
        ${lib.optionalString isHub "set gossip-rate { type ipv4_addr; flags dynamic; timeout 1m; }"}
        chain input {
          type filter hook input priority filter - 1; policy accept;
          ${gossipRate}
          iifname "wgx" ct state new drop # exit clients never reach hub-local services, nor the hub a client's open ports
          iifname != { "lo", "wg0", "wg1", "wgr", "wgx" } ip saddr 10.77.0.0/16 drop # mesh sources only from the tunnels (rogue LAN/DHCP/RA)
          iifname != { "lo", "wg0", "wg1", "wgr", "wgx" } ip6 saddr fd77::/16 drop
          ${lib.optionalString rpOn "udp dport ${toString rpPort} jump rosenpass"}
          iifname != { "wg0", "wg1", "wgr" } accept
          ${lib.optionalString (sealPeers != { }) (if sealOn then "iifname \"wg1\" jump relayed" else "iifname \"wg1\" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) sealPeers)} udp dport ${toString sealPort} accept")}
          ct state != new accept
          iifname { "wg0", "wg1", "wgr" } ${lib.optionalString (!isHub && !me.trusted) "ip saddr ${set (trusted4 ++ [ (ip4 0 hub) (ip4 1 hub) ])} "}udp dport ${gossipPort} accept
          ${lib.optionalString (me.openPorts != [ ]) "tcp dport ${tcpSet me.openPorts} accept"}
          ${lib.optionalString (free != { }) "${pinned} ip saddr ${set free4} accept"}
          ${limitedRules (if isHub then limited else lib.filterAttrs (_: p: !p.mobile) limited) pinned isHub}
          ${lib.optionalString (free != { } && isHub) "iifname \"wg1\" ip6 saddr ${set free6} accept"}
          ${lib.optionalString (!isHub) (lib.optionalString (sshPorts != [ ]) (relayRules (lib.filterAttrs (_: p: p.ports == null) trustedPhones) sshPorts) + limitedRules (lib.filterAttrs (_: p: p.mobile) limited) "iifname \"wg1\"" true + lib.optionalString (sshPorts != [ ] && !sealOn) (relayRules trustedHosts sshPorts))}
          ${lib.optionalString (cfg.moshServer && !isHub && free != { }) ''iifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) free)} udp dport ${toString moshPorts.from}-${toString moshPorts.to} accept''}
          ${lib.optionalString (rpOn && !isHub && trustedHosts != { }) ''iifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) trustedHosts)} udp dport ${toString rpPort} accept''}
          drop
        }
        chain output { # a rogue DHCP/RA route must not capture mesh destinations onto the LAN
          type filter hook output priority filter - 1; policy accept;
          oifname != { "lo", "wg0", "wg1", "wgr", "wgx" } ip daddr 10.77.0.0/16 drop
          oifname != { "lo", "wg0", "wg1", "wgr", "wgx" } ip6 daddr fd77::/16 drop
          ${lib.optionalString (!isHub) (lib.concatMapStrings (p: "ip daddr ${ip4 1 p} udp dport ${gossipPort} drop # lan = false: nor over a direct link, past the hub's rule below\n") (lib.filter (p: !p.lan) (lib.attrValues otherHosts)))}
        }
        ${lib.optionalString isHub ''
          chain forward { # the NixOS chain accepts ICMPv6 from anywhere to anywhere: only mesh relay and exit traffic crosses the hub
            type filter hook forward priority filter - 1; policy accept;
            ${gossipRate}
            ${lib.concatMapStrings (p: ''ip daddr ${ip4 1 p} udp dport ${gossipPort} drop
            ip saddr ${ip4 1 p} udp dport ${gossipPort} drop
            '') (lib.filter (p: !p.lan) (lib.attrValues hosts))}
            oifname { "wg0", "wg1" } iifname != "wg1" drop
            iifname "wg1" oifname != "wg1" drop
            iifname != { "wg1", "wgx" } ct state new drop
          }
        ''}
      '';
    };
    # tunnelled hub: playit delivers wg1/wgx on loopback, so those ports stay shut on its LAN
    networking.firewall.allowedUDPPorts = [ port.mesh ] ++ lib.optionals (isHub && !tunnelled) [ port.hub port.exit ];

    # <host> = its relay address
    networking.hosts = lib.zipAttrs (lib.mapAttrsToList (n: p: { ${ip4 1 p} = n; }) others);

    borealis.meshInterfaces = [ "wg0" "wg1" "wgr" ];
    services.openssh = {
      openFirewall = false;
      # second gate behind the mesh-trust table (whole ranges until any key exists)
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") (if trusted != { } then trusted4 ++ trusted6 else [ "10.77.0.0/23" "fd77:1::/64" ]);
    };
    networking.firewall.interfaces = lib.genAttrs [ "wg0" "wg1" "wgr" ] (i: {
      allowedTCPPorts = lib.mkIf config.services.openssh.enable config.services.openssh.ports;
      allowedUDPPortRanges = lib.optional cfg.moshServer moshPorts; # mesh-trust: trusted peers only
      allowedUDPPorts = [ config.services.wgautomesh.settings.gossip_port ] # gossip runs over the mesh
        ++ lib.optional (i == "wg1" && sealPeers != { }) sealPort
        ++ lib.optional rpOn rpPort; # Rosenpass, inside the mesh only; mesh-trust decides who may open an exchange
    });
  }
  # mesh-enroll [host...]: copy the gossip secret where missing, record public keys, redeploy if any changed
  (lib.mkIf (config.services.greetd.enable || name == config.borealis.buildHost) (let # where the flake is checked out
    jq = "${pkgs.jq}/bin/jq";
    keys = "${config.borealis.flake}/mesh-keys.json";
    bh = config.borealis.buildHost;
    remote = bh != null && bh != name;
    sshBh = "ssh ${config.borealis.user}@${bh}";
    pull = if remote then "${sshBh} \"cat ${keys} 2>/dev/null; or echo '{}'\" > $kf" else "begin; cat ${keys} 2>/dev/null; or echo '{}'; end > $kf";
    # the gossip secret is made once, for an empty mesh: a host without it in a keyed mesh would split it in two
    gossip = "sudo test -e ${dir}/gossip; or begin; test (${jq} length $kf) = 0; or begin; echo 'no gossip secret on ${name} but the mesh has keys: run mesh-enroll ${name} from a host that has it' >&2; return 1; end; sudo sh -c 'umask 077; head -c32 /dev/urandom | base64 > ${dir}/gossip'; end; or return";
    push = if remote then "${sshBh} \"cat > ${keys}.new; and mv ${keys}.new ${keys}; and git -C ${config.borealis.flake} add -N mesh-keys.json\" < $kf${commitNote}" else "install -m 644 $kf ${keys}; and git -C ${config.borealis.flake} add -N mesh-keys.json${commitNote}";
    commitNote = "; and echo \"mesh-keys.json changed in ${toString bh}:${config.borealis.flake}: commit it there (sys-sync skips a dirty build host tree)\" >&2";
    hostNames = toString (lib.attrNames (lib.filterAttrs (_: p: !p.mobile) cfg.peers));
    mobileNames = toString (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers));
    install = "sudo sh -c 'install -m 600 -o root -g root \\\"\\$1\\\" ${dir}/gossip && rm \\\"\\$1\\\"; systemctl restart wgautomesh 2>/dev/null; true' sh \\\"\\$XDG_RUNTIME_DIR/mesh-gossip\\\"";
    user = config.borealis.user;
    pskOn = cfg.presharedKeys != null;
    epoch = toString (if pskOn then cfg.presharedKeys else 1); # mesh-psk's default: what this host's config runs
    # init/copy: the seed only on trusted desktops (not the build host or a server: unencrypted /persist, more exposure)
    desktop = config.services.greetd.enable && me.trusted && name != bh;
    seedCandidates = lib.attrNames (lib.filterAttrs (n: p: p.trusted && !p.mobile && n != bh && n != cfg.hub) cfg.peers);
    seedHolders = lib.attrNames (lib.filterAttrs (n: p: p.trusted && !p.mobile && n != bh && n != cfg.hub && n != name) cfg.peers);
    mobileJson = builtins.toJSON (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers));
    namesJson = builtins.toJSON (lib.attrNames cfg.peers);
    staticKeys = pkgs.writeText "mesh-static-keys.json" (builtins.toJSON (lib.mapAttrs (_: p: p.pubkey) (lib.filterAttrs (_: p: p.pubkey != null) cfg.peers)));
    noSeed = "echo 'no preshared key seed on ${name}: run this on a desktop that has it, or mesh-psk init / mesh-psk copy ${name} (apps/mesh.md)' >&2";
    # host names and WireGuard keys from argv, ssh or the flake: checked before they reach a path, jq or a shell
    validHost = v: "string match -qr '^[a-z0-9][a-z0-9-]*$' -- ${v}; or begin; echo \"bad host name: ${v}\" >&2; return 1; end";
    validKey = v: "string match -qr '^${wgKeyRe}$' -- ${v}";
    # true when another host has this key: posing with its public key would get a host that one's preshared keys
    dupKey = h: k: file: "${jq} -se --arg h ${h} --arg k \"${k}\" 'any(.[] | to_entries[]; .key != $h and .value == $k)' ${file} ${staticKeys} >/dev/null; and echo \"${h}: another host has this public key: refusing\" >&2";
    # a recorded key that changed: a reinstalled host, or one claiming a key (another host's retired one) to get its preshared keys
    confirmKey = h: k: file: "set -l old (${jq} -r --arg h ${h} '.[$h] // \"\"' ${file}); if test -n \"$old\"; read -P \"${h}: its WireGuard public key changed ($old -> ${k}). Only right if you reinstalled it. Replace it? [y/N] \" -l ok; string match -qi y -- \"$ok\"; or begin; echo \"${h}: kept the old key\" >&2; false; end; end";
    pushPsk = hosts: lib.optionalString pskOn "mesh-psk push ${hosts}; or echo 'preshared keys missing on the hosts above: those links stay down (fail closed) until mesh-psk push reaches them' >&2";
  in {
    # mesh-psk: the preshared keys (presharedKeys). The seed (${seed}, root 0600) lives only on trusted desktops; each
    # host gets only its own pairs' keys from `mesh-psk push`, as root via one sudo per host whose keys changed.
    #   mesh-psk init                         first desktop: make the seed
    #   mesh-psk copy <desktop>               give another trusted desktop the seed (over ssh, post-quantum key exchange)
    #   mesh-psk push [-e epoch] [host...]    write each host's pair keys (default: every keyed host; phones: mesh-phone)
    #   mesh-psk write [-e epoch] <host> <root>   the same onto a mounted /persist (mesh-provision: a card, extra-files)
    environment.etc."fish/functions/mesh-psk.fish".text = ''
      function mesh-psk --description 'mesh preshared keys: the seed (desktops only) and each host its own pair keys'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-psk $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-psk
        set -l tmp $argv[1]; set -e argv[1]
        argparse 'e/epoch=' -- $argv; or return
        set -l epoch ${epoch}; set -q _flag_epoch; and set epoch $_flag_epoch
        string match -qr '^[1-9][0-9]*$' -- $epoch; or begin; echo "mesh-psk: the epoch is a positive number" >&2; return 1; end
        set -l cmd $argv[1]; set -e argv[1]
        if contains -- "$cmd" push write # a new seed under the running epoch would leave each pair with two different keys
          set -l min (sudo sed -n 2p ${seed} 2>/dev/null)
          if test -n "$min"; and test $epoch -lt "$min"; echo "mesh-psk: this seed starts at epoch $min, not $epoch: mesh-psk push -e $min, then presharedKeys = $min (mesh.md)" >&2; return 1; end
        end
        switch "$cmd"
          case init
            ${if desktop then ''
            if sudo test -e ${seed}
              echo "${seed} exists. A new seed changes every pair's key: sudo rm it, mesh-psk init, then roll out a bumped epoch (apps/mesh.md)" >&2; return 1
            end
            sudo sh -c 'umask 077; { head -c32 /dev/urandom | base64; echo "$2"; } > "$1.new" && mv "$1.new" "$1"' sh ${seed} ${toString (if pskOn then cfg.presharedKeys + 1 else 1)}; or return # line 2: the first epoch it may write
            echo "seed made. mesh-psk copy <desktop> to enrol from another desktop too, then mesh-psk push" >&2'' else ''
            echo "mesh-psk: the seed belongs on a trusted desktop only, not ${name}" >&2; return 1''}
          case copy
            set -l h $argv[1]
            contains -- "$h" ${toString seedHolders}; or begin; echo "usage: mesh-psk copy <trusted desktop: ${toString seedHolders}>" >&2; return 1; end
            sudo test -e ${seed}; or begin; ${noSeed}; return 1; end
            ssh ${user}@$h "test -e /etc/fish/functions/mesh-psk.fish"; or begin; echo "$h is not a desktop that enrols (no greetd): the seed stays off it" >&2; return 1; end
            ssh ${user}@$h "test -e ${seed}"; and begin; echo "$h already has a seed" >&2; return 1; end
            set -l s (sudo cat ${seed}); or return
            printf '%s\n' $s | ssh ${user}@$h 'umask 077; cat > $XDG_RUNTIME_DIR/mesh-psk-seed'
            and ssh -t ${user}@$h "sudo sh -c 'install -m 600 -o root -g root \"\$1\" ${seed} && rm \"\$1\"' sh \$XDG_RUNTIME_DIR/mesh-psk-seed"
            set -l st $status; set -e s; return $st
          case push write
            sudo test -e ${seed}; or begin; ${noSeed}; return 1; end
            set -l hosts $argv; set -l root
            if test $cmd = write
              set -q argv[2]; or begin; echo "usage: mesh-psk write [-e epoch] <host> <root (its /persist, mounted)>" >&2; return 1; end
              set hosts $argv[1]; set root $argv[2]
            end
            set -q hosts[1]; or set hosts ${hostNames}
            set -l kf (mktemp -p $tmp); ${pull}; or return # public keys: the build host's mesh-keys.json, then this config's own
            set -l pk (mktemp -p $tmp)
            ${jq} -s --argjson names '${namesJson}' '(.[0] * .[1]) | with_entries(select(.key as $k | any($names[]; . == $k)))' $kf ${staticKeys} > $pk; or return
            rm -f $kf
            set -l inst (${pkgs.coreutils}/bin/base64 -w0 ${pskInstall})
            set -l failed
            for h in $hosts
              ${validHost "$h"}
              contains -- $h ${mobileNames}; and continue # a phone's key is in its QR (mesh-phone)
              set -l mine (${jq} -r --arg h $h '.[$h] // empty' $pk)
              test -n "$mine"; or begin; echo "$h: no public key yet (mesh-enroll or mesh-provision it first)" >&2; continue; end
              ${dupKey "$h" "$mine" "$pk"}; and begin; set -a failed $h; continue; end
              set -l b (mktemp -p $tmp)
              # the hub peers with every host and phone; any other host with every host
              ${jq} -r --arg h $h --arg hub ${cfg.hub} --argjson mobile '${mobileJson}' 'to_entries[] | select(.key != $h) | select($h == $hub or (.key as $k | any($mobile[]; . == $k) | not)) | "\(.key) \(.value)"' $pk \
                | sudo ${pskBundle} ${seed} $epoch $mine > $b
              string match -qv 0 -- $pipestatus; and begin; rm -f $b; set -a failed $h; continue; end # a cut-off bundle would delete keys
              if test $cmd = write
                sudo sh ${pskInstall} $epoch - $root < $b >/dev/null; or set -a failed $h
                rm -f $b; continue
              end
              set -l run ssh -o ConnectTimeout=5 ${user}@$h; test $h = ${name}; and set run fish -c
              set -l cur ($run "sudo -n cat ${dir}/psk-$epoch.sum 2>/dev/null" | string trim) # 0640: without passwordless sudo, rewrite
              if test (${pkgs.coreutils}/bin/sha256sum < $b | string sub -l 64) = "$cur"
                rm -f $b; continue # already has exactly these keys
              end
              echo "$h: writing its preshared keys (epoch $epoch)" >&2
              if test $h = ${name}
                sudo sh ${pskInstall} $epoch - < $b
              else
                $run 'umask 077; cat > $XDG_RUNTIME_DIR/mesh-psk' < $b
                and ssh -t ${user}@$h "sudo sh -c 'eval \"\$(printf %s $inst | base64 -d)\"' sh $epoch \$XDG_RUNTIME_DIR/mesh-psk"
              end; or set -a failed $h
              rm -f $b
            end
            rm -f $pk
            set -q failed[1]; and begin; echo "preshared keys not written on: $failed" >&2; return 1; end
            true
          case '*'
            echo "usage: mesh-psk init | copy <desktop> | push [-e epoch] [host...] | write [-e epoch] <host> <root>" >&2; return 1
        end
      end
    '';
    # mesh-rp: Rosenpass (borealis.mesh.rosenpass)
    #   mesh-rp collect [host...]   copy each host's Rosenpass public key into the flake on the build host (rosenpass-keys/)
    #   mesh-rp status              this host's peers: pq (fresh post-quantum key), static (fallback) or unknown (just started)
    environment.etc."fish/functions/mesh-rp.fish".text = let
      rpKeys = "${config.borealis.flake}/rosenpass-keys";
    in ''
      function mesh-rp --description 'mesh Rosenpass: collect public keys, show this host'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-rp $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-rp
        set -l tmp $argv[1]; set -e argv[1]
        set -l cmd $argv[1]; set -e argv[1]
        switch "$cmd"
          case collect
            set -l hosts $argv; set -q hosts[1]; or set hosts ${hostNames}
            set -l changed; set -l missing
            set -l t (mktemp -p $tmp)
            for h in $hosts
              ${validHost "$h"}
              set -l run ssh -o ConnectTimeout=5 ${user}@$h; test $h = ${name}; and set run fish -c
              $run "cat ${rpDir}/public 2>/dev/null" | head -c 524161 > $t # one byte over: a hacked host can't fill /tmp
              if test (${pkgs.coreutils}/bin/stat -c %s $t) -ne 524160
                set -a missing $h; continue # not deployed with rosenpass on yet, offline, or no key made
              end
              set -l sum (${pkgs.coreutils}/bin/sha256sum < $t | string sub -l 64)
              # one host's key under another's name would shut both out (peer ids must be unique)
              if ${if remote then ''${sshBh} "for f in ${rpKeys}/*.pk; sha256sum \$f; end"'' else "begin; for f in ${rpKeys}/*.pk; sha256sum $f; end; end"} | string match -v -- "*/$h.pk" | string match -q -- "$sum *"
                echo "$h: another host has this Rosenpass public key: refusing" >&2; continue
              end
              set -l old (${if remote then ''${sshBh} "test -e ${rpKeys}/$h.pk; and sha256sum < ${rpKeys}/$h.pk"'' else "test -e ${rpKeys}/$h.pk; and sha256sum < ${rpKeys}/$h.pk"} | string sub -l 64)
              test "$sum" = "$old"; and continue
              if test -n "$old" # a changed key: a reinstalled host, or someone posing as it
                read -P "$h: its Rosenpass public key changed (sha256 $old -> $sum). Replace it? [y/N] " -l ok
                string match -qi y -- "$ok"; or begin; echo "$h: kept the old key" >&2; continue; end
              end
              ${if remote then ''${sshBh} "mkdir -p ${rpKeys}; and cat > ${rpKeys}/$h.pk.new; and mv ${rpKeys}/$h.pk.new ${rpKeys}/$h.pk; and git -C ${config.borealis.flake} add -N rosenpass-keys/$h.pk" < $t''
                else ''mkdir -p ${rpKeys}; and install -m 644 $t ${rpKeys}/$h.pk; and git -C ${config.borealis.flake} add -N rosenpass-keys/$h.pk''}
              or begin; echo "$h: could not write its key on ${toString bh}" >&2; continue; end
              set -a changed $h
            end
            rm -f $t
            set -q missing[1]; and echo "no Rosenpass key from: $missing (deploy them with rosenpass on first; they keep the static keys meanwhile)" >&2
            set -q changed[1]; or begin; echo "no new Rosenpass keys" >&2; return; end
            echo "new Rosenpass keys: $changed. Commit rosenpass-keys/ in ${toString bh}:${config.borealis.flake}, then nde -a (a switch is enough: a pair starts once both ends have both keys)" >&2
          case status
            sudo cat /run/mesh-rosenpass/.state 2>/dev/null; or echo "mesh-rosenpass not running on ${name} (rosenpass off, no peers with keys yet, or no key made)" >&2
            sudo journalctl -b -u mesh-rosenpass -o cat -n 10 --no-pager
          case '*'
            echo "usage: mesh-rp collect [host...] | status" >&2; return 1
        end
      end
    '';
    environment.etc."fish/functions/mesh-enroll.fish".text = ''
      function mesh-enroll --description 'copy the mesh gossip secret, collect public keys, redeploy'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-enroll $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-enroll
        set -l tmp $argv[1]; set -e argv[1]
        set -l kf (mktemp -p $tmp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -l hosts $argv # none named: every recorded host. Never one that was revoked but still has a peers entry
        set -q hosts[1]; or set hosts (${jq} -r --argjson m '${mobileJson}' 'keys - $m | .[]' $kf); set -q hosts[1]; or set hosts ${hostNames}
        ${lib.optionalString pskOn "sudo test -e ${seed}; or begin; ${noSeed}; return 1; end # preshared keys: every enrolled host needs the new pairs"}
        ${gossip}
        set -l secret (sudo cat ${dir}/gossip); or return
        set -l changed
        for h in $hosts
          ${validHost "$h"}
          set -l run ssh -t ${config.borealis.user}@$h; test $h = ${name}; and set run fish -c
          if not $run "test -e ${dir}/gossip"
            echo "$h: copying gossip secret" >&2
            printf '%s\n' $secret | $run 'umask 077; cat > $XDG_RUNTIME_DIR/mesh-gossip'; and $run "${install}"; or begin; echo "$h: gossip copy failed" >&2; continue; end
          end
          set -l pub ($run "cat ${key}.pub 2>/dev/null" | string trim)
          if test -z "$pub" # new host: its first switch makes the key (wireguard-key.service)
            echo "$h: no key yet, deploying it" >&2
            nde -s $h; and set pub ($run "cat ${key}.pub" | string trim)
            test -n "$pub"; or begin; echo "$h: still no key" >&2; continue; end
          end
          ${validKey "$pub"}; or begin; echo "$h: not a WireGuard public key: $pub" >&2; continue; end
          test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' $kf); and continue
          ${dupKey "$h" "$pub" "$kf"}; and continue
          ${confirmKey "$h" "$pub" "$kf"}; or continue
          ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
          set -a changed $h
        end
        set -q changed[1]; or begin; echo "no new keys" >&2; return; end
        echo "new keys: $changed" >&2
        ${push}; or return
        set -l enrolled (${jq} -r 'keys[]' $kf); rm -f $kf
        for m in ${mobileNames}; set enrolled (string match -v -- $m $enrolled); end # phones: no nde
        ${pushPsk "$enrolled"}
        nde -s $enrolled
        ${lib.optionalString rpOn ''and echo "Rosenpass: new hosts made their key on this deploy; mesh-rp collect $changed, commit, nde -a (until then they use the static keys)" >&2''}
      end
    '';
    # mesh-provision <host> <root>: key a new host on its mounted /persist before first boot, so it joins as it boots
    environment.etc."fish/functions/mesh-provision.fish".text = ''
      function mesh-provision --description 'make a new host mesh key on its /persist before first boot'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-provision $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-provision
        set -l tmp $argv[1]; set -e argv[1]
        ${lib.optionalString pskOn "sudo test -e ${seed}; or begin; ${noSeed}; return 1; end"}
        set -l kf (mktemp -p $tmp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -l h $argv[1]; set -l root $argv[2]
        set -q root[1]; or begin; echo "usage: mesh-provision host root (its /persist, mounted)" >&2; return 1; end
        ${validHost "$h"}
        # a foreign card: a symlink there would aim root's writes (key, gossip secret, preshared keys) anywhere on this host
        for c in "" /var /var/lib /var/lib/wireguard
          sudo test -L $root$c; and begin; echo "mesh-provision: $root$c is a symlink: refusing" >&2; return 1; end
        end
        if sudo test -d $root${dir}; and test -n "$(sudo ${pkgs.findutils}/bin/find $root${dir} -type l -print -quit)"
          echo "mesh-provision: symlinks under $root${dir}: refusing" >&2; return 1
        end
        contains -- $h ${hostNames}; or echo "$h: not a peer in this host's config (stale?): its key is ignored until borealis.mesh.peers.$h exists" >&2
        set -l d $root${dir}; set -l made
        if not sudo test -e $d/key
          set made 1
          sudo sh -c 'set -e; umask 027; install -d -m 0751 -g ${gid} "$1"; ${wgBin}/bin/wg genkey > "$1/key.new"; ${wgBin}/bin/wg pubkey < "$1/key.new" > "$1/key.pub"; chmod 644 "$1/key.pub"; chgrp ${gid} "$1/key.new"; mv "$1/key.new" "$1/key"' sh $d; or return
        end
        ${gossip}
        sudo test -e $d/gossip; or sudo install -m 600 -o 0 -g 0 ${dir}/gossip $d/gossip; or return
        set -l pub (sudo cat $d/key.pub | string trim); ${validKey "$pub"}; or begin; echo "$h: bad public key in $d/key.pub" >&2; return 1; end
        ${dupKey "$h" "$pub" "$kf"}; and return 1
        set -l known (test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' $kf); and echo 1)
        if not set -q known[1]
          if not set -q made[1] # the key came with the card
            ${confirmKey "$h" "$pub" "$kf"}; or return 1
          end
          ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
          ${push}; or return
        end
        ${lib.optionalString pskOn "mesh-psk write $h $root; or return # its own pairs' keys onto the card, before it boots"}
        set -q known[1]; and begin; rm -f $kf; echo "$h: already enrolled" >&2; return; end
        set -l rest (string match -v -- $h (${jq} -r 'keys[]' $kf)); rm -f $kf
        for m in ${mobileNames}; set rest (string match -v -- $m $rest); end
        echo "$h enrolled; redeploying $rest" >&2
        ${pushPsk "$rest"}
        nde -s $rest
        ${lib.optionalString rpOn ''echo "Rosenpass: once $h has booted, mesh-rp collect $h, commit, nde -a (until then it uses the static keys)" >&2''}
      end
    '';
    # mesh-phone <phone>: WireGuard app config as a QR code, with a new key that never touches disk
    environment.etc."fish/functions/mesh-phone.fish".text = let
      ids = lib.concatStringsSep " " (lib.mapAttrsToList (n: p: "${n}=${toString p.id}") (lib.filterAttrs (_: p: p.mobile) cfg.peers));
    in ''
      function mesh-phone --description 'WireGuard app config for a phone, as a QR code'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-phone $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-phone
        set -l tmp $argv[1]; set -e argv[1]
        set -l h $argv[1]
        set -l id (string replace -rf -- "^$h=" "" ${ids}); or begin; echo "usage: mesh-phone <mobile peer: ${mobileNames}>" >&2; return 1; end
        ${if hub.pubkey == null || hub.endpoints.hub == null then ''echo "hub ${cfg.hub} has no key or endpoints.hub yet" >&2; return 1''
          else ''
        set -l kf (mktemp -p $tmp); ${pull}; or return
        set -l priv (${wgBin}/bin/wg genkey); set -l pub (printf '%s\n' $priv | ${wgBin}/bin/wg pubkey)
        ${lib.optionalString pskOn ''set -l psk (printf '%s %s\n' ${cfg.hub} ${hub.pubkey} | sudo ${pskBundle} ${seed} ${epoch} $pub | string split -f2 ' '); and test -n "$psk"; or begin; ${noSeed}; return 1; end''}
        ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
        ${push}; or return
        rm -f $kf
        printf '%s\n' "[Interface]" "PrivateKey = $priv" "Address = 10.77.1.$id/32, fd77:1::$id/128" ${lib.optionalString tunnelled ''"MTU = 1280"''} ${lib.optionalString (cfg.phoneDns != [ ]) ''"DNS = ${lib.concatStringsSep ", " cfg.phoneDns}"''} \
          "[Peer]" "PublicKey = ${hub.pubkey}" ${lib.optionalString pskOn ''"PresharedKey = $psk"''} "Endpoint = ${hub.endpoints.hub}" "AllowedIPs = 10.77.1.0/24, fd77:1::/64" "PersistentKeepalive = 25" \
          | ${pkgs.qrencode}/bin/qrencode -t ansiutf8
        set -e priv psk
        read -P "scan it in the WireGuard app, then press enter: " -l ok
        clear; printf '\e[3J'; set -q TMUX; and tmux clear-history # the key stays out of the scrollback
        ${pushPsk cfg.hub}
        echo "redeploying the hub..." >&2
        nde -s ${cfg.hub}''}
      end
    '';
    # mesh-revoke [-l] <host>...: cut a lost host off everywhere at once, then drop its key and redeploy the rest.
    # -l: only the cut (seconds; needs neither the build host nor GitHub). It drops the host's mesh addresses before
    # conntrack, open connections too, and holds until that host reboots or `sudo nft delete table inet mesh-cut`
    environment.etc."fish/functions/mesh-revoke.fish".text = let
      ids = toString (lib.mapAttrsToList (n: p: "${n}=${toString p.id}") cfg.peers);
      # the hub first (every way in from outside), then the rest; the build host last: waking it can take 90 s
      order = toString ([ cfg.hub ] ++ lib.filter (n: n != cfg.hub && n != bh) (lib.attrNames (lib.filterAttrs (_: p: !p.mobile) cfg.peers)) ++ lib.optional (bh != null && bh != cfg.hub) bh);
    in ''
      function mesh-revoke --description 'cut a lost host off the mesh, remove its key, redeploy the rest'
        set -l tmp (mktemp -d); or return # every temp file in here: removed on any return
        __mesh-revoke $tmp $argv
        set -l st $status; rm -rf $tmp; return $st
      end
      function __mesh-revoke
        set -l tmp $argv[1]; set -e argv[1]
        argparse l/lost -- $argv; and set -q argv[1]; or begin; echo "usage: mesh-revoke [-l] host...  (-l: only cut it off now, no deploy)" >&2; return 1; end
        set -l addrs
        set -l cut "add table inet mesh-cut; add chain inet mesh-cut in { type filter hook prerouting priority -300; }"
        for h in $argv
          ${validHost "$h"}
          set -l id (string replace -rf -- "^$h=" "" ${ids}); or begin; echo "$h: no such peer. Peers: ${toString (lib.attrNames cfg.peers)}" >&2; return 1; end
          set cut "$cut; add rule inet mesh-cut in ip saddr { 10.77.0.$id, 10.77.1.$id, 10.77.2.$id } drop; add rule inet mesh-cut in ip6 saddr { fd77:1::$id, fd77:2::$id } drop"
          set -a addrs 10.77.1.$id/32
        end
        contains -- ${name} $argv; and begin; echo "mesh-revoke: that is this host: run it from another one" >&2; return 1; end
        set -l uncut
        for t in ${order}
          contains -- $t $argv; and continue
          echo "$t: cutting off $argv" >&2
          if test $t = ${name}; sudo nft $cut; else; ssh -t -o ConnectTimeout=5 ${user}@$t "sudo nft '$cut'"; end; or set -a uncut $t
        end
        set -q uncut[1]; and echo "NOT cut off on: $uncut (offline?)" >&2
        if set -q _flag_lost; echo "then, once there is time: mesh-revoke $argv" >&2; not set -q uncut[1]; return; end
        contains -- ${cfg.hub} $argv; and begin; echo "${cfg.hub} is the hub: removing its key takes every link away from home down. First a new hub (mesh.md, hub lost)" >&2; return 1; end
        contains -- "${toString bh}" $argv; and begin; echo "${toString bh} builds the deploys: first make another host the build host (mesh.md, alecpc lost), then this again" >&2; return 1; end
        set -l kf (mktemp -p $tmp); ${pull}; or return # the build host's copy: nde builds its checkout
        for h in $argv
          ${jq} -e --arg h $h '.[$h]' $kf >/dev/null; or echo "$h: no key recorded (already revoked?)" >&2
          ${jq} --arg h $h 'del(.[$h])' $kf > $kf.new; and mv $kf.new $kf; or return
          ${lib.optionalString rpOn (if remote then ''${sshBh} "rm -f ${config.borealis.flake}/rosenpass-keys/$h.pk"'' else ''rm -f ${config.borealis.flake}/rosenpass-keys/$h.pk'')} # its Rosenpass key goes too
        end
        ${push}; or return
        set -l rest (${jq} -r 'keys[]' $kf); rm -f $kf
        for m in ${mobileNames}; set rest (string match -v -- $m $rest); end
        nde -s $rest
        set -l st $status
        # nde skips offline hosts without failing: ask each one whether the peer is really gone. By its address: a second
        # run, for the hosts the first one missed, has no key left to look for
        set -l still
        for t in $rest
          set -l run ssh -o BatchMode=yes -o ConnectTimeout=5 ${user}@$t; test $t = ${name}; and set run fish -c
          for a in $addrs; $run "grep -qF $a /etc/systemd/network/*.netdev; and echo yes; or echo no" 2>/dev/null | string match -q no; or set -a still $t; end
        end
        echo "keys removed: $argv. Its other credentials: the flake's recovery.md. No hurry, on a quiet day: a new gossip secret (mesh.md)" >&2
        ${lib.optionalString pskOn ''for h in $argv; contains -- $h ${toString seedCandidates}; and echo "  if $h held the preshared key seed (sudo test -e ${seed}): a new seed and epoch (mesh.md). Also no hurry: without its key the seed opens nothing" >&2; end''}
        set -q still[1]; or return $st
        set still (path sort -u -- $still)
        echo "STILL TRUST $argv: $still. Deploy them as soon as they are on: nde -s $still" >&2
        return 1
      end
    '';
  })) ];
}
