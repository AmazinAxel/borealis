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
  # flurry's module builds from its flake's nixpkgs.legacyPackages, a second nixpkgs evaluation per host (~0.6M
  # thunks) of the same nixpkgs (follows): the same expression from this host's pkgs gives the same package
  programs.flurry.package = pkgs.callPackage "${borealis.flurry}/package.nix" {
    inherit (borealis.flurry.packages.${pkgs.stdenv.hostPlatform.system}) sideview;
    settings = lib.filterAttrs (_: v: v != null) config.programs.flurry.settings;
  };
}
