{ pkgs, config, ... }: let
  # AC mode only when plugged in and full, battery mode otherwise (including while charging)
  tlpMode = pkgs.writeShellScript "tlp-mode" ''
    bat=(/sys/class/power_supply/BAT*) # no subshell; the first battery if there are several
    read -r cap < "$bat/capacity"
    read -r status < "$bat/status"
    read -r cur 2>/dev/null < /run/tlp/manual_mode
    case "$status" in
      Full|"Not charging") mode=ac pp=0 ;;
      # stay ac while topping off at 99% so it doesn't flap
      Charging|Unknown) [ "$cap" -ge 100 ] || [ "$cur" = 0 ] && mode=ac pp=0 || mode=bat pp=1 ;;
      *) mode=bat pp=1 ;;
    esac
    # skip if tlp already holds this mode, battery emits change events every ~1%
    [ "$cur" = "$pp" ] && exit 0
    exec ${pkgs.tlp}/bin/tlp $mode
  '';
in {
  imports = [ ./desktop.nix ./lock-limits.nix ];
  home-manager.users.${config.borealis.user}.imports = [ ../home-manager/laptop.nix ];

  boot.initrd = {
    includeDefaultModules = false;
    compressorArgs = [ "-19" "-T0" ];
  };

  environment.persistence."/persist".directories = [
    { directory = "/var/lib/bluetooth"; mode = "0700"; } # bt paired devices
  ];

  systemd.tmpfiles.rules = [ "z /persist/var/lib/bluetooth 0700 root root -" ]; # impermanence mode only applies on creation

  # The text consoles (Ctrl+Alt+F2 works at the lock screen too) and greetd: no finger alone and 8 s per wrong password, or
  # they'd sidestep the lock screen's limits on tries
  security.pam.services.login = { fprintAuth = false; failDelay = { enable = true; delay = 8000000; }; };
  security.sudo-rs.extraConfig = "Defaults timestamp_timeout=1"; # not 15 min of root for whoever takes an open laptop, or a program in that terminal

  # flaws nixpkgs doesn't fix yet, in the two daemons that parse radio frames: only the daemons, not the library everything links.
  # Delete each once nixpkgs has bluez 5.88 / an iwd after 3.12
  networking.wireless.iwd.package = pkgs.iwd.overrideAttrs (o: { patches = o.patches ++ [ ../apps/iwd-eap-tls.patch ]; }); # CVE-2026-156847
  hardware.bluetooth = {
    package = pkgs.bluez.overrideAttrs (o: { # CVE-2026-80186, -85218 and more
      version = "5.88";
      src = pkgs.fetchFromGitHub { owner = "bluez"; repo = "bluez"; rev = "5.88"; hash = "sha256-1ED8XgGeUAQf/aiRqIhn3Y6fkm0wggUIDKWwORE2alw="; };
      patches = [ ]; # readline's link flags (don't apply), a fix 5.88 has
      postInstall = builtins.replaceStrings [ "install -Dm755 attrib/gatttool $out/bin/gatttool" ] [ "" ] o.postInstall; # gone in 5.88
    });
    enable = true;
    powerOnBoot = false;
    settings.General = {
      Experimental = true; # battery reporting
      FastConnectable = true;
      JustWorksRepairing = "never";
      Privacy = "device";
    };
    settings.Policy = {
      ReconnectAttempts = 7;
      ReconnectIntervals = "1,2,4,8,16,32,64";
    };
  };

  systemd = {
    sleep.settings.Sleep = { # hibernation is broken on laptops
      AllowHibernation = "no";
      AllowSuspendThenHibernate = "no";
      AllowHybridSleep = "no";
    };
    network.wait-online.enable = false; # nothing here needs network-online
    services.tlp.serviceConfig.ExecStartPost = "${tlpMode}"; # no udev event if already full at boot
  };

  services = {
    logind.settings.Login.HandleLidSwitchDocked = "lock"; # with an external screen: no sleep, but locked
    # only power button, lid and the clock (lock-limits.nix) can wake from sleep
    udev.extraRules = ''
      ACTION=="add|change", SUBSYSTEM=="pci", ATTR{class}=="0x0c0330", ATTR{power/wakeup}="disabled"
      ACTION=="add|change", SUBSYSTEM=="pci", ATTR{class}=="0x060400", ATTR{power/wakeup}="disabled"

      # flurry writes the backlight directly (video group), no logind round trip
      ACTION=="add", SUBSYSTEM=="backlight", RUN+="${pkgs.coreutils}/bin/chgrp video /sys/class/backlight/%k/brightness", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/backlight/%k/brightness"
      # flurry drives the mute LED from the default sink, any output (the kernel trigger only sees the codec)
      ACTION=="add", SUBSYSTEM=="leds", KERNEL=="hda::mute", ATTR{trigger}="none", ATTR{brightness}="1", RUN+="${pkgs.coreutils}/bin/chgrp audio /sys/class/leds/%k/brightness", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys/class/leds/%k/brightness"

      # runs after tlp's own 85-tlp.rules
      ACTION=="change", SUBSYSTEM=="power_supply", KERNEL=="BAT*", RUN+="${tlpMode}"
    '';

    # no upower: flurry reads the battery from sysfs and warns at low levels itself (no batsignal)

    tlp = {
      enable = true;
      settings = {
        TLP_PROFILE_DEFAULT = "BAL"; # bat profile until tlp-mode picks
        TLP_AUTO_SWITCH = 0; # tlp-mode sets manual mode, auto/resume keep it

        CPU_ENERGY_PERF_POLICY_ON_AC = "performance";
        CPU_ENERGY_PERF_POLICY_ON_BAT = "power";
        CPU_BOOST_ON_AC = 1;
        CPU_BOOST_ON_BAT = 0;

        PLATFORM_PROFILE_ON_BAT = "low-power";
        PCIE_ASPM_ON_BAT = "powersupersave";
        USB_EXCLUDE_PHONE = 1; # a plugged-in phone is tethering, idle wakeups would add latency

        # causes crackling noises otherwise
        SOUND_POWER_SAVE_ON_AC = 0;
        SOUND_POWER_SAVE_ON_BAT = 0;
        SOUND_POWER_SAVE_CONTROLLER = "N";
      };
    };
  };
}
