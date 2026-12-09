{ config, pkgs, lib, ... }: let
  # Caps Lock = Claude button. LED: off = nothing waits on you, on = one session does, blinking = 2+ (attached sessions only). Focusing its pane (tmux pane-focus-in) clears it; one already on screen never lights it.
  # Caps: oldest waiting session (again: next one), else the last one you prompted, else nothing.
  # Ctrl+Caps: new session, Shift+Caps: resume; footclient + tmux with `c `/`cr ` typed, pick a project. Sessions keep tmux's numeric name until the cd names them (restore skips numeric names).
  # Claude's hooks (claude.nix, every host) write "<wait|busy|end> <host> <pane>" to $XDG_RUNTIME_DIR/claude-caps.sock:
  # here a systemd socket (no daemon), over ssh the RemoteForward of it. Only panes in an attached tmux session count;
  # remote ones count while their ssh lives and focus the local pane running that ssh.
  inherit (config.borealis) user;
  caps = pkgs.writeShellApplication {
    name = "claude-caps";
    runtimeInputs = [ pkgs.tmux pkgs.util-linux pkgs.sway-unwrapped pkgs.foot config.systemd.package ];
    text = ''
      case $1 in # launchers first, before any state setup
        new|resume|quick|quickresume) # cmd: c, +q for quick, +r for resume (cq, cqr)
          cmd=c; [[ $1 == quick* ]] && cmd+=q; [[ $1 == *resume ]] && cmd+=r
          exec footclient --app-id foot-float tmux new -e CLAUDE_CAPS=1 \; send-keys "$cmd " ;;
      esac
      shopt -s nullglob extglob
      d=$XDG_RUNTIME_DIR/claude-caps # w/: waiting, a/: last prompted, s/: watched ssh pids; files hold the ssh pid
      [[ -d $d/s ]] || mkdir -p "$d/w" "$d/a" "$d/s"
      lock() { exec 9>"$d/lock"; flock 9; }
      bytime() { # s = names in $d/$1, oldest first (insertion sort on mtime, no ls)
        local f i; s=()
        for f in "$d/$1"/*; do
          i=''${#s[@]}
          while (( i > 0 )) && [[ $d/$1/''${s[i-1]} -nt $f ]]; do s[i]=''${s[i-1]}; i=$((i - 1)); done
          s[i]=''${f##*/}
        done
      }

      declare -A att=() byPid=(); listed=
      panes() {
        [[ $listed ]] && return; listed=1; local id a pid
        while read -r id a pid; do att[$id]=$a byPid[$pid]=$id; done < <(tmux list-panes -a -F '#{pane_id} #{session_attached} #{pane_pid}' 2>/dev/null)
      }

      # entry $1 counts: 0; p = local pane showing it, "" if none. Drops entries whose pane or ssh is gone.
      resolve() {
        local k=''${1##*/} pid st
        p=
        if [[ ''${k%\%*} == "$HOSTNAME" ]]; then
          p=%''${k##*%}
          [[ ''${att[$p]+x} ]] || { rm -f "$d"/[wa]/"$k"; return 1; }
        else
          read -r pid < "$1" || true
          [[ $pid && -d /proc/$pid ]] || { rm -f "$d"/[wa]/"$k"; return 1; }
          while (( pid > 1 )) && [[ ! ''${byPid[$pid]+x} ]]; do # up from ssh to the pane's shell
            read -r st 2>/dev/null < "/proc/$pid/stat" || return 0
            st=''${st##*) } st=''${st#* } pid=''${st%% *}
          done
          p=''${byPid[$pid]:-}
          [[ $p ]] || return 0 # ssh outside tmux: counts, can't be focused
        fi
        (( ''${att[$p]} > 0 ))
      }

      # pane $1 is on screen: the current pane of a focused client
      looking() {
        local id fl; while read -r id fl; do [[ $id == "$1" && $fl == *focused* ]] && return 0; done < <(tmux list-clients -F '#{pane_id} #{client_flags}'); return 1
      }

      led() {
        local n=0 f l
        panes
        for f in "$d"/w/*; do resolve "$f" && n=$((n + 1)); done
        for l in /sys/class/leds/input*::capslock; do # kernel timer blinks, 500/500ms
          if (( n > 1 )); then echo timer > "$l/trigger"
          else echo none > "$l/trigger"; echo $((n > 0)) > "$l/brightness"; fi
        done
        w=("$d"/w/*); tmux set -gq @caps_wait "''${#w[@]}" 2>/dev/null || : # the hooks below run only while something waits
      }

      case $1 in
        event) # one connection to the socket; $2 = systemd instance N-PID-UID, PID = ssh for remote ones
          read -r ev host pane _ || exit 0
          [[ $host == +([A-Za-z0-9.-]) && $pane == %+([0-9]) ]] || exit 0
          k=$host$pane peer=
          [[ $host == "$HOSTNAME" ]] || { peer=''${2#*-} peer=''${peer%-*}; }
          lock
          case $ev in
            wait) o=-; [[ -e $d/w/$k ]] && { read -r o < "$d/w/$k" || :; }; [[ $o == "$peer" ]] || echo "$peer" > "$d/w/$k" # mtime = waiting since
              panes; if resolve "$d/w/$k" && [[ $p ]] && looking "$p"; then rm -f "$d/w/$k"; fi ;; # already on screen
            busy) rm -f "$d/w/$k"; echo "$peer" > "$d/a/$k" ;;
            end) rm -f "$d/w/$k" "$d/a/$k" ;;
            *) exit 0 ;;
          esac
          if [[ $peer && ! -e $d/s/$peer ]]; then # resync when this ssh exits (pidfd, no polling)
            : > "$d/s/$peer"
            systemd-run --user --collect -q -u "claude-caps-ssh-$peer" "$0" gone "$peer" || true
          fi
          led ;;
        gone) waitpid "$2" 2>/dev/null || true; rm -f "$d/s/$2"; w=("$d"/w/*); (( ''${#w[@]} )) || exit 0; lock; led ;; # nothing waits: LED already off
        seen) # tmux pane-focus-in, $2 = the pane: whatever it shows no longer waits on you
          for f in "$d"/w/*; do k=''${f##*/}; [[ $k == "$HOSTNAME$2" || ''${k%\%*} != "$HOSTNAME" ]] && break; f=; done # only its own entry or remote ones (via ssh) can match
          [[ ''${f:-} ]] || exit 0
          lock; panes
          for f in "$d"/w/*; do if resolve "$f" && [[ $p == "$2" ]]; then rm -f "$f"; fi; done
          led ;;
        sync) w=("$d"/w/*); (( ''${#w[@]} )) || exit 0; lock; led ;;
        focus)
          lock; panes
          bytime w; ws=("''${s[@]}")
          j=; [[ -e $d/j ]] && { read -r j < "$d/j" || :; }
          t="" first="" seen=""
          for k in "''${ws[@]}"; do # oldest first, the one after the last jump
            resolve "$d/w/$k" && [[ $p ]] || continue
            [[ $first ]] || first="$k $p"
            [[ $seen ]] && { t="$k $p"; break; }
            [[ $k == "$j" ]] && seen=1
          done
          t=''${t:-$first}
          if [[ ! $t ]]; then
            bytime a; as=(); for ((i = ''${#s[@]} - 1; i >= 0; i--)); do as+=("''${s[i]}"); done # newest first
            for k in "''${as[@]}"; do resolve "$d/a/$k" && [[ $p ]] && { t="$k $p"; break; }; done
          fi
          exec 9>&-
          [[ $t ]] || exit 0
          echo "''${t% *}" > "$d/j"
          p=''${t#* }
          read -r tty < <(tmux list-clients -t "$p" -F '#{client_tty}')
          tmux switch-client -c "$tty" -t "$p"
          swaymsg -q "[title=\"^$tty\$\"] focus" ;; # tmux titles each window with its client's tty
      esac
    '';
  };
  exe = lib.getExe caps;

  # sessions Caps made are named after the project: path under ~/Projects, -2.. on clashes
  name = pkgs.writeShellApplication {
    name = "claude-caps-name";
    runtimeInputs = [ pkgs.tmux ];
    text = ''
      [[ ''${CLAUDE_CAPS:-} && ''${TMUX_PANE:-} ]] || exit 0
      n=''${CLAUDE_PROJECT_DIR:-$PWD}
      case $n in "$HOME"/Projects/?*) n=''${n#"$HOME"/Projects/} ;; *) n=''${n##*/} ;; esac
      n=''${n//[.:]/_}
      s=$(tmux display -p -t "$TMUX_PANE" '#S')
      [[ $s == "$n" || $s == "$n"-[2-9] ]] && exit 0
      for t in "$n" "$n"-{2..9}; do tmux rename-session -t "$TMUX_PANE" "$t" 2>/dev/null && exit 0; done
    '';
  };
in {
  options.borealis.claudeCaps.sshHosts = lib.mkOption { # their sshd needs AllowStreamLocalForwarding + StreamLocalBindUnlink
    type = lib.types.listOf lib.types.str;
    default = [ ];
  };

  config = {
    boot.kernelModules = [ "ledtrig_timer" ];
    services.udev.extraRules = ''
      ACTION=="add", SUBSYSTEM=="leds", KERNEL=="input*::capslock", ATTR{trigger}="none", RUN+="${pkgs.coreutils}/bin/chown ${user} /sys/class/leds/%k/brightness /sys/class/leds/%k/trigger"
    '';

    # interactive ssh only (tty stdin): a deploy's ControlMaster would take the remote socket over
    programs.ssh.extraConfig = lib.concatMapStrings (h: ''
      Match host ${h} exec "test -t 0"
        RemoteForward /run/user/%i/claude-caps.sock /run/user/%i/claude-caps.sock
    '') config.borealis.claudeCaps.sshHosts + "Match all\n";

    # a Caps session takes its project name as soon as `c`/`cr` lands the cd, not when claude starts
    # (claude's SessionStart hook still names it otherwise); once per shell
    programs.fish.interactiveShellInit = ''
      if set -q CLAUDE_CAPS TMUX_PANE
        function __caps_name --on-variable PWD; functions -e __caps_name; ${lib.getExe name}; end
      end
    '';

    programs.tmux.extraConfig = lib.mkAfter (''
      set -g set-titles on
      set -g set-titles-string "#{client_tty}"
      set-hook -ga pane-focus-in "if -F '#{@caps_wait}' \"run -b '${exe} seen #{pane_id}'\""
    '' + lib.concatMapStrings (h: "set-hook -ga ${h} \"if -F '#{@caps_wait}' \\\"run -b '${exe} sync'\\\"\"\n") [ "client-attached" "client-detached" "session-closed" ]);

    home-manager.users.${user} = {
      systemd.user.sockets.claude-caps = {
        Socket = { ListenStream = "%t/claude-caps.sock"; Accept = true; };
        Install.WantedBy = [ "sockets.target" ];
      };
      systemd.user.services."claude-caps@".Service = { ExecStart = "${exe} event %i"; StandardInput = "socket"; StandardOutput = "null"; };

      programs.claude-code.settings.hooks.SessionStart = [{ hooks = [{ type = "command"; command = lib.getExe name; }]; }];

      wayland.windowManager.sway.extraConfig = ''
        bindcode --no-repeat 66 exec ${exe} focus
        bindcode --no-repeat Control+66 exec ${exe} new
        bindcode --no-repeat Shift+66 exec ${exe} resume
        bindcode --no-repeat Mod4+66 exec ${exe} quick
        bindcode --no-repeat Mod4+Shift+66 exec ${exe} quickresume
      '';
    };
  };
}
