{ pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  # nixpkgs' pre-switch-checks script, same text, checked with bash -n instead of shellcheck: shellcheck is haskell, and
  # its drvPath alone evaluates the whole ghc bootstrap (~250k thunks, a fifth of a server's eval cpu). Its checks
  # (no-nix-channel, switchInhibitors) are nixpkgs' own, linted upstream. The option is readOnly with a default, so
  # this declaration adds an apply that replaces it (the default is then never evaluated; a nixpkgs apply would clash
  # loudly here, not silently).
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
  imports = [ ./options.nix ./hardening.nix ./fish.nix preSwitchChecks ];

  # Perlless (from nixpkgs profiles/perlless.nix): users and /etc without the perl activation scripts
  system = {
    etc.overlay.enable = lib.mkDefault true; # needs EROFS_FS in the kernel: a custom kernel without it (alechandheld linux-h700) fails boot at /run/nixos-etc-metadata, so set this false there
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
    initialPassword = "nixos";
  };

  boot = {
    loader.timeout = lib.mkForce 0; # Hold down space on boot to access
    tmp.useTmpfs = true;
    kernelParams = [ "nowatchdog" "nmi_watchdog=0" ];
    blacklistedKernelModules = [ "sp5100_tco" ]; # speeds up shutdown on amd stop since it doesnt wait for watchdog
    kernelModules = [ "tcp_bbr" ];

    # faster networking
    kernel.sysctl = {
      "net.ipv4.tcp_congestion_control" = "bbr";
      "net.core.default_qdisc" = "fq"; # goes with BBR
      "net.ipv4.tcp_fastopen" = 3; # saves a round-trip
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
      dhcpV4Config = { UseMTU = true; RouteMetric = metric; }; # MTU: avoid fragmentation
      ipv6AcceptRAConfig = { RouteMetric = metric; Token = "prefixstable"; }; # RFC 7217: no MAC in the SLAAC address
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

  programs = {
    fish = {
      enable = true;
      useBabelfish = true; # env scripts translated at build, no bash spawn per shell
    };
  };
  i18n.supportedLocales = [ "en_US.UTF-8/UTF-8" ]; # glibc-locales: ~3M, not 223M
  boot.enableContainers = false; # no nspawn/nixos-container (nixos-container pulls perl)
  # no machinectl/importctl image pulls (importd: gnupg in the closure)
  # vsock sshd: VMs only, no host is one; lastlog2-import: one-off migration from the old lastlog
  systemd.suppressedSystemUnits = [ "systemd-importd.service" "systemd-importd.socket" "sshd-vsock.socket" "sshd-vsock@.service" "lastlog2-import.service" ];
  programs.bash.completion.enable = false; # fish everywhere; also drops nix-bash-completions
  # nix.nix and the nftables firewall add these unconditionally: nix-info (bug-report helper), nixos-firewall-tool, emptied;
  # every FHS env (steam, steam-run, ...) bundles full glibcLocales (222M): give them the system set instead
  nixpkgs.overlays = [ (final: prev: {
    nix-info = final.emptyDirectory;
    nixos-firewall-tool = final.emptyDirectory;
    buildFHSEnv = prev.buildFHSEnv.override {
      callPackage = fn: args: final.callPackage fn (args // { pkgs = final // { glibcLocales = config.i18n.glibcLocales; }; });
    };
  }) ];

  zramSwap = {
    enable = lib.mkDefault true;
    memoryPercent = lib.mkDefault 100;
  };
  # nixpkgs builds it against pkgs.systemd, but the system runs a patched systemd.package: a second 68M systemd.
  # Copy the cached build and repoint it (same-length store paths, binary safe). No recompile.
  services.zram-generator.package = lib.mkIf (config.systemd.package != pkgs.systemd) (let zg = pkgs.zram-generator; in pkgs.runCommand zg.name {
    inherit (zg) passthru meta;
    disallowedReferences = [ pkgs.systemd ];
  } ''
    cp -r --no-preserve=ownership ${zg} $out
    chmod -R u+w $out
    find $out -type f -exec sed -i 's|${zg}|'$out'|g; s|${pkgs.systemd}|${config.systemd.package}|g' {} +
  '');

  nixpkgs.config.allowUnfree = true;
  # gc after every deploy (nde; the build host after each deploy it built): keep 14 days of generations to roll back
  # to (boot deploys need the running one in the menu), then trim what it freed. No timers. Runs in the background so
  # no deploy waits on it (journalctl -u deploy-gc); restart: a deploy mid-gc reruns it against the newest roots.
  # Nix gc is safe beside builds/copies (temp roots) and to interrupt (reboot right after a boot deploy).
  systemd.services.deploy-gc = {
    description = "Nix gc and fstrim after a deploy";
    serviceConfig = { Type = "oneshot"; Nice = 19; IOSchedulingClass = "idle"; };
    script = ''
      ${config.nix.package}/bin/nix-collect-garbage --delete-older-than 14d
      ${pkgs.util-linux}/bin/fstrim -a || : # SD cards without discard
    '';
  };
  environment.etc.deploy-gc = {
    mode = "0755"; # a real file, not a store symlink: the sudo rule matches this exact path
    text = ''
      #!${pkgs.runtimeShell}
      exec ${config.systemd.package}/bin/systemctl restart --no-block deploy-gc.service
    '';
  };
  security.sudo-rs.extraRules = [{ groups = [ "wheel" ]; commands = [{ command = "/etc/deploy-gc"; options = [ "NOPASSWD" ]; }]; }]; # nde: no second password prompt
  # hosts that build for others: nde points /nix/var/nix/gcroots/hosts/<host> at that host's latest system, so gc here
  # keeps exactly one closure per host (the next deploy repoints it, the old one becomes garbage)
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
    # The same cap for a journal kept in RAM (tmpfs-root hosts: Storage=volatile, /run/log/journal), which SystemMaxUse
    # doesn't cover: there journald's default is a tenth of /run, itself a quarter of the RAM (51 MB of a 2 GB host,
    # 400 MB of 16 GB), all of it memory nothing else can use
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
    # core packages minus GNU coreutils/find/diff (uutils below), cpio, patch, netcat (libressl), host (bind):
    # replaces NixOS's list and network-interfaces' additions (one merged option, so all of it)
    corePackages = lib.mkForce (with pkgs; [
      acl attr bashInteractive bzip2 curl gawk getent getconf gnugrep gnused gnutar gzip xz less libcap ncurses
      mkpasswd procps su time util-linux which zstd stdenv.cc.libc
      hostname-debian iproute2 iputils openssh
    ]);
    systemPackages = with pkgs; [ uutils-coreutils-noprefix uutils-findutils uutils-diffutils ];
    persistence."/persist".enable = lib.mkDefault false; # apps add paths, tmpfs-root hosts enable it
  };

  system.stateVersion = lib.mkDefault "24.05";
}
