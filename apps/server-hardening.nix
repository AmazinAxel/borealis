# Hardening on top of headless for internet-facing boxes on shared hardware (VPS): trades a little speed. Assumes
# tmpfs-root (ssh host keys under /persist).
{ lib, ... }: {
  # zeroed allocations (<1%; init_on_free's 3-5% skipped): the nixpkgs kernel's default, kept for one without it
  boot.kernelParams = [ "init_on_alloc=1" ];
  boot.kernel.sysctl = {
    "vm.mmap_rnd_bits" = 32; # max ASLR entropy (x86_64; aarch64 with 48-bit VA allows 33)
    "vm.mmap_rnd_compat_bits" = 16;
  };
  boot.specialFileSystems."/dev/shm".options = [ "noexec" ];
  # setuid/caps binaries nothing here uses (keep sudo, passwd, unix_chkpwd)
  security.wrappers = lib.genAttrs [ "su" "sg" "newgrp" "chsh" "mount" "umount" "newuidmap" "newgidmap" ] (_: { enable = lib.mkForce false; });
  # no rsa host key; mkForce, or tmpfs-root's keys are kept too (lists concatenate)
  services.openssh.hostKeys = lib.mkForce [
    { type = "ed25519"; path = "/persist/etc/ssh/ssh_host_ed25519_key"; }
    { type = "mldsa44-ed25519"; path = "/persist/etc/ssh/ssh_host_mldsa44_ed25519_key"; }
  ];
  services.resolved.settings.Resolve.DNSOverTLS = lib.mkForce "yes"; # strict: no captive portals in a datacenter
}
