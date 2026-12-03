{
  # Trim closure for slow remote deploys (arm, headless); HM follows these (home-manager.nix)
  # (nixpkgs source + installer tools: options.nix, for every host that builds elsewhere)
  xdg.mime.enable = false; # pulls shared-mime-info
  programs.fish.generateCompletions = false; # parses man pages of every package at build time
}
