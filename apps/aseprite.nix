{ config, pkgs, ... }: let
  inherit (config.borealis) user;
  nordTheme = pkgs.fetchFromGitHub {
    owner = "marsn3";
    repo = "aseprite-nord";
    rev = "919d9e230ef397f05a4caa870585c99639451d63";
    hash = "sha256-OXeOBBEXHDQF9qMtuOta3jjd0KpcGXQ45XanfPgxQc0=";
  };
in {
  # downloaded sprites and scripts (Lua extensions): contained (contain.nix), no network. Xlib only: Xwayland
  environment.systemPackages = [ (import ../contain.nix pkgs pkgs.aseprite {
    name = "aseprite";
    keep = [ ".config/aseprite" "Pictures" "Downloads" ] ++ config.borealis.appFolders.aseprite or [ ];
    files = true;
    net = false;
    x11 = true;
  }) ];
  programs.yazi.settings.yazi.opener.aseprite = [{ run = "aseprite %s"; desc = "Aseprite"; orphan = true; }];
  environment.persistence."/persist".users.${user}.directories = [ ".config/aseprite" ];

  home-manager.users.${user} = { lib, ... }: {
    xdg.configFile."aseprite/extensions/aseprite-nord" = {
      source = nordTheme;
      recursive = true; # a plain link breaks the build
    };

    # aseprite keeps the value once set: run crudini (python) only when [theme] lacks it
    home.activation.asepriteTheme = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
      ini=$HOME/.config/aseprite/aseprite.ini
      sed -n '/^\[theme\]/,/^\[/p' "$ini" 2>/dev/null | grep -x 'selected = Nord' >/dev/null \
        || run ${pkgs.crudini}/bin/crudini --set "$ini" theme selected Nord
    '';
  };
}
