{ config, pkgs, lib, ... }: {
  # Servers: smallest closure for fast remote deploys, plus hardening with a small speed cost
  imports = [ ./slim.nix ];
  system.forbiddenDependenciesRegexes = [ "perl" ]; # fail the build if perl sneaks back in (desktop apps need it)
  boot.enableContainers = false; # nixos-container pulls perl
  # nor machinectl/importctl image pulls (importd: gnupg and its libraries in the closure)
  systemd.suppressedSystemUnits = [ "systemd-importd.service" "systemd-importd.socket" ];
  # su's X11 cookie forwarding: xauth and the X11 libraries on a server without X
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
  ] ++ lib.optional pkgs.stdenv.hostPlatform.isx86_64 "vsyscall=none";
  boot.kernel.sysctl = lib.mapAttrs (_: lib.mkOverride 900) {
    "net.core.bpf_jit_harden" = 2;
    "kernel.yama.ptrace_scope" = 2; # only root can ptrace
    "kernel.perf_event_paranoid" = 3;
    "kernel.io_uring_disabled" = 2; # large attack surface, nothing here uses it
    "vm.unprivileged_userfaultfd" = 0;
  };
  security.protectKernelImage = lib.mkDefault true; # no kexec or hibernation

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
