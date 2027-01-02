# contain package { ... }: the same package (bin, .desktop files, icons, D-Bus services), its programs run in bwrap with
# nothing of the home but what is listed. Gone inside: keys, agents and ssh masters, ~/.config, ~/Projects, /persist, other
# apps' data, sway's and systemd's sockets, other processes. An app that keeps state only in its persisted folders loses nothing
pkgs: package: {
  name ? package.pname,
  keep ? [ ], # its own folders in ~, writable
  see ? [ ], # folders in ~, read-only
  hide ? [ ], # folders in those that stay out of its sight
  files ? false, # arguments that name files are shown to it (read-only)
  net ? true,
  bus ? null, # xdg-dbus-proxy rules for the session bus; null: no bus. Never systemd's name: it starts programs outside
  dev ? [ ], # device nodes beyond the GPU's render nodes
  sound ? "play", # it plays but records nothing, no microphone and no other app (modules/contain-sound.nix, in desktop.nix); "full": all of PipeWire
  x11 ? false, # Xwayland, for what can't do without: X clients see each other's keys
  env ? { },
}: let
  inherit (pkgs) lib;
  helper = pkgs.runCommandCC "contain" { buildInputs = [ pkgs.wayland ]; nativeBuildInputs = [ pkgs.wayland-scanner ]; } ''
    xml=${pkgs.wayland-protocols}/share/wayland-protocols/staging/security-context/security-context-v1.xml
    wayland-scanner client-header $xml security-context-v1.h; wayland-scanner private-code $xml security-context-v1.c
    mkdir -p $out/bin; $CC -O2 -Wall -I. ${./contain.c} security-context-v1.c -lwayland-client -o $out/bin/contain
  '';
  # ALSA's own way to PipeWire needs the full socket (Rustify's Java plays through ALSA): this one plays through the other
  alsa = pkgs.runCommand "contain-alsa.conf" { } ''
    sed '/^@hooks \[/,/^\]/d' ${lib.getLib pkgs.alsa-lib}/share/alsa/alsa.conf > $out # not /etc/alsa/conf.d: it names PipeWire
    for t in pcm ctl; do echo "''${t}_type.pulse.lib \"${pkgs.alsa-plugins}/lib/alsa-lib/libasound_module_''${t}_pulse.so\"
    $t.!default { type pulse }"; done >> $out
  '';
  home = flag: map (d: ''${flag} "$HOME/${d}" "$HOME/${d}"'');
  portal = "org.freedesktop.portal.Desktop";
  rules = [ # links open in the browser through the portal (xdg-open below)
    "--call=org.freedesktop.Notifications=org.freedesktop.Notifications.*" "--broadcast=${portal}=@/org/freedesktop/portal/*"
  ] ++ map (i: "--call=${portal}=org.freedesktop.${i}.*") [ "DBus.Properties" "DBus.Introspectable" "portal.OpenURI" "portal.Settings" "portal.Request" "portal.Session" ];
  run = pkgs.writeShellScript "contain-${name}" ''
    set -eu
    run=''${XDG_RUNTIME_DIR:?}; own=$HOME/.cache/contain/${name} # its /tmp and ~/.cache: shared by its instances (single-instance sockets), until reboot
    [ -d "$own/cache" ] || ${pkgs.coreutils}/bin/mkdir -p -m 700 "$HOME/.cache/contain" "$own" "$own/tmp" "$own/cache"
    a=() # before the folders below: a file in a writable one stays writable
    b=() # after them
    ${lib.optionalString (keep != [ ]) ''
      for d in ${lib.escapeShellArgs keep}; do
        [ -d "$HOME/$d" ] || ${pkgs.coreutils}/bin/mkdir -p "$HOME/$d"
        # a repo in there, or one level down: its .git read-only (git outside runs the hooks and programs it names), the
        # repo a mount of its own, or the app could move it away and put another in its place
        for r in "$HOME/$d" "$HOME/$d"/*; do
          [ -e "$r/.git" ] && [ ! -L "$r" ] && [ ! -L "$r/.git" ] && b+=(--bind "$r" "$r" --ro-bind "$r/.git" "$r/.git")
        done
      done
    ''}
    for d in ${lib.escapeShellArgs hide}; do [ -d "$HOME/$d" ] && b+=(--tmpfs "$HOME/$d"); done
    for d in /dev/dri/renderD*; do a+=(--dev-bind-try "$d" "$d"); done
    ${lib.optionalString files ''
      for x; do # as given or as a file:// link
        case $x in file:///*) x=''${x#file://}; printf -v x %b "''${x//%/\\x}" ;; esac
        [ -f "$x" ] && { x=$(${pkgs.coreutils}/bin/realpath -s -- "$x"); a+=(--ro-bind "$x" "$x"); }
      done
    ''}
    ${lib.optionalString (bus != null) ''
      # says one byte once it listens, ends when the app has closed fd 5
      exec 5< <(exec ${pkgs.xdg-dbus-proxy}/bin/xdg-dbus-proxy --fd=1 "''${DBUS_SESSION_BUS_ADDRESS:-unix:path=$run/bus}" "$own/bus" --filter ${lib.escapeShellArgs (rules ++ bus)})
      read -rN1 -u5
      a+=(--ro-bind "$own/bus" "$run/bus")
    ''}
    exec ${helper}/bin/contain "$own/wayland" ${name} ${if x11 then "1" else "0"} ${pkgs.bubblewrap}/bin/bwrap \
      --unshare-user --unshare-pid ${lib.optionalString (!net) "--unshare-net"} ${lib.optionalString (!x11) "--unshare-ipc"} --new-session \
      --ro-bind /nix/store /nix/store --ro-bind /etc /etc --ro-bind /sys /sys --ro-bind-try /bin /bin --ro-bind-try /usr /usr --ro-bind-try /lib64 /lib64 \
      ${toString (map (d: "--ro-bind-try /run/${d} /run/${d}") [ "current-system" "opengl-driver" "opengl-driver-32" "systemd/resolve" "nscd" "udev" ])} \
      --proc /proc --dev /dev ${toString (map (d: "--dev-bind-try /dev/${d} /dev/${d}") dev)} \
      --bind "$own/tmp" /tmp ${lib.optionalString x11 "--ro-bind-try /tmp/.X11-unix /tmp/.X11-unix"} \
      --perms 0700 --dir "$run" --ro-bind "$own/wayland" "$run/wayland-0" \
      ${{ full = ''--ro-bind-try "$run/pipewire-0" "$run/pipewire-0" --ro-bind-try "$run/pulse/native" "$run/pulse/native"''; play = ''--ro-bind-try "$run/contain-sound/native" "$run/pulse/native"''; }.${sound}} \
      --perms 0700 --tmpfs "$HOME" --bind "$own/cache" "$HOME/.cache" "''${a[@]}" \
      ${toString (home "--ro-bind-try" ([ ".config/gtk-3.0" ".config/gtk-4.0" ".config/fontconfig" ".config/dconf" ".config/user-dirs.dirs" ".icons" ".local/share/icons" ] ++ see))} \
      ${toString (home "--bind" keep)} "''${b[@]}" \
      --setenv WAYLAND_DISPLAY wayland-0 --setenv DBUS_SESSION_BUS_ADDRESS "unix:path=$run/bus" --setenv NIXOS_XDG_OPEN_USE_PORTAL 1 \
      ${toString (map (v: "--unsetenv ${v}") ([ "SSH_AUTH_SOCK" "SWAYSOCK" "I3SOCK" "TMPDIR" ] ++ lib.optionals (!x11) [ "DISPLAY" "XAUTHORITY" ]))} \
      ${lib.optionalString (sound == "play") "--setenv ALSA_CONFIG_PATH ${alsa}"} \
      ${toString (lib.mapAttrsToList (k: v: "--setenv ${k} ${lib.escapeShellArg v}") env)} \
      --chdir "$HOME" -- ${package}/bin/"''${0##*/}" "$@"
  '';
in pkgs.runCommandLocal "${package.name}-contained" { meta = removeAttrs package.meta [ "outputsToInstall" ]; passthru = { inherit package run; }; } ''
  mkdir -p $out/bin $out/share
  for b in ${package}/bin/*; do ln -s ${run} $out/bin/''${b##*/}; done
  ln -s ${package}/share/* $out/share
  for d in applications dbus-1; do # these may name the bare program
    [ -e ${package}/share/$d ] || continue
    rm $out/share/$d; cp -rL --no-preserve=mode ${package}/share/$d $out/share/$d
    find $out/share/$d -type f -exec sed -i "s|${package}/bin/|$out/bin/|g" {} +
  done
''
