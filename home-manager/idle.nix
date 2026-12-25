{ lib, pkgs, ... }: let
  # Asks flurry to lock and waits until it has (logind's LockedHint). One that is starting or between two runs can't hear it:
  # its own "was locked" mark, so it locks as soon as it is up. One that hangs is killed (a lock it holds stays) and does the
  # same a second later, within logind's 5 s sleep delay: without that the laptop went to sleep unlocked
  lock = pkgs.writeShellScript "lock-session" ''
    PATH=${lib.makeBinPath [ pkgs.systemd pkgs.coreutils ]}
    locked() {
      for ((i = 0; i < $1; i++)); do
        [ "$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1/session/auto org.freedesktop.login1.Session LockedHint)" = "b true" ] && return
        sleep 0.1
      done
      return 1
    }
    mkdir -p "$XDG_RUNTIME_DIR/flurry"; : > "$XDG_RUNTIME_DIR/flurry/locked"
    loginctl lock-session
    locked 15 && exit
    systemctl --user kill -s KILL flurry.service
    locked 25
  '';
in {
  # sway sets no logind IdleHint, so logind's IdleAction never fires: swayidle asks logind to lock (flurry handles Lock).
  # A plain unit: home-manager.nix doesn't load HM's swayidle module
  systemd.user.services.swayidle = {
    Unit = { Description = "Lock the session when idle and before sleep"; PartOf = [ "graphical-session.target" ]; After = [ "graphical-session.target" ]; };
    Service = {
      ExecStart = "${pkgs.swayidle}/bin/swayidle -w timeout 300 ${lock} before-sleep ${lock}";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
