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
    # only the HM program/service modules borealis configures, not all ~800 (faster eval); hosts using other HM
    # programs add them: home-manager.sharedModules = [ "${borealis.home-manager}/modules/programs/<name>.nix" ]
    minimal = true;
    sharedModules = map (m: "${borealis.home-manager}/modules/${m}") [
      "programs/claude-code" "programs/foot.nix" "programs/git.nix" "programs/gitui.nix" "programs/helix.nix" "programs/prismlauncher.nix"
      "programs/ssh.nix" "programs/swappy.nix" "programs/tmux.nix" "programs/vscode" "programs/yazi.nix" "services/mpd.nix"
    ];
    useGlobalPkgs = true; # Faster eval
    useUserPackages = true; # skip nix-env profile install on boot
  };
}
