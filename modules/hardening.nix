{ pkgs, lib, ... }: let
  # never loaded: old or rare protocols and filesystems, a common source of kernel bugs
  unused = [
    "dccp" "sctp" "rds" "tipc" "n-hdlc" "ax25" "netrom" "x25" "rose" "decnet" "econet" "ieee802154_socket" "ipx"
    "appletalk" "psnap" "p8023" "p8022" "can" "atm" "rxrpc" "kcm" "smc" "phonet" "llc2"
    "af_key" "algif_rng" "nfc" # any user's socket() loads them too; IPsec tools use netlink
    "l2tp_ip" "l2tp_ip6" # L2TPv3 over bare IP: any user's socket(AF_INET, SOCK_DGRAM, 115) loads it (L2TP VPNs use UDP)
    "cramfs" "freevxfs" "jffs2" "hfs" "hfsplus" "udf"
    "firewire-core" "firewire-ohci" "firewire-sbp2"
    "tls" # kernel TLS: nothing here uses it, any user's setsockopt() loads it (CVE-2026-145930, local root)
  ];
in {
  # Every host: hardening that costs nothing and breaks no desktop use. Servers add more in headless.nix.
  # Left out on purpose: the hardened kernel, init_on_free and hardened malloc (slower; desktop.nix adds init_on_alloc), lockdown (blocks
  # unsigned modules, NixOS modules are unsigned) and modules_disabled (breaks on-demand nftables/veth/tun modules).
  boot = {
    extraModprobeConfig = lib.concatMapStrings (m: "install ${m} ${pkgs.coreutils}/bin/false\n") unused;

    kernel.sysctl = lib.mapAttrs (_: lib.mkOverride 900) { # above nixpkgs mkDefaults, below plain host values
      "kernel.kptr_restrict" = 2; # hide kernel pointers
      "kernel.dmesg_restrict" = 1;
      "kernel.unprivileged_bpf_disabled" = 1;
      "kernel.sysrq" = 0;
      "dev.tty.ldisc_autoload" = 0;
      "fs.suid_dumpable" = 0;
      # no core dumps (systemd's own value for that). NixOS's "core" would leave them in the working directory: PID 1 gives
      # services no size limit
      "kernel.core_pattern" = "|/bin/false";
      "fs.protected_fifos" = 2;
      "fs.protected_regular" = 2;

      # no ICMP redirects (source routing, syncookies, bogus ICMP already kernel defaults)
      "net.ipv4.conf.all.accept_redirects" = 0;
      "net.ipv4.conf.default.accept_redirects" = 0;
      "net.ipv4.conf.all.secure_redirects" = 0;
      "net.ipv4.conf.default.secure_redirects" = 0;
      "net.ipv4.conf.all.send_redirects" = 0;
      "net.ipv4.conf.default.send_redirects" = 0;
      "net.ipv6.conf.*.accept_redirects" = 0; # IPv6 ignores "all", and "default" misses interfaces that already exist
      "net.ipv4.tcp_rfc1337" = 1;
      "kernel.kexec_load_disabled" = 1;
      "net.core.bpf_jit_harden" = 2;
      "net.ipv4.conf.all.rp_filter" = 2; # loose: mesh/multi-homed safe
      "net.ipv4.conf.default.rp_filter" = 2;
      "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
      "vm.unprivileged_userfaultfd" = 0;
      "kernel.perf_event_paranoid" = 2; # headless.nix: 3
      "kernel.yama.ptrace_scope" = 1; # only ancestors can ptrace (no same-uid process memory reads); headless.nix: 2
    };
  };

  # memory-safe sudo, only runnable by wheel (sudo-rs turns plain sudo off)
  security.sudo-rs = {
    enable = true;
    execWheelOnly = true;
    extraConfig = "Defaults !pwfeedback";
  };

  # setuid/caps helpers nothing here runs (server-hardening.nix drops su, mount and umount too)
  security.wrappers = lib.genAttrs [ "chsh" "newgrp" "sg" "newuidmap" "newgidmap" ] (_: { enable = lib.mkDefault false; });

  # crashes leave no dumps (they can hold secrets): core_pattern above. systemd-coredump only logged that one happened, and
  # every boot waited for its daemon
  systemd.coredump.enable = false;
  security.pam.loginLimits = [{ domain = "*"; item = "core"; type = "hard"; value = "0"; }];

  nix.settings = { allowed-users = lib.mkDefault [ "@wheel" ]; trusted-users = [ "root" ]; require-sigs = true; sandbox = true; };
  security.pam.services = lib.genAttrs [ "su" "su-l" ] (_: { requireWheel = true; }); # su-l: `su -`

  # keys only from users.users.<name>.openssh.authorizedKeys (/etc/ssh/authorized_keys.d), never ~/.ssh/authorized_keys
  services.openssh.authorizedKeysInHomedir = lib.mkDefault false;
  services.openssh.settings = lib.mapAttrs (_: lib.mkDefault) {
    PasswordAuthentication = false; # key auth only
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "no";
    AuthenticationMethods = "publickey";
    MaxAuthTries = 3;
    LoginGraceTime = 20;
    AllowAgentForwarding = false;
    AllowTcpForwarding = false;
    AllowStreamLocalForwarding = false;
    X11Forwarding = false;
    PermitUserEnvironment = false;
    PermitUserRC = false; # no ~/.ssh/rc run at login
    ClientAliveInterval = 300;
    ClientAliveCountMax = 2;
    MaxSessions = 20; # nde/nsp multiplex over one ControlMaster
    KexAlgorithms = [ "mlkem768x25519-sha256" "sntrup761x25519-sha512" "sntrup761x25519-sha512@openssh.com" "curve25519-sha256" "curve25519-sha256@libssh.org" ];
  };

}
