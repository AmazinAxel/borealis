{ borealis, config, lib, pkgs, ... }: let
  inherit (config.borealis) user;
  spicePkgs = borealis.spicetify-nix.legacyPackages.${pkgs.stdenv.hostPlatform.system};
in {
  environment.persistence."/persist".users.${user}.directories = [
    { directory = ".config/spotify"; mode = "0700"; } # login
    ".cache/spotify"
  ];
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${user}.home}/.config/spotify 0700 - - -" ]; # impermanence mode only applies on creation

  home-manager.users.${user} = hm: {
    imports = [ borealis.spicetify-nix.homeManagerModules.default ];

    home.packages = [ (lib.hiPrio (import ../contain.nix pkgs hm.config.programs.spicetify.spicedSpotify { # over the module's own
      name = "spotify"; sound = "play";
      keep = [ ".config/spotify" ".cache/spotify" ];
      see = [ "Music" ]; # local files
      bus = [ "--own=org.mpris.MediaPlayer2.spotify" ];
    })) ];

    programs.spicetify = {
      enable = true; # wayland: nixpkgs' spotify wrapper unsets DISPLAY under NIXOS_OZONE_WL=1 (desktop.nix)

      theme = spicePkgs.themes.hazy;

      enabledExtensions = with spicePkgs.extensions; [
        autoSkipVideo
        adblock
        keyboardShortcut
        aiBandBlocker
        shuffle
        sideHide
        hidePodcasts
      ];
    };
  };
}
