{ lib, config, pkgs, ... }: let
  # Kernel WireGuard instead of tailscaled. Three interfaces, one key per host:
  #   wg0 mesh:  direct p2p between NixOS hosts. wgautomesh gossips the endpoints each peer sees
  #              (the hub sees everyone's public address, so NATed peers punch through) and finds LAN peers.
  #   wg1 hub:   every host and phone to the hub, which forwards between them. Always up: `<host>-relay`
  #              reaches a host whose direct path failed, phones (no wgautomesh) live here only.
  #   wgx exit:  wg-exit.service (flurry's VPN button) sends all traffic out through the hub.
  # Bootstrap: deploy, put `sudo cat /var/lib/wireguard/key.pub` into peers.<host>.pubkey, deploy again. Every host
  # needs the same gossip secret in /var/lib/wireguard/gossip (root 0600, e.g. `head -c32 /dev/urandom | base64`).
  cfg = config.borealis.mesh;
  name = config.networking.hostName;
  me = cfg.peers.${name};
  isHub = name == cfg.hub;
  hub = cfg.peers.${cfg.hub};
  keyed = lib.filterAttrs (_: p: p.pubkey != null) cfg.peers;
  others = lib.filterAttrs (n: _: n != name) keyed;
  hosts = lib.filterAttrs (_: p: !p.mobile) keyed;
  lanSide = !isHub || hub.endpoints.mesh == null; # on a LAN: every host but a datacenter hub
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  key = "/var/lib/wireguard/key";
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  netdev = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  # keepalive holds the NAT open so the hub reaches back in (relay, phones); the exit only carries replies
  toHub = ep: keepalive: { PublicKey = hub.pubkey; Endpoint = ep; AllowedIPs = [ "0.0.0.0/0" "::/0" ]; } // lib.optionalAttrs keepalive { PersistentKeepalive = 25; };
  fromHub = net: peers: lib.mapAttrsToList (_: p: { PublicKey = p.pubkey; AllowedIPs = [ "${ip4 net p}/32" "${ip6 net p}/128" ]; }) peers;
  link = extra: { linkConfig.RequiredForOnline = "no"; } // extra;
  # the bare wg binary: wireguard-tools wraps both tools in a PATH of iptables, iproute2, openresolv and procps (110 MiB)
  wgBin = pkgs.runCommand "wg-${pkgs.wireguard-tools.version}" { disallowedReferences = [ pkgs.wireguard-tools ]; } "install -Dm555 ${pkgs.wireguard-tools}/bin/.wg-wrapped $out/bin/wg";
  meshConnect = pkgs.writeCBin "mesh-connect" (builtins.readFile ./mesh-connect.c);
in {
  options.borealis.mesh = with lib; {
    hub = mkOption { type = types.str; }; # peer reachable from anywhere (public address or UDP tunnel): relay, exit node
    externalInterface = mkOption { type = types.nullOr types.str; default = null; }; # hub's uplink for exit NAT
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

  config = {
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
      unitConfig.RequiresMountsFor = [ "/var/lib/wireguard" ];
      unitConfig.ConditionPathExists = "!${key}";
      path = [ wgBin ];
      serviceConfig = {
        Type = "oneshot";
        ExecStartPost = "-${config.systemd.package}/bin/networkctl reload"; # first switch: networkd already skipped the keyless netdevs
      };
      script = ''
        umask 027
        mkdir -p /var/lib/wireguard
        chgrp systemd-network /var/lib/wireguard # networkd reads the key as systemd-network
        wg genkey > ${key}.new
        wg pubkey < ${key}.new > ${key}.pub
        chgrp systemd-network ${key}.new
        mv ${key}.new ${key}
      '';
    };
    environment.persistence."/persist".directories = [{ directory = "/var/lib/wireguard"; group = "systemd-network"; mode = "0750"; }];

    systemd.network = {
      netdevs = {
        "50-wg0" = netdev "wg0" { ListenPort = port.mesh; }; # peers come from wgautomesh
        "50-wg1" = netdev "wg1" ({ RouteTable = "off"; } // lib.optionalAttrs isHub { ListenPort = port.hub; }) // {
          wireguardPeers = if isHub then fromHub 1 others else lib.optional (hub.pubkey != null && hub.endpoints.hub != null) (toHub hub.endpoints.hub true);
        };
        "50-wgx" = netdev "wgx" (if isHub then { ListenPort = port.exit; } else { RouteTable = mark; }) // {
          wireguardPeers = if isHub then fromHub 2 (lib.filterAttrs (_: p: !p.mobile) others) else lib.optional (hub.pubkey != null && hub.endpoints.exit != null) (toHub hub.endpoints.exit false);
        };
      };
      networks = {
        "50-wg0" = link { matchConfig.Name = "wg0"; address = [ "${ip4 0 me}/24" ]; };
        "50-wg1" = link { matchConfig.Name = "wg1"; address = [ "${ip4 1 me}/24" "${ip6 1 me}/64" ]; };
        "50-wgx" = link ({ matchConfig.Name = "wgx"; } // (if isHub then {
          address = [ "${ip4 2 me}/24" "${ip6 2 me}/64" ];
        } else {
          address = [ "${ip4 2 me}/32" "${ip6 2 me}/128" ];
          linkConfig = { RequiredForOnline = "no"; ActivationPolicy = "manual"; };
          routingPolicyRules = [ # wg-quick's: main table except its default route, then everything else (minus wireguard's own udp) via wgx
            { Table = "main"; SuppressPrefixLength = 0; Family = "both"; Priority = 31000; }
            { FirewallMark = mark; InvertRule = true; Table = mark; Family = "both"; Priority = 31001; }
          ];
        }));
      };
    };

    # exit node toggle for the user (flurry's VPN button): the unit holds wgx up while it runs
    systemd.services.wg-exit = lib.mkIf (!isHub) {
      description = "All traffic through the mesh hub";
      after = [ "systemd-networkd.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${config.systemd.package}/bin/networkctl up wgx";
        ExecStop = "${config.systemd.package}/bin/networkctl down wgx";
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
      serviceConfig.LoadCredential = [ "gossip_secret:/var/lib/wireguard/gossip" ];
      unitConfig.ConditionPathExists = "/var/lib/wireguard/gossip"; # no secret yet (bootstrap): skip instead of a restart loop every 30s; restart wgautomesh once it exists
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
    '') (lib.filterAttrs (_: p: !p.mobile) others)) + "Match all\n");

    borealis.tailnet = [ "wg0" "wg1" ];
    services.openssh = {
      openFirewall = false;
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") [ "10.77.0.0/23" "fd77:1::/64" ];
    };
    networking.firewall.interfaces = lib.genAttrs [ "wg0" "wg1" ] (i: {
      allowedTCPPorts = lib.mkIf config.services.openssh.enable config.services.openssh.ports;
      allowedUDPPorts = lib.optional (i == "wg0") config.services.wgautomesh.settings.gossip_port; # gossip runs over the mesh
    });
  };
}
