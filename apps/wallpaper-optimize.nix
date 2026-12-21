# wallpaper-optimize FILE...: wallpapers into what flurry loads fastest (baseline JPEG covering the largest output).
# ImageMagick runs on downloaded images, so it is limited to JPEG/PNG/WebP (wallpaper-optimize.xml).
{ pkgs, ... }: {
  config.environment.systemPackages = [
    (pkgs.writeShellApplication {
      name = "wallpaper-optimize";
      runtimeInputs = with pkgs; [ imagemagick libjpeg_turbo ];
      text = ''
        export MAGICK_CONFIGURE_PATH=${pkgs.writeTextDir "policy.xml" (builtins.readFile ./wallpaper-optimize.xml)}
        W=1920
        H=1080
      '' + builtins.readFile ./wallpaper-optimize.sh;
    })
  ];
}
