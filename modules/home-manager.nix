{ borealis, config, lib, ... }: {
  home-manager = {
    users.${config.borealis.user} = {
      home.stateVersion = lib.mkDefault "26.05";
      home.enableNixpkgsReleaseCheck = false;
      programs.man.enable = false; # HM default-on, pulls man-db + groff; system docs are off anyway
      manual.manpages.enable = false;
      # follow the system trims (slim.nix)
      xdg.mime.enable = lib.mkDefault config.xdg.mime.enable;
      systemd.user.systemctlPath = "${config.systemd.package}/bin/systemctl"; # the system's systemd, not a second copy
    };
    extraSpecialArgs = { inherit borealis; };
    useGlobalPkgs = true; # Faster eval
    useUserPackages = true; # skip nix-env profile install on boot
  };
}
