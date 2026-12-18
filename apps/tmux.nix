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
  # Sessions survive reboot: save on structural change (and fish cd), never on a timer; restore on server start.
  # Skipped while restoring (partial state: checked by tmux itself, no client per save) and during shutdown
  # (dying panes would save a shrinking layout).
  state = "$HOME/.local/share/tmux/sessions";
  save = pkgs.writeShellScript "tmux-save" ''
    [ "$(${config.systemd.package}/bin/systemctl is-system-running)" = stopping ] && exit
    exec 9>/tmp/tmux-save-$UID; ${pkgs.util-linux}/bin/flock 9 # serialize: a slow older snapshot must not land last
    out=$(tmux -u lsp -a -F $'#S\t#I\t#P\t#{window_layout}\t#{pane_current_path}\t#{pane_pid}' | while IFS=$'\t' read -r s w p layout dir pid; do # -u: a client without a UTF-8 locale prints the tabs as _
      read -ra st < /proc/$pid/stat; fg=''${st[7]} cmd= # foreground process group of the pane's tty
      if [ "$fg" != "$pid" ] && mapfile -d "" -t a < /proc/$fg/cmdline 2>/dev/null; then
        n=''${a[0]##*/}; n=''${n#.}; a[0]=''${n%-wrapped*}; cmd=''${a[*]@Q} # bare name: store paths go stale
      fi
      printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$w" "$p" "$layout" "$dir" "$cmd"
    done) && echo "$out" > ${state}.tmp && mv ${state}.tmp ${state} # atomic rename: concurrent hooks can't interleave, and a restore mid-read keeps its old copy (an in-place rewrite fed it a line tail as a session name)
  '';
  restore = pkgs.writeShellScript "tmux-restore" ''
    [ -f ${state} ] || exec tmux set -gu @restoring
    seen=$'\n'
    while IFS=$'\t' read -r s w p layout dir cmd; do
      [[ $s =~ ^[0-9]+$ ]] && continue # never named (bare `tmux new`, a Caps session before its cd): just a shell, and a new server's own session "0" must not get a cd typed in
      if [[ $seen == *$'\n'"$s:$w"$'\n'* ]]; then id=$(tmux splitw -dP -F '#D' -t "=$s:$w.$((p - 1))" -c "$dir")
      elif [[ $seen == *$'\n'"$s:"$'\n'* ]]; then id=$(tmux neww -dP -F '#D' -t "=$s:$w" -c "$dir")
      elif tmux has -t "=$s" 2>/dev/null; then # made by the client that started the server: reuse its pane
        id=$(tmux display -p -t "=$s:" '#D'); tmux movew -s "=$s:" -t "=$s:$w" 2>/dev/null; tmux send -t "$id" " cd ''${dir@Q}" Enter
      else id=$(tmux new -dP -F '#D' -s "$s" -c "$dir"); tmux movew -s "=$s:" -t "=$s:$w" 2>/dev/null
      fi
      seen+="$s:"$'\n'"$s:$w"$'\n'
      tmux selectl -t "=$s:$w" "$layout" 2>/dev/null # applies once the window has all its panes
      case ''${cmd%% *} in # preapproved apps rerun; anything else is only typed, since rerunning could repeat side effects
        "'claude'") tmux send -t "$id" "claude --dangerously-skip-permissions --continue" Enter ;; # reopens and waits for a prompt; Bash stays in its sandbox (claude.nix)
        "'yazi'" | "'m'" | "'nvim'") tmux send -t "$id" -l "$cmd"; tmux send -t "$id" Enter ;;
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
  environment.systemPackages = [ pkgs.foot.terminfo ]; # tmux refuses to start over ssh from foot without it
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ ".local/share/tmux" ];
  programs.fish.shellFunctions = {
    t.body = "if set -q argv[1]; tmux new -A -s $argv[1]; else; tmux new; end"; # attach or create
    tk.body = "for s in $argv; tmux kill-session -t $s; end";
  };
  programs.fish.interactiveShellInit = ''
    complete -c t -c tk -f -a "(tmux ls -F '#S' 2>/dev/null)"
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
      bind -n M-Tab last
      bind -n M-f resizep -Z
      bind -n M-r switchc -T resize
      bind -n M-R command-prompt -I "#S" "rename-session -- '%%'"
      bind -n M-= if -F '#{==:#{session_name},scratch}' detach "${popup} 'TMUX= tmux new -A -s scratch'"
      bind -n M-n ${popup} yazi
      bind -n M-N ${popup} 'sudo -i yazi' # root's login env: its HOME and PATH, never the user's (a ~/.nix-profile/bin binary yazi would run as root)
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
