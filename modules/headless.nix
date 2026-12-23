{ config, pkgs, lib, ... }: {
  # Servers: smallest closure for fast remote deploys, plus hardening with a small speed cost
  imports = [ ./slim.nix ../apps/dns-strict.nix ];
  system.forbiddenDependenciesRegexes = [ "perl" ]; # fail the build if perl sneaks back in (desktop apps need it)
  systemd.suppressedSystemUnits = [ "systemd-backlight@.service" ]; # no screen: no brightness to restore
  systemd.coredump.enable = false; # nobody debugs crash dumps on a server (and / is tmpfs)
  security.pam.services = lib.genAttrs [ "su" "su-l" ] (_: { forwardXAuth = lib.mkForce false; }); # no xauth/X11 libs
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
    # THP is madvise-only and nothing here madvises, yet khugepaged raises min_free_kbytes (2 GB host: 44 MB, not 5.4)
    "transparent_hugepage=never"
    # KFENCE's 100 ms sampling timer woke an idle 1 vCPU VM 10 times/s; deferrable samples only when awake anyway
    "kfence.deferrable=1"
  ] ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "vsyscall=none";
  boot.kernel.sysctl = lib.mapAttrs (_: lib.mkOverride 900) {
    "kernel.io_uring_disabled" = 2; # large attack surface, nothing here uses it
    # coredump is off above, which leaves the pattern at "core": PID 1 gives services no size limit, so a crash wrote its
    # memory to its working directory. systemd's own value for "no dumps"
    "kernel.core_pattern" = "|/bin/false";
  } // lib.optionalAttrs config.zramSwap.enable {
    # base.nix's desktop 125 kept 54 MB of a 2 GB host free under pressure; the kernel's 10 keeps 9 MB
    # (kswapd wakes later, so bursts reclaim in the allocating process)
    "vm.watermark_scale_factor" = lib.mkOverride 900 10;
  } // lib.mapAttrs (_: lib.mkOverride 899) { "kernel.perf_event_paranoid" = 3; "kernel.yama.ptrace_scope" = 2; }; # over hardening.nix's 2 and 1; ptrace: only root
  security.protectKernelImage = lib.mkDefault true; # no kexec or hibernation
  # fbcon cursor blink redraws 5 times/s: about half of an idle VM's wakeups. The cursor stays, it just doesn't blink
  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="graphics", KERNEL=="fb[0-9]*", RUN+="${pkgs.runtimeShell} -c 'echo 0 > /sys/class/graphics/fbcon/cursor_blink'"
  '';

  # fish without python (fish_config, man completion parser) from the cached build: copy it, repoint its self
  # references and null the python3/man-db paths (as remove-references-to does) in one sed pass (~1s each, emulated)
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
