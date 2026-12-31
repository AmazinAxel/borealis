{ borealis, config, lib, pkgs, ... }: let
  inherit (config.borealis) user;
  mods = [
    "ad97bb70-0066-4e42-9b5f-173a5e42c6fc" # better pins/essentials
    "a6335949-4465-4b71-926c-4a52d34bc9c0" # better find bar
    "81fcd6b3-f014-4796-988f-6c3cb3874db8" # declutter context menu
    "c6813222-6571-4ba6-8faf-58f3343324f6" # remove rounded corners
    "d8b79d4a-6cba-4495-9ff6-d6d30b0e94fe" # better active tab highlight
    "e51b85e6-cef5-45d4-9fff-6986637974e1" # smaller toast
  ];
  # their CSS styles the browser's own UI (the URL bar too), and zen-browser-flake downloads it from the store's main
  # branch, unchecked. Pinned here; a new mod or version: rev + hash
  modStore = pkgs.fetchFromGitHub {
    owner = "zen-browser";
    repo = "theme-store";
    rev = "7173dba5d060417fd65764b706856ae609496e31";
    nonConeMode = true;
    sparseCheckout = map (m: "/themes/${m}/") mods ++ [ "!*.png" ];
    hash = "sha256-r+wHoWAPOE4xtHZjzkMDTICQ2UArC9q0DoLiYBTgjoI=";
  };
in {
  environment.sessionVariables.MOZ_DBUS_REMOTE = "1"; # fix zen screensharing
  programs.yazi.settings.yazi.opener.browser = [{ run = "zen-beta %s"; desc = "Zen Browser"; orphan = true; }];
  environment.persistence."/persist".users.${user}.directories = [ { directory = ".config/zen"; mode = "0700"; } ];

  home-manager.users.${user} = hm: {
    imports = [ borealis.zen-browser.homeModules.beta ];

    programs.zen-browser = {
      enable = true;
      # same derivation from our pkgs instead of the flake's own nixpkgs instance: ~195k fewer eval thunks
      unwrappedPackage = (import "${borealis.zen-browser}/default.nix" { inherit pkgs; }).beta-unwrapped.override {
        inherit (hm.config.programs.zen-browser) policies enablePrivateDesktopEntry;
      };
      setAsDefaultBrowser = true;
      nativeMessagingHosts = [ pkgs.passff-host ]; # pass store integration
      # PassFF reads managed storage (locks these in its options page); only non-default prefs, and checkDomain
      policies = {
        DisableTelemetry = true;
        DisableFirefoxStudies = true;
        DisablePocket = true;
        OfferToSaveLogins = false; # passwords live in pass
        PasswordManagerEnabled = false;
        DisableFormHistory = true;
        # extension allowlist: anything else is blocked (a malicious addon reads every page + passff); add an ID here to install a new one
        ExtensionSettings = { "*".installation_mode = "blocked"; } // lib.genAttrs [
          "{333f4540-f467-419b-8410-233078ae8813}" "{5f884915-160e-4276-a216-770a753a3abe}" "{aecec67f-0d10-4fa7-b7c7-609a2db280cf}"
          "{f4c9e1d6-6630-4600-ad50-d223eab7f3e7}" "addon@darkreader.org" "caramel@devino.ca" "myallychou@gmail.com"
          "noebayliveFF@pinkavocado.dev" "passff@invicem.pro" "uBlock0@raymondhill.net"
        ] (_: { installation_mode = "allowed"; });
      };
      policies."3rdparty".Extensions."passff@invicem.pro" = {
        autoFill = false; # true decrypts on page load -> pinentry prompt
        autoSubmit = false; # a look-alike page gets no automatic form post of the filled credentials
        checkDomain = 1; # the default, locked: ask before filling a login on a host that doesn't match the entry (a look-alike phishing domain)
        contextMenu = false;
        enterBehavior = 2;
        shiftEnterBehavior = 3;
        indexMetaUrls = false; # true decrypts every entry at browser start (to index url: lines) -> pinentry prompt
        markFillable = false;
        showNewPassButton = false;
        showStatus = false;
        submitFillable = false;
        tbMenuShortcut = "Ctrl+Y";
      };

      profiles.default = {
        settings = { # the rest comes from Mozilla settings sync
          "mousewheel.min_line_scroll_amount" = 50;

          "dom.security.https_only_mode" = true;
          # WebRTC: no local/LAN addresses leak to pages
          "media.peerconnection.ice.default_address_only" = true;
          "media.peerconnection.ice.no_host" = true;

          # DoH first: HTTPS records enable ECH (encrypted SNI); falls back to resolved, so captive portals still load
          "network.trr.mode" = 2;
          "network.trr.uri" = "https://mozilla.cloudflare-dns.com/dns-query";

          # middle mouse fixes
          "middlemouse.paste" = false;
          "middlemouse.contentLoadURL" = false;
          "toolkit.tabbox.switchByScrolling" = true;

          # pages get shortcuts first (ctrl+s, ctrl+shift+z in web VS Code), Zen only what they ignore; ctrl+t/n/w/q and ctrl+shift+p stay Zen's
          "zen.keyboard.shortcuts.override-page-shortcuts" = false;

          "zen.view.window.scheme" = 2; # follow system theme
          "zen.view.compact.hide-toolbar" = true;
          "zen.view.compact.toolbar-hide-after-hover.duration" = 500;
          "zen.watermark.enabled" = false;
          "zen.little-window.intro-dismissed" = true; # no ctrl+w hint in little windows
          "zen.urlbar.wait-to-clear" = 5000;
          "zen.urlbar.replace-newtab" = true; # open new tab page
          "zen.workspaces.show-workspace-indicator" = false;

          # hide new tab clutter
          "browser.newtabpage.activity-stream.feeds.system.topsites" = false;
          "browser.newtabpage.activity-stream.feeds.system.topstories" = false;

          # MOD THEMING
          "uc.essentials.width" = "Normal"; # thin normal wide
          "uc.essentials.gap" = "Normal"; # small normal big
          "uc.essentials.same-height" = true;
          "uc.superpins.border" = "pins";
          "uc.remove-sidebar-scrollbar" = true;
          "uc.tabs.show-separator" = "never";
          "uc.tabs.dim-type" = "both";
          "uc.pinned.height" = "small";
          "uc.favicon.size" = "large";
          "uc.workspace.icon.size" = "large";
          "uc.workspace.current.icon.size" = "large";

          "theme.better_find_bar.transparent_background" = true;
          "theme-better_find_bar-hide_match_case" = "hide_immediately";
          "theme-better_find_bar-hide_match_diacritics" = "hide_immediately";
          "theme-better_find_bar-hide_whole_words" = "hide_immediately";
          "theme.better_find_bar.hide_find_status" = true;

          "uc.fixcontext.ergonomicsfortabs" = true;
          "uc.hidecontext.separators" = true;
          "uc.hidecontext.icons" = true;
          "uc.fixcontext.applyzenaccent" = true;
          "uc.hidecontext.copylink" = true;
          "uc.hidecontext.bookmark" = true;
          "uc.hidecontext.mutetab" = true;
          "uc.hidecontext.newcontainer" = true;
          "uc.hidecontext.sendtodevice" = true;
          "uc.hidecontext.closetab" = true;
          "uc.hidecontext.askchatbot" = true;
          "uc.hidecontext.search" = true;
          "uc.hidecontext.searchinpriv" = true;
          "uc.hidecontext.translate" = true;
          "uc.hidecontext.printselection" = true;
          "uc.hidecontext.image" = true;
          "uc.hidecontext.audiovideo" = true;
          "uc.hidecontext.checkspelling" = true;
          "uc.hidecontext.selectalltext" = true;
          "uc.hidecontext.reloadtab" = true;
          "uc.hidecontext.duplicatetab" = true;
          "uc.hidecontext.savelink" = true;
          "uc.hidecontext.screenshot" = true;
          "uc.hidecontext.navigation" = true;
        };

        # little window: hide whole toolbar; copy-url button everywhere
        userChrome = ''
          #zen-copy-url-button, :root[zen-little-window] #navigator-toolbox, :root[zen-little-window] #zen-appcontent-navbar-wrapper { display: none !important; }
        '';

        search = {
          default = "bing";
          force = true;
          engines = {
            "MyNixOS" = {
              urls = [{
                template = "https://mynixos.com/search";
                params = [{ name = "q"; value = "{searchTerms}"; }];
              }];
              definedAliases = [ "@nix" ];
              icon = "https://mynixos.com/favicon.ico";
              updateInterval = 24 * 60 * 60 * 1000;
            };
          };
        };

        inherit mods;
      };
      # before the flake's own fragment (priority 100), which only downloads a mod whose directory is missing. Zen reads
      # each mod's settings from these files, so they stay in its layout
      activationFragments.default = [{ priority = 50; text = ''
        zen="${hm.config.programs.zen-browser.profilesPath}/${hm.config.programs.zen-browser.profiles.default.path}"
        pinned=; [ "$(cat "$zen/zen-mods-pin" 2>/dev/null)" = ${modStore} ] && pinned=1
        for m in ${toString mods}; do [ -d "$zen/chrome/zen-themes/$m" ] || pinned=; done
        if [ -z "$pinned" ]; then
          mkdir -p "$zen/chrome/zen-themes"
          for m in ${toString mods}; do
            rm -rf "$zen/chrome/zen-themes/$m"
            cp -r --no-preserve=mode ${modStore}/themes/$m "$zen/chrome/zen-themes/$m"
          done
          [ -s "$zen/zen-themes.json" ] || echo '{}' > "$zen/zen-themes.json"
          # a mod switched off in Zen stays off
          ${lib.getExe pkgs.jq} -s '.[0] as $old | reduce .[1:][] as $m ($old; .[$m.id] = $m + ($old[$m.id] // {} | with_entries(select(.key == "enabled"))))' \
            "$zen/zen-themes.json" ${modStore}/themes/*/theme.json > "$zen/zen-themes.json.new" \
            && mv "$zen/zen-themes.json.new" "$zen/zen-themes.json" && echo ${modStore} > "$zen/zen-mods-pin"
        fi
      ''; }];
    };

    xdg.mimeApps.defaultApplications."application/pdf" = "zen-beta.desktop";
    wayland.windowManager.sway.config = {
      keybindings."Mod4+E" = "exec zen-beta";
      window.commands = map (title: { criteria = { app_id = "zen-beta"; inherit title; }; command = "floating enable"; }) [
        "Little Zen$" # popup/link windows
        ".*PassFF.*" # PassFF popup
      ];
    };
  };
}
