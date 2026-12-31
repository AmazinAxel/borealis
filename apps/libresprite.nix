{ config, pkgs, ... }: {
  # pixel editor on Wayland (SDL; Aseprite itself is Xlib only). Downloaded sprites and Lua scripts: contained
  # (contain.nix), no network, its config, Pictures, Downloads and borealis.appFolders.libresprite
  environment.systemPackages = [ (import ../contain.nix pkgs pkgs.libresprite {
    name = "libresprite";
    keep = [ ".config/libresprite" "Pictures" "Downloads" ] ++ config.borealis.appFolders.libresprite or [ ];
    files = true;
    net = false;
    env.SDL_VIDEODRIVER = "wayland";
  }) ];
  programs.yazi.settings.yazi.opener.libresprite = [{ run = "libresprite %s"; desc = "LibreSprite"; orphan = true; }];
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".config/libresprite" ];
}
