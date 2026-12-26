{ config, pkgs, ... }: {
  environment.systemPackages = with pkgs; [
    (symlinkJoin {
      name = "kicad"; paths = [ kicad ]; nativeBuildInputs = [ makeWrapper ];
      postBuild = "wrapProgram $out/bin/kicad --set GTK_THEME Adwaita";
    })
  ];
  programs.yazi.settings.yazi.opener.kicad = [{ run = "kicad %s1"; desc = "KiCad"; orphan = true; }];
  programs.yazi.settings.yazi.opener.pcbnew = [{ run = "pcbnew %s1"; desc = "KiCad PCB editor"; orphan = true; }];
  programs.yazi.settings.yazi.opener.eeschema = [{ run = "eeschema %s1"; desc = "KiCad schematic editor"; orphan = true; }];
  programs.yazi.settings.yazi.opener.gerbview = [{ run = "gerbview %s"; desc = "GerbView"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [
    ".config/kicad"
    ".local/share/kicad"
  ];
}
