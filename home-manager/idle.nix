{ pkgs, ... }: let
  lock = "${pkgs.systemd}/bin/loginctl lock-session";
  sleep = pkgs.writeShellScript "lock-before-sleep" ''
    # flurry restarting right now can't hear it: its own "was locked" mark, so it locks as soon as it is up
    ${pkgs.systemd}/bin/systemctl --user -q is-active flurry.service || { mkdir -p "$XDG_RUNTIME_DIR/flurry"; : > "$XDG_RUNTIME_DIR/flurry/locked"; }
    exec ${lock}
  '';
in {
  # sway sets no logind IdleHint, so logind's IdleAction never fires: swayidle asks logind to lock (flurry handles Lock).
  # A plain unit: home-manager.nix doesn't load HM's swayidle module
  systemd.user.services.swayidle = {
    Unit = { Description = "Lock the session when idle and before sleep"; PartOf = [ "graphical-session.target" ]; After = [ "graphical-session.target" ]; };
    Service = {
      ExecStart = "${pkgs.swayidle}/bin/swayidle -w timeout 300 '${lock}' before-sleep '${sleep}'";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
