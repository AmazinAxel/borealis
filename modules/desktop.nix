{ borealis, pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  inherit (config.users.users.${user}) home;
  nord = import ../nord.nix;
  fonts = import ../home-manager/fonts.nix pkgs;
  # greetd parses its config itself and rejects the """ strings nix emits for commands containing ", so no nested quotes
  sway = pkgs.writeShellScript "sway-session" "exec fish -lc 'exec sway'";
in {
  imports = [ ../apps/yazi.nix ../apps/tmux.nix ../apps/gitui.nix ../apps/helix.nix ../apps/zen.nix ../apps/gnome-text-editor.nix ./contain-sound.nix ]; # every desktop: yazi, tmux (Win+N types `f ` in it), gitui, helix, browser, GUI editor

  # Cachy kernel
  nixpkgs.overlays = [ borealis.nix-cachyos-kernel.overlays.pinned (final: prev: {
    # full git: +78M perl modules, docs. GnuPG 2.5 (gnupg.package below): decrypts the store's ML-KEM subkey
    pass = prev.pass.override { git = final.gitMinimal; x11Support = false; gnupg = final.gnupg_25_experimental; };
  }) ];
  # cachyos kernel cache, desktops only. Accepted risk: lantian (one person's cache) signs the kernel, the alternative is
  # building it on every bump
  nix.settings = {
    extra-substituters = [ "https://cache.lantian.pub/lantian" ];
    extra-trusted-public-keys = [ "lantian:WVGO7vsRMSEN+h7Lp7kv6SAmrkEXgUGbbXm7jMDjBuQ=" ];
  };

  boot = {
    kernelPackages = pkgs.cachyosKernels.linuxPackages-cachyos-latest;

    initrd.systemd.tpm2.enable = false; # no TPM unlock! dont need

    loader.efi.canTouchEfiVariables = true;
    lanzaboote = {
      enable = true;
      pkiBundle = "/var/lib/sbctl";
      configurationLimit = 2;
    };
  };

  # kernel self-protection: no slab merging, zeroed allocations, randomized kernel stack and page allocator, no debugfs
  # (a host that needs debugfs appends debugfs=on: the last one wins). IOMMU on Intel too, strict (synchronous) TLB flushes
  boot.kernelParams = [
    "slab_nomerge" "init_on_alloc=1" "randomize_kstack_offset=on" "page_alloc.shuffle=1" "debugfs=off"
    "intel_iommu=on" "iommu.strict=1"
  ];
  boot.lanzaboote.settings.editor = false; # no editing the kernel command line at the boot menu
  services.hardware.bolt.enable = true; # behind the strict IOMMU above bolt authorizes new thunderbolt devices itself; the IOMMU keeps them out of memory

  # NTS-authenticated time (desktops have an RTC, so strict DoT can resolve the NTS names at boot; arm/headless keep
  # timesyncd: no RTC there, and DoT certificate checks need the clock first)
  services.chrony = {
    enable = true;
    enableNTS = true;
    servers = [ "time.cloudflare.com" "nts.netnod.se" "ptbtime1.ptb.de" ];
    makestep = { threshold = 1; limit = 3; }; # step a large boot offset instead of slewing for hours
    # a dead RTC: skip the NTS certificates' validity check until the first clock update (else no NTS source ever syncs);
    # the pinned address below still resolves while the wrong date breaks strict DoT. No plain NTP server as a last
    # resort: authselectmode mix never selects one while no NTS source answers
    extraConfig = "nocerttimecheck 1";
  };
  networking.hosts = lib.genAttrs [ "162.159.200.123" "162.159.200.1" ] (_: [ "time.cloudflare.com" ]);

  # git (system gitconfig): no fsmonitor hooks, and no implicit bare repos (embedded bare repos can carry a hostile config)
  programs.git.config = { core.fsmonitor = false; safe.bareRepository = "explicit"; };

  home-manager = {
    users.${user}.imports = [ ../home-manager/home.nix ];
    backupFileExtension = "backup2";
  };

  programs.yazi.settings.yazi.opener = {
    gthumb = [{ run = "gthumb %s"; desc = "gThumb"; orphan = true; }];
    swappy = [{ run = "swappy -f %s1"; desc = "Annotate (swappy)"; orphan = true; }];
  };

  environment = {
    systemPackages = with pkgs; [
      # Desktop services
      pass # overlay above: git-minimal, no X11
      xdg-terminal-exec # open in terminals
      wl-clipboard-rs # wl-copy/wl-paste: helix, claude image paste, yazi

      # Desktop applications
      # its gst-plugins-rs has gtk4paintablesink, which embeds video (else autovideosink opens a separate window). It decodes
      # whatever was downloaded: no network, only the media folders; a file from elsewhere is shown alone and read-only
      (import ../contain.nix pkgs gthumb { files = true; net = false; sound = "play"; keep = [ "Downloads" "Pictures" "Videos" "Wallpapers" ]; see = [ "Music" ]; })
    ];
    persistence."/persist" = {
      directories = [
        { directory = "/var/lib/chrony"; user = toString config.ids.uids.chrony; group = toString config.ids.gids.chrony; mode = "0750"; } # drift, NTS cookies; by number: activation creates it before userborn adds the user
        "/var/lib/systemd/backlight"
        "/var/lib/systemd/rfkill" # wifi/bt soft block
        "/var/lib/systemd/timers" # persistent timer stamps
        { directory = "/var/lib/sbctl"; mode = "0700"; } # secure boot keys
      ];
      users.${user} = {
        directories = [
          "Documents"
          "Downloads"
          "Pictures"
          "Videos"
          "Music"
          "Wallpapers"
          "Projects"

          # keys
          { directory = ".gnupg"; mode = "0700"; }
          { directory = ".password-store"; mode = "0700"; }

          # apps
          { directory = ".local/share/fish"; mode = "0700"; } # shell history
          ".local/share/mpd"
          ".local/share/flurry-sideview"
          { directory = ".config/flurry-sideview"; mode = "0700"; } # claude-token (claude setup-token): lost, the sideview's chat gets the main Claude login instead
          ".local/state/flurry" # last sync time, bluetooth order
          ".local/state/wireplumber" # per-route volumes (speaker zeroed each start below)
        ];
      };
    };
    sessionVariables = {
      NIXOS_OZONE_WL = "1"; # Electron apps still need this
      NO_AT_BRIDGE = "1"; # suppress warnings
      GTK_A11Y = "none";
    };
  };

  systemd = {
    tmpfiles.rules = [
      "R! ${home}/*/.Trash-* - - - - -" # wipe trash in each persisted folder on boot
      "d /run/media/system 0755 ${user} root -" # usb mount points: user-owned so eject and unplug can drop the empty dir systemd leaves
      "z /persist${home}/.gnupg 0700 - - -" # impermanence mode only applies on creation
      "z /persist${home}/.password-store 0700 - - -"
      "z /persist${home}/.local/share/fish 0700 - - -"
      "R! /persist${home}/.local/share/fish/[!f]* - - - - -" # fish_history only: fish also runs vendor_conf.d and vendor_functions.d from here
      "z /persist${home}/.local/share/git 0700 - - -"
      "z /persist/var/lib/sbctl 0700 root root -"
    ] # xdg user dirs here, not in HM activation (createDirectories is off in home.nix): ~10 ms less before greetd
      ++ map (d: "d ${d} 0755 ${user} ${config.users.users.${user}.group} -") (with config.home-manager.users.${user}.xdg.userDirs;
        lib.filter (d: d != null && d != home) ([ documents download music pictures videos ] ++ lib.attrValues extraConfig));
    sleep.settings.Sleep.HibernateMode = "platform"; # ONLY POWER BUTTON FOR UNHIBERNATION
    oomd.enable = false; # earlyoom already handles OOM
    tpm2.enable = false; # no TPM unlock, faster boot!
    services.systemd-boot-random-seed.enable = false; # faster boot
    services.greetd.serviceConfig.Type = lib.mkForce "simple"; # faster boot

    user.services = {
      # Speakers start at volume 0; headphone/bluetooth route volumes persist
      wireplumber.serviceConfig.ExecStartPre = "-${pkgs.gnused}/bin/sed -Ei '/:output:.*[Ss]peaker=/s/[0-9]+[.][0-9]+([],])/0.0\\\\1/g' %S/wireplumber/default-routes"; # \\\\ = systemd unescapes once
    };
  };

  fonts = {
    enableDefaultPackages = false; # drops noto cjk, unifont, freefont, gyre (~155M)
    packages = with pkgs; [
      fonts.iosevka-mono
      fonts.noto-sans-cjk
      dejavu_fonts # fallback sans/serif
      liberation_ttf # metric-compatible Arial/Times for web pages
      noto-fonts-color-emoji
    ];
  };
  # nde trims after its gc (/etc/deploy-gc): nothing on a timer
  services.fstrim.enable = false;

  programs = {
    dconf = {
      enable = true;
      # HM's dconf.settings as a system database compiled at build time, not loaded on every boot before greetd.
      # HM writes bare ints as int32; NixOS wants them marked
      profiles.user.databases = let int32 = v: if lib.isInt v then lib.gvariant.mkInt32 v else if lib.isList v then map int32 v else v; in
        [ { settings = lib.mapAttrs (_: lib.mapAttrs (_: int32)) config.home-manager.users.${user}.dconf.settings; } ];
    };
    gpu-screen-recorder.enable = true; # Clipping & recording software
    # 2.5: post-quantum (ML-KEM-768 + X25519) encryption subkeys, so a pass store recorded today can't be opened by a future
    # quantum computer. Only gpg, the agent and pass use it (no rebuild of everything else that links gnupg). Decrypting is
    # about as fast as X25519. Add the subkey: gpg --compliance=gnupg --quick-add-key <fpr> ky768_cv25519 encr, then
    # `pass init <id>` re-encrypts the store to it. 2.4 (and phone apps) can't read those files
    gnupg.package = pkgs.gnupg_25_experimental;
    gnupg.agent = { # passff unlocks: flurry asks in a dimmed modal (pinentry-flurry forwards to the running shell)
      enable = true;
      pinentryPackage = null;
      settings.default-cache-ttl = 300;
      settings.max-cache-ttl = 1800;
      settings.pinentry-program = "${config.home-manager.users.${user}.programs.flurry.package}/bin/pinentry-flurry";
    };
    ssh = { # passphrase asked once per login, then cached
      startAgent = true;
      extraConfig = "AddKeysToAgent 1h"; # key dropped from the agent after an hour
    };
  };

  console.colors = with nord; [ # TTY
    "000000" # black (background)
    nord11 # red
    nord14 # green
    nord13 # yellow
    nord9 # blue
    nord15 # magenta
    nord8 # cyan
    nord5 # white
    nord3 # bright black
    nord11 # bright red
    nord14 # bright green
    nord13 # bright yellow
    nord9 # bright blue
    nord15 # bright magenta
    nord7 # bright cyan
    nord6 # bright white
  ];

  # the user may stop the usb automount units (yazi's E), nothing else: no other verb, and only what sits right in
  # /run/media/system ("-" separates path components, one in a label is \x2d)
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" && subject.user == "${user}" && subject.local && subject.active &&
          action.lookup("verb") == "stop" && /^run-media-system-[^\/-]+\.(auto)?mount$/.test(action.lookup("unit") || "")) {
        return polkit.Result.YES;
      }
    });
  '';
  services = {
    # unused daemons: usb automount is the udev rule below, remote files are yazi's sftp
    colord.enable = false;
    udisks2.enable = false;
    # usb automount, no daemon: mounts on first access at /run/media/system/<label>, unmounts after 10s idle (safe to pull),
    # units go away on unplug; --owner gives the user filesystems without unix owners. Only those three types: a stick
    # plugged into a locked laptop shouldn't reach the kernel's ext4/btrfs/xfs/f2fs parsers by itself (mount those by
    # hand: sudo systemd-mount /dev/sdX1); noexec: nothing on a stick runs from it. At most 16 MB of
    # unwritten data per drive, so a copy ends when it is really written and eject has next to nothing to flush
    udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{ID_FS_TYPE}=="vfat|exfat|ntfs", RUN+="${config.systemd.package}/bin/systemd-mount --no-block --automount=yes --timeout-idle-sec=10s --collect --owner=${user} -o nosuid,nodev,noexec $devnode"
      ACTION=="remove", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{ID_FS_LABEL}=="?*", RUN+="${pkgs.coreutils}/bin/rmdir /run/media/system/$env{ID_FS_LABEL}"
      ACTION=="add", SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_BUS}=="usb", ATTR{bdi/strict_limit}="1", ATTR{bdi/max_bytes}="16777216"
    '';
    logind.settings.Login.HandlePowerKey = "ignore"; # Don't turn off computer on power key press

    # Prevent crashes
    earlyoom.enable = true;
    earlyoom.package = pkgs.earlyoom.override { withManpage = false; }; # its man page is pandoc (~480 drvs at eval, docs are off)
    speechd.enable = false; # unused TTS daemon, browsers spawn it
    scx-loader = { # sched_ext scheduler that favors interactive tasks
      enable = true;
      config.default_sched = "scx_lavd";
    };

    greetd = { # Autologin; enables graphical-desktop: pipewire (alsa, pulse), graphics, default fonts
      enable = true;
      settings = {
        # class=user session: as the greeter, an ssh login would take over the display session and break polkit
        initial_session = {
          command = "${sway}";
          inherit user;
        };
        # autologin is first start per boot only (greetd's /run/greetd.run); if sway exits later (crash, OOM, a locked
        # session killed), a password prompt, never a fresh unlocked desktop. greetd started the user session after it
        # (class=user)
        default_session = {
          command = "${config.services.greetd.package}/bin/agreety --cmd ${sway}";
          user = "greeter";
        };
      };
    };
  };

  # DNS-over-TLS with the certificate checked: opportunistic lets anyone on a cafe's wifi downgrade it to plain DNS. A
  # captive portal that blocks port 853 leaves no DNS until you log in: `dns-portal` relaxes it for 15 minutes, or until
  # `dns-portal off`, as a runtime drop-in
  services.resolved.settings.Resolve.DNSOverTLS = "yes";
  environment.etc."fish/functions/dns-portal.fish".text = ''
    function dns-portal -d "captive portal: opportunistic DNS-over-TLS for 15 minutes, or until `dns-portal off`"
      if test "$argv[1]" = off
        sudo systemctl stop dns-portal.service
      else
        sudo systemctl restart dns-portal.service
      end
    end
  '';
  systemd.services.dns-portal = {
    description = "Opportunistic DNS-over-TLS for a captive portal";
    serviceConfig = {
      ExecStartPre = pkgs.writeShellScript "dns-portal-on" ''
        mkdir -p /run/systemd/resolved.conf.d
        printf '[Resolve]\nDNSOverTLS=opportunistic\n' > /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      '';
      ExecStart = "${pkgs.coreutils}/bin/sleep 15m";
      ExecStopPost = pkgs.writeShellScript "dns-portal-off" ''
        rm -f /run/systemd/resolved.conf.d/portal.conf
        systemctl restart systemd-resolved
      '';
    };
  };

  security = {
    rtkit.enable = true; # better audio latency
    pam.services.flurry-auth.nodelay = true; # handle our own delays
    pam.services.flurry-auth.fprintAuth = false;
  };
  # yazi in a floating foot (sway rule for foot-float); suggested: opens where the app asked
  environment.etc."xdg/xdg-desktop-portal-termfilechooser/config".text = ''
    [filechooser]
    cmd=${pkgs.xdg-desktop-portal-termfilechooser}/share/xdg-desktop-portal-termfilechooser/yazi-wrapper.sh
    default_dir=$HOME
    env=TERMCMD=footclient -a foot-float
    open_mode=suggested
    save_mode=suggested
  '';

  # no sway nix module, so the portals are set here
  xdg.portal = {
    wlr = {
      enable = true;
      settings.screencast = { # needed for now
        chooser_type = "simple";
        chooser_cmd = "${pkgs.slurp}/bin/slurp -f %o -or";
      };
    };
    extraPortals = [ pkgs.xdg-desktop-portal-gtk pkgs.xdg-desktop-portal-termfilechooser ];
    config.sway = {
      default = [ "gtk" "wlr" ];
      "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
      "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
      "org.freedesktop.impl.portal.FileChooser" = [ "termfilechooser" ]; # portal open/save dialogs (browsers, flatpaks) are yazi
    };
  };
}
