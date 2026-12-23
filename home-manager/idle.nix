{ pkgs, ... }: let
  lock = "${pkgs.systemd}/bin/loginctl lock-session";
in {
  # sway sets no logind IdleHint, so logind's IdleAction never fires: swayidle asks logind to lock (flurry handles Lock).
  # A plain unit: home-manager.nix doesn't load HM's swayidle module
  systemd.user.services.swayidle = {
    Unit = { Description = "Lock the session when idle and before sleep"; PartOf = [ "graphical-session.target" ]; After = [ "graphical-session.target" ]; };
    Service = {
      ExecStart = "${pkgs.swayidle}/bin/swayidle -w timeout 300 '${lock}' before-sleep '${lock}'";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
