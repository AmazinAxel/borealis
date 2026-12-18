{ lib, config, ... }: let
  pi = config.boot.loader ? raspberry-pi && config.boot.loader.raspberry-pi.enable; # pi.nix: firmware boots the kernel directly
in {
  # Generic aarch64 SD-card device: tmpfs root, /persist on the card; u-boot extlinux unless pi.nix
  imports = [ ./tmpfs-root.nix ./slim.nix ];

  boot = {
    loader.generic-extlinux-compatible = lib.mkIf (!pi) { # u-boot extlinux boot (grub is off in base.nix)
      enable = true;
      configurationLimit = 2;
    };

    supportedFilesystems = lib.mkForce [ "ext4" ]; # no zfs build
    initrd.supportedFilesystems = lib.mkForce [ "ext4" ];
    # compressed under emulation: zstd's default -10 took ~11s for ~60M, -6 takes ~2s for a 3% bigger file
    initrd.compressorArgs = [ "-6" "-T0" ];

    kernel.sysctl = {
      "vm.dirty_background_bytes" = 32 * 1024 * 1024; # start background writeback
      "vm.dirty_bytes" = 96 * 1024 * 1024; # only block the writer here
      "vm.dirty_expire_centisecs" = 6000; # a page may sit dirty 60s before forced out
      "vm.vfs_cache_pressure" = 50; # keep dentry/inode cache, avoids re-reads
    };
  };

  nixpkgs.hostPlatform = "aarch64-linux";

  services.openssh.enable = true; # journald is volatile (tmpfs-root.nix)

  fileSystems = {
    "/persist" = {
      device = "/dev/disk/by-label/NIXOS_SD";
      fsType = "ext4";
      neededForBoot = true;
      options = [ "noatime" "commit=600" "errors=remount-ro" ];
    };
    "/boot" = lib.mkIf (!pi) { # extlinux kernels
      device = "/persist/boot";
      fsType = "none";
      options = [ "bind" ];
      neededForBoot = true;
      depends = [ "/persist" ];
    };
  };
}
