{ config, pkgs, ... }: {
  # closed-source vendor app: contained (contain.nix), its folder and Downloads only. X11 (its wrapper sets xcb), the
  # printer over USB serial or the network
  environment.systemPackages = [ (import ../contain.nix pkgs pkgs.flashprint {
    name = "flashprint";
    keep = [ ".FlashPrint5" "Downloads" ] ++ config.borealis.appFolders.flashprint or [ ];
    files = true; # a model opened from anywhere: read-only
    x11 = true;
    dev = [ "bus/usb" "ttyACM0" "ttyACM1" ]; # the printer must be plugged in before FlashPrint starts
  }) ];
  programs.yazi.settings.yazi.opener.flashprint = [{ run = "flashprint %s1"; desc = "FlashPrint"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".FlashPrint5" ];
}
