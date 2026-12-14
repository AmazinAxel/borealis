{ borealis, pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  # greetd parses its config itself and rejects the """ strings nix emits for commands containing ", so no nested quotes
  sway = pkgs.writeShellScript "sway-session" "exec fish -lc 'exec sway'";
in {
  imports = [ ./tmpfs-root.nix ];

  # Cachy kernel
  nixpkgs.overlays = [ borealis.nix-cachyos-kernel.overlays.pinned ];
  nix.settings = { # cachyos kernel cache, desktops only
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

  home-manager = {
    users.${user}.imports = [ ../home-manager/home.nix ];
    backupFileExtension = "backup2";
  };

  environment = {
    systemPackages = with pkgs; [
      # Desktop services
      pass # password management
      xdg-terminal-exec # open in terminals
      wl-clipboard-rs # wl-copy/wl-paste: helix, claude image paste, yazi

      # Desktop applications
      # gtk4paintablesink embeds video, else autovideosink opens a separate window
      (gthumb.overrideAttrs (old: {
        buildInputs = old.buildInputs ++ [ (gst_all_1.gst-plugins-rs.override { plugins = [ "gtk4" ]; }) ];
      }))
      nemo-with-extensions
      nemo-fileroller
      file-roller
    ];
    persistence."/persist" = {
      directories = [
        "/var/lib/systemd/backlight"
        "/var/lib/systemd/rfkill" # wifi/bt soft block
        "/var/lib/systemd/timers" # persistent timer stamps
        "/var/lib/sbctl" # secure boot keys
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
          ".ssh"
          { directory = ".gnupg"; mode = "0700"; }
          ".password-store"

          # apps
          ".local/share/fish" # shell history
          ".local/share/mpd"
          ".local/share/flurry-sideview"
          ".local/state/flurry" # last sync time, bluetooth order
          ".local/state/wireplumber" # per-route volumes (speaker zeroed each start below)
        ] ++ lib.optionals (!lib.elem "nvidia" config.services.xserver.videoDrivers) [ # GPU cache
          ".cache/mesa_shader_cache"
          ".cache/mesa_shader_cache_db"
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
      "R! /home/${user}/*/.Trash-* - - - - -" # wipe trash in each persisted folder on boot
      "z /persist${config.users.users.${user}.home}/.gnupg 0700 - - -" # impermanence mode only applies on creation
    ];
    sleep.settings.Sleep.HibernateMode = "platform"; # ONLY POWER BUTTON FOR UNHIBERNATION
    oomd.enable = false; # earlyoom already handles OOM
    tpm2.enable = false; # no TPM unlock, faster boot!
    services.systemd-boot-random-seed.enable = false; # faster boot
    services.greetd.serviceConfig.Type = lib.mkForce "simple"; # faster boot

    user.services = {
      # Speakers start at volume 0; headphone/bluetooth route volumes persist
      wireplumber.serviceConfig.ExecStartPre = "-${pkgs.gnused}/bin/sed -Ei '/:output:.*[Ss]peaker=/s/[0-9]+[.][0-9]+([],])/0.0\\\\1/g' %S/wireplumber/default-routes"; # \\\\ = systemd unescapes once
      # pinentry-bemenu reads BEMENU_OPTS from gpg-agent's env: nord colors, no wrapper process
      gpg-agent.environment.BEMENU_OPTS = with (import ../nord.nix).hex;
        "--fn 'monospace 11' --tb '${nord0}' --tf '${nord8}' --fb '${nord0}' --ff '${nord6}' --cb '${nord0}' --cf '${nord6}' --nb '${nord0}' --nf '${nord4}' --hb '${nord10}' --hf '${nord6}'";
    };
  };

  fonts = {
    enableDefaultPackages = false; # drops noto cjk, unifont, freefont, gyre (~155M)
    packages = with pkgs; [
      # reduce font size
      (runCommand "iosevka-nerd-font-mono" {} ''
        mkdir -p $out/share/fonts/truetype
        cp ${nerd-fonts.iosevka}/share/fonts/truetype/NerdFonts/Iosevka/IosevkaNerdFontMono-{Regular,Bold,Italic,BoldItalic}.ttf $out/share/fonts/truetype/
      '')
      # one variable ttc covers SC/TC/HK/JP/KR, drops the mono ttc
      (runCommand "noto-sans-cjk" {} ''
        install -Dm444 -t $out/share/fonts/opentype ${noto-fonts-cjk-sans}/share/fonts/opentype/noto-cjk/NotoSansCJK-VF.otf.ttc
      '')
      dejavu_fonts # fallback sans/serif
      liberation_ttf # metric-compatible Arial/Times for web pages
      noto-fonts-color-emoji
    ];
  };
  # ns/nde trim after their gc (/etc/deploy-gc): nothing on a timer
  services.fstrim.enable = false;

  programs = {
    dconf.enable = true; # For hm
    gpu-screen-recorder.enable = true; # Clipping & recording software
    gnupg.agent = { # passff unlocks need a GUI pinentry; bemenu hides typed input entirely (GTK ones show dots)
      enable = true;
      pinentryPackage = pkgs.pinentry-bemenu;
    };
    ssh = { # passphrase asked once per login, then cached
      startAgent = true;
      extraConfig = "AddKeysToAgent yes";
    };
  };

  console.colors = with import ../nord.nix; [ # TTY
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

  services = {
    # no daemons nothing here uses: color profiles (only printing pulls colord), udisks (usb automount is the udev rule below, no gvfs:
    # remote files are yazi's sftp)
    colord.enable = false;
    udisks2.enable = false;
    # usb automount, no daemon: mounts on first access at /run/media/system/<label>, unmounts after 10s idle (safe to pull),
    # units go away on unplug; --owner gives the user filesystems without unix owners (refused on the rest)
    udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{ID_FS_TYPE}=="vfat|exfat|ntfs", RUN+="${config.systemd.package}/bin/systemd-mount --no-block --automount=yes --timeout-idle-sec=10s --collect --owner=${user} -o nosuid,nodev $devnode"
      ACTION=="add", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{ID_FS_USAGE}=="filesystem", ENV{ID_FS_TYPE}!="vfat|exfat|ntfs", RUN+="${config.systemd.package}/bin/systemd-mount --no-block --automount=yes --timeout-idle-sec=10s --collect -o nosuid,nodev $devnode"
    '';
    logind.settings.Login.HandlePowerKey = "ignore"; # Don't turn off computer on power key press

    # Prevent crashes
    earlyoom.enable = true;
    speechd.enable = false; # unused TTS daemon, browsers spawn it
    scx-loader = { # sched_ext scheduler that favors interactive tasks
      enable = true;
      config.default_sched = "scx_lavd";
    };

    greetd = { # Autologin; enables graphical-desktop: pipewire (alsa, pulse), graphics, default fonts
      enable = true;
      settings = {
        # a class=user session: as the greeter (class=greeter) it isn't the display session, so any
        # ssh login would take that over and polkit would deny the user services (suspend, fprintd)
        initial_session = {
          command = "${sway}";
          inherit user;
        };
        default_session.command = "${pkgs.greetd}/bin/agreety --cmd ${sway}"; # after logout
      };
    };
  };

  security = {
    rtkit.enable = true; # better audio latency
    pam.services.flurry-auth.nodelay = true; # handle our own delays
  };

  # Since we dont use the sway nix module we have to set the portal explicitly for things like flatpak and screensharing to work
  xdg.portal = {
    wlr = {
      enable = true;
      settings.screencast = { # needed for now
        chooser_type = "simple";
        chooser_cmd = "${pkgs.slurp}/bin/slurp -f %o -or";
      };
    };
    extraPortals = [ pkgs.xdg-desktop-portal-gtk ];
    config.sway = {
      default = [ "gtk" "wlr" ];
      "org.freedesktop.impl.portal.Screenshot" = [ "wlr" ];
      "org.freedesktop.impl.portal.ScreenCast" = [ "wlr" ];
    };
  };
}
