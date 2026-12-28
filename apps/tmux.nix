{ lib, pkgs, config, ... }: let
  nord = (import ../nord.nix).hex;

  # Prefixless, sway-style: Alt mirrors sway's Super. Panes = sway windows, windows = sway workspaces.
  cwd = ''-c "#{pane_current_path}"'';
  # Clamp at the first window, create past the last, like flurry's workspace stepping
  step = {
    "-" = "if -F '#{?window_start_flag,,1}' prev";
    "+" = "if -F '#{window_end_flag}' 'neww ${cwd}' next";
  };
  move = {
    "-" = "if -F '#{window_start_flag}' 'breakp -b' 'joinp -t :-'";
    "+" = "if -F '#{window_end_flag}' 'breakp -a' 'joinp -t :+'";
  };
  dirs = { h = "L"; j = "D"; k = "U"; l = "R"; Left = "L"; Down = "D"; Up = "U"; Right = "R"; };
  dirBinds = lib.concatStrings (lib.mapAttrsToList (key: d: let
    shifted = if lib.stringLength key == 1 then lib.toUpper key else "S-${key}";
    s = if d == "L" || d == "U" then "-" else "+";
    of = { L = "left"; D = "down"; U = "up"; R = "right"; }.${d};
  in ''
    bind -n M-${key} selectp -${d}
    bind -n M-${shifted} swapp -t '{${of}-of}'
    bind -n C-M-${key} ${step.${s}}
    bind -n C-M-${shifted} ${move.${s}}
    bind -T resize ${key} resizep -${d} 5 \; switchc -T resize
  '') dirs);
  windowBinds = lib.concatMapStrings (n: let i = toString n; in ''
    bind -n M-${i} if -F '#{W:#{?#{==:#{window_index},${i}},1,}}' 'selectw -t :${i}' 'neww -t :${i} ${cwd}'
  '') (lib.range 1 9);
  popup = "popup -E -w 90% -h 90% -d '#{pane_current_path}'";
  # no local desktop: only reached over ssh, so the status line says where
  host = lib.optionalString (!config.services.greetd.enable) "(#h) ";
  # Sessions survive reboot: save on structural change (and fish cd), restore on server start.
  # No saves while restoring (partial state) or during shutdown (dying panes shrink the layout).
  state = "$HOME/.local/share/tmux/sessions";
  save = pkgs.writeShellScript "tmux-save" ''
    [ "$(${config.systemd.package}/bin/systemctl is-system-running)" = stopping ] && exit
    exec 9>"''${XDG_RUNTIME_DIR:?}/tmux-save.lock"; ${pkgs.util-linux}/bin/flock 9 # a slow older snapshot must not land last
    out=$(tmux -u lsp -a -F $'#S\t#I\t#P\t#{window_layout}\t#{pane_current_path}\t#{pane_pid}' | while IFS=$'\t' read -r s w p layout dir pid; do # -u: else tabs print as _
      [[ $pid =~ ^[0-9]+$ ]] || continue # a tab or newline in a directory's name: the rest of the line is its, not tmux's
      read -ra st < /proc/$pid/stat; fg=''${st[7]} cmd= # foreground process group of the pane's tty
      if [ "$fg" != "$pid" ] && mapfile -d "" -t a < /proc/$fg/cmdline 2>/dev/null; then
        n=''${a[0]##*/}; n=''${n#.}; a[0]=''${n%-wrapped*}; cmd=''${a[*]@Q} # bare name: store paths go stale
      fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$w" "$p" "$layout" "$dir" "$cmd"
    done) && echo "$out" > ${state}.tmp && mv ${state}.tmp ${state} # atomic: a restore mid-read keeps its old copy
  '';
  restore = pkgs.writeShellScript "tmux-restore" ''
    [ -f ${state} ] || exec tmux set -gu @restoring
    seen=$'\n'
    known="^'(yazi|m|nvim|claude)'( '[^'\\\\]*')*$" # no backslash: fish, unlike bash, reads \' inside single quotes as a quote
    names='^[A-Za-z0-9_. -]+$' # a space too: a session named after a project dir
    layouts='^[]["0-9A-Za-z,:{}%]+$' # tmux 3.8 writes JSON, older a checksum + cells
    while IFS=$'\t' read -r s w p layout dir cmd; do
      [[ $s =~ ^[0-9]+$ ]] && continue # unnamed sessions are just shells (and "0" may be the new server's own)
      [[ $s =~ $names && $w =~ ^[0-9]+$ && $p =~ ^[0-9]+$ && $layout =~ $layouts ]] || continue # tampered or odd line: skip, never evaluate
      raw=$dir dir=''${dir//#/##} # -c expands tmux formats
      if [[ $seen == *$'\n'"$s:$w"$'\n'* ]]; then id=$(tmux splitw -dP -F '#D' -t "=$s:$w.$((p - 1))" -c "$dir")
      elif [[ $seen == *$'\n'"$s:"$'\n'* ]]; then id=$(tmux neww -dP -F '#D' -t "=$s:$w" -c "$dir")
      elif tmux has -t "=$s" 2>/dev/null; then # made by the client that started the server: reuse its pane
        id=$(tmux display -p -t "=$s:" '#D'); tmux movew -s "=$s:" -t "=$s:$w" 2>/dev/null; [[ $raw == *\\* ]] || tmux send -t "$id" " cd ''${raw@Q}" Enter # backslash: as in known
      else id=$(tmux new -dP -F '#D' -s "$s" -c "$dir"); tmux movew -s "=$s:" -t "=$s:$w" 2>/dev/null
      fi
      seen+="$s:"$'\n'"$s:$w"$'\n'
      tmux selectl -t "=$s:$w" "$layout" 2>/dev/null # applies once the window has all its panes
      case ''${cmd%% *} in # known apps rerun; anything else is only typed (could repeat side effects)
        "'claude'") tmux send -t "$id" "claude --dangerously-skip-permissions --continue" Enter ;;
        # Enter only for plain single-quoted words: a crafted state line (or an arg with a quote in it) is only typed
        "'yazi'" | "'m'" | "'nvim'") tmux send -t "$id" -l "$cmd"; [[ $cmd =~ $known ]] && tmux send -t "$id" Enter ;;
        ?*) tmux send -t "$id" -l "$cmd" ;;
      esac
    done < ${state}
    tmux set -gu @restoring
  '';
  runSave = "if -F '#{@restoring}' '' 'run -b ${save}'";
  saveHooks = lib.concatMapStrings (h: "set-hook -g ${h} \"${runSave}\"\n") [
    "window-layout-changed" "window-renamed" "session-created" "session-closed" "session-renamed" "client-detached"
  ];
in {
  environment.systemPackages = [ pkgs.foot.terminfo ] # tmux refuses to start over ssh from foot without it
    ++ map (c: pkgs.writeTextDir "share/fish/vendor_completions.d/${c}.fish" "complete -c ${c} -f -a \"(tmux ls -F '#S' 2>/dev/null)\"\n") [ "t" "tk" ]; # completions loaded on first tab, not every shell start
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".local/share/tmux"; mode = "0700"; } ]; # saved pane command lines
  systemd.tmpfiles.rules = [ "z /persist${config.users.users.${config.borealis.user}.home}/.local/share/tmux 0700 - - -" ]; # impermanence mode only applies on creation
  programs.fish.shellFunctions = {
    t.body = "if set -q argv[1]; tmux new -A -s $argv[1]; else; tmux new; end"; # attach or create
    tk.body = "for s in $argv; tmux kill-session -t $s; end";
  };
  programs.fish.interactiveShellInit = ''
    function __tmux_save --on-variable PWD; set -q TMUX; and tmux ${runSave}; end
  '';

  programs.tmux = {
    enable = true;
    keyMode = "vi";
    escapeTime = 0;
    baseIndex = 1;
    terminal = "tmux-256color";
    secureSocket = false; # /run/user socket is removed on logout, sessions become unreachable over ssh
    withUtempter = false;
    extraConfig = ''
      # flag set synchronously, before session-created would save the empty new server over the state
      ${saveHooks}if -F "#{server_sessions}" "" "set -g @restoring 1; run -b ${restore}"

      set -g focus-events on # mouse: on by default (tmux 3.8); foot's terminfo (installed above) has Tc
      set -g extended-keys on # pass Shift+Enter etc. to apps
      set -g extended-keys-format csi-u
      set -ga terminal-features ",foot*:extkeys:clipboard"

      set -g prefix None
      unbind -a -T prefix
      ${dirBinds}${windowBinds}
      bind -n C-M-WheelUpPane ${move."-"}
      bind -n C-M-WheelDownPane ${move."+"}
      bind -n M-WheelUpPane ${step."-"}
      bind -n M-WheelDownPane ${step."+"}
      bind -n M-Enter if -F '#{e|>:#{pane_width},#{e|*:#{pane_height},2}}' 'splitw -h ${cwd}' 'splitw -v ${cwd}'
      bind -n M-q killp
      bind -n M-d detach
      bind -n M-Tab last
      bind -n M-f resizep -Z
      bind -n M-r switchc -T resize
      bind -n M-, command-prompt -I "#S" "rename-session -- '%%'"
      bind -n M-= if -F '#{==:#{session_name},scratch}' detach "${popup} 'TMUX= tmux new -A -s scratch'"
      bind -n M-n ${popup} yazi
      bind -n M-N ${popup} 'sudo -i ${config.borealis.rootYazi or "yazi"}' # no decoders as root (yazi.nix; hosts without that app: plain yazi, if any); root's login env: its HOME and PATH, never the user's (a ~/.nix-profile/bin binary yazi would run as root)
      bind -n M-Space choose-tree -Zs
      bind -n M-v copy-mode
      bind -T copy-mode-vi v send -X begin-selection
      bind -T copy-mode-vi y send -X copy-selection-and-cancel

      set -g status-interval 0 # no periodic redraw
      set -g status-style "bg=default,fg=default"
      set -g status-left "#[bg=${nord.nord4},fg=${nord.nord3}] ${host}#S #[bg=${nord.nord10},fg=${nord.nord4}]#[bg=#{?#{==:#{window_index},#{base-index}},${nord.nord9},default},fg=${nord.nord10}]"
      set -g status-left-length 50 # default 10 truncates session names
      set -g status-right ""
      set -g window-status-current-style default
      set -g pane-status-current-style default
      set -g session-status-current-style default
      set -g window-status-separator ""
      set -g window-status-format " #I:#W "
      set -g window-status-current-format "#[bg=${nord.nord9},fg=${nord.nord0}] #I:#W #[bg=default,fg=${nord.nord9}]"
      set -g pane-active-border-style "fg=${nord.nord9}"
      set -g message-style "bg=${nord.nord9},fg=${nord.nord0}"
      set -g mode-style "bg=${nord.nord9},fg=${nord.nord0}"
    '';
  };
}
