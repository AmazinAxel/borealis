{ config, pkgs, ... }: {
  environment.systemPackages = [ (pkgs.discord.override { useFHSEnv = false; }) ]; # FHS env pulls gcc + all glibc locales (~530M)
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".config/discord"; mode = "0700"; } ]; # login token
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.config/discord 0700 - - -" ]; # impermanence mode only applies on creation
}
