{ config, lib, pkgs, ... }: let
  nord = import ../nord.nix;
  inherit (config.borealis) buildHost user;
  remote = buildHost != null && buildHost != config.networking.hostName;
  ssh = "${user}@${buildHost}";
  cache = "http://${buildHost}:5000"; # harmonia (options.nix); signatures checked on copy
in {
  environment.systemPackages = [ (pkgs.writeShellApplication {
    # nsp a b [-c cmd args] -> nix shell nixpkgs#a nixpkgs#b [-c cmd args]; a real binary so every shell (and claude) can run it
    # remote: build on the build host (eval there too: no local eval, no .drv upload), copy only the runtime closure here
    name = "nsp";
    runtimeInputs = lib.optional remote pkgs.openssh;
    text = ''
      refs=()
      while (( $# )); do
        case $1 in
          -c) shift; break ;;
          *) refs+=("nixpkgs#$1"); shift ;;
        esac
      done
      (( ''${#refs[@]} )) || { echo "usage: nsp pkg... [-c cmd args...]" >&2; exit 2; }
      run=(); (( $# )) && run=(-c "$@")
    '' + (if remote then ''
      # reuse one ssh connection: handshake + login is ~1s, the warm remote eval ~0.1s
      out=$(ssh -o BatchMode=yes -o ControlMaster=auto -o "ControlPath=''${XDG_RUNTIME_DIR:-/tmp}/nsp-%C" -o ControlPersist=30m ${ssh} nix build --no-link --print-out-paths "''${refs[@]}")
      mapfile -t paths <<<"$out"
      nix copy --from ${cache} "''${paths[@]}"
      exec nix shell "''${paths[@]}" "''${run[@]}"
    '' else ''
      exec nix shell "''${refs[@]}" "''${run[@]}"
    '');
  }) ];

  # every fish host, HM or not (headless servers have no HM): nord colors and the powerline prompt
  # autoloaded from /etc/fish/functions, only parsed when the prompt first draws
  environment.etc."fish/functions/fish_prompt.fish".text = ''
    function fish_prompt
      set -l root $PWD
      while test -n "$root"; and not test -f $root/.git/HEAD
        set root (string replace -r '/[^/]*$' "" $root)
      end
      set -l dir (prompt_pwd -D 4)
      set -l branch
      if test -n "$root"
        read -l head < $root/.git/HEAD
        set branch (string replace -f 'ref: refs/heads/' "" $head)
        set dir (string replace -r '.*/' "" $root)(string replace $root "" $PWD)
      end
      test -n "$branch"; and set branch "($branch)"

      echo
      if contains -- "$TERM" linux dumb
        echo -n "$hostname $dir $branch > "
        return
      end
      set_color -b ${nord.nord4} ${nord.nord3}; echo -n " $hostname "
      set_color -b ${nord.nord10} ${nord.nord4}; echo -n 
      set_color -b ${nord.nord9} ${nord.nord10}; echo -n 
      set_color ${nord.nord0}; echo -n " $dir $branch"
      set_color normal; set_color ${nord.nord9}; echo -n " "
      set_color normal
    end
  '';
  # fetch: system info on every non-tmux shell start, ssh included; sshd's "Last login" line is noise, off
  environment.etc."fish/functions/fetch.fish".text = "function fetch\n${builtins.readFile ../scripts/fetch.fish}\nend\n";
  services.openssh.settings.PrintLastLog = false;
  programs.fish.interactiveShellInit = lib.mkMerge [ (lib.mkAfter "set -q TMUX; or fetch") (lib.mkBefore ''
    set fish_greeting
    set fish_color_command ${nord.nord9}
    set fish_color_quote ${nord.nord14}
    set fish_color_redirection ${nord.nord9}
    set fish_color_end ${nord.nord6}
    set fish_color_error ${nord.nord11}
    set fish_color_param normal
    set fish_color_comment ${nord.nord3}
    set fish_color_match ${nord.nord8}
    set fish_color_search_match ${nord.nord8}
    set fish_color_operator ${nord.nord9}
    set fish_color_escape ${nord.nord13}
    set fish_color_cwd ${nord.nord8}
    set fish_color_autosuggestion ${nord.nord6}
    set fish_color_user normal
    set fish_color_host ${nord.nord9}
    set fish_color_cancel ${nord.nord15}
    set fish_pager_color_prefix ${nord.nord13}
    set fish_pager_color_completion ${nord.nord6}
    set fish_pager_color_description ${nord.nord10}
    set fish_pager_color_progress ${nord.nord12}
    set fish_pager_color_secondary ${nord.nord1}
  '') ];
}
