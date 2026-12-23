# playit agent: the only way in from outside on these hosts, so retried every 5 s forever, not 5 starts in 10 s
{ lib, pkgs, ... }: {
  services.playit = {
    enable = true;
    # agent + CLI only: playit-gui drags vulkan, wayland and libxcb in (~38M of closure)
    package = lib.mkDefault (let full = pkgs.playit; in
      pkgs.runCommand full.name { inherit (full) meta; disallowedReferences = [ full ]; }
        "install -Dm555 -t $out/bin ${full}/bin/playitd ${full}/bin/playit-cli");
  };
  systemd.services.playit = { # nixpkgs' unit sandboxes the rest
    serviceConfig = { MemoryDenyWriteExecute = lib.mkDefault true; MemoryMax = "48M"; RestartSec = "5s"; };
    startLimitIntervalSec = 0;
  };
}
