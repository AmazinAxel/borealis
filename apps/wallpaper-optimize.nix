# wallpaper-optimize FILE...: wallpapers into what flurry loads fastest (baseline JPEG covering the largest output).
# ImageMagick runs on downloaded images, so it is limited to JPEG/PNG/WebP (wallpaper-optimize.xml).
{ config, lib, pkgs, ... }: let
  cfg = config.borealis.wallpaperOptimize;
in {
  options.borealis.wallpaperOptimize.size = lib.mkOption {
    type = lib.types.submodule { options = { width = lib.mkOption { type = lib.types.ints.positive; }; height = lib.mkOption { type = lib.types.ints.positive; }; }; };
    default = { width = 1920; height = 1080; };
    description = "Largest output across your desktops, in device pixels. Never upscaled.";
  };
  config.environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "wallpaper-optimize";
      runtimeInputs = with pkgs; [ imagemagick libjpeg_turbo ];
      text = ''
        export MAGICK_CONFIGURE_PATH=${pkgs.writeTextDir "policy.xml" (builtins.readFile ./wallpaper-optimize.xml)}
        W=${toString cfg.size.width}
        H=${toString cfg.size.height}
      '' + builtins.readFile ./wallpaper-optimize.sh;
    })
  ];
}
