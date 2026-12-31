{ config, pkgs, ... }: let
  inherit (config.borealis) user;
  prismThemes = pkgs.fetchFromGitHub {
    owner = "PrismLauncher";
    repo = "Themes";
    rev = "9e921ca23a1838f87e0699517a77da5e92921a11";
    hash = "sha256-V6mkItSVA/TSC0yWKvcps/ewAC0nSd1KSBr8Pvdv8z8=";
  };
in {
  programs.yazi.settings.yazi.opener.prism = [{ run = "prismlauncher %s1"; desc = "Prism Launcher"; orphan = true; }];
  environment.persistence."/persist".users.${user}.directories = [
    { directory = ".local/share/PrismLauncher"; mode = "0700"; } # Microsoft account tokens
  ];
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${user}.home}/.local/share/PrismLauncher 0700 - - -" ]; # impermanence mode only applies on creation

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
      # current Minecraft only (not 8/17/21 too); mods are strangers' code: of the home they get this and Downloads
      package = import ../contain.nix pkgs (pkgs.prismlauncher.override { jdks = [ pkgs.jdk25 ]; }) {
        keep = [ ".local/share/PrismLauncher" "Downloads" ];
        sound = "play"; # "full" for a voice chat mod: those need the microphone
        bus = [ ];
        dev = [ "input" ]; # controllers
        env.SDL_JOYSTICK_DISABLE_UDEV = "1"; # udev's hotplug events don't arrive in a namespace: SDL watches /dev/input instead
      };
    };
    # HM's own settings activation runs crudini (python) every boot: run it only when a line is missing
    home.activation.prismlauncherConfigActivation = hm.lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      cfg="${data}/prismlauncher.cfg"
      mkdir -p "${data}"
      [ -e "$cfg" ] || echo '[General]' > "$cfg"
      grep -qFxvf "$cfg" ${settings} && run ${pkgs.crudini}/bin/crudini --merge --ini-options=nospace "$cfg" < ${settings}
    '';
    # programs.prismlauncher.themes.Nord minus its pathIsDirectory assertion (import-from-derivation at eval)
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
