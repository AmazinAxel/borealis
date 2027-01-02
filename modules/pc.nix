# An x86 PC with Secure Boot, a desktop or not: CachyOS kernel, lanzaboote, zero-cost kernel hardening, no TPM, earlyoom
{ borealis, pkgs, lib, ... }: {
  nixpkgs.overlays = [ borealis.nix-cachyos-kernel.overlays.pinned ];
  # cachyos kernel cache. Accepted risk: lantian (one person's cache) signs the kernel, the alternative is building it on
  # every bump
  nix.settings = {
    extra-substituters = [ "https://cache.lantian.pub/lantian" ];
    extra-trusted-public-keys = [ "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ=" ];
  };

  boot = {
    kernelPackages = lib.mkDefault pkgs.cachyosKernels.linuxPackages-cachyos-latest;
    # kernel self-protection: no slab merging, zeroed allocations, randomized kernel stack and page allocator, no debugfs
    # (a host that needs debugfs appends debugfs=on: the last one wins), strict (synchronous) IOMMU TLB flushes
    kernelParams = [ "slab_nomerge" "init_on_alloc=1" "randomize_kstack_offset=on" "page_alloc.shuffle=1" "debugfs=off" "iommu.strict=1" ];
    initrd.systemd.tpm2.enable = false; # no TPM unlock! dont need
    loader.efi.canTouchEfiVariables = true;
    lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
      configurationLimit = 2;
      settings.editor = false; # no editing the kernel command line at the boot menu
    };
  };

  systemd = {
    oomd.enable = false; # earlyoom already handles OOM
    tpm2.enable = false; # no TPM unlock, faster boot!
    services.systemd-boot-random-seed.enable = false; # faster boot
  };
  services = {
    earlyoom.enable = true; # prevent crashes
    earlyoom.package = pkgs.earlyoom.override { withManpage = false; }; # its man page is pandoc (~480 drvs at eval, docs are off)
    fstrim.enable = false; # nde trims after its gc (/etc/deploy-gc): nothing on a timer
    scx-loader = { # sched_ext scheduler that favors interactive tasks
      enable = true;
      config.default_sched = "scx_lavd";
    };
  };

  environment.persistence."/persist".directories = [
    "/var/lib/systemd/rfkill" # wifi/bt soft block
    "/var/lib/systemd/timers" # persistent timer stamps
    { directory = "/var/lib/sbctl"; mode = "0700"; } # secure boot keys
  ];
}
