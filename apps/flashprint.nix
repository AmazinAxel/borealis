{ config, pkgs, ... }: {
  environment.systemPackages = [ pkgs.flashprint ];
  programs.yazi.settings.yazi.opener.flashprint = [{ run = "flashprint %s1"; desc = "FlashPrint"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".FlashPrint5" ];
}
