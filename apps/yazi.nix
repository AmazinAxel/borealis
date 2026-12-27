{ config, lib, pkgs, ... }: let
  nord = (import ../nord.nix).hex;
  hosts = config.borealis.yaziHosts;
  # clipboard media -> clip-<time>.<ext> in $1 (the cwd when $1 isn't a dir); non-media clipboard: no-op, else the new file is revealed + selected
  pasteMedia = pkgs.writeShellScript "yazi-paste-media" ''
    PATH=${lib.makeBinPath (with pkgs; [ wl-clipboard coreutils gnugrep yazi ])}
    dir=''${1:-.}; [ -d "$dir" ] || dir=.
    type=$(wl-paste -l 2>/dev/null | grep -m1 -E '^(image|video|audio)/[A-Za-z0-9.+-]+(;|$)') || exit 0
    ext=''${type#*/}; ext=''${ext%%;*}; ext=''${ext#x-}
    case $ext in jpeg) ext=jpg ;; svg+xml) ext=svg ;; quicktime) ext=mov ;; mpeg) ext=mp3 ;; esac
    f=$(realpath -s "$dir/clip-$(date +%Y%m%d-%H%M%S).$ext")
    wl-paste -n -t "$type" > "$f" && ya emit reveal "$f" && ya emit toggle "$f" --state=on
  '';
  # the drive under the cwd, else the hovered one. Never prints or fails (by choice): the drive leaving the list means done
  ejectUsb = pkgs.writeShellScript "yazi-eject-usb" ''
    exec >/dev/null 2>&1
    PATH=${lib.makeBinPath (with pkgs; [ config.systemd.package coreutils findutils yazi ])}
    for p in "$PWD" "$1"; do
      case $p in /run/media/system/?*) r=''${p#/run/media/system/}; d=/run/media/system/''${r%%/*}; break ;; esac
    done
    [ -n "''${d:-}" ] || exit 0
    cd /; u=$(systemd-escape --path "$d")
    # stopping the automount detaches the mount even when busy, so what could lose data comes first: leave the drive alone
    # while a file on it is open for writing (a copy), then flush. Not mounted (idle): skip both, they would mount it
    if systemctl is-active -q "$u.mount"; then
      [ -z "$(find /proc/[0-9]*/fd -lname "$d/*" -perm -200 -print -quit)" ] && sync -f "$d" || exit 0
    fi
    # automount before the cd: yazi listing /run/media/system would trigger it again
    systemctl stop "$u.automount"
    ya emit cd /run/media/system
    systemctl stop "$u.mount"
    rmdir /run/media/system/* # the mount point, and empty ones left by drives pulled earlier (mounted ones refuse)
    exit 0
  '';
  cacheDir = "${config.users.users.${config.borealis.user}.home}/.cache/yazi";
  # decoders yazi runs on whatever file is hovered (a hostile image/video/pdf/archive is one exploit away from running as
  # the user): each runs in bwrap with no network, no namespaces shared, the whole fs read-only, $HOME, /persist, /tmp and
  # /run/user (agent sockets, wayland) masked, only the preview cache writable and the absolute paths among its args
  # (minus a JPG:-style prefix or [n] suffix) bound back read-only. <when> (shell test): sandbox only these calls
  # (7zz/ouch also create and extract archives in the cwd for compress.yazi and the extract opener)
  sandbox = name: real: when: pkgs.writeShellScriptBin name ''
    set -u
    ${when} || exec ${real} "$@"
    a=(--ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --tmpfs /run/user --tmpfs /persist --tmpfs "''${HOME:-/root}" --bind-try ${cacheDir} ${cacheDir})
    for x in "$@"; do
      case $x in [A-Za-z0-9]*:/*) x=/''${x#*:/} ;; esac
      for y in "$x" "''${x%\[*\]}"; do # as given too: a name may end in [n]
        case $y in ${cacheDir}/*) ;; /*) [ -e "$y" ] && a+=(--ro-bind "$y" "$y") ;; esac
      done
    done
    exec ${pkgs.bubblewrap}/bin/bwrap "''${a[@]}" --unshare-all --unshare-user --disable-userns --die-with-parent --new-session --cap-drop ALL -- ${real} "$@"
  '';
  decoders = pkgs.symlinkJoin { name = "yazi-decoders"; paths = with pkgs; [
    (sandbox "magick" (lib.getExe' imagemagick "magick") "true")
    (sandbox "ffmpeg" (lib.getExe' ffmpeg-headless "ffmpeg") "true")
    (sandbox "ffprobe" (lib.getExe' ffmpeg-headless "ffprobe") "true")
    (sandbox "exiftool" (lib.getExe exiftool) "true") # Show EXIF
    (sandbox "mediainfo" (lib.getExe mediainfo) "true") # Show media info
    (sandbox "pdftoppm" (lib.getExe' poppler-utils "pdftoppm") "true")
    (sandbox "resvg" (lib.getExe resvg) "true")
    (sandbox "chafa" (lib.getExe chafa) "true")
    (sandbox "7zz" (lib.getExe' _7zz "7zz") ''{ [ "''${1-}" = l ] || [[ " $* " == *" -so "* ]]; }'') # archive previews: l, x -so | l -si
    (sandbox "ouch" (lib.getExe ouch) ''[ "''${1-}" = l ]'') # ouch.yazi previews: ouch l
  ]; };
  # extensions mime-ext lacks where file(1) can't tell either, or that it gets wrong for us: .mts is TypeScript, .pub a
  # public key, .bat a script, .gbr a Gerber
  mimeExts = lib.concatMapAttrs (mime: exts: lib.genAttrs (lib.splitString " " exts) (_: mime)) {
    "text/plain" = "pub bat cmd sk json5";
    "text/typescript" = "mts cts";
    "application/json" = "ipynb geojson webmanifest gltf gbrjob";
    "application/ndjson" = "ndjson jsonl";
    "application/aseprite" = "ase aseprite";
    "application/xcf" = "xcf";
    "application/camera-raw" = "cr2 cr3 crw nef arw dng raf orf rw2 pef srw";
    "image/heic" = "heic heif";
    "model/amf" = "amf";
    "application/gcode" = "gcode gco bgcode";
    "application/flashprint" = "gx fpp";
    "application/kicad-project" = "kicad_pro";
    "application/kicad-pcb" = "kicad_pcb";
    "application/kicad-schematic" = "kicad_sch";
    "application/gerber" = "gbr gtl gbl gts gbs gto gbo gtp gbp gko gm1 drl";
    "application/modrinth" = "mrpack";
    "application/apple.iwork" = "pages numbers";
  };
  # the git and vcs-files plugins' git: nothing at all when the repo config names a program or pulls in another file
  # (filter/diff drivers, core.sshCommand/pager/editor, include) or can't be read; no fetch of a partial clone's missing
  # objects (runs remote.*.uploadpack). Submodules have a config of their own: callers pass --ignore-submodules=dirty
  gitGuard = pkgs.writeShellScript "yazi-git" ''
    PATH=${lib.makeBinPath [ pkgs.gitMinimal ]}
    risky='^(filter|diff)\.|^core\.(fsmonitor|sshcommand|pager|editor|hookspath|askpass|gitproxy)$|^include(if)?\.'
    r=$(git config --show-scope --get-regexp "$risky" 2>/dev/null); (( $? <= 1 )) || exit 1 # 1: no match
    [[ $'\n'$r == *$'\n'@(local|worktree)$'\t'* ]] && { echo "repo config names a program" >&2; exit 1; }
    GIT_NO_LAZY_FETCH=1 exec git -c core.fsmonitor=false -c core.hooksPath=/dev/null "$@"
  '';
in {
  # remote file management over ssh: yazi's own sftp (no FUSE mount, no daemon), keys from the ssh agent
  options.borealis.yaziHosts = lib.mkOption {
    type = lib.types.attrsOf lib.types.str; # key -> ssh host reachable by name (mesh), logged into as borealis.user
    example = { p = "permabox"; };
    default = { };
  };
  options.borealis.rootYazi = lib.mkOption { type = lib.types.str; internal = true; readOnly = true; };
  # no previewers, preloaders or git fetcher, only yazi's own mime one, file(1), which opening by type needs (a crafted
  # file in /root or another user's dir would be parsed by a decoder running as root; git.yazi would run git on any repo config)
  config.borealis.rootYazi = with config.programs.yazi; lib.getExe (package.override {
    inherit initLua plugins flavors;
    settings = lib.recursiveUpdate settings { yazi.plugin = {
      prepend_previewers = [{ url = "*"; run = "noop"; }];
      prepend_preloaders = [{ url = "*"; run = "noop"; }];
      prepend_fetchers = [ ];
    }; };
  });
  config.environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".cache/yazi" ]; # preview cache survives reboots
  config.programs.yazi = {
    enable = true;
    package = pkgs.yazi.override {
      # the stock decoders swapped for sandboxed ones (ouch, 7zz among them: compress.yazi uses 7zz, zip, zstd; tar, gzip,
      # xz, bzip2 are on every host)
      optionalDeps = with pkgs; [ jq fd ripgrep fzf zoxide decoders ];
      extraPackages = with pkgs; [ zip zstd ];
      # patches: no preview flicker while scrolling, a which-key popup that fits the width, synchronized sixel
      # redraws, sftp only to a host whose key is in known_hosts (upstream takes any); every built-in border square
      yazi-unwrapped = pkgs.yazi-unwrapped.overrideAttrs (o: {
        patches = (o.patches or [ ]) ++ [ ./yazi-keep-preview.patch ./yazi-which-fit.patch ./yazi-sixel-sync.patch ./yazi-hostkey.patch ];
        postPatch = (o.postPatch or "") + ''
          find . -name '*.rs' -exec sed -i s/BorderType::Rounded/BorderType::Plain/g {} +
        '';
      });
    };
    plugins = {
      ouch = pkgs.yaziPlugins.ouch;
      mime-ext = pkgs.yaziPlugins.mime-ext; # mime from the extension, file(1) only for unknown ones: listings + previews without the extra frame
      smart-enter = pkgs.yaziPlugins.smart-enter; # l/Enter: open a file or enter a dir
      smart-paste = pkgs.yaziPlugins.smart-paste; # p: into the hovered dir, else the cwd
      toggle-pane = pkgs.yaziPlugins.toggle-pane;
      inherit (pkgs.yaziPlugins) chmod compress full-border smart-filter zoom;
      # both through gitGuard: a repo's own config can name programs
      git = pkgs.runCommand "git.yazi" { } ''
        cp -r ${pkgs.yaziPlugins.git} $out; chmod -R u+w $out
        substituteInPlace $out/main.lua --replace-fail 'Command("git")' 'Command("${gitGuard}")' --replace-fail '"status",' '"status", "--ignore-submodules=dirty",'
      '';
      vcs-files = pkgs.runCommand "vcs-files.yazi" { } ''
        cp -r ${pkgs.yaziPlugins.vcs-files} $out; chmod -R u+w $out
        substituteInPlace $out/main.lua --replace-fail 'Command("git")' 'Command("${gitGuard}")' --replace-fail '"diff",' '"diff", "--ignore-submodules=dirty",'
      '';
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
        cache_dir = cacheDir; # default: $TMPDIR, lost every boot
        image_delay = 0; # default: 30ms wait before each image preview
        image_filter = "nearest"; # cheapest downscale (default triangle): faster previews, rougher edges
        # previews scale to the pane up to this (default 600x900, so a maximized pane showed them small); cached at this size
        max_width = 2560;
        max_height = 2560;
      };
      tasks.preload_workers = 4; # pre-render neighbors' previews (default 2)
      opener.extract = [{ run = ''ouch d -y %s''; desc = "Extract here"; }];
      # the system EDITOR when the environment has none (a service's), not the built-in vi
      opener.edit = [{ run = ''''${EDITOR:-${config.environment.variables.EDITOR or "vi"}} %s''; desc = "$EDITOR"; block = true; for = "unix"; }];
      # Open-with menus: an app's module names it (opener.<app>), a host without that app gets the menu without it. First is
      # what Enter runs. By mime only: a rule on names would also catch sftp files not downloaded yet (vfs/*)
      open.prepend_rules = let
        known = [ "edit" "open" "play" "reveal" "extract" ] ++ lib.attrNames config.programs.yazi.settings.yazi.opener;
        rule = mime: use: { inherit mime; use = lib.filter (u: lib.elem u known) (use ++ [ "reveal" ]); };
        text = [ "edit" "code" "text-editor" ];
      in [
        (rule "{text/html,application/xhtml+xml}" [ "edit" "browser" "code" "text-editor" ])
        (rule "application/{json,ndjson}" (text ++ [ "browser" ]))
        (rule "text/{csv,tab-separated-values}" [ "edit" "office" "code" "text-editor" ])
        (rule "{message/rfc822,text/calendar,text/vcard}" ([ "mail" ] ++ text))
        (rule "text/*" text)
        (rule "image/svg+xml" ([ "gthumb" "browser" ] ++ text))
        (rule "image/{png,jpeg,gif,webp,bmp,icon}" [ "gthumb" "libresprite" "aseprite" "swappy" "browser" ])
        (rule "image/tga" [ "libresprite" "aseprite" "gthumb" ])
        (rule "application/aseprite" [ "libresprite" "aseprite" ])
        (rule "image/{dxf,cgm,cdr,coreldraw}" [ "office" "open" ])
        (rule "image/avif" [ "gthumb" "browser" ])
        (rule "{image/{tiff,jxl,heic,adobe.photoshop},application/{xcf,camera-raw}}" [ "gthumb" ])
        (rule "{audio/mpegurl,application/{apple.mpegurl,xspf+xml}}" ([ "mpv" "vlc" ] ++ text))
        (rule "{audio,video}/*" [ "play" "mpv" "vlc" ])
        (rule "application/{ogg,mxf}" [ "mpv" "vlc" "open" ])
        (rule "application/pdf" [ "browser" "office" ])
        (rule "model/obj" ([ "orca" "flashprint" ] ++ text))
        (rule "model/{stl,3mf}" [ "orca" "flashprint" ])
        (rule "model/{step,amf}" [ "orca" ])
        (rule "application/gcode" ([ "orca" "flashprint" ] ++ text))
        (rule "application/flashprint" [ "flashprint" ])
        (rule "application/kicad-project" ([ "kicad" ] ++ text))
        (rule "application/kicad-pcb" ([ "pcbnew" ] ++ text))
        (rule "application/kicad-schematic" ([ "eeschema" ] ++ text))
        (rule "application/gerber" ([ "gerbview" ] ++ text))
        (rule "application/modrinth" [ "prism" ])
        (rule "application/{msword,rtf,ms-word*,ms-excel*,ms-powerpoint*,ms-works,mswrite,mspublisher,msmetafile,visio,openxmlformats*,oasis.opendocument.*,sun.xml.*,stardivision.*,wordperfect,abiword,lotus-1-2-3,apple.iwork}" [ "office" ])
        (rule "application/{zip,rar,7z*,tar,gzip,xz,zstd,bzip*,java-archive}" [ "extract" ])
        # code and config that mime-ext files under application/: in place, as text/*
        (rule "application/{xml,*+xml,xml-dtd,sql,kdl,tex,texinfo,tcl,toml,yaml,shellscript,javascript,ecmascript,subrip,pgp-*,pkix-*,x509-*,pkcs8,mswinurl,mbox}" text)
        (rule "application/*" [ "open" "edit" ]) # the rest: its xdg default
      ];
      plugin.prepend_previewers = [{ mime = "application/{*zip,tar,bzip2,7z*,rar,xz,zstd,java-archive}"; run = "ouch"; }];
      # git.yazi: status signs in the file list, only in ~/Projects: git runs programs a repo's own .git/config names
      # (core.fsmonitor, clean filters) on a plain status, so a .git in an extracted archive or on a USB stick ran code
      # as soon as yazi showed it
      plugin.prepend_fetchers = let p = "${config.users.users.${config.borealis.user}.home}/Projects/**"; in
        [
          # mime-ext, ahead of the stock mime fetchers: its own setup() looks for them by a field this yazi lacks, and silently did nothing
          { url = "local://*"; run = "mime-ext.local"; prio = "high"; group = "mime"; }
          { url = "remote://*"; run = "mime-ext.remote"; prio = "high"; group = "mime"; }
          { url = p; run = "git"; group = "git"; } { url = "${p}/"; run = "git"; group = "git"; }
        ];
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
      { on = "E"; run = ''shell -- ${ejectUsb} %h''; desc = "Eject USB drive"; }
      { on = "F"; run = "plugin smart-filter"; desc = "Smart filter"; }
      { on = [ "g" "v" ]; run = "plugin vcs-files"; desc = "Git changed files"; }
      { on = [ "g" "c" ]; run = "noop"; } # drop yazi's g c (~/.config: read-only store config here)
      { on = "<C-o>"; run = "plugin visual-pivot"; desc = "Other end of the selection"; }
      { on = "+"; run = "plugin zoom 1"; desc = "Zoom in"; }
      { on = "-"; run = "plugin zoom -1"; desc = "Zoom out"; }
      { on = [ "t" "t" ]; run = "plugin smart-tab"; desc = "New tab in the hovered dir"; }
      { on = [ "g" "r" ]; run = ''shell -- ya emit cd "$(git rev-parse --show-toplevel)"''; desc = "Git root"; }
      # g e: edit the cwd path in a prefilled prompt, cd to the result
      { on = [ "g" "e" ]; run = ''shell --block -- ${pkgs.bash}/bin/bash -c 'read -e -r -i "$PWD/" -p "cd: " p && ya emit cd "$p"' ''; desc = "Edit path"; }
      # g q: pick a ~/Projects dir by the start of its name, any case; enters as soon as one match is left (or on Enter)
      { on = [ "g" "q" ]; run = ''shell --block -- d=$(find ~/Projects -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | ${pkgs.fzf}/bin/fzf --reverse -i -e --disabled --prompt 'project> ' --bind 'change:transform-search:echo "^$FZF_QUERY"' --bind 'result:transform:[ "$FZF_QUERY" ] && [ "$FZF_MATCH_COUNT" = 1 ] && echo accept') && ya emit cd "$HOME/Projects/$d"''; desc = "Go to project"; }
      # C-v: the clipboard's image/video/audio as a new file in the hovered dir, else the cwd (nothing if it holds no media)
      { on = "<C-v>"; run = "shell -- ${pasteMedia} %h"; desc = "Paste clipboard media (into the hovered dir, else here)"; }
      # y also puts the selected files on the clipboard, pasteable into GUI apps
      { on = "y"; run = [ ''shell -- for path in %s; do echo "file://$path"; done | wl-copy -t text/uri-list'' "yank" ]; desc = "Yank + clipboard"; }
    ] ++ map (n: { on = toString n; run = "plugin smart-switch ${toString (n - 1)}"; desc = "Tab ${toString n}"; }) (lib.range 1 9);
    settings.keymap.input.prepend_keymap = [{ on = "<Esc>"; run = "close"; desc = "Cancel input"; }]; # one Esc, no vi normal mode
    # no status bar (yazi has no option for it): its row gets 0 height
    initLua = pkgs.writeText "init.lua" ''
      require("mime-ext.local"):setup { fallback_file1 = true, with_exts = ${lib.generators.toLua { multiline = false; } mimeExts} }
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
