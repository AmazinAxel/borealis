{ config, pkgs, ... }: let
  kicad = pkgs.symlinkJoin {
    name = "kicad"; paths = [ pkgs.kicad ]; nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = "wrapProgram $out/bin/kicad --set GTK_THEME Adwaita";
    inherit (pkgs.kicad) meta;
  };
in {
  # downloaded projects, footprints and plugins (Python): contained (contain.nix). Its config and libraries, Documents
  # and Downloads, plus borealis.appFolders.kicad for project folders elsewhere
  environment.systemPackages = [ (import ../contain.nix pkgs kicad {
    name = "kicad";
    keep = [ ".config/kicad" ".local/share/kicad" "Documents" "Downloads" ] ++ config.borealis.appFolders.kicad or [ ];
    hide = config.borealis.appHide;
    files = true;
    bus = [ ]; # help and datasheet links open in the browser
  }) ];
  programs.yazi.settings.yazi.opener.kicad = [{ run = "kicad %s1"; desc = "KiCad"; orphan = true; }];
  programs.yazi.settings.yazi.opener.pcbnew = [{ run = "pcbnew %s1"; desc = "KiCad PCB editor"; orphan = true; }];
  programs.yazi.settings.yazi.opener.eeschema = [{ run = "eeschema %s1"; desc = "KiCad schematic editor"; orphan = true; }];
  programs.yazi.settings.yazi.opener.gerbview = [{ run = "gerbview %s"; desc = "GerbView"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [
    ".config/kicad"
    ".local/share/kicad"
  ];
}
