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
    })) (_: "org.gnome.gthumb.desktop") // { "inode/directory" = "yazi.desktop"; }; # "show in folder" too
  };
  # over the packages' own entries, which say Terminal=true: xdg-open ignores that and starts them without a terminal
  xdg.desktopEntries = {
    yazi = {
      name = "Yazi File Manager";
      icon = "yazi";
      terminal = false;
      exec = "footclient yazi %f";
      categories = [ "System" "FileManager" "FileTools" ];
      mimeType = [ "inode/directory" ];
    };
    Helix = {
      name = "Helix";
      genericName = "Text Editor";
      icon = "helix";
      terminal = false;
      exec = "footclient hx %F";
      categories = [ "Utility" "TextEditor" ];
      mimeType = [ "text/plain" ];
    };
  };
}
