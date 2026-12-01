{ lib, config, pkgs, ... }: let
  # Kernel WireGuard instead of tailscaled. Three interfaces, one key per host:
  #   wg0 mesh:  direct p2p between NixOS hosts. wgautomesh gossips the endpoints each peer sees
  #              (the hub sees everyone's public address, so NATed peers punch through) and finds LAN peers.
  #   wg1 hub:   every host and phone to the hub, which forwards between them. Always up: `<host>-relay`
  #              reaches a host whose direct path failed, phones (no wgautomesh) live here only.
  #   wgx exit:  `networkctl up wgx` sends all traffic out through the hub, `networkctl down wgx` stops.
  # Bootstrap: deploy, read `wg show wg0 public-key` into peers.<host>.pubkey, deploy again. Every host
  # needs the same gossip secret in /var/lib/wireguard/gossip (root 0600, e.g. `head -c32 /dev/urandom | base64`).
  cfg = config.borealis.mesh;
  name = config.networking.hostName;
  me = cfg.peers.${name};
  isHub = name == cfg.hub;
  hub = cfg.peers.${cfg.hub};
  keyed = lib.filterAttrs (_: p: p.pubkey != null) cfg.peers;
  others = lib.filterAttrs (n: _: n != name) keyed;
  hosts = lib.filterAttrs (_: p: !p.mobile) keyed;
  ip4 = net: p: "10.77.${toString net}.${toString p.id}";
  ip6 = net: p: "fd77:${toString net}::${toString p.id}";
  key = "/var/lib/wireguard/key";
  mark = 51820; # wireguard's own udp: skips the exit route
  port = { mesh = 51820; hub = 51821; exit = 51822; };
  wg = n: extra: { netdevConfig = { Name = n; Kind = "wireguard"; }; wireguardConfig = { PrivateKeyFile = key; FirewallMark = mark; } // extra; };
  toHub = p: { PublicKey = hub.pubkey; Endpoint = "${hub.endpoint}:${toString p}"; AllowedIPs = [ "0.0.0.0/0" "::/0" ]; PersistentKeepalive = 25; };
  fromHub = net: peers: lib.mapAttrsToList (_: p: { PublicKey = p.pubkey; AllowedIPs = [ "${ip4 net p}/32" "${ip6 net p}/128" ]; }) peers;
  link = extra: { linkConfig.RequiredForOnline = "no"; } // extra;
in {
  options.borealis.mesh = with lib; {
    hub = mkOption { type = types.str; }; # peer with a public address: relay, exit node, endpoint bootstrap
    externalInterface = mkOption { type = types.nullOr types.str; default = null; }; # hub's uplink for exit NAT
    peers = mkOption {
      type = types.attrsOf (types.submodule {
        options = {
          id = mkOption { type = types.ints.between 1 254; }; # 10.77.{0,1,2}.id, fd77:{1,2}::id
          pubkey = mkOption { type = types.nullOr types.str; default = null; }; # null until the host generated its key
          endpoint = mkOption { type = types.nullOr types.str; default = null; }; # hub only: public host or ip ([v6])
          mobile = mkOption { type = types.bool; default = false; }; # phone: stock wireguard app, hub only
        };
      });
    };
  };

  config = {
    assertions = [
      { assertion = cfg.peers ? ${name} && !me.mobile; message = "borealis.mesh.peers.${name} missing or mobile"; }
      { assertion = hub.endpoint != null; message = "borealis.mesh.peers.${cfg.hub}.endpoint unset"; }
      { assertion = isHub -> cfg.externalInterface != null; message = "borealis.mesh.externalInterface unset on the hub"; }
    ];

    environment.systemPackages = [ pkgs.wireguard-tools ];
    systemd.services.wireguard-key = {
      wantedBy = [ "multi-user.target" "systemd-networkd.service" ];
      before = [ "systemd-networkd.service" ];
      unitConfig.ConditionPathExists = "!${key}";
      path = [ pkgs.wireguard-tools ];
      serviceConfig = {
        Type = "oneshot";
        ExecStartPost = "-${config.systemd.package}/bin/networkctl reload"; # first switch: networkd already skipped the keyless netdevs
      };
      script = ''
        umask 027
        mkdir -p /var/lib/wireguard
        chgrp systemd-network /var/lib/wireguard # networkd reads the key as systemd-network
        wg genkey > ${key}.new
        chgrp systemd-network ${key}.new
        mv ${key}.new ${key}
      '';
    };
    environment.persistence."/persist".directories = [{ directory = "/var/lib/wireguard"; group = "systemd-network"; mode = "0750"; }];

    systemd.network = {
      netdevs = {
        "50-wg0" = wg "wg0" { ListenPort = port.mesh; }; # peers come from wgautomesh
        "50-wg1" = wg "wg1" ({ RouteTable = "off"; } // lib.optionalAttrs isHub { ListenPort = port.hub; }) // {
          wireguardPeers = if isHub then fromHub 1 others else lib.optional (hub.pubkey != null) (toHub port.hub);
        };
        "50-wgx" = wg "wgx" (if isHub then { ListenPort = port.exit; } else { RouteTable = mark; }) // {
          wireguardPeers = if isHub then fromHub 2 (lib.filterAttrs (_: p: !p.mobile) others) else lib.optional (hub.pubkey != null) (toHub port.exit);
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

    # exit on: replies to wireguard's udp carry no mark, so reverse path checks would look them up via wgx and drop them
    boot.kernel.sysctl."net.ipv4.conf.all.src_valid_mark" = lib.mkIf (!isHub) 1;
    networking.nftables.tables.wg-mark = lib.mkIf (!isHub) {
      family = "inet";
      content = ''
        chain pre { type filter hook prerouting priority mangle; meta l4proto udp meta mark set ct mark; }
        chain post { type filter hook postrouting priority mangle; meta l4proto udp meta mark ${toString mark} ct mark set meta mark; }
      '';
    };

    services.wgautomesh = {
      enable = true;
      gossipSecretFile = "/var/lib/wireguard/gossip";
      settings = {
        interface = "wg0";
        peers = lib.mapAttrsToList (n: p: {
          inherit (p) pubkey;
          address = ip4 0 p;
          endpoint = if n == cfg.hub then "${hub.endpoint}:${toString port.mesh}" else null;
        }) hosts;
      };
    };
    systemd.services.wgautomesh = rec { # runs while wg0 exists
      wantedBy = [ "sys-subsystem-net-devices-wg0.device" ];
      bindsTo = wantedBy;
      after = wantedBy;
    };

    networking.nat = lib.mkIf isHub {
      enable = true;
      enableIPv6 = true;
      externalInterface = cfg.externalInterface;
      internalInterfaces = [ "wg1" "wgx" ];
    };
    networking.firewall.allowedUDPPorts = [ port.mesh ] ++ lib.optionals isHub [ port.hub port.exit ];

    # names: <host> direct, <host>-relay through the hub, phones by name on the hub net
    networking.hosts = lib.zipAttrs (lib.flatten (lib.mapAttrsToList (n: p:
      if p.mobile then [{ ${ip4 1 p} = n; }] else [{ ${ip4 0 p} = n; } { ${ip4 1 p} = "${n}-relay"; }]
    ) others));

    borealis.tailnet = [ "wg0" "wg1" ];
    services.openssh = {
      openFirewall = false;
      settings.AllowUsers = map (from: "${config.borealis.user}@${from}") [ "10.77.0.0/23" "fd77:1::/64" ];
    };
    networking.firewall.interfaces = lib.genAttrs [ "wg0" "wg1" ] (_: {
      allowedTCPPorts = lib.mkIf config.services.openssh.enable config.services.openssh.ports;
    });
  };
}
