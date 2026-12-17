{ config, pkgs, lib, ... }: {
  # Servers: smallest closure for fast remote deploys, plus hardening with a small speed cost
  imports = [ ./slim.nix ../apps/dns-strict.nix ];
  system.forbiddenDependenciesRegexes = [ "perl" ]; # fail the build if perl sneaks back in (desktop apps need it)
  # su's X11 cookie forwarding: xauth and the X11 libraries on a server without X
  systemd.suppressedSystemUnits = [ "systemd-backlight@.service" ]; # no screen: no brightness to restore
  systemd.coredump.enable = false; # nobody debugs crash dumps on a server (and / is tmpfs)
  security.pam.services = lib.genAttrs [ "su" "su-l" ] (_: { forwardXAuth = lib.mkForce false; });
  services.lvm.enable = false;
  fonts.fontconfig.enable = false;
  xdg.icons.enable = false;
  environment.stub-ld.enable = false;
  # nothing here unlocks or measures with a TPM: no tpm2 units, initrd modules or libraries
  boot.initrd.systemd.tpm2.enable = lib.mkDefault false; # a server that unlocks with its TPM turns these back on
  systemd.tpm2.enable = lib.mkDefault false;
  console.enable = false; # keymap us and kernel font are the kernel's own defaults: no kbd, no vconsole setup at boot
  # oomd only acts on slices with ManagedOOM*, which nothing sets unless one of these is on: else an idle daemon at boot
  systemd.oomd.enable = lib.mkDefault (with config.systemd.oomd; enableRootSlice || enableSystemSlice || enableUserSlices);

  boot.kernelParams = [
    "slab_nomerge" # heap overflows can't spill into other caches
    "randomize_kstack_offset=on"
    "page_alloc.shuffle=1"
    "debugfs=off"
    # THP here is madvise-only and nothing on a server madvises, yet khugepaged still raises min_free_kbytes
    # for them at boot: 44 MB of a 2 GB host kept free instead of the kernel's 5.4 (512 MB: 25 instead of 2.8)
    "transparent_hugepage=never"
    # KFENCE (kernel heap bug detector) samples an allocation every 100 ms and its timer wakes an idle CPU to do it:
    # 10 wakeups/s, a third of what was left on an idle 1 vCPU VM (37 to 25 context switches/s). Deferrable: it
    # samples whenever the CPU is awake anyway, so a busy server is checked as often as before
    "kfence.deferrable=1"
  ] ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "vsyscall=none";
  boot.kernel.sysctl = lib.mapAttrs (_: lib.mkOverride 900) {
    "net.core.bpf_jit_harden" = 2;
    "kernel.yama.ptrace_scope" = 2; # only root can ptrace
    "kernel.perf_event_paranoid" = 3;
    "kernel.io_uring_disabled" = 2; # large attack surface, nothing here uses it
    "vm.unprivileged_userfaultfd" = 0;
  } // lib.optionalAttrs config.zramSwap.enable {
    # base.nix's 125 (desktop zram tuning) puts 1.25 % of RAM between watermarks: under pressure kswapd keeps up to
    # min + 2.5 % free, 54 MB of a 2 GB host that no process or cache gets (92 with the THP reserve). The kernel's 10:
    # 9 MB. Measured, 2 GB 1 vCPU VM. The cost: kswapd wakes later, so a burst of allocations reclaims (compresses to
    # zram) in the allocating process, on a small server's cores that kswapd would have used anyway
    "vm.watermark_scale_factor" = lib.mkOverride 900 10;
  };
  security.protectKernelImage = lib.mkDefault true; # no kexec or hibernation
  # The framebuffer console blinks its cursor 5 times a second even with nobody watching. On a VM's emulated display
  # (bochs/virtio DRM) each blink is a redraw and a damage flush: about half of an idle server's wakeups. Measured,
  # 1 vCPU VM: 71 context switches/s to 38, busy 1.3 % to 0.9 %. The cursor stays visible, it just doesn't blink
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="graphics", KERNEL=="fb[0-9]*", RUN+="${pkgs.runtimeShell} -c 'echo 0 > /sys/class/graphics/fbcon/cursor_blink'"
  '';

  # fish without python (fish_config web UI, man page completion parser), from the cached build: no recompile.
  # Copy it, point its self references at the copy, and null out the python3 path embedded in the binaries
  # (as remove-references-to does), all in one sed pass: each pass is ~1s under emulation on an aarch64 build.
  nixpkgs.overlays = [ (final: prev: {
    fish = let drop = [ prev.python3 prev.man-db prev.fish.doc ]; in prev.runCommand prev.fish.name {
      inherit (prev.fish) passthru meta;
      disallowedReferences = drop; # docs are off on headless hosts
    } ''
      cp -r --no-preserve=ownership ${prev.fish} $out
      chmod -R u+w $out
      find $out -type f -exec sed -i -e 's|${prev.fish}|'$out'|g' \
        -e 's#${lib.concatMapStringsSep "\\|" (p: builtins.substring 11 32 "${p}") drop}#${lib.fixedWidthString 32 "e" ""}#g' {} +
      sed -i 's|/nix/store/e\{32\}-[^ ]*||g' $out/nix-support/* # drop nulled propagated inputs (man-db)
    '';
    # shtab only runs fish in its tests: the stock fish keeps it (and nixos-rebuild-ng on top of it) cached
    pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [ (_: py: { shtab = py.shtab.override { inherit (prev) fish; }; }) ];
  }) ];
}
