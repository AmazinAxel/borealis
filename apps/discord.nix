{ config, pkgs, ... }: {
  environment.systemPackages = [ (import ../contain.nix pkgs (pkgs.discord.override { useFHSEnv = false; }) { # FHS env pulls gcc + all glibc locales (~530M)
    keep = [ ".config/discord" "Downloads" ]; # uploads: from here, Pictures or Videos, or pasted
    see = [ "Pictures" "Videos" ".cache/flurry" ]; # flurry: compressed videos, pasted by path
    bus = map (i: "--call=org.freedesktop.portal.Desktop=org.freedesktop.portal.${i}.*") [ "ScreenCast" "FileChooser" ]; # FileChooser: uploads pick in yazi, only the path comes back
    sound = "full"; # calls, and screen shares with sound
    dev = map (n: "video${toString n}") [ 0 1 2 3 ]; # cameras
  }) ];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".config/discord"; mode = "0700"; } ]; # login token
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.config/discord 0700 - - -" ]; # impermanence mode only applies on creation
}
