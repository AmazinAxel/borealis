{ config, pkgs, ... }: {
  # mail from anyone, attachments and add-ons: contained (contain.nix), its profile and Downloads writable, attachable
  # folders read-only
  environment.systemPackages = [ (import ../contain.nix pkgs pkgs.thunderbird {
    name = "thunderbird";
    keep = [ ".thunderbird" "Downloads" ] ++ config.borealis.appFolders.thunderbird or [ ];
    see = [ "Documents" "Pictures" "Videos" ];
    hide = config.borealis.appHide;
    files = true; # .eml opened from yazi
    bus = [ "--own=org.mozilla.thunderbird" "--own=org.mozilla.thunderbird.*" ]; # its single-instance remote, notifications
  }) ];
  programs.yazi.settings.yazi.opener.mail = [{ run = "thunderbird %s1"; desc = "Thunderbird"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".thunderbird"; mode = "0700"; } ]; # mail, saved passwords
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.thunderbird 0700 - - -" ]; # impermanence mode only applies on creation
}
