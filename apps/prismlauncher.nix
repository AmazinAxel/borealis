{ config, pkgs, ... }: let
  inherit (config.borealis) user;
  prismThemes = pkgs.fetchFromGitHub {
    owner = "PrismLauncher";
    repo = "Themes";
    rev = "9e921ca23a1838f87e0699517a77da5e92921a11";
    hash = "sha256-V6mkItSVA/TSC0yWKvcps/ewAC0nSd1KSBr8Pvdv8z8=";
  };
in {
  environment.persistence."/persist".users.${user}.directories = [
    ".local/share/PrismLauncher"
    ".cache/qtshadercache-x86_64-little_endian-lp64"
  ];

  home-manager.users.${user} = hm: let
    data = "${hm.config.xdg.dataHome}/PrismLauncher";
    # same file HM's programs.prismlauncher.settings generates; merged below by a guarded copy of its activation
    settings = (pkgs.formats.ini { }).generate "prismlauncher-static.cfg" { General = {
      CloseAfterLaunch = true;
      QuitAfterGameStop = true;
      ShowConsoleOnError = false;

      StatusBarVisible = false;

      ShowGameTime = false;
      RecordGameTime = false;
      ShowGlobalGameTime = false;

      ApplicationTheme = "Nord";
      IconTheme = "Ore UI";
      ConsoleFont = "Iosevka Nerd Font Mono";

      Env = ''"{\"SDL_VIDEO_DRIVER\":\"wayland\"}"''; # SDL3 game window on Wayland, not XWayland (Qt-quoted JSON)
    }; };
  in {
    programs.prismlauncher = {
      enable = true;
      package = pkgs.prismlauncher.override { jdks = [ pkgs.jdk25 ]; }; # current Minecraft only (not 8/17/21 too)
    };
    # HM's settings activation starts python (crudini) on every activation, so every boot; merging only changes
    # the file when a line is missing, so start it only then
    home.activation.prismlauncherConfigActivation = hm.lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      cfg="${data}/prismlauncher.cfg"
      mkdir -p "${data}"
      [ -e "$cfg" ] || echo '[General]' > "$cfg"
      grep -qFxvf "$cfg" ${settings} && run ${pkgs.crudini}/bin/crudini --merge --ini-options=nospace "$cfg" < ${settings}
    '';
    # what programs.prismlauncher.themes.Nord writes, minus its pathIsDirectory assertion: that read the fetched
    # source during eval (import-from-derivation: every eval waits on the download, and fails where IFD is off)
    home.file = {
      "${data}/themes/Nord" = { source = "${prismThemes}/themes/Nord"; recursive = true; };
      "${data}/iconthemes/Ore UI".source = "${prismThemes}/icons/Ore UI";
    };

    wayland.windowManager.sway.config.window.commands = [{
      criteria.app_id = "PrismLauncher"; # Minecraft launcher
      command = "floating enable";
    }];
  };
}
