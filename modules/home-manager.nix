{ borealis, config, lib, pkgs, ... }: {
  home-manager = {
    users.${config.borealis.user} = { lib, ... }: {
      # The desktop waits for the activation at every boot, and its four nix commands (a self-test, a profile nobody uses,
      # two GC roots) were 40% of it, starting nix-daemon too. The system generation already keeps this one from the GC
      home.activationGenerateGcRoot = false;
      home.extraActivationPath = [ (pkgs.runCommand "hm-no-nix" { } ''
        mkdir -p $out/bin
        printf '#!${pkgs.runtimeShell}\n' > $out/bin/nix-build
        chmod +x $out/bin/nix-build
        ln -s nix-build $out/bin/nix-env
      '') ];
      # where the next deploy finds the files and units of this one, to clean up after it
      home.activation.currentHome = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        run mkdir -p "''${currentGenGcPath%/*}"
        run ln -sfn "$newGenPath" "$currentGenGcPath"
      '';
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
    useGlobalPkgs = true; # faster eval
    useUserPackages = true; # skip nix-env profile install on boot
  };
}
