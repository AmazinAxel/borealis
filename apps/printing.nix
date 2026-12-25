# Add a printer (no mDNS discovery, so use its IP from the router or printer menu):
#   sudo lpadmin -p <name> -E -v ipp://<printer-ip>/ipp/print -m everywhere
#   lpoptions -d <name>  # make default
# Test: lp -d <name> <file>; list: lpstat -v; remove: sudo lpadmin -x <name>
# Or use the web UI at http://localhost:631
{ lib, ... }: {
  services.printing = {
    enable = true;
    browsed.enable = false; # CUPS uses ipp
  };
  # nixpkgs lets wheel use cups-pk-helper (a root D-Bus helper for GUI printer settings, unused here) without a password.
  # The first rule to answer wins: ask for it. lpadmin and the web UI don't go through it
  security.polkit.extraConfig = lib.mkBefore ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.opensuse.cupspkhelper.mechanism.all-edit") return polkit.Result.AUTH_ADMIN;
    });
  '';
  # cupsd runs as root with no sandbox upstream and parses what printers and local clients send. No device limits (USB
  # printers), MemoryDenyWriteExecute or SystemCallArchitectures (third-party filters)
  systemd.services.cups.serviceConfig = {
    NoNewPrivileges = true; ProtectSystem = "strict"; ProtectHome = true;
    StateDirectory = "cups"; ReadWritePaths = [ "/var/cache" "/var/spool" "/run/cups" ];
    ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true; ProtectHostname = true;
    RestrictNamespaces = true; RestrictRealtime = true; RestrictSUIDSGID = true; LockPersonality = true;
    RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" "AF_INET" "AF_INET6" ];
    # filters and backends run as cups:lp; DAC_OVERRIDE also reads /etc/shadow for the web UI login
    CapabilityBoundingSet = [ "CAP_CHOWN" "CAP_DAC_OVERRIDE" "CAP_FOWNER" "CAP_FSETID" "CAP_KILL" "CAP_SETUID" "CAP_SETGID" "CAP_AUDIT_WRITE" "CAP_NET_BIND_SERVICE" ];
    SystemCallFilter = [ "@system-service" ];
  };
  environment.persistence."/persist".directories = [ "/var/lib/cups" ]; # printer config
}
