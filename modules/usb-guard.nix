# USB devices plugged in while the screen is locked get no driver until it is unlocked (attack sticks, fake keyboards).
# What was plugged in before keeps working, and so does what the firmware marks as built in: `fixed` in
# `grep . /sys/bus/usb/devices/*/removable`. flurry tells logind when it locks and unlocks (LockedHint)
{ pkgs, lib, config, ... }: let
  systemd = "${config.systemd.package}/bin";
  watch = pkgs.writeShellScript "usb-guard" ''
    shopt -s nullglob
    new=/sys/module/usbcore/parameters/authorized_default # for controllers that show up later (a Thunderbolt dock's)
    ports() { for f in /sys/bus/usb/devices/usb*/authorized_default; do echo "$1" > "$f"; done; }
    locked() { echo 2 > $new; ports 2; } # built-in devices only
    unlocked() {
      echo -1 > $new; ports 1
      for d in /sys/bus/usb/devices/*/authorized; do # what came meanwhile; its add rules run again, they may refuse it for good
        [ "$(< "$d")" = 0 ] && echo 1 > "$d" && ${systemd}/udevadm trigger -c add "''${d%/authorized}"
      done
      return 0
    }
    prop() { ${systemd}/loginctl show-session "$1" -P "$2"; }
    state() { # $1: a state whose sessions don't count
      for s in $(${systemd}/loginctl list-sessions --no-legend | ${pkgs.gawk}/bin/awk '{ print $1 }'); do
        [ "$(prop "$s" LockedHint)" = yes ] && [ "$(prop "$s" State)" != "''${1-}" ] && { locked; return; }
      done
      unlocked
    }
    login() { # a locked desktop that crashed never says it unlocked: the password typed for the next one does (not greetd's prompt, not ssh)
      [ "$(prop "$1" Class)" = user ] && [ "$(prop "$1" Seat)" = seat0 ] && state closing
    }
    while read -r l; do
      case $l in
        *"'LockedHint': <true>"*) locked ;;
        *"'LockedHint': <false>"*) unlocked ;;
        *".Manager.SessionNew ('"*) l=''${l#*"('"}; login "''${l%%"'"*}" ;;
        *" is owned by "*) state ;; # listening now, or logind restarted and forgot the lock
      esac
    done < <(exec ${pkgs.glib.bin}/bin/gdbus monitor --system --dest org.freedesktop.login1)
    exit 1 # the bus went away: Restart
  '';
in {
  options.borealis.usbGuard = lib.mkOption { type = lib.types.bool; default = false; };
  config.systemd.services.usb-guard = lib.mkIf config.borealis.usbGuard {
    description = "No new USB devices while the screen is locked";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-logind.service" ];
    serviceConfig = {
      ExecStart = watch; Restart = "always"; RestartSec = 2;
      NoNewPrivileges = true; ProtectSystem = "strict"; ProtectHome = true; PrivateTmp = true; PrivateNetwork = true; CapabilityBoundingSet = [ "" ];
      RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" ]; RestrictNamespaces = true; MemoryDenyWriteExecute = true; SystemCallArchitectures = "native";
    };
  };
}
