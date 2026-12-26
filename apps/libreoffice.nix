{ config, pkgs, ... }: {
  environment.systemPackages = [ pkgs.libreoffice ];
  programs.yazi.settings.yazi.opener.office = [{ run = "libreoffice %s"; desc = "LibreOffice"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".config/libreoffice" ];
}
