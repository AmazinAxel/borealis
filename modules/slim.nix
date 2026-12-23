{ lib, ... }: {
  # Trim closure for slow remote deploys (arm, headless); HM follows these (home-manager.nix)
  # (nixpkgs source + installer tools: options.nix, for every host that builds elsewhere)
  xdg.mime.enable = false; # pulls shared-mime-info
  programs.fish.generateCompletions = false; # parses man pages of every package at build time
  # per download, up to 16 at once: base.nix's 256M could take all the RAM of a small host
  nix.settings.download-buffer-size = lib.mkOverride 90 (4 * 1024 * 1024);
}
