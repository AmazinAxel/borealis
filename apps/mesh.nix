{ lib, config, pkgs, ... }: let
  # Kernel WireGuard instead of tailscaled. Three interfaces, one key per host:
  #   wg0 mesh:  direct p2p between NixOS hosts. wgautomesh gossips the endpoints each peer sees
  #              (the hub sees everyone's public address, so NATed peers punch through) and finds LAN peers.
  #   wg1 hub:   every host and phone to the hub, which forwards between them. Always up: `<host>-relay`
  #              reaches a host whose direct path failed, phones (no wgautomesh) live here only.
  #   wgx exit:  wg-exit.service (flurry's VPN button) sends all traffic out through the hub.
  # New host: add peers.<host>.id, `nde <host>`, then `mesh-enroll <host>` (desktops): it copies the gossip secret
  # (/var/lib/wireguard/gossip, root 0600; made on the first run) to the host if missing, writes its public key into
  # <borealis.flake>/mesh-keys.json (read via keysFile) and redeploys every enrolled host live.
  cfg = config.borealis.mesh;
  name = config.networking.hostName;
  me = cfg.peers.${name};
  isHub = name == cfg.hub;
  hub = cfg.peers.${cfg.hub};
  keyed = lib.filterAttrs (_: p: p.pubkey != null) cfg.peers;
  others = lib.filterAttrs (n: _: n != name) keyed;
  hosts = lib.filterAttrs (_: p: !p.mobile) keyed;
  otherHosts = lib.filterAttrs (n: _: n != name) hosts;
  lanSide = !isHub || hub.endpoints.mesh == null; # on a LAN: every host but a datacenter hub
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  dir = "/var/lib/wireguard";
  key = "${dir}/key";
  networkctl = "${config.systemd.package}/bin/networkctl";
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  netdev = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  addrs = net: p: subnet: [ "${ip4 net p}/${if subnet then "24" else "32"}" "${ip6 net p}/${if subnet then "64" else "128"}" ];
  # keepalive holds the NAT open so the hub reaches back in (relay, phones); the exit only carries replies. none until the hub has a key
  toHub = ep: keepalive: lib.optional (hub.pubkey != null && ep != null)
    ({ PublicKey = hub.pubkey; Endpoint = ep; AllowedIPs = [ "0.0.0.0/0" "::/0" ]; } // lib.optionalAttrs keepalive { PersistentKeepalive = 25; });
  fromHub = net: peers: lib.mapAttrsToList (_: p: { PublicKey = p.pubkey; AllowedIPs = addrs net p false; }) peers;
  link = n: extra: { matchConfig.Name = n; linkConfig.RequiredForOnline = "no"; } // extra;
  # the bare wg binary: wireguard-tools wraps both tools in a PATH of iptables, iproute2, openresolv and procps (110 MiB)
  wgBin = pkgs.runCommand "wg-${pkgs.wireguard-tools.version}" { disallowedReferences = [ pkgs.wireguard-tools ]; } "install -Dm555 ${pkgs.wireguard-tools}/bin/.wg-wrapped $out/bin/wg";
  meshConnect = pkgs.writeCBin "mesh-connect" (builtins.readFile ./mesh-connect.c);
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
          # hub only: "host:port" per interface, default endpoint + the listen port. Behind NAT, a UDP tunnel (playit)
          # maps its own address per port: set hub and exit to it, mesh = null (tunnelled wg0 would gossip the tunnel's
          # local source as everyone's endpoint), and the hub finds LAN peers like any other host
          endpoints = genAttrs [ "mesh" "hub" "exit" ] (n: mkOption { type = types.nullOr types.str; default = null; });
        };
        config.endpoints = mkIf (config.endpoint != null) (mapAttrs (_: p: mkDefault "${config.endpoint}:${toString p}") port);
      }));
    };
  };

  config = lib.mkMerge [ (lib.mkIf (cfg.keysFile != null) {
    borealis.mesh.peers = lib.mapAttrs (_: k: { pubkey = lib.mkDefault k; }) (lib.importJSON cfg.keysFile);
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
    systemd.tmpfiles.rules = [ "z ${dir} 0751 - systemd-network -" "z ${key}.pub 0644 - - -" ]; # hosts keyed before 0751

    systemd.network = {
      netdevs = {
        "50-wg0" = netdev "wg0" { ListenPort = port.mesh; }; # peers come from wgautomesh
        "50-wg1" = netdev "wg1" ({ RouteTable = "off"; } // lib.optionalAttrs isHub { ListenPort = port.hub; }) // {
          wireguardPeers = if isHub then fromHub 1 others else toHub hub.endpoints.hub true;
        };
        "50-wgx" = netdev "wgx" (if isHub then { ListenPort = port.exit; } else { RouteTable = mark; }) // {
          wireguardPeers = if isHub then fromHub 2 otherHosts else toHub hub.endpoints.exit false;
        };
      };
      networks = {
        "50-wg0" = link "wg0" { address = [ "${ip4 0 me}/24" ]; };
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
    systemd.services.wg-exit = lib.mkIf (!isHub) {
      description = "All traffic through the mesh hub";
      after = [ "systemd-networkd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${networkctl} up wgx";
        ExecStop = "${networkctl} down wgx";
      };
    };
    security.polkit.extraConfig = lib.mkIf (!isHub && config.security.polkit.enable) ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" && action.lookup("unit") == "wg-exit.service" && subject.user == "${config.borealis.user}") {
          return polkit.Result.YES;
        }
      });
    '';

    # exit on: wireguard's own udp replies arrive unmarked, so a strict reverse path check looks their source up
    # via wgx and drops them; loose only asks for any route back (no per-packet mark bookkeeping)
    networking.firewall.checkReversePath = lib.mkIf (!isHub) "loose";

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
      path = lib.mkForce [ wgBin ];
      serviceConfig.LoadCredential = [ "gossip_secret:${dir}/gossip" ];
      unitConfig.ConditionPathExists = "${dir}/gossip"; # no secret yet (bootstrap): skip instead of a restart loop every 30s; restart wgautomesh once it exists
    };

    networking.nat = lib.mkIf isHub {
      enable = true;
      enableIPv6 = true;
      externalInterface = cfg.externalInterface;
      internalInterfaces = [ "wg1" "wgx" ];
    };
    # forwarding is on for the NAT: without a forward filter anything that reaches ens18 routes into the mesh.
    # only hub peers (relay between them, exit to the internet) may be forwarded; replies ride conntrack
    networking.firewall.filterForward = isHub;
    networking.firewall.extraForwardRules = lib.mkIf isHub ''iifname { "wg1", "wgx" } accept'';
    networking.firewall.allowedUDPPorts = [ port.mesh ] ++ lib.optionals isHub [ port.hub port.exit ];

    # names: <host> direct, <host>-relay through the hub, phones by name on the hub net
    networking.hosts = lib.zipAttrs (lib.flatten (lib.mapAttrsToList (n: p:
      if p.mobile then [{ ${ip4 1 p} = n; }] else [{ ${ip4 0 p} = n; } { ${ip4 1 p} = "${n}-relay"; }]
    ) others));

    # `ssh <host>`: direct and relay raced, first to connect wins (mesh-connect.c); a master (fish.nix) then reuses it.
    # x86_64 only: compiled on the build host, never under emulation for the Pis (they keep plain direct names)
    programs.ssh.extraConfig = lib.mkIf pkgs.stdenv.hostPlatform.isx86_64 (lib.concatStrings (lib.mapAttrsToList (n: p: ''
      Match host ${n}
        ProxyCommand ${meshConnect}/bin/mesh-connect %p 10000 ${ip4 0 p} ${ip4 1 p}
        ProxyUseFdpass yes
    '') otherHosts) + "Match all\n");

    borealis.tailnet = [ "wg0" "wg1" ];
    services.openssh = {
      openFirewall = false;
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") [ "10.77.0.0/23" "fd77:1::/64" ];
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
    install = "sudo sh -c 'install -m 600 -o root -g root \\\"\\$1\\\" ${dir}/gossip && rm \\\"\\$1\\\"; systemctl restart wgautomesh 2>/dev/null; true' sh \\\"\\$XDG_RUNTIME_DIR/mesh-gossip\\\"";
  in {
    environment.etc."fish/functions/mesh-enroll.fish".text = ''
      function mesh-enroll --description 'copy the mesh gossip secret, collect public keys, redeploy'
        set -l hosts $argv; set -q hosts[1]; or set hosts ${toString (lib.attrNames (lib.filterAttrs (_: p: !p.mobile) cfg.peers))}
        test -e ${keys}; or echo '{}' > ${keys}; or return
        sudo test -e ${dir}/gossip; or sudo sh -c 'umask 077; head -c32 /dev/urandom | base64 > ${dir}/gossip'; or return
        set -l secret (sudo cat ${dir}/gossip); or return
        set -l changed
        for h in $hosts
          set -l run ssh -t ${config.borealis.user}@$h; test $h = ${name}; and set run fish -c
          if not $run "test -e ${dir}/gossip"
            echo "$h: copying gossip secret" >&2
            printf '%s\n' $secret | $run 'umask 077; cat > $XDG_RUNTIME_DIR/mesh-gossip'; and $run "${install}"; or begin; echo "$h: gossip copy failed" >&2; continue; end
          end
          set -l pub ($run "cat ${key}.pub" | string trim); test -n "$pub"; or begin; echo "$h: no key yet, nde it first" >&2; continue; end
          test "$pub" = (${jq} -r --arg h $h '.[$h] // ""' ${keys}); and continue
          ${jq} --arg h $h --arg k $pub '.[$h] = $k' ${keys} > ${keys}.new; and mv ${keys}.new ${keys}; or return
          set -a changed $h
        end
        set -q changed[1]; or begin; echo "no new keys" >&2; return; end
        echo "new keys: $changed" >&2
        git -C ${config.borealis.flake} add -N mesh-keys.json
        set -l enrolled (${jq} -r 'keys[]' ${keys})
        for m in ${toString (lib.attrNames (lib.filterAttrs (_: p: p.mobile) cfg.peers))}; set enrolled (string match -v -- $m $enrolled); end # phones: no nde
        nde -s $enrolled
      end
    '';
  })) ];
}
