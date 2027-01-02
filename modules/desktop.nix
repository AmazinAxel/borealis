{ borealis, pkgs, lib, config, ... }: let
  inherit (config.borealis) user;
  inherit (config.users.users.${user}) home;
  nord = import ../nord.nix;
  fonts = import ../home-manager/fonts.nix pkgs;
  # greetd parses its config itself and rejects the """ strings nix emits for commands containing ", so no nested quotes
  sway = pkgs.writeShellScript "sway-session" "exec fish -lc 'exec sway'";
in {
  imports = [ ../apps/yazi.nix ../apps/tmux.nix ../apps/gitui.nix ../apps/helix.nix ../apps/zen.nix ../apps/gnome-text-editor.nix ../apps/nts.nix ../apps/dns-portal.nix ./contain-sound.nix ./pc.nix ]; # every desktop: yazi, tmux (Win+N types `f ` in it), gitui, helix, browser, GUI editor

  # full git: +78M perl modules, docs. GnuPG 2.5 (gnupg.package below): decrypts the store's ML-KEM subkey
  nixpkgs.overlays = [ (final: prev: {
    pass = prev.pass.override { git = final.gitMinimal; x11Support = false; gnupg = final.gnupg_25_experimental; };
  }) ];

  boot.kernelParams = [ "intel_iommu=on" ]; # pc.nix has the strict IOMMU flushes and the rest of the kernel hardening
  services.hardware.bolt.enable = true; # behind a strict IOMMU (pc.nix) bolt authorizes new thunderbolt devices itself; the IOMMU keeps them out of memory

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
      (import ../contain.nix pkgs gthumb { files = true; net = false; keep = [ "Downloads" "Pictures" "Videos" "Wallpapers" ]; see = [ "Music" ]; })
    ];
    persistence."/persist" = {
      directories = [ "/var/lib/systemd/backlight" ];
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
      "R! /persist${home}/.local/share/fish/[!f]* - - - - -" # fish_history only: fish also runs vendor_conf.d and vendor_functions.d from here
    ] # xdg user dirs here, not in HM activation (createDirectories is off in home.nix): ~10 ms less before greetd
      ++ map (d: "d ${d} 0755 ${user} ${config.users.users.${user}.group} -") (with config.home-manager.users.${user}.xdg.userDirs;
        lib.filter (d: d != null && d != home) ([ documents download music pictures videos ] ++ lib.attrValues extraConfig));
    sleep.settings.Sleep.HibernateMode = "platform"; # ONLY POWER BUTTON FOR UNHIBERNATION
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

    speechd.enable = false; # unused TTS daemon, browsers spawn it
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
