{ lib, ... }: {
  xdg.mimeApps = {
    enable = true;
    defaultApplications = lib.genAttrs (lib.concatLists (lib.mapAttrsToList (kind: map (t: "${kind}/${t}")) {
      image = [
        "png" "apng" "jpeg" "gif" "webp" "bmp" "svg+xml" "jxl" "heif" "heic" "avif" "tiff"
        "x-canon-cr2" "x-canon-crw" "x-fuji-raf" "x-dcraw" "x-olympus-orf" "x-xcf" "vnd.adobe.photoshop"
      ];
      video = [ "mp4" "mpeg" "3gpp" "3gpp2" "x-matroska" "webm" "vnd.avi" "x-msvideo" "quicktime" ];
      audio = [ "mpeg" "flac" "vnd.wave" "wav" "ogg" "mp4" "x-matroska" ];
    })) (_: "org.gnome.gthumb.desktop");
  };
}
