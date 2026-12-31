{ pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  # nixpkgs' pre-switch-checks script, checked with bash -n instead of shellcheck: shellcheck's drvPath alone evaluates
  # the ghc bootstrap (a fifth of a server's eval). The option is readOnly, so an apply replaces it
  preSwitchChecks = { options.system.preSwitchChecksScript = lib.mkOption {
    apply = _: lib.getExe (pkgs.writeShellApplication {
      name = "pre-switch-checks";
      text = lib.concatLines (lib.mapAttrsToList (name: text: ''
        # pre-switch check ${name}
        #
        # Run with errexit in a subshell that is not part of an `if`/`||`
        # condition, so that `set -e` is actually honoured inside the
        # check body.
        set +e
        (
          set -e
          ${text}
        ) >&2
        _rc=$?
        set -e
        if [ "$_rc" -ne 0 ]; then
          echo "Pre-switch check '${name}' failed" >&2
          exit 1
        fi
      '') config.system.preSwitchChecks);
      checkPhase = ''${pkgs.stdenv.shellDryRun} "$target"'';
    });
  }; };
in {
  imports = [ ./options.nix ./hardening.nix ./fish.nix ./tmpfs-root.nix preSwitchChecks ]; # every host: tmpfs /, state on /persist

  # Perlless (from nixpkgs profiles/perlless.nix): users and /etc without the perl activation scripts
  system = {
    etc.overlay.enable = lib.mkDefault true; # needs EROFS_FS in the kernel
    tools = lib.genAttrs [ "nixos-rebuild" "nixos-generate-config" "nixos-install" "nixos-enter" "nixos-option" "nixos-build-vms" ]
      (_: { enable = lib.mkDefault false; }); # never install from here (nixos-generate-config pulls perl); ns/nde replace nixos-rebuild
  };
  services.userborn.enable = lib.mkDefault true;
  boot.loader.grub.enable = lib.mkDefault false;
  boot.kexec.enable = false; # unused, servers block kexec_load anyway
  boot.bcache.enable = false;
  xdg.sounds.enable = false;
  programs.nano.enable = false; # helix on desktops

  users.users.${user} = { # Default user
    isNormalUser = true;
    shell = pkgs.fish;
    extraGroups = [ "wheel" "audio" "video" "dialout" ];
    # Only applies when the account is first created; set the real password with `passwd` (see tmpfs-root.nix)
    initialHashedPassword = lib.mkDefault "!"; # locked until a password is set (hashedPasswordFile, or passwd from root); existing hosts keep theirs via persist-passwd
    homeMode = "700";
  };

  boot = {
    loader.timeout = lib.mkForce 0; # Hold down space on boot to access
    tmp.useTmpfs = true;
    kernelParams = [ "nowatchdog" "nmi_watchdog=0" ]
      ++ lib.optional config.zramSwap.enable "zswap.enabled=0"; # cachyos kernels turn it on: every swapped page compressed twice
    blacklistedKernelModules = [ "sp5100_tco" ]; # speeds up shutdown on amd stop since it doesnt wait for watchdog
    kernelModules = [ "tcp_bbr" ];

    # faster networking
    kernel.sysctl = {
      "net.ipv4.tcp_congestion_control" = "bbr";
      "net.core.default_qdisc" = "fq"; # goes with BBR
      "net.ipv4.tcp_fastopen" = 1; # client only: no TFO server attack surface # saves a round-trip
      "net.ipv4.tcp_slow_start_after_idle" = 0; # don't reset cwnd after idle
      "net.ipv4.tcp_mtu_probing" = 1; # reduces fragmentation
      "net.ipv4.tcp_notsent_lowat" = 16384; # reduce latency

      "vm.dirty_writeback_centisecs" = 6000; # batch disk writes

    # zram is enabled on a lot of hosts, this optimizes it
    } // lib.optionalAttrs config.zramSwap.enable {
      "vm.swappiness" = 180;
      "vm.page-cluster" = 0;
      "vm.watermark_boost_factor" = 0;
      "vm.watermark_scale_factor" = lib.mkOverride 950 125; # kswapd starts early, swap compresses in the background (headless.nix: not on servers)
    };
  };

  networking = {
    nftables.enable = true; # native firewall, no iptables compat layer
    useNetworkd = lib.mkDefault true; # newer
    wireless.iwd = {
      enable = lib.mkDefault true;
      settings.General.AddressRandomization = lib.mkDefault "network"; # random MAC per network (stable per SSID)
      settings.Scan = { # periodic scans only run while disconnected
        InitialPeriodicScanInterval = 10;
        MaximumPeriodicScanInterval = 300; # low value caused roam flapping between mesh APs
      };
    };
  };

  systemd.network = let
    dhcp = type: metric: extra: {
      matchConfig.Type = type;
      networkConfig = {
        DHCP = "yes";
        IPv6AcceptRA = true;
        # DHCP/RA DNS stays on the link (captive portals) but never answers: resolved's global ~. alone didn't stop it
        DNSDefaultRoute = false;
        IPv6PrivacyExtensions = "yes"; # rotating temporary source addresses
      } // extra;
      # no hostname, MAC client id and link-layer DUID (not machine-id derived) sent to DHCP servers
      dhcpV4Config = { UseMTU = true; RouteMetric = metric; SendHostname = false; ClientIdentifier = "mac"; }; # MTU: avoid fragmentation
      dhcpV6Config = { SendHostname = false; DUIDType = "link-layer"; };
      # RFC 7217: no MAC in the SLAAC address. networkd handles ICMPv6 redirects itself, whatever the accept_redirects sysctl says
      ipv6AcceptRAConfig = { RouteMetric = metric; Token = "prefixstable"; UseRedirect = false; };
    };
  in {
    # ethernet and USB tethering beat wifi when both are up (DHCP/RA routes default to metric 1024 each)
    networks."20-wired" = dhcp "ether" 100 { };
    networks."25-wireless" = dhcp "wlan" 600 { IgnoreCarrierLoss = "5s"; }; # tolerate short wifi drops
    wait-online = {
      timeout = 10; # Dont prolong boot for too long
      anyInterface = true; # an unplugged ethernet port or tether must not hold boot until the timeout
      extraArgs = [ "--operational-state=routable" ];
    };
  };

  programs.fish = {
    enable = true;
    useBabelfish = true; # env scripts translated at build, no bash spawn per shell
  };
  i18n.supportedLocales = [ "en_US.UTF-8/UTF-8" ]; # glibc-locales: ~3M, not 223M
  # no machinectl/importctl image pulls (importd: gnupg in the closure)
  # vsock sshd: VMs only, no host is one; lastlog2-import: one-off migration from the old lastlog
  systemd.suppressedSystemUnits = [ "systemd-importd.service" "systemd-importd.socket" "sshd-vsock.socket" "sshd-vsock@.service" "lastlog2-import.service" ];
  programs.bash.completion.enable = false; # fish everywhere; also drops nix-bash-completions
  # nix-info and nixos-firewall-tool are added unconditionally: emptied. FHS envs get the system locales, not 222M
  nixpkgs.overlays = [ (final: prev: {
    nix-info = final.emptyDirectory;
    nixos-firewall-tool = final.emptyDirectory;
    # its tests look for their helper binary in cargo's old target layout; drop once nixpkgs builds it again
    uutils-findutils = prev.uutils-findutils.overrideAttrs (o: { postPatch = (o.postPatch or "") + ''
      substituteInPlace tests/common/test_helpers.rs --replace-fail \
        'path_to_use.to_string_lossy().to_string()' 'env!("CARGO_BIN_EXE_testing-commandline").to_string()'
    ''; });
    buildFHSEnv = prev.buildFHSEnv.override {
      callPackage = fn: args: final.callPackage fn (args // { pkgs = final // { glibcLocales = config.i18n.glibcLocales; }; });
    };
  }) ];

  # scx-loader: only the scheduler it runs (13M), not all of scx_rustscheds (228M)
  services.scx-loader.schedsPackages = let
    s = config.services.scx-loader.config.default_sched;
    all = pkgs.scx.rustscheds;
  in lib.mkIf (s != null && s != "") [ (pkgs.runCommand "${s}-${all.version}" {
    passthru.schedulers = [ s ];
    inherit (all) meta;
    disallowedReferences = [ all ];
  } "install -Dm555 -t $out/bin ${all}/bin/${s}") ];

  zramSwap = {
    enable = lib.mkDefault true;
    memoryPercent = lib.mkDefault 100;
  };
  # built against pkgs.systemd, not the patched systemd.package (a second 68M systemd): repoint the cached build
  services.zram-generator.package = lib.mkIf (config.systemd.package != pkgs.systemd) (let zg = pkgs.zram-generator; in pkgs.runCommand zg.name {
    inherit (zg) passthru meta;
    disallowedReferences = [ pkgs.systemd ];
  } ''
    cp -r --no-preserve=ownership ${zg} $out
    chmod -R u+w $out
    find $out -type f -exec sed -i 's|${zg}|'$out'|g; s|${pkgs.systemd}|${config.systemd.package}|g' {} +
  '');

  nixpkgs.config.allowUnfree = true;
  # gc after every deploy instead of a timer, in the background; a deploy mid-gc reruns it against the newest roots
  systemd.services = let
    sandbox = {
      NoNewPrivileges = true; PrivateTmp = true; PrivateNetwork = true;
      ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true; ProtectControlGroups = true;
      ProtectClock = true; ProtectHostname = true; RestrictNamespaces = true;
      RestrictRealtime = true; RestrictSUIDSGID = true; LockPersonality = true; MemoryDenyWriteExecute = true;
      SystemCallArchitectures = "native"; SystemCallFilter = [ "@system-service" ];
      Type = "oneshot"; Nice = 19; IOSchedulingClass = "idle";
    };
  in {
    deploy-gc = {
      description = "Nix gc after a deploy";
      # trim even if the gc failed
      unitConfig = { OnSuccess = [ "deploy-trim.service" ]; OnFailure = [ "deploy-trim.service" ]; };
      environment.NIX_REMOTE = "daemon"; # the daemon deletes store paths: this unit only drops profile generations
      serviceConfig = sandbox // {
        PrivateDevices = true; ProtectSystem = "strict"; ProtectHome = "read-only";
        RestrictAddressFamilies = [ "AF_UNIX" ]; # daemon socket only
        ReadWritePaths = [ "/nix/var/nix/profiles" "-/root/.local/state/nix" "-/root/.cache/nix" ];
        CapabilityBoundingSet = [ "CAP_DAC_OVERRIDE" "CAP_FOWNER" ]; # per-user profile dirs aren't root's
      };
      script = "${config.nix.package}/bin/nix-collect-garbage --quiet --delete-older-than 14d"; # quiet: a line per deleted path pushes everything else out of the 20M journal
    };
    # needs the block devices and rw mounts (fstrim -a skips read-only ones): no PrivateDevices/ProtectSystem
    deploy-trim = {
      description = "fstrim after a deploy gc";
      serviceConfig = sandbox // {
        RestrictAddressFamilies = [ "AF_UNIX" ]; # no ProtectHome: it hides /home from fstrim -a
        CapabilityBoundingSet = [ "CAP_SYS_ADMIN" "CAP_DAC_READ_SEARCH" ]; # it opens one mountpoint per disk, which may be a 0700 dir of a user
        ExecStart = "-${pkgs.util-linux}/bin/fstrim -a"; # SD cards without discard
      };
    };
    # iwd parses frames from anyone in radio range: a user of its own, since uid 0 in any sandbox can still have systemd run
    # things as root over D-Bus. On top of its unit's own limits, only the sockets it uses (AF_ALG: WPA crypto, AF_PACKET:
    # EAPOL) and ordinary syscalls. No ProtectKernelTunables: it sets arp/ndisc sysctls
    iwd = lib.mkIf config.networking.wireless.iwd.enable { serviceConfig = {
      User = "iwd"; Group = "iwd"; # systemd hands /var/lib/iwd over at start (and back to root after a rollback)
      AmbientCapabilities = [ "CAP_NET_ADMIN" "CAP_NET_RAW" "CAP_NET_BIND_SERVICE" ];
      RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" "AF_PACKET" "AF_ALG" "AF_INET" "AF_INET6" ];
      RestrictNamespaces = true; RestrictRealtime = true; RestrictSUIDSGID = true; LockPersonality = true;
      MemoryDenyWriteExecute = true; ProtectKernelLogs = true; ProtectHostname = true;
      SystemCallArchitectures = "native"; SystemCallFilter = [ "@system-service" ];
    }; };
  };
  users.users.iwd = lib.mkIf config.networking.wireless.iwd.enable { isSystemUser = true; group = "iwd"; };
  users.groups.iwd = lib.mkIf config.networking.wireless.iwd.enable { };
  # iwd as its own user: rfkill's switch, and the D-Bus rights its package gives root only
  services.udev.extraRules = lib.mkIf config.networking.wireless.iwd.enable ''KERNEL=="rfkill", GROUP="iwd", MODE="0664"'';
  services.dbus.packages = lib.optional config.networking.wireless.iwd.enable (pkgs.writeTextDir "share/dbus-1/system.d/iwd-user.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig><policy user="iwd">
      <allow own="net.connman.iwd"/>
      <allow send_destination="net.connman.iwd"/>
      <allow send_interface="net.connman.iwd.Agent"/>
      <allow send_interface="net.connman.iwd.SignalLevelAgent"/>
      <allow send_interface="net.connman.iwd.SharedCodeAgent"/>
    </policy></busconfig>'');
  environment.etc.deploy-gc = {
    mode = "0755"; # a real file, not a store symlink: the sudo rule matches this exact path
    text = ''
      #!${pkgs.runtimeShell}
      exec ${config.systemd.package}/bin/systemctl restart --no-block deploy-gc.service
    '';
  };
  security.sudo-rs.extraRules = [{ groups = [ "wheel" ]; commands = [{ command = "/etc/deploy-gc"; options = [ "NOPASSWD" ]; }]; }]; # nde: no second password prompt
  # build hosts keep one root per deployed host (nde repoints it)
  systemd.tmpfiles.rules = lib.mkIf (config.borealis.buildHost == null || config.borealis.buildHost == config.networking.hostName)
    [ "d /nix/var/nix/gcroots/hosts 0755 ${user} - -" ];
  nix = {
    channel.enable = false; # we only use flakes

    settings = {
      experimental-features = [ "nix-command" "flakes" ];
      warn-dirty = false;
      flake-registry = ""; # no channels.nixos.org/flake-registry.json fetch; nixpkgs resolves via the system registry
      download-buffer-size = 268435456; # 256 MiB
      auto-optimise-store = true; # hardlink identical files as paths land: no timer, typically 20-40% less store
      build-dir = "/nix/var/nix/builds"; # /tmp is tmpfs, too small for kernel builds
    };
  };
  nixpkgs.flake.setNixPath = false; # no NIX_PATH: no <nixpkgs> or nix-shell users, flakes and nsp only

  services = {
    # RuntimeMaxUse caps a journal kept in RAM, which SystemMaxUse doesn't cover
    journald.settings.Journal = { SystemMaxUse = "20M"; RuntimeMaxUse = "20M"; };
    logrotate.enable = lib.mkDefault false; # journald only, no log files

    resolved = {
      enable = true;
      settings.Resolve = {
        MulticastDNS = "no"; # hosts resolve via the mesh's /etc/hosts
        LLMNR = "no";
        DNS = "1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com 2606:4700:4700::1111#cloudflare-dns.com 2606:4700:4700::1001#cloudflare-dns.com";
        FallbackDNS = ""; # no plaintext fallback servers
        DNSOverTLS = lib.mkDefault "opportunistic"; # desktops: strict, dns-portal for captive portals (desktop.nix); servers: dns-strict
        Domains = "~."; # override DHCP-provided DNS (ISP)
        StaleRetentionSec = "1d"; # serve expired cache instantly, refresh in background
      };
    };
  };
  fileSystems."/".options = [ "noatime" ];
  documentation = {
    enable = false;
    man.enable = false; # faster rebuilds, even if docs off
    info.enable = false;
    nixos.enable = false;
  };
  environment = {
    defaultPackages = lib.mkForce [];
    # core packages minus GNU coreutils/find/diff (uutils below), cpio, patch, netcat and host
    corePackages = lib.mkForce (with pkgs; [
      acl attr bashInteractive bzip2 curl gawk getent getconf gnugrep gnused gnutar gzip xz less libcap ncurses
      mkpasswd procps su time util-linux which zstd stdenv.cc.libc
      hostname-debian iproute2 iputils openssh
    ]);
    systemPackages = with pkgs; [ uutils-coreutils-noprefix uutils-findutils uutils-diffutils ];
    persistence."/persist".enable = lib.mkDefault false; # apps add paths, tmpfs-root.nix enables it
  };

  system.stateVersion = lib.mkDefault "24.05";
}
