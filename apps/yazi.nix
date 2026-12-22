{ config, lib, pkgs, ... }: let
  nord = (import ../nord.nix).hex;
  hosts = config.borealis.yaziHosts;
  # clipboard media -> clip-<time>.<ext> in $1 (the cwd when $1 isn't a dir); non-media clipboard: no-op, else the new file is revealed + selected
  pasteMedia = pkgs.writeShellScript "yazi-paste-media" ''
    PATH=${lib.makeBinPath (with pkgs; [ wl-clipboard coreutils gnugrep yazi ])}
    dir=''${1:-.}; [ -d "$dir" ] || dir=.
    type=$(wl-paste -l 2>/dev/null | grep -m1 -E '^(image|video|audio)/') || exit 0
    ext=''${type#*/}; ext=''${ext%%;*}; ext=''${ext#x-}
    case $ext in jpeg) ext=jpg ;; svg+xml) ext=svg ;; quicktime) ext=mov ;; mpeg) ext=mp3 ;; esac
    f=$(realpath -s "$dir/clip-$(date +%Y%m%d-%H%M%S).$ext")
    wl-paste -n -t "$type" > "$f" && ya emit reveal "$f" && ya emit toggle "$f" --state=on
  '';
  # the drive under the cwd, else the hovered one; leaves it first so yazi does not keep it busy
  ejectUsb = pkgs.writeShellScript "yazi-eject-usb" ''
    for p in "$PWD" "$1"; do
      case $p in /run/media/system/?*) r=''${p#/run/media/system/}; d=/run/media/system/''${r%%/*}; break ;; esac
    done
    [ -n "''${d:-}" ] || { echo "not on a USB drive"; read -r _; exit; }
    cd / && ya emit cd "$HOME" # not the drive list yet: previewing the hovered drive remounts it mid-stop ("Job canceled")
    ${config.systemd.package}/bin/systemd-umount "$d" && ya emit cd /run/media/system || read -r _ # failed: keep the error on screen
  '';
in {
  # remote file management over ssh: yazi's own sftp (no FUSE mount, no daemon), keys from the ssh agent
  options.borealis.yaziHosts = lib.mkOption {
    type = lib.types.attrsOf lib.types.str; # key -> ssh host reachable by name (mesh), logged into as borealis.user
    example = { p = "permabox"; };
    default = { };
  };
  config.environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".cache/yazi" ]; # preview cache survives reboots
  config.programs.yazi = {
    enable = true;
    package = pkgs.yazi.override {
      extraPackages = with pkgs; [ ouch _7zz zip zstd ]; # compress.yazi: 7zz, zip, zstd (tar, gzip, xz, bzip2 are on every host)
      # patches: no preview flicker while scrolling, a which-key popup that fits the width, synchronized sixel
      # redraws; every built-in border square
      yazi-unwrapped = pkgs.yazi-unwrapped.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [ ./yazi-keep-preview.patch ./yazi-which-fit.patch ./yazi-sixel-sync.patch ];
        postPatch = (o.postPatch or "") + ''
          find . -name '*.rs' -exec sed -i s/BorderType::Rounded/BorderType::Plain/g {} +
        '';
      });
    };
    plugins = {
      ouch = pkgs.yaziPlugins.ouch;
      mime-ext = pkgs.yaziPlugins.mime-ext; # mime from the extension, no file(1) per dir: listings + previews without the extra frame
      smart-enter = pkgs.yaziPlugins.smart-enter; # l/Enter: open a file or enter a dir
      smart-paste = pkgs.yaziPlugins.smart-paste; # p: into the hovered dir, else the cwd
      toggle-pane = pkgs.yaziPlugins.toggle-pane;
      inherit (pkgs.yaziPlugins) chmod compress full-border git smart-filter vcs-files zoom;
      visual-pivot = "${pkgs.yaziPlugins.chmod.src}/visual-pivot.yazi"; # unpackaged: same yazi-rs/plugins checkout as the rest
      # from yazi's tips: t t opens the hovered dir in a new tab; 1-9 switch tabs, creating missing ones
      smart-tab = pkgs.writeTextDir "main.lua" ''
        --- @sync entry
        return { entry = function()
          local h = cx.active.current.hovered
          ya.emit("tab_create", h and h.cha.is_dir and { h.url } or { current = true })
        end }
      '';
      smart-switch = pkgs.writeTextDir "main.lua" ''
        --- @sync entry
        return { entry = function(_, job)
          local cur = cx.active.current
          for _ = #cx.tabs, job.args[1] do
            ya.emit("tab_create", { cur.cwd })
            if cur.hovered then ya.emit("reveal", { cur.hovered.url }) end
          end
          ya.emit("tab_switch", { job.args[1] })
        end }
      '';
    };
    settings.yazi = {
      mgr = {
        ratio = [ 1 3 4 ];
        show_hidden = false; # . toggles
        scrolloff = 8;
      };
      preview = {
        cache_dir = "${config.users.users.${config.borealis.user}.home}/.cache/yazi"; # default: $TMPDIR, lost every boot
        image_delay = 0; # default: 30ms wait before each image preview
        image_filter = "nearest"; # cheapest downscale (default triangle): faster previews, rougher edges
        # previews scale to the pane up to this (default 600x900, so a maximized pane showed them small); cached at this size
        max_width = 2560;
        max_height = 2560;
      };
      tasks.preload_workers = 4; # pre-render neighbors' previews (default 2)
      opener.extract = [{ run = ''ouch d -y "$@"''; desc = "Extract here"; }];
      plugin.prepend_previewers = [{ mime = "application/{*zip,tar,bzip2,7z*,rar,xz,zstd,java-archive}"; run = "ouch"; }];
      # git.yazi: status signs in the file list, only in ~/Projects: git runs programs a repo's own .git/config names
      # (core.fsmonitor, clean filters) on a plain status, so a .git in an extracted archive or on a USB stick ran code
      # as soon as yazi showed it
      plugin.prepend_fetchers = let p = "${config.users.users.${config.borealis.user}.home}/Projects/**"; in
        [ { url = p; run = "git"; group = "git"; } { url = "${p}/"; run = "git"; group = "git"; } ];
    };
    # one sftp service per host; g + its key opens its home (keep keys clear of yazi's g h/c/d/g/space and our g r/v)
    settings.vfs = lib.mkIf (hosts != { }) { # none: no vfs.toml at all
      sftp = lib.genAttrs (lib.attrValues hosts) (host: { kind = "sftp"; inherit host; user = config.borealis.user; port = 22; });
    };
    settings.keymap.mgr.prepend_keymap = lib.mapAttrsToList (key: host: { on = [ "g" key ]; run = "cd sftp://${host}//home/${config.borealis.user}"; desc = host; }) hosts ++ [
      { on = "C"; run = "plugin ouch"; desc = "Compress"; }
      { on = "l"; run = "plugin smart-enter"; desc = "Enter dir or open file"; }
      { on = "<Enter>"; run = "plugin smart-enter"; desc = "Enter dir or open file"; }
      { on = "p"; run = "plugin smart-paste"; desc = "Paste (into the hovered dir, else here)"; }
      { on = "T"; run = "plugin toggle-pane max-preview"; desc = "Maximize preview"; }
      { on = "<C-p>"; run = "plugin toggle-pane min-preview"; desc = "Hide preview"; }
      { on = [ "c" "m" ]; run = "plugin chmod"; desc = "Chmod selected"; }
      { on = [ "c" "a" "a" ]; run = "plugin compress"; desc = "Archive selected"; }
      { on = [ "c" "a" "p" ]; run = "plugin compress -p"; desc = "Archive selected (password)"; }
      { on = [ "c" "a" "h" ]; run = "plugin compress -ph"; desc = "Archive selected (password + header)"; }
      { on = [ "c" "a" "l" ]; run = "plugin compress -l"; desc = "Archive selected (level)"; }
      # usb drives (udev automount in desktop.nix, no udisks): M lists them, E unmounts the one hovered or entered
      { on = "M"; run = "cd /run/media/system"; desc = "USB drives"; }
      { on = "E"; run = ''shell --block -- ${ejectUsb} "$0"''; desc = "Eject USB drive"; }
      { on = "F"; run = "plugin smart-filter"; desc = "Smart filter"; }
      { on = [ "g" "v" ]; run = "plugin vcs-files"; desc = "Git changed files"; }
      { on = [ "g" "c" ]; run = "noop"; } # drop yazi's g c (~/.config: read-only store config here)
      { on = "<C-o>"; run = "plugin visual-pivot"; desc = "Other end of the selection"; }
      { on = "+"; run = "plugin zoom 1"; desc = "Zoom in"; }
      { on = "-"; run = "plugin zoom -1"; desc = "Zoom out"; }
      { on = [ "t" "t" ]; run = "plugin smart-tab"; desc = "New tab in the hovered dir"; }
      { on = [ "g" "r" ]; run = ''shell -- ya emit cd "$(git rev-parse --show-toplevel)"''; desc = "Git root"; }
      # g j: fuzzy-pick a ~/Projects dir; enters as soon as one match is left (or on Enter)
      { on = [ "g" "q" ]; run = ''shell --block -- d=$(find ~/Projects -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | ${pkgs.fzf}/bin/fzf --reverse --prompt 'project> ' --bind 'result:transform:[ "$FZF_QUERY" ] && [ "$FZF_MATCH_COUNT" = 1 ] && echo accept') && ya emit cd "$HOME/Projects/$d"''; desc = "Go to project"; }
      # C-v: the clipboard's image/video/audio as a new file in the hovered dir, else the cwd (nothing if it holds no media)
      { on = "<C-v>"; run = "shell -- ${pasteMedia} %h"; desc = "Paste clipboard media (into the hovered dir, else here)"; }
      # y also puts the selected files on the clipboard, pasteable into GUI apps
      { on = "y"; run = [ ''shell -- for path in %s; do echo "file://$path"; done | wl-copy -t text/uri-list'' "yank" ]; desc = "Yank + clipboard"; }
    ] ++ map (n: { on = toString n; run = "plugin smart-switch ${toString (n - 1)}"; desc = "Tab ${toString n}"; }) (lib.range 1 9);
    settings.keymap.input.prepend_keymap = [{ on = "<Esc>"; run = "close"; desc = "Cancel input"; }]; # one Esc, no vi normal mode
    # no status bar (yazi has no option for it): its row gets 0 height
    initLua = pkgs.writeText "init.lua" ''
      require("mime-ext"):setup()
      require("full-border"):setup { set = "plain" } -- square, as m.c's boxes
      require("git"):setup { order = 1500 }
      function Root:layout()
        self._chunks = ui.Layout():direction(ui.Layout.VERTICAL):constraints({
          ui.Constraint.Length(1), ui.Constraint.Length(Tabs.height()), ui.Constraint.Fill(1), ui.Constraint.Length(0),
        }):split(self._area)
      end
    '';
    settings.theme = with nord; {
      mgr = {
        cwd = { fg = "cyan"; bold = true; };
        border_style.fg = nord3; # m.c box color
        find_keyword = { fg = "yellow"; bold = true; };
        find_position.fg = "magenta";
        marker_copied = { fg = nord14; bg = nord14; };
        marker_cut = { fg = nord11; bg = nord11; };
        marker_selected = { fg = nord13; bg = nord13; };
        count_copied = { fg = nord0; bg = nord14; };
        count_cut = { fg = nord0; bg = nord11; };
        count_selected = { fg = nord0; bg = nord13; };
      };
      icon = { globs = []; dirs = []; files = []; exts = []; conds = []; };
      # colors by name, not mime: mime lands a frame after the listing, so mime rules repaint every dir (a flicker)
      filetype.rules = let ext = e: { url = "*.{${lib.concatStringsSep "," (e ++ map lib.toUpper e)}}"; }; in [
        (ext [ "png" "jpg" "jpeg" "gif" "webp" "avif" "heic" "jxl" "svg" "bmp" "tif" "tiff" "ico" ] // { fg = "yellow"; })
        (ext [ "mp3" "flac" "ogg" "opus" "m4a" "wav" "aac" "mp4" "mkv" "webm" "mov" "avi" "m4v" ] // { fg = "magenta"; })
        (ext [ "zip" "rar" "7z" "tar" "gz" "tgz" "xz" "zst" "bz2" "lz" "lzma" "cpio" "jar" "deb" "rpm" "iso" ] // { fg = "red"; })
        (ext [ "pdf" "doc" "docx" "odt" "rtf" "epub" ] // { fg = "cyan"; })
        { url = "*"; is = "orphan"; bg = "red"; }
        { url = "*"; is = "exec"; fg = "green"; }
        { url = "*/"; fg = "blue"; }
      ];
      notify = { icon_info = ""; icon_warn = ""; icon_error = ""; };
      cmp = { icon_file = ""; icon_folder = ""; icon_command = ""; };
      which.separator = " ";
      indicator = { # hovered row like m.c's selected process: nord6 on nord3
        padding = { open = ""; close = ""; };
        parent = { fg = nord6; bg = nord3; };
        current = { fg = nord6; bg = nord3; bold = true; };
        preview = { fg = nord6; bg = nord3; };
      };
      tabs = {
        sep_inner = { open = ""; close = ""; };
        sep_outer = { open = ""; close = ""; };
        active = { fg = nord0; bg = nord9; bold = true; };
        inactive = { fg = "cyan"; };
      };
      mode = {
        normal_main = { fg = nord0; bg = nord9; bold = true; };
        normal_alt = { fg = "cyan"; };
        select_main = { fg = nord0; bg = nord15; bold = true; };
        select_alt = { fg = "magenta"; };
        unset_main = { fg = nord0; bg = nord11; bold = true; };
        unset_alt = { fg = "red"; };
      };
      status = {
        sep_left = { open = ""; close = ""; };
        sep_right = { open = ""; close = ""; };
        perm_sep.fg = "darkgray";
        perm_type.fg = "green";
        perm_read.fg = "yellow";
        perm_write.fg = "red";
        perm_exec.fg = "cyan";
        progress_normal = { fg = "cyan"; };
        progress_error = { fg = "red"; };
      };
    };
  };
}
