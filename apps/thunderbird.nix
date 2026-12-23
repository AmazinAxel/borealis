{ config, pkgs, ... }: {
  environment.systemPackages = [ pkgs.thunderbird ];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".thunderbird"; mode = "0700"; } ]; # mail, saved passwords
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.thunderbird 0700 - - -" ]; # impermanence mode only applies on creation
}
