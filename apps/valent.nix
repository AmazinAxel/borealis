{ config, pkgs, lib, ... }: {
  # programs.kdeconnect minus its global firewall ranges: kde connect ports on the mesh only
  environment.systemPackages = [ pkgs.valent ];
  hardware.uinput.enable = lib.mkDefault true; # remote input plugin
  networking.firewall.interfaces = lib.genAttrs config.borealis.meshInterfaces (_: rec {
    allowedTCPPortRanges = [{ from = 1714; to = 1764; }];
    allowedUDPPortRanges = allowedTCPPortRanges;
  });
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".config/valent" ];
  home-manager.users.${config.borealis.user}.wayland.windowManager.sway.config.window.commands = [{
    criteria.app_id = "ca.andyholmes.Valent"; # device panel + sms window
    command = "floating enable";
  }];
}
