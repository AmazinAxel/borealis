{ borealis, pkgs, lib, config, osConfig, ... }: {
  imports = [ borealis.flurry.homeManagerModules.default ];

  programs.flurry = {
    enable = true;
    settings = {
      fileManager = [ "footclient" "yazi" ]; # folder reminders open yazi there
      imageViewer = [ "gthumb" ];
      vpn = lib.mkIf (osConfig.systemd.services ? wg-exit) { unit = "wg-exit.service"; interface = "wgx"; }; # apps/mesh.nix exit node
      # Mod+Enter: float over workspaces with apps other than foot
      # Mod+B: foot's server switches palettes on SIGUSR1/SIGUSR2
      theme = {
        dark = "Graphite-Dark-nord";
        light = "Graphite-Light-nord";
        dir = "${config.gtk.theme.package}/share/themes";
        signalUnits = [ "foot.service" ];
      };
      terminal = {
        command = [ "footclient" ];
        floating = [ "footclient" "--app-id" "foot-float" ];
        tiledWith = [ "foot" ];
      };
      fonts = with pkgs; let trimmed = import ./fonts.nix pkgs; in [
        trimmed.sora
        # setting fonts replaces flurry's default list
        nerd-fonts.iosevka
        noto-fonts-color-emoji
        trimmed.noto-sans-cjk # the system's: variable ttc, SC/TC/HK/JP/KR
        trimmed.noto-symbols
        dejavu_fonts
      ];
    };
  };
  # same package from this host's pkgs, not a second nixpkgs evaluation from flurry's flake (~0.6M thunks)
  programs.flurry.package = pkgs.callPackage "${borealis.flurry}/package.nix" {
    inherit (borealis.flurry.packages.${pkgs.stdenv.hostPlatform.system}) sideview;
    settings = lib.filterAttrs (_: v: v != null) config.programs.flurry.settings;
  };
}
