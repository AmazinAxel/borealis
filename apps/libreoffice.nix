{ config, pkgs, ... }: {
  # documents can carry macros: contained (contain.nix), with its profile and the document folders only. Network on:
  # printing reaches cups on localhost:631
  environment.systemPackages = [ (import ../contain.nix pkgs pkgs.libreoffice {
    name = "libreoffice";
    keep = [ ".config/libreoffice" "Documents" "Downloads" ] ++ config.borealis.appFolders.libreoffice or [ ];
    see = [ "Pictures" ]; # images to insert
    hide = config.borealis.appHide;
    files = true; # a document opened from anywhere else: read-only, Save As into Documents
    bus = [ ];
  }) ];
  programs.yazi.settings.yazi.opener.office = [{ run = "libreoffice %s"; desc = "LibreOffice"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".config/libreoffice" ];
}
