{ config, pkgs, ... }: let
  inherit (config.borealis) user;
in {
  programs.yazi.settings.yazi.opener.code = [{ run = "code %s"; desc = "VS Code"; orphan = true; }];
  environment.persistence."/persist".users.${user}.directories = [
    { directory = ".config/Code"; mode = "0700"; } # extension secrets
    { directory = ".vscode-shared"; mode = "0700"; } # logins and recents
    { directory = ".vscode"; mode = "0700"; } # password store
  ];
  systemd.tmpfiles.rules = map (d: "z /persist${config.users.users.${user}.home}/${d} 0700 - - -") [ ".config/Code" ".vscode-shared" ".vscode" ]; # impermanence mode only applies on creation

  home-manager.users.${user} = { config, lib, ... }: {
    # HM's profile bookkeeping (bash + jq, every boot) only registers non-default profiles: skip it while there are none
    home.activation.vscodeProfiles = lib.mkIf (builtins.attrNames config.programs.vscode.profiles == [ "default" ])
      (lib.mkForce (lib.hm.dag.entryAfter [ "writeBoundary" ] ""));

    programs.vscode = {
      enable = true;
      mutableExtensionsDir = false; # extensions all nix-pinned: a rogue install has nowhere to land
      profiles.default = {
        enableExtensionUpdateCheck = false; # pinned by nix: nothing it finds could be installed
        extensions = with pkgs.vscode-extensions; [
          arcticicestudio.nord-visual-studio-code
          jnoortheen.nix-ide
          mechatroner.rainbow-csv
          davidanson.vscode-markdownlint # .md lint & spellcheck
          yzhang.markdown-all-in-one # .md keybinds, preview support
          github.vscode-github-actions
          dbaeumer.vscode-eslint
          ms-vscode.live-server
          ms-vscode-remote.remote-ssh
          svelte.svelte-vscode
          ms-vsliveshare.vsliveshare
        ] ++ pkgs.vscode-utils.extensionsFromVscodeMarketplace [{
          name = "Sk-VSC";
          publisher = "ayhamalali";
          version = "2.6.6";
          sha256 = "sha256-hTMSi3UTbum+mht9ELWReAX8V5/s61/f7iFEj70xj7Q";
        } {
          name = "vscode-nbt";
          publisher = "Misodee";
          version = "0.9.3";
          sha256 = "sha256-47AO385wHsiMquXX6YvhWbCkjOENzB4DECgwMCpeSv4";
        } {
          name = "nord-light";
          publisher = "huytd";
          version = "0.1.1";
          sha256 = "sha256-q2GG3j5j3CLGF02J7/plywKLkhUmm2Gn3MiSVmiZ+48=";
        }];

        userSettings = {
          # restricted mode until a folder is trusted (asked once per folder, kept in .config/Code):
          # no workspace settings, tasks or extension-run workspace binaries before that
          security.workspace.trust = { enabled = true; startupPrompt = "once"; untrustedFiles = "prompt"; };
          editor = {
            wordWrap = "on";
            fontFamily = "'Iosevka Nerd Font Mono'";
            fontLigatures = "'calt'"; # Iosevka ligatures
            minimap.enabled = false;
          };
          explorer = {
            confirmDelete = false;
            confirmDragAndDrop = false;
            confirmPasteNative = false;
          };
          git = {
            enableSmartCommit = true;
            confirmSync = false;
          };
          workbench = {
            startupEditor = "none";
            colorTheme = "Nord";
            preferredDarkColorTheme = "Nord";
            preferredLightColorTheme = "Nord Light";
            experimental.modernUI = false;
          };
          window = {
            autoDetectColorScheme = true; # follow system
            titleBarStyle = "custom"; # fixes a Wayland bug
          };
          chat.disableAIFeatures = true;
          terminal.integrated = {
            defaultProfile.linux = "fish";
            profiles.linux.fish = {
              path = "fish";
              icon = "terminal-bash";
            };
          };
          update.mode = "none";
          telemetry.telemetryLevel = "off";
          svelte.enable-ts-plugin = true; # Svelte TS intellisense
          javascript.updateImportsOnFileMove.enabled = "always";
          typescript.updateImportsOnFileMove.enabled = "always";
          diffEditor.ignoreTrimWhitespace = false;
          markdownlint.focusMode = 5; # no warnings near the cursor while typing
          "claudeCode.preferredLocation" = "panel"; # quoted: the key has a dot
        };
      };
    };
  };
}
