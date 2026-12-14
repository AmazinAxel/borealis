{ config, lib, pkgs, modulesPath, extendModules, ... }: let
  # Headless 24/7 Raspberry Pi (Zero 2W: variant "02", Pi 4: "4"; set boot.loader.raspberry-pi.variant per host).
  # No u-boot: the Pi firmware loads kernel, initrd and device tree straight from the FAT partition, generations in
  # FIRMWARE/nixos/ (nixos-raspberrypi "kernel" bootloader). Kernel is nixpkgs' mainline one: cached, no arm builds.
  # SD card: FIRMWARE (1G FAT, /boot/firmware, mounted only while a deploy writes it) + NIXOS_SD (ext4, /persist).
  # New card: nix build .#nixosConfigurations.<host>.config.system.build.piImage, flash, then write the secrets onto
  # NIXOS_SD (= /persist) before first boot, root-only: var/lib/iwd/<ssid>.psk, secrets/tailscale-key (one-off,
  # pre-approved auth key), and any state to keep (etc/ssh host keys, var/lib/{tailscale,wireguard,nixos}).
  rpi = config.boot.loader.raspberry-pi;
  outer = config;
  boards = { # mainline device tree -> the name the firmware loads for that board; fw: the boot firmware it can load
    "02" = { dtb = "bcm2837-rpi-zero-2-w.dtb"; as = "bcm2710-rpi-zero-2-w.dtb"; fw = "bootcode.bin start.elf start_*.elf fixup.dat fixup_*.dat"; };
    "4" = { dtb = "bcm2711-rpi-4-b.dtb"; as = "bcm2711-rpi-4-b.dtb"; fw = "start4*.elf fixup4*.dat"; }; # bootcode is in its EEPROM
  };
  board = boards.${rpi.variant};
in {
  imports = [ ./arm.nix ./headless.nix ];

  assertions = [{ assertion = boards ? ${rpi.variant}; message = "pi.nix: boot.loader.raspberry-pi.variant must be one of ${toString (lib.attrNames boards)}"; }];

  boot.loader.raspberry-pi = {
    enable = true;
    bootloader = "kernel";
    configurationLimit = 2; # + the default one: ~100M each (mainline Image is uncompressed)
    # only this board's boot firmware (start*.elf, fixup*.dat): the full package is 77M, mostly vendor kernels and
    # device trees that are never used here (mainline kernel, the generation's device tree). Copied on every deploy
    firmwarePackage = pkgs.runCommandLocal "${pkgs.raspberrypifw.name}-${rpi.variant}" { } ''
      mkdir -p $out/share/raspberrypi/boot
      cd ${pkgs.raspberrypifw}/share/raspberrypi/boot
      cp ${board.fw} $out/share/raspberrypi/boot/
    '';
  };
  # FAT has no journal: files are written beside and renamed (nixos-raspberrypi), then flushed before the switch finishes
  system.build.installBootLoader = lib.mkForce (pkgs.writeShellScript "install-bootloader" ''
    set -e
    ${rpi.firmwarePopulateCmd} -f ${rpi.firmwarePath} -c "$@" # already carries -g <configurationLimit>
    ${pkgs.coreutils}/bin/sync -f ${rpi.firmwarePath}
  '');
  fileSystems."/boot/firmware" = {
    device = "/dev/disk/by-label/FIRMWARE";
    fsType = "vfat";
    options = [ "noatime" "flush" "umask=0077" "noauto" "x-systemd.automount" "x-systemd.idle-timeout=1min" ];
  };

  # only this board's device tree, under the name the firmware looks for; hardware.deviceTree.overlays still apply
  hardware.deviceTree.dtbSource = pkgs.runCommand "rpi-dtb" { } ''
    mkdir -p $out/broadcom
    cp ${config.boot.kernelPackages.kernel}/dtbs/broadcom/${board.dtb} $out/broadcom/${board.as}
  '';

  # config.txt (the loader adds kernel=, os_prefix= and initramfs). Mainline device tree: no dtparam/dtoverlay here.
  hardware.raspberry-pi.config.all.options = lib.mapAttrs (_: value: { enable = true; inherit value; }) {
    arm_64bit = 1;
    arm_boost = 1; # Pi 4: 1.8 GHz where the board allows it
    gpu_mem = 16; # headless: smallest GPU split, loads the small start*_cd.elf firmware
    enable_uart = 0; # no serial console: keeps the core clock free (Zero 2W), nothing printed on boot
    boot_delay = 0;
    disable_splash = 1;
    avoid_warnings = 1;
    disable_fw_kms_setup = 1;
    disable_overscan = 1;
    hdmi_blanking = 2; # HDMI off
    camera_auto_detect = 0; # skip camera / display / HAT probing at boot
    display_auto_detect = 0;
    force_eeprom_read = 0;
    initial_turbo = 60; # full clock from power-on until Linux cpufreq takes over: faster firmware + kernel load
  };

  boot = {
    initrd = {
      includeDefaultModules = false; # SD controller, ext4 and vfat are built in; root needs only this
      availableKernelModules = [ "mmc_block" ];
      systemd = {
        tpm2.enable = false; # no TPM
        settings.Manager.RuntimeWatchdogSec = "15s"; # a hung initrd resets the board too
        # a failed initrd (bad card read after a power cut) reboots to retry instead of waiting at a locked console
        services.emergency.serviceConfig.ExecStart = [ "" "${config.boot.initrd.systemd.package}/bin/systemctl --force reboot" ];
        storePaths = [ "${config.boot.initrd.systemd.package}/bin/systemctl" ];
      };
    };
    kernelModules = [ "reset_gpio" ]; # the wifi power sequencer waits on it; udev only loads it late, holding wifi back ~5s
    # headless: vc4/v3d hold a CMA pool for HDMI that nothing uses; no audio, camera, or bluetooth unless the host enables it
    blacklistedKernelModules = [ "vc4" "v3d" "vchiq" "bcm2835_mmal_vchiq" "bcm2835_v4l2" "bcm2835_isp" "bcm2835_codec"
      "snd_bcm2835" ] ++ lib.optionals (!config.hardware.bluetooth.enable) [ "btbcm" "hci_uart" "bluetooth" ];
    extraModprobeConfig = "options brcmfmac roamoff=1 feature_disable=0x82000"; # help with wifi drops
    kernelParams = [
      "pty.legacy_count=0" # no legacy /dev/ttyp* /dev/ptyp* nodes for udev to process at boot
      "panic=10" # reboot 10s after a panic instead of sitting dead
      "oops=panic" # a half-dead kernel after an oops is worse than a reboot on an unattended server
      "fsck.repair=yes" # after a power cut: repair, never stop for a human
    ];
  };

  # bcm2835 hardware watchdog (15s is its max): a hung kernel or PID 1 resets the board, as does a reboot that stalls
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "15s";
    RebootWatchdogSec = "15s";
  };
  systemd.enableEmergencyMode = false; # a failed unit at boot carries on (ssh still comes up) instead of a dead shell
  systemd.tpm2.enable = false;
  systemd.network.wait-online.timeout = lib.mkForce 30; # brcmfmac probes ~25s into boot: the shared 10s always failed

  networking.wireless.iwd.settings.DriverQuirks = {
    DefaultInterface = "brcmfmac"; # don't recreate wlan0
    PowerSaveDisable = "brcmfmac"; # stops network drops
  };
  hardware.firmware = [ pkgs.raspberrypiWirelessFirmware ]; # needed for wifi to work
  hardware.wirelessRegulatoryDatabase = true; # "failed to load regulatory.db"

  # first boot joins the tailnet with a one-off key from the card (ssh is tailnet-only); skipped once logged in or without it
  services.tailscale.authKeyFile = "/persist/secrets/tailscale-key";
  systemd.services.tailscaled-autoconnect = lib.mkIf config.services.tailscale.enable { # else this alone is a bare unit
    unitConfig.ConditionPathExists = config.services.tailscale.authKeyFile;
  };

  # the logs of the boot before a watchdog reset, panic or power cut are the only clue to it; 20M cap (base.nix)
  services.journald.settings.Journal.Storage = lib.mkForce "persistent";
  # no RTC: keep the last known time across power cuts, so the clock never starts before the last shutdown
  environment.persistence."/persist".directories = [ "/var/lib/systemd/timesync" ];

  systemd.tmpfiles.rules = [ # LEDs off, PWR only exists on some boards
    "w- /sys/class/leds/ACT/trigger - - - - none"
    "w- /sys/class/leds/PWR/trigger - - - - none"
  ];

  # Flashable image of this host. First boot grows NIXOS_SD to the card and registers the store, then it is the host.
  system.build.piImage = (extendModules { modules = [ ({ config, ... }: {
    imports = [ (modulesPath + "/installer/sd-card/sd-image.nix") ];
    disabledModules = [ (modulesPath + "/profiles/all-hardware.nix") ];
    fileSystems."/" = lib.mkForce outer.fileSystems."/"; # keep tmpfs root: NIXOS_SD is /persist (its /nix = /nix)
    fileSystems."/boot/firmware" = lib.mkForce outer.fileSystems."/boot/firmware";
    image.baseName = lib.mkForce "${outer.networking.hostName}-sd";
    sdImage = {
      firmwareSize = 1024;
      populateFirmwareCommands = "${rpi.firmwarePopulateCmd} -c ${config.system.build.toplevel} -f ./firmware";
      populateRootCommands = ""; # secrets never go in the image or the store: written onto NIXOS_SD after flashing
      nixPathRegistrationFile = "/persist/nix-path-registration";
    };
    systemd.services.expand-root-partition.script = lib.mkForce ''
      part=$(${pkgs.util-linux}/bin/findmnt -n -o SOURCE /persist)
      dev=$(${pkgs.util-linux}/bin/lsblk -npo PKNAME "$part")
      num=$(cat /sys/class/block/"$(basename "$part")"/partition) # lsblk pads its columns: sfdisk rejected '2  '
      echo ",+," | ${pkgs.util-linux}/bin/sfdisk -N"$num" --no-reread "$dev"
      ${pkgs.parted}/bin/partprobe
      ${pkgs.e2fsprogs}/bin/resize2fs "$part"
    '';
  }) ]; }).config.system.build.sdImage;
}
