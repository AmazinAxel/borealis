# A lost laptop must not stay an open disk behind a lock screen (laptop.nix). flurry tells logind when it locks and unlocks
# (LockedHint); lock-watch starts and stops a clock on that, which powers the laptop off
{ pkgs, lib, config, ... }: let
  systemd = "${config.systemd.package}/bin";
  limit = config.borealis.lockedPoweroff;
  anyLocked = pkgs.writeShellScript "any-locked" ''
    for s in $(${systemd}/loginctl list-sessions --no-legend | ${pkgs.gawk}/bin/awk '{ print $1 }'); do
      [ "$(${systemd}/loginctl show-session "$s" -P LockedHint)" = yes ] && exit 0
    done
    exit 1
  '';
  lockWatch = pkgs.writeShellScript "lock-watch" ''
    locked() { ${systemd}/systemctl "$1" --no-block locked-poweroff.timer; }
    unlocked() { ${systemd}/systemctl stop --no-block locked-poweroff.timer; }
    exec 3< <(exec ${pkgs.glib.bin}/bin/gdbus monitor --system --dest org.freedesktop.login1)
    read -r _ <&3 # listening: the state now, then every change
    if ${anyLocked}; then locked start; else unlocked; fi # start: one already running keeps its clock
    while read -r l <&3; do
      case $l in
        *"'LockedHint': <true>"*) locked restart ;; # just locked: a new clock, also where a logind restart lost the unlock before it
        *"'LockedHint': <false>"*) unlocked ;;
      esac
    done
    exit 1 # the bus went away: Restart
  '';
in {
  options.borealis.lockedPoweroff = lib.mkOption { type = lib.types.nullOr lib.types.str; default = "12h"; }; # locked this long, asleep or awake: power off, which drops the disk key. null: never
  config = lib.mkIf (limit != null) {
    systemd.services.lock-watch = {
      description = "Limits while the screen is locked";
      wantedBy = [ "multi-user.target" ];
      after = [ "systemd-logind.service" ];
      serviceConfig = {
        ExecStart = lockWatch; Restart = "always"; RestartSec = 2;
        NoNewPrivileges = true; ProtectSystem = "strict"; ProtectHome = true; PrivateTmp = true; PrivateNetwork = true;
        RestrictAddressFamilies = [ "AF_UNIX" ]; MemoryDenyWriteExecute = true;
      };
    };
    boot.kernelModules = [ "rtc_cmos" ]; # the alarm's clock: without it the timer can't start
    # counts asleep too and wakes the laptop for it (RTC). A long job behind the lock: `sudo systemctl stop locked-poweroff.timer`
    systemd.timers.locked-poweroff.timerConfig = { OnActiveSec = limit; WakeSystem = true; AccuracySec = "1min"; RemainAfterElapse = false; };
    systemd.services.locked-poweroff = {
      description = "Power off: locked too long";
      serviceConfig = { Type = "oneshot"; ExecCondition = anyLocked; ExecStart = "${systemd}/systemctl start --no-block --job-mode=replace-irreversibly poweroff.target"; };
    };
  };
}
