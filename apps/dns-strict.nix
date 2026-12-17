{ config, lib, ... }: {
  # Hosts that never meet a captive portal (servers, home boxes; headless.nix imports it). Never on a roaming desktop:
  # a portal that only allows its own DNS would leave it with no DNS at all.
  services.resolved.settings.Resolve.DNSOverTLS = lib.mkForce "yes"; # authenticated (opportunistic skips the cert check)

  # Strict DoT checks certificate dates: a Pi with no saved clock boots in 1980, DNS fails, and NTP can't resolve its
  # servers. An address needs no DNS.
  networking.timeServers = lib.mkOptionDefault [ "162.159.200.123" ]; # time.cloudflare.com

  # Only resolved speaks plain DNS off the box: anything with its own resolver must go through 127.0.0.53
  networking.nftables.tables.dns-leak = {
    family = "inet";
    content = ''
      chain output {
        type filter hook output priority 0; policy accept;
        oifname "lo" accept
        meta skuid ${toString config.users.users.systemd-resolve.uid} accept # numeric: the build-time ruleset check has no such user
        meta l4proto { tcp, udp } th dport { 53, 853 } drop
      }
    '';
  };
}
