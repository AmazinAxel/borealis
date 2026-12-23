{ config, pkgs, lib, ... }: {
  # programs.kdeconnect minus its global firewall ranges: kde connect ports on the mesh only
  environment.systemPackages = [ pkgs.valent ];
  hardware.uinput.enable = lib.mkDefault true; # remote input plugin (any paired device can type into the session: pair only own devices)
  networking.firewall.interfaces = lib.genAttrs (lib.intersectLists [ "wg0" ] config.borealis.meshInterfaces) (_: rec { # wg0 only: on wg1 the hub can forge a peer address
    allowedTCPPortRanges = [{ from = 1714; to = 1764; }];
    allowedUDPPortRanges = allowedTCPPortRanges;
  });
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".config/valent"; mode = "0700"; } ]; # pairing keys
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.config/valent 0700 - - -" ]; # impermanence mode only applies on creation
  home-manager.users.${config.borealis.user}.wayland.windowManager.sway.config.window.commands = [{
    criteria.app_id = "ca.andyholmes.Valent"; # device panel + sms window
    command = "floating enable";
  }];
}
