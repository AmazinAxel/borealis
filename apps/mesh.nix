{ lib, config, pkgs, ... }: let
  # Kernel WireGuard mesh, one key per host:
  #   wg0: direct links between NixOS hosts; wgautomesh gossips endpoints and finds LAN peers
  #   wg1: every host and phone through the hub. `<host>` (its wg1 address) goes over wg0 while a direct link is up
  #   wgx: exit node (wg-exit.service, flurry's VPN button)
  # New host: add peers.<host>.id, then `mesh-provision` before first boot or `mesh-enroll` once it runs.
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
  lanSide = !isHub || hub.endpoints.mesh == null; # on a LAN: every host but a datacenter hub
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  dir = "/var/lib/wireguard";
  key = "${dir}/key";
  networkctl = "${config.systemd.package}/bin/networkctl";
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  netdev = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; } // lib.optionalAttrs (n != "wg0" && tunnelled) { MTUBytes = "1280"; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  # hub behind a UDP tunnel (playit): 1280 fits inside any tunnel's wrapping, oversized packets stalled transfers
  tunnelled = hub.endpoint == null && hub.endpoints.mesh == null;
  addrs = net: p: subnet: [ "${ip4 net p}/${if subnet then "24" else "32"}" "${ip6 net p}/${if subnet then "64" else "128"}" ];
  # keepalive holds the NAT open for the relay; the exit only carries replies
  toHub = ep: keepalive: allowed: lib.optional (hub.pubkey != null && ep != null)
    ({ PublicKey = hub.pubkey; Endpoint = ep; AllowedIPs = allowed; } // lib.optionalAttrs keepalive { PersistentKeepalive = 25; });
  fromHub = net: peers: lib.mapAttrsToList (_: p: { PublicKey = p.pubkey; AllowedIPs = addrs net p false; }) peers;
  link = n: extra: { matchConfig.Name = n; linkConfig.RequiredForOnline = "no"; } // extra;
  # the bare wg binary: wireguard-tools' wrapper pulls in iptables, iproute2, openresolv and procps (110 MiB)
  wgBin = pkgs.runCommand "wg-${pkgs.wireguard-tools.version}" { disallowedReferences = [ pkgs.wireguard-tools ]; } "install -Dm555 ${pkgs.wireguard-tools}/bin/.wg-wrapped $out/bin/wg";
  # wgautomesh, patched: each peer's relay address (10.77.1.N) routes over wg0 (table 77) while its handshake is
  # under 130s, so one name per host works at home and away. Also silences errno 89/126, the normal state of a
  # peer with no direct path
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
  set = xs: "{ ${lib.concatStringsSep ", " xs} }";
  # trusted sources over wg0 (pinned to their keys) and wg1 (only the hub could forge these)
  trusted4 = lib.concatLists (lib.mapAttrsToList (_: p: [ (ip4 0 p) (ip4 1 p) ]) trusted);
  trusted6 = lib.mapAttrsToList (_: p: ip6 1 p) trusted;
  tcpSet = ports: set (map toString ports);
in {
  options.borealis.mesh = with lib; {
    hub = mkOption { type = types.str; }; # peer reachable from anywhere (public address or UDP tunnel): relay, exit node
    externalInterface = mkOption { type = types.nullOr types.str; default = null; }; # hub's uplink for exit NAT
    keysFile = mkOption { type = types.nullOr types.path; default = null; }; # { host = pubkey; } written by mesh-enroll: set ./mesh-keys.json at the flake root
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
    ];

    systemd.services.wireguard-key = {
      wantedBy = [ "multi-user.target" ];
      # after networkd, not before: ordering it first deadlocked the reload. networkd skips keyless netdevs until then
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
    systemd.tmpfiles.rules = [ "z ${dir} 0751 - systemd-network -" "z ${key}.pub 0644 - - -" ]; # hosts keyed before 0751

    systemd.network = {
      netdevs = {
        "50-wg0" = netdev "wg0" { ListenPort = port.mesh; } // {
          # AllowedIPs here, not from wgautomesh: it skips peers with a fresh handshake, so ones lost on a networkd restart never came back
          wireguardPeers = lib.mapAttrsToList (_: p: { PublicKey = p.pubkey; AllowedIPs = [ "${ip4 0 p}/32" "${ip4 1 p}/32" ]; }) otherHosts;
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

    # exit users only: wireguard's unmarked replies fail a strict check through wgx
    networking.firewall.checkReversePath = lib.mkIf (!isHub && me.trusted) "loose";
    # WireGuard already pins wg0 sources to their keys, and relay addresses arrive there while a direct link is up
    networking.firewall.extraReversePathFilterRules = ''iifname "wg0" accept'';

    nixpkgs.overlays = [ wgautomeshOverlay ];
    services.wgautomesh = {
      enable = true;
      logLevel = "warn"; # info logs every endpoint attempt
      # the secret comes in as a credential instead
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
      # parses gossip from every peer with CAP_NET_ADMIN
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
    # forwarding is on for the NAT, so only relay and exit traffic may be forwarded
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
    # new connections over the mesh only from trusted peers, bar gossip and openPorts. Its own table runs before the
    # NixOS firewall, so ports opened on borealis.meshInterfaces stay trusted-only
    networking.nftables.tables.mesh-trust = {
      family = "inet";
      content = ''
        chain input {
          type filter hook input priority filter - 1; policy accept;
          iifname != { "wg0", "wg1" } accept
          ct state != new accept
          iifname "wg0" udp dport ${toString config.services.wgautomesh.settings.gossip_port} accept
          ${lib.optionalString (me.openPorts != [ ]) "tcp dport ${tcpSet me.openPorts} accept"}
          ${lib.optionalString (trusted != { }) "ip saddr ${set trusted4} accept"}
          ${lib.optionalString (trusted != { }) "ip6 saddr ${set trusted6} accept"}
          drop
        }
      '';
    };
    # tunnelled hub: playit delivers wg1/wgx on loopback, so those ports stay shut on its LAN
    networking.firewall.allowedUDPPorts = [ port.mesh ] ++ lib.optionals (isHub && !tunnelled) [ port.hub port.exit ];

    # <host> = its relay address
    networking.hosts = lib.zipAttrs (lib.mapAttrsToList (n: p: { ${ip4 1 p} = n; }) others);

    borealis.meshInterfaces = [ "wg0" "wg1" ];
    services.openssh = {
      openFirewall = false;
      # second gate behind the mesh-trust table (whole ranges until any key exists)
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") (if trusted != { } then trusted4 ++ trusted6 else [ "10.77.0.0/23" "fd77:1::/64" ]);
    };
    networking.firewall.interfaces = lib.genAttrs [ "wg0" "wg1" ] (i: {
      allowedTCPPorts = lib.mkIf config.services.openssh.enable config.services.openssh.ports;
      allowedUDPPorts = lib.optional (i == "wg0") config.services.wgautomesh.settings.gossip_port; # gossip runs over the mesh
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
    gid = toString config.ids.gids.systemd-network;
    install = "sudo sh -c 'install -m 600 -o root -g root \\\"\\$1\\\" ${dir}/gossip && rm \\\"\\$1\\\"; systemctl restart wgautomesh 2>/dev/null; true' sh \\\"\\$XDG_RUNTIME_DIR/mesh-gossip\\\"";
  in {
    environment.etc."fish/functions/mesh-enroll.fish".text = ''
      function mesh-enroll --description 'copy the mesh gossip secret, collect public keys, redeploy'
        set -l kf (mktemp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -l hosts $argv; set -q hosts[1]; or set hosts ${hostNames}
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
        for m in ${mobileNames}; set enrolled (string match -v -- $m $enrolled); end # phones: no nde
        nde -s $enrolled
      end
    '';
    # mesh-provision <host> <root>: key a new host on its mounted /persist before first boot, so it joins as it boots
    environment.etc."fish/functions/mesh-provision.fish".text = ''
      function mesh-provision --description 'make a new host mesh key on its /persist before first boot'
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
        test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' $kf); and begin; echo "$h: already enrolled" >&2; return; end
        ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
        ${push}; or return
        set -l rest (string match -v -- $h (${jq} -r 'keys[]' $kf)); rm -f $kf
        for m in ${mobileNames}; set rest (string match -v -- $m $rest); end
        echo "$h enrolled; redeploying $rest" >&2
        nde -s $rest
      end
    '';
    # mesh-phone <phone>: WireGuard app config as a QR code, with a new key that never touches disk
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
        ${jq} --arg h $h --arg k $pub '.[$h] = $k' $kf > $kf.new; and mv $kf.new $kf; or return
        ${push}; or return
        rm -f $kf
        printf '%s\n' "[Interface]" "PrivateKey = $priv" "Address = 10.77.1.$id/32, fd77:1::$id/128" ${lib.optionalString tunnelled ''"MTU = 1280"''} \
          "[Peer]" "PublicKey = ${hub.pubkey}" "Endpoint = ${hub.endpoints.hub}" "AllowedIPs = 10.77.1.0/24, fd77:1::/64" "PersistentKeepalive = 25" \
          | ${pkgs.qrencode}/bin/qrencode -t ansiutf8
        set -e priv
        read -P "scan it in the WireGuard app, then press enter: " -l ok
        clear; printf '\e[3J'; set -q TMUX; and tmux clear-history # the key stays out of the scrollback
        echo "redeploying the hub..." >&2
        nde -s ${cfg.hub}''}
      end
    '';
    # mesh-revoke <host>: drop a lost host's key and redeploy the rest
    environment.etc."fish/functions/mesh-revoke.fish".text = ''
      function mesh-revoke --description 'remove a host key from the mesh, redeploy the rest'
        set -l kf (mktemp); ${pull}; or return # the build host's copy: nde builds its checkout
        set -q argv[1]; or begin; echo "usage: mesh-revoke host..." >&2; return 1; end
        for h in $argv
          ${jq} --arg h $h 'del(.[$h])' $kf > $kf.new; and mv $kf.new $kf; or return
        end
        ${push}; or return
        set -l rest (${jq} -r 'keys[]' $kf); rm -f $kf
        for m in ${mobileNames}; set rest (string match -v -- $m $rest); end
        echo "revoked: $argv. Also remove its peers entry (or a phone's whole config) and rotate the gossip secret if it was a host:" >&2
        echo "  sudo rm ${dir}/gossip here and on every host (ssh -t <host> sudo rm ${dir}/gossip), then mesh-enroll" >&2
        nde -s $rest; or echo "some hosts still trust the revoked key: redeploy them" >&2
      end
    '';
  })) ];
}
