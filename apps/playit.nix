# playit agent: the only way in from outside on these hosts, so retried every 5 s forever, not 5 starts in 10 s
{ lib, pkgs, ... }: {
  services.playit = {
    enable = true;
    # agent + CLI only: playit-gui drags vulkan, wayland and libxcb in (~38M of closure)
    package = lib.mkDefault (let full = pkgs.playit; in
      pkgs.runCommand full.name { inherit (full) meta; disallowedReferences = [ full ]; }
        "install -Dm555 -t $out/bin ${full}/bin/playitd ${full}/bin/playit-cli");
  };
  systemd.services.playit = {
    serviceConfig = lib.mapAttrs (_: lib.mkDefault) {
      NoNewPrivileges = true; PrivateTmp = true; PrivateDevices = true; ProtectHome = true;
      ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true;
      LockPersonality = true; RestrictNamespaces = true; RestrictRealtime = true; RestrictSUIDSGID = true;
      SystemCallArchitectures = "native"; CapabilityBoundingSet = ""; RestrictAddressFamilies = [ "AF_INET" "AF_INET6" "AF_UNIX" ];
    } // { MemoryMax = "48M"; RestartSec = "5s"; };
    startLimitIntervalSec = 0;
  };
}
