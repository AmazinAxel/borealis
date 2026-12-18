{ lib, config, pkgs, ... }: let
  # Kernel WireGuard mesh. Three interfaces, one key per host:
  #   wg0 mesh:  direct p2p between NixOS hosts. wgautomesh gossips the endpoints each peer sees
  #              (the hub sees everyone's public address, so NATed peers punch through) and finds LAN peers.
  #   wg1 hub:   every host and phone to the hub, which forwards between them. Always up: `<host>` (its wg1 address)
  #              goes direct over wg0 while wgautomesh sees a direct link, else here. Phones live here only.
  #   wgx exit:  wg-exit.service (flurry's VPN button) sends all traffic out through the hub.
  # New host: add peers.<host>.id, then `mesh-provision <host> <its /persist>` before first boot, or `mesh-enroll <host>`
  # (desktops) once it runs: it deploys the host if keyless, copies the gossip secret
  # (/var/lib/wireguard/gossip, root 0600; made on the first run) to the host if missing, writes its public key into
  # <borealis.flake>/mesh-keys.json (read via keysFile), pushes the new pairs' preshared keys (below) and redeploys every
  # enrolled host live.
  # presharedKeys: a WireGuard preshared key per pair, mixed into each handshake on top of X25519, so traffic recorded
  # today stays sealed against a future quantum computer (ChaCha20-Poly1305 itself already is). Free at runtime: only the
  # handshake hashes it in. Pair key = sha256(epoch, seed, both public keys); the seed lives only on the enrolling
  # desktops (/var/lib/wireguard/psk-seed), and `mesh-psk push` gives each host only its own pairs' keys (psk/<epoch>/<peer>, on
  # /persist; never the store or git). A stolen host exposes only traffic it was an end of. Design, rollout: ./mesh.md
  cfg = config.borealis.mesh;
  name = config.networking.hostName;
  # mesh-keys.json applied here, not as option definitions: a key for a host with no peers entry (typo, removed host)
  # is ignored instead of breaking every host's eval with an undefined id
  keysJson = if cfg.keysFile != null then lib.importJSON cfg.keysFile else { };
  peers = lib.mapAttrs (n: p: p // { pubkey = if p.pubkey != null then p.pubkey else keysJson.${n} or null; }) cfg.peers;
  me = peers.${name};
  isHub = name == cfg.hub;
  hub = peers.${cfg.hub};
  keyed = lib.filterAttrs (_: p: p.pubkey != null) peers;
  others = lib.filterAttrs (n: _: n != name) keyed;
  hosts = lib.filterAttrs (_: p: !p.mobile) keyed;
  otherHosts = lib.filterAttrs (n: _: n != name) hosts;
  lanSide = !isHub || hub.endpoints.mesh == null; # on a LAN: every host but a datacenter hub
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  dir = "/var/lib/wireguard";
  key = "${dir}/key";
  seed = "${dir}/psk-seed"; # root 0600, enrolling desktops only (mesh-psk init/copy)
  pskDir = "${dir}/psk/${toString cfg.presharedKeys}"; # one file per peer, pushed by mesh-psk (root:systemd-network 0640)
  psk = n: lib.optionalAttrs (cfg.presharedKeys != null) { PresharedKeyFile = "${pskDir}/${n}"; };
  gid = toString config.ids.gids.systemd-network; # static: also right on a card or an extra-files dir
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
    printf '%s' "$all" | sha256sum | cut -c1-64 > "$d/psk-$e.sum.new"; chmod 644 "$d/psk-$e.sum.new"; mv -f "$d/psk-$e.sum.new" "$d/psk-$e.sum"
    echo "''${changed:- unchanged}"
  '';
  networkctl = "${config.systemd.package}/bin/networkctl";
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  netdev = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; } // lib.optionalAttrs (n != "wg0" && tunnelled) { MTUBytes = "1280"; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  # hub behind a UDP tunnel (playit): its wrapping eats into the 1420 default, and dropped oversized packets stall
  # ssh/nix copy mid-transfer. 1280 (the IPv6 minimum) fits any tunnel; set the phone config's MTU to match
  tunnelled = hub.endpoint == null && hub.endpoints.mesh == null;
  addrs = net: p: subnet: [ "${ip4 net p}/${if subnet then "24" else "32"}" "${ip6 net p}/${if subnet then "64" else "128"}" ];
  # keepalive holds the NAT open so the hub reaches back in (relay, phones); the exit only carries replies. none until the hub has a key
  toHub = ep: keepalive: allowed: lib.optional (hub.pubkey != null && ep != null)
    ({ PublicKey = hub.pubkey; Endpoint = ep; AllowedIPs = allowed; } // psk cfg.hub // lib.optionalAttrs keepalive { PersistentKeepalive = 25; });
  fromHub = net: peers: lib.mapAttrsToList (n: p: { PublicKey = p.pubkey; AllowedIPs = addrs net p false; } // psk n) peers;
  link = n: extra: { matchConfig.Name = n; linkConfig.RequiredForOnline = "no"; } // extra;
  # the bare wg binary: wireguard-tools wraps both tools in a PATH of iptables, iproute2, openresolv and procps (110 MiB)
  wgBin = pkgs.runCommand "wg-${pkgs.wireguard-tools.version}" { disallowedReferences = [ pkgs.wireguard-tools ]; } "install -Dm555 ${pkgs.wireguard-tools}/bin/.wg-wrapped $out/bin/wg";
  # wgautomesh, patched: per peer, the relay address (wg1, 10.77.1.N) also routes over wg0 while that peer's direct link
  # is up (handshake < 130s: WireGuard rekeys every 120s under keepalive; checked in its own 30s loop), so one name
  # per host works on the LAN and away. Table 77, local traffic only (rule iif lo): the hub still forwards phones'
  # wg1 traffic over wg1
  # Also quiet: errno 89 (peer without an endpoint) and 126 (no key/route to it yet) are the normal state of a peer
  # with no direct path (off-LAN, playbox), logged every 30s for each; every other error still logs
  wgautomeshOverlay = _: prev: { wgautomesh = prev.wgautomesh.overrideAttrs (old: { postPatch = (old.postPatch or "") + ''
    substituteInPlace src/main.rs \
      --replace-fail '    peers: Vec<Peer>,' '    peers: Vec<Peer>, #[serde(default)] relay_octet: Option<u8>,' \
      --replace-fail '&format!("{}/32", peer_cfg.address),' '&match relay { Some(r) => format!("{}/32,{}/32", peer_cfg.address, r), None => format!("{}/32", peer_cfg.address) },' \
      --replace-fail '            if let Some(peer) = self.peers.get_mut(&peer_cfg.pubkey) {' '            let relay = match (peer_cfg.address, daemon.config.relay_octet) { (IpAddr::V4(v), Some(o)) => { let mut b = v.octets(); b[2] = o; Some(IpAddr::from(b)) } _ => None }; if let Some(r) = relay { let direct = self.peers.get(&peer_cfg.pubkey).map_or(false, |p| now < p.last_seen + 130); let dst = format!("{}/32", r); let _ = Command::new("ip").args(["route", if direct { "replace" } else { "del" }, &dst[..], "dev", &daemon.config.interface[..], "table", "77"]).output(); } if let Some(peer) = self.peers.get_mut(&peer_cfg.pubkey) {' \
      --replace-fail 'fn fasthash(' 'fn expected(e: &str) -> bool { e.contains("(os error 89)") || e.contains("(os error 126)") } fn fasthash(' \
      --replace-fail 'error!("Error sending initial request to {}: {}", addr, e);' 'if !expected(&e.to_string()) { error!("Error sending initial request to {}: {}", addr, e); }' \
      --replace-fail 'error!("Wireguard configuration loop error: {}", e);' 'if !expected(&e.to_string()) { error!("Wireguard configuration loop error: {}", e); }' \
      --replace-fail 'error!("Receive loop error: {}", e);' 'if !expected(&e.to_string()) { error!("Receive loop error: {}", e); }'
  ''; }); };
  trusted = lib.filterAttrs (_: p: p.trusted) keyed;
  set = xs: "{ ${lib.concatStringsSep ", " xs} }";
  # trusted sources: wg0 (direct, AllowedIPs pin each address to its key) and wg1 (relayed; only the hub could forge these)
  trusted4 = lib.concatLists (lib.mapAttrsToList (_: p: [ (ip4 0 p) (ip4 1 p) ]) trusted);
  trusted6 = lib.mapAttrsToList (_: p: ip6 1 p) trusted;
  # by interface for mesh-trust: on a host's wg1 only the hub's key vouches for a source, so the hub could forge any
  # trusted relay address there. Phones (wg1 is all they have) keep every port; hosts' relayed sources reach sshd only
  # (its key login is the second gate), or nothing with trustRelay off. On the hub each wg1 peer is pinned like wg0
  trustedPhones = lib.filterAttrs (_: p: p.mobile) trusted;
  trustedHosts = lib.filterAttrs (_: p: !p.mobile) trusted;
  sshPorts = lib.optionals config.services.openssh.enable config.services.openssh.ports;
  relayRules = sel: ports: let ps = lib.optionalString (ports != null) " tcp dport ${tcpSet ports}"; in lib.optionalString (sel != { }) ''
    iifname "wg1" ip saddr ${set (lib.mapAttrsToList (_: ip4 1) sel)}${ps} accept
    iifname "wg1" ip6 saddr ${set (lib.mapAttrsToList (_: ip6 1) sel)}${ps} accept
  '';
  tcpSet = ports: set (map toString ports);
in {
  options.borealis.mesh = with lib; {
    hub = mkOption { type = types.str; }; # peer reachable from anywhere (public address or UDP tunnel): relay, exit node
    externalInterface = mkOption { type = types.nullOr types.str; default = null; }; # hub's uplink for exit NAT
    keysFile = mkOption { type = types.nullOr types.path; default = null; }; # { host = pubkey; } written by mesh-enroll: set ./mesh-keys.json at the flake root
    # trusted hosts may ssh in over the relay (wg1). The hub could forge their relay addresses there, so off it leaves the
    # hub nothing to reach but phones' ports and openPorts, and hosts without a direct link (off the LAN) can't ssh in
    trustRelay = mkOption { type = types.bool; default = true; };
    # null: off. A number (the epoch) turns them on: `mesh-psk push` the keys first, then every host at once with boot +
    # reboot (a pair with a key on one end only can't handshake). Bump it to rotate every pair's key (mesh.md)
    presharedKeys = mkOption { type = types.nullOr types.ints.positive; default = null; };
    peers = mkOption {
      type = types.attrsOf (types.submodule ({ config, ... }: {
        options = {
          id = mkOption { type = types.ints.between 1 254; }; # 10.77.{0,1,2}.id, fd77:{1,2}::id
          pubkey = mkOption { type = types.nullOr types.str; default = null; }; # null until the host generated its key
          endpoint = mkOption { type = types.nullOr types.str; default = null; }; # hub only: public host or ip ([v6])
          mobile = mkOption { type = types.bool; default = false; }; # phone: stock wireguard app, hub only
          # may open connections to other peers. Untrusted peers (servers, the hub) only answer, gossip, and reach openPorts
          trusted = mkOption { type = types.bool; default = false; };
          openPorts = mkOption { type = types.listOf types.port; default = [ ]; }; # TCP any peer may open on this host
          # hub only: "host:port" per interface, default endpoint + the listen port. Behind NAT, a UDP tunnel (playit)
          # maps its own address per port: set hub and exit to it, mesh = null (tunnelled wg0 would gossip the tunnel's
          # local source as everyone's endpoint), and the hub finds LAN peers like any other host
          endpoints = genAttrs [ "mesh" "hub" "exit" ] (n: mkOption { type = types.nullOr types.str; default = null; });
        };
        config.endpoints = mkIf (config.endpoint != null) (mapAttrs (_: p: mkDefault "${config.endpoint}:${toString p}") port);
      }));
    };
  };

  config = lib.mkMerge [ (lib.mkIf (config.borealis.buildHost != null) {
    # every host substitutes its deploys from the build host's harmonia (options.nix), untrusted servers too
    borealis.mesh.peers.${config.borealis.buildHost}.openPorts = [ 5000 ];
  }) {
    assertions = [
      { assertion = cfg.peers ? ${name} && !me.mobile; message = "borealis.mesh.peers.${name} missing or mobile"; }
      { assertion = hub.pubkey != null -> hub.endpoints.hub != null; message = "borealis.mesh.peers.${cfg.hub}: endpoint or endpoints.hub unset"; } # keyless hub: nobody peers with it yet
      { assertion = isHub -> cfg.externalInterface != null; message = "borealis.mesh.externalInterface unset on the hub"; }
    ];

    systemd.services.wireguard-key = {
      wantedBy = [ "multi-user.target" ];
      # never blocks boot: networkd starts without the key (skips the wg netdevs), this reloads it once the key exists.
      # ordering it before networkd deadlocked: the reload waited on networkd, networkd waited on this (45s varlink timeout)
      after = [ "systemd-networkd.service" ];
      unitConfig.RequiresMountsFor = [ dir ];
      unitConfig.ConditionPathExists = "!${key}";
      path = [ wgBin ];
      serviceConfig = {
        Type = "oneshot";
        ExecStartPost = "-${networkctl} reload"; # first switch: networkd already skipped the keyless netdevs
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
    environment.persistence."/persist".directories = [{ directory = dir; group = "systemd-network"; mode = "0751"; }];
    environment.systemPackages = [ wgBin ]; # `sudo wg show`, the runbooks' `wg set`

    # preshared keys: ${pskDir}/<peer>, pushed by mesh-psk from a desktop (no unit here makes them: a host never sees
    # the seed). networkd reads them with the private key; this bind mount (impermanence) has to be up first. A peer
    # whose file is missing is left out of its netdev: fails closed
    systemd.services.systemd-networkd = lib.mkIf (cfg.presharedKeys != null) rec {
      wants = [ "var-lib-wireguard.mount" ];
      after = wants;
    };
    systemd.tmpfiles.rules = [ "z ${dir} 0751 - systemd-network -" "z ${key}.pub 0644 - - -" ]; # hosts keyed before 0751

    systemd.network = {
      netdevs = {
        "50-wg0" = netdev "wg0" { ListenPort = port.mesh; } // {
          # keys + AllowedIPs here, endpoints from wgautomesh. It only sets AllowedIPs while (re)configuring a peer and
          # skips peers with a fresh handshake, so ones lost (networkd restart on deploy) would never come back
          wireguardPeers = lib.mapAttrsToList (n: p: { PublicKey = p.pubkey; AllowedIPs = [ "${ip4 0 p}/32" "${ip4 1 p}/32" ]; } // psk n) (removeAttrs hosts [ name ]);
        };
        "50-wg1" = netdev "wg1" ({ RouteTable = "off"; } // lib.optionalAttrs isHub { ListenPort = port.hub; }) // {
          wireguardPeers = if isHub then fromHub 1 others else toHub hub.endpoints.hub true [ "10.77.1.0/24" "fd77:1::/64" ]; # relayed sources only: the hub cannot pose as a wg0 address
        };
        "50-wgx" = netdev "wgx" (if isHub then { ListenPort = port.exit; } else { RouteTable = mark; }) // {
          wireguardPeers = if isHub then fromHub 2 (lib.filterAttrs (n: _: n != name) (lib.filterAttrs (_: p: !p.mobile) trusted)) else lib.optionals me.trusted (toHub hub.endpoints.exit false [ "0.0.0.0/0" "::/0" ]); # trusted only: a hacked server never egresses as your home IP
        };
      };
      networks = {
        "50-wg0" = link "wg0" { address = [ "${ip4 0 me}/24" ]; routingPolicyRules = [{ Table = 77; IncomingInterface = "lo"; Priority = 30000; }]; }; # wgautomesh's direct routes, local traffic only
        "50-wg1" = link "wg1" { address = addrs 1 me true; };
        "50-wgx" = link "wgx" (if isHub then {
          address = addrs 2 me true;
        } else {
          address = addrs 2 me false;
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
      after = [ "systemd-networkd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${networkctl} up wgx";
        ExecStop = "${networkctl} down wgx";
      };
    };
    security.polkit.extraConfig = lib.mkIf (!isHub && me.trusted && config.security.polkit.enable) ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" && action.lookup("unit") == "wg-exit.service" && subject.user == "${config.borealis.user}") {
          return polkit.Result.YES;
        }
      });
    '';

    # exit on: wireguard's own udp replies arrive unmarked, so a strict reverse path check looks their source up
    # via wgx and drops them; loose only asks for any route back (no per-packet mark bookkeeping)
    networking.firewall.checkReversePath = lib.mkIf (!isHub && me.trusted) "loose"; # only exit users (trusted); the rest keep strict
    # wg0 needs no reverse path check: WireGuard only accepts each peer's own AllowedIPs, and relay addresses arrive
    # there while a direct link is up (the strict check would look them up via wg1)
    networking.firewall.extraReversePathFilterRules = ''iifname "wg0" accept'';

    nixpkgs.overlays = [ wgautomeshOverlay ];
    services.wgautomesh = {
      enable = true;
      logLevel = "warn"; # info logs every endpoint attempt
      # the secret goes in as a credential at its fixed path: no envsubst pass over the config each start
      enableGossipEncryption = false;
      openFirewall = lanSide; # LAN discovery broadcasts; a datacenter hub gossips over wg0 only
      settings = {
        interface = "wg0";
        gossip_secret_file = "/run/credentials/wgautomesh.service/gossip_secret";
        lan_discovery = lanSide; # no LAN peers in a datacenter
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
      # parses gossip from every peer with CAP_NET_ADMIN: sandboxed to sockets, netlink and the wg binary
      serviceConfig = {
        LoadCredential = [ "gossip_secret:${dir}/gossip" ];
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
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
    # forwarding is on for the NAT: without a forward filter anything that reaches ens18 routes into the mesh.
    # only hub peers (relay between them, exit to the internet) may be forwarded; replies ride conntrack
    networking.firewall.filterForward = isHub;
    networking.firewall.extraForwardRules = lib.mkIf isHub (lib.concatStringsSep "\n" ([
      ''iifname "wgx" oifname "${cfg.externalInterface}" accept'' # exit: out to the internet only, never into the mesh
    ] ++ lib.optionals (trusted != { }) [
      ''iifname "wg1" oifname "wg1" ip saddr ${set trusted4} accept''
      ''iifname "wg1" oifname "wg1" ip6 saddr ${set trusted6} accept''
    ] ++ lib.concatLists (lib.mapAttrsToList (_: p: lib.optionals (p.openPorts != [ ]) [
      ''iifname "wg1" oifname "wg1" ip daddr ${ip4 1 p} tcp dport ${tcpSet p.openPorts} accept''
      ''iifname "wg1" oifname "wg1" ip6 daddr ${ip6 1 p} tcp dport ${tcpSet p.openPorts} accept''
    ]) hosts)));
    # every host: new connections in over the mesh only from trusted peers, bar gossip and this host's openPorts.
    # Its own table before the NixOS firewall, so ports later opened on borealis.meshInterfaces stay trusted-only.
    # Untrusted peers' replies to connections we opened ride conntrack
    networking.nftables.tables.mesh-trust = {
      family = "inet";
      content = ''
        chain input {
          type filter hook input priority filter - 1; policy accept;
          iifname != { "wg0", "wg1" } accept
          ct state != new accept
          iifname "wg0" udp dport ${toString config.services.wgautomesh.settings.gossip_port} accept
          ${lib.optionalString (me.openPorts != [ ]) "tcp dport ${tcpSet me.openPorts} accept"}
          ${lib.optionalString (trusted != { }) "iifname ${if isHub then "{ \"wg0\", \"wg1\" }" else "\"wg0\""} ip saddr ${set trusted4} accept"}
          ${lib.optionalString (trusted != { } && isHub) "iifname \"wg1\" ip6 saddr ${set trusted6} accept"}
          ${lib.optionalString (!isHub) (relayRules trustedPhones null + lib.optionalString (cfg.trustRelay && sshPorts != [ ]) (relayRules trustedHosts sshPorts))}
          drop
        }
      '';
    };
    # tunnelled hub: playit delivers wg1/wgx on loopback, so those ports stay shut on its LAN
    networking.firewall.allowedUDPPorts = [ port.mesh ] ++ lib.optionals (isHub && !tunnelled) [ port.hub port.exit ];

    # names: <host> = its relay address, direct while wgautomesh sees a direct link (above), else through the hub
    networking.hosts = lib.zipAttrs (lib.flatten (lib.mapAttrsToList (n: p:
      [{ ${ip4 1 p} = n; }]
    ) others));


    borealis.meshInterfaces = [ "wg0" "wg1" ];
    services.openssh = {
      openFirewall = false;
      # trusted peers only, by address: a second gate behind the mesh-trust table (whole ranges until any key exists)
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") (if trusted != { } then trusted4 ++ trusted6 else [ "10.77.0.0/23" "fd77:1::/64" ]);
    };
    networking.firewall.interfaces = lib.genAttrs [ "wg0" "wg1" ] (i: {
      allowedTCPPorts = lib.mkIf config.services.openssh.enable config.services.openssh.ports;
      allowedUDPPorts = lib.optional (i == "wg0") config.services.wgautomesh.settings.gossip_port; # gossip runs over the mesh
    });
  }
  # mesh-enroll [host...] (default: every non-mobile peer): per host, copy this host's gossip secret over if it has none
  # (a user-only file in its runtime dir, moved into place by one sudo), read its public key (0644, no sudo), and write
  # it into mesh-keys.json; then, if any key changed, `nde -s` every enrolled host so each peers with the new one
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
    seedHolders = lib.attrNames (lib.filterAttrs (n: p: p.trusted && !p.mobile && n != bh && n != cfg.hub && n != name) cfg.peers);
    mobileJson = builtins.toJSON (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers));
    namesJson = builtins.toJSON (lib.attrNames cfg.peers);
    staticKeys = pkgs.writeText "mesh-static-keys.json" (builtins.toJSON (lib.mapAttrs (_: p: p.pubkey) (lib.filterAttrs (_: p: p.pubkey != null) cfg.peers)));
    noSeed = "echo 'no preshared key seed on ${name}: run this on a desktop that has it, or mesh-psk init / mesh-psk copy ${name} (apps/mesh.md)' >&2";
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
        argparse 'e/epoch=' -- $argv; or return
        set -l epoch ${epoch}; set -q _flag_epoch; and set epoch $_flag_epoch
        string match -qr '^[1-9][0-9]*$' -- $epoch; or begin; echo "mesh-psk: the epoch is a positive number" >&2; return 1; end
        set -l cmd $argv[1]; set -e argv[1]
        switch "$cmd"
          case init
            ${if desktop then ''
            if sudo test -e ${seed}
              echo "${seed} exists. A new seed changes every pair's key: sudo rm it, mesh-psk init, then roll out a bumped epoch (apps/mesh.md)" >&2; return 1
            end
            sudo sh -c 'umask 077; head -c32 /dev/urandom | base64 > "$1.new" && mv "$1.new" "$1"' sh ${seed}; or return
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
            set -l kf (mktemp); ${pull}; or return # public keys: the build host's mesh-keys.json, then this config's own
            set -l pk (mktemp)
            ${jq} -s --argjson names '${namesJson}' '(.[0] * .[1]) | with_entries(select(.key as $k | any($names[]; . == $k)))' $kf ${staticKeys} > $pk; or return
            rm -f $kf
            set -l inst (${pkgs.coreutils}/bin/base64 -w0 ${pskInstall})
            set -l failed
            for h in $hosts
              contains -- $h ${mobileNames}; and continue # a phone's key is in its QR (mesh-phone)
              set -l mine (${jq} -r --arg h $h '.[$h] // empty' $pk)
              test -n "$mine"; or begin; echo "$h: no public key yet (mesh-enroll or mesh-provision it first)" >&2; continue; end
              set -l b (mktemp)
              # the hub peers with every host and phone; any other host with every host
              ${jq} -r --arg h $h --arg hub ${cfg.hub} --argjson mobile '${mobileJson}' 'to_entries[] | select(.key != $h) | select($h == $hub or (.key as $k | any($mobile[]; . == $k) | not)) | "\(.key) \(.value)"' $pk \
                | sudo ${pskBundle} ${seed} $epoch $mine > $b
              or begin; rm -f $b; set -a failed $h; continue; end
              if test $cmd = write
                sudo sh ${pskInstall} $epoch - $root < $b >/dev/null; or set -a failed $h
                rm -f $b; continue
              end
              set -l run ssh -o ConnectTimeout=5 ${user}@$h; test $h = ${name}; and set run fish -c
              set -l cur ($run "cat ${dir}/psk-$epoch.sum 2>/dev/null" | string trim) # public: a checksum of its keys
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
    environment.etc."fish/functions/mesh-enroll.fish".text = ''
      function mesh-enroll --description 'copy the mesh gossip secret, collect public keys, redeploy'
        set -l kf (mktemp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -l hosts $argv; set -q hosts[1]; or set hosts ${toString (lib.attrNames (lib.filterAttrs (_: p: !p.mobile) cfg.peers))}
        ${lib.optionalString pskOn "sudo test -e ${seed}; or begin; ${noSeed}; return 1; end # preshared keys: every enrolled host needs the new pairs"}
        ${gossip}
        set -l secret (sudo cat ${dir}/gossip); or return
        set -l changed
        for h in $hosts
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
          test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' $kf); and continue
          ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
          set -a changed $h
        end
        set -q changed[1]; or begin; echo "no new keys" >&2; return; end
        echo "new keys: $changed" >&2
        ${push}; or return
        set -l enrolled (${jq} -r 'keys[]' $kf); rm -f $kf
        for m in ${toString (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers))}; set enrolled (string match -v -- $m $enrolled); end # phones: no nde
        ${pushPsk "$enrolled"}
        nde -s $enrolled
      end
    '';
    # mesh-provision <host> <root>: new host, before its first boot. <root> is its /persist mounted here (pi-flash's
    # card, nixos-anywhere's --extra-files dir). Makes its key there (wireguard-key.service then skips), copies the
    # gossip secret, records the public key and redeploys every other enrolled host: it joins the mesh as it boots,
    # no ssh to it first (no trust on first use)
    environment.etc."fish/functions/mesh-provision.fish".text = ''
      function mesh-provision --description 'make a new host mesh key on its /persist before first boot'
        ${lib.optionalString pskOn "sudo test -e ${seed}; or begin; ${noSeed}; return 1; end"}
        set -l kf (mktemp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -l h $argv[1]; set -l root $argv[2]
        set -q root[1]; or begin; echo "usage: mesh-provision host root (its /persist, mounted)" >&2; return 1; end
        contains -- $h ${hostNames}; or echo "$h: not a peer in this host's config (stale?): its key is ignored until borealis.mesh.peers.$h exists" >&2
        set -l d $root${dir}
        if not sudo test -e $d/key
          sudo sh -c 'set -e; umask 027; install -d -m 0751 -g ${gid} "$1"; ${wgBin}/bin/wg genkey > "$1/key.new"; ${wgBin}/bin/wg pubkey < "$1/key.new" > "$1/key.pub"; chmod 644 "$1/key.pub"; chgrp ${gid} "$1/key.new"; mv "$1/key.new" "$1/key"' sh $d; or return
        end
        ${gossip}
        sudo test -e $d/gossip; or sudo install -m 600 -o 0 -g 0 ${dir}/gossip $d/gossip; or return
        set -l pub (sudo cat $d/key.pub | string trim); test -n "$pub"; or return
        set -l known (test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' $kf); and echo 1)
        if not set -q known[1]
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
      end
    '';
    # mesh-phone <phone>: (re)makes a mobile peer's WireGuard app config as a QR code: new key (only in this terminal
    # and the QR, never on disk), the hub's current key/endpoint/MTU. Records the public key, redeploys the hub. Rerun
    # after moving the hub; a lost phone: mesh-revoke it
    environment.etc."fish/functions/mesh-phone.fish".text = let
      ids = lib.concatStringsSep " " (lib.mapAttrsToList (n: p: "${n}=${toString p.id}") (lib.filterAttrs (_: p: p.mobile) cfg.peers));
    in ''
      function mesh-phone --description 'WireGuard app config for a phone, as a QR code'
        set -l h $argv[1]
        set -l id (string replace -rf -- "^$h=" "" ${ids}); or begin; echo "usage: mesh-phone <mobile peer: ${mobileNames}>" >&2; return 1; end
        ${if hub.pubkey == null || hub.endpoints.hub == null then ''echo "hub ${cfg.hub} has no key or endpoints.hub yet" >&2; return 1''
          else ''
        set -l kf (mktemp); ${pull}; or return
        set -l priv (${wgBin}/bin/wg genkey); set -l pub (printf '%s\n' $priv | ${wgBin}/bin/wg pubkey)
        ${lib.optionalString pskOn ''set -l psk (printf '%s %s\n' ${cfg.hub} ${hub.pubkey} | sudo ${pskBundle} ${seed} ${epoch} $pub | string split -f2 ' '); and test -n "$psk"; or begin; ${noSeed}; return 1; end''}
        ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
        ${push}; or return
        rm -f $kf
        printf '%s\n' "[Interface]" "PrivateKey = $priv" "Address = 10.77.1.$id/32, fd77:1::$id/128" ${lib.optionalString tunnelled ''"MTU = 1280"''} \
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
    # mesh-revoke <host>: lost or compromised host. Drops its key and redeploys every other enrolled host; any it
    # couldn't reach still trusts the key, so nde reports them: redeploy those before trusting the mesh again
    environment.etc."fish/functions/mesh-revoke.fish".text = ''
      function mesh-revoke --description 'remove a host key from the mesh, redeploy the rest'
        set -l kf (mktemp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -q argv[1]; or begin; echo "usage: mesh-revoke host..." >&2; return 1; end
        for h in $argv
          ${jq} --arg h $h 'del(.[$h])' $kf > $kf.new; and mv $kf.new $kf; or return
        end
        ${push}; or return
        set -l rest (${jq} -r 'keys[]' $kf); rm -f $kf
        for m in ${toString (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers))}; set rest (string match -v -- $m $rest); end
        echo "revoked: $argv. Also remove its peers entry (or a phone's whole config) and rotate the gossip secret if it was a host:" >&2
        echo "  sudo rm ${dir}/gossip here and on every host (ssh -t <host> sudo rm ${dir}/gossip), then mesh-enroll" >&2
        ${lib.optionalString (cfg.presharedKeys != null) ''echo "Preshared keys need no rotation: only its own pairs' keys were on it, and they die with its key (apps/mesh.md)" >&2''}
        nde -s $rest; or echo "some hosts still trust the revoked key: redeploy them" >&2
      end
    '';
  })) ];
}
