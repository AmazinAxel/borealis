{ config, lib, pkgs, ... }: let
  nord = import ../nord.nix;
  inherit (config.borealis) buildHost user flake;
  host = config.networking.hostName;
  remote = buildHost != null && buildHost != host;
  ssh = "${user}@${buildHost}";
  cache = "http://${buildHost}:5000"; # harmonia (options.nix); signatures checked on copy
  roots = "/nix/var/nix/gcroots/hosts"; # on the build host (base.nix): one root per host, repointed each deploy
  # one ssh master per host for 30m, shared by ns, nde, nsp and nix copy: a handshake + login is ~1s each
  mux = "-o ControlMaster=auto -o ControlPath=$XDG_RUNTIME_DIR/ssh-%C -o ControlPersist=30m";
  bh = lib.optionalString remote "ssh ${mux} ${ssh} "; # prefix: run on the build host
  top = h: "${flake}#nixosConfigurations.${h}.config.system.build.toplevel";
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
      batch=(); [[ -t 0 ]] || batch=(-o BatchMode=yes) # tty: ask the key passphrase once (AddKeysToAgent caches it); scripts/claude fail fast
      out=$(ssh "''${batch[@]}" -o ControlMaster=auto -o "ControlPath=''${XDG_RUNTIME_DIR:-/tmp}/ssh-%C" -o ControlPersist=30m ${ssh} nix build --no-link --print-out-paths "''${refs[@]}")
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
  programs.fish.shellFunctions = lib.mapAttrs (_: cmd: { body = "${cmd} $argv"; modifiers.wraps = cmd; }) {
    g = "git";
    ga = "git add -A";
    gl = "git pull";
    glr = "git pull --rebase";
    gp = "git push";
    gs = "git stash";
    gsp = "git stash pop";
    gd = "git diff";
    gdh = "git diff HEAD";
    gc = "git commit -v";
    gac = "git add -A && git commit -v";
    gu = "git reset"; # unstage everything
    guc = "git reset HEAD~"; # undo last commit

    n = "nix";
    nfu = "nix flake update";
    nb = "nix build";
    nd = "nix develop";
    nfc = "nix flake check";
  } // lib.mapAttrs (_: body: { inherit body; }) {
    gcm = ''git commit -m "$argv"'';
    gacm = ''git add -A && git commit -m "$argv"'';
    gsy = "git pull --rebase; and git push"; # sync: pull, then push
    cdp = "cd ~/Projects/$argv[1]";
    __cdp_arg = "if set -q argv[1]; cdp $argv[1]; end";
    __proj_dirs = "for d in ~/Projects/(commandline -ct)*/; string replace ~/Projects/ '' $d; end";
    # ns: switch this host. Eval + build as the user (build host over ssh when remote: its checkout of the flake is the
    # source, dirty tree included, so this machine needs no repo), rooted in ${roots} so no gc can race it. No
    # nixos-rebuild: one eval, no re-exec eval, no python. One sudo up front holds a root shell that waits on the pipe
    # for the system path: a re-auth after a long build would stop at pam_fprintd, which ignores piped passwords.
    # deploy-gc returns at once (background unit, base.nix); remote: the build host drops this host's previous build too
    ns = ''
      sudo -v; or return
      echo "Updating..." >&2
      begin
        set -l sys (${bh}nix build --out-link ${roots}/${host} --print-out-paths ${top host})
    '' + lib.optionalString remote ''
        and nix copy --from ${cache} $sys
    '' + ''
        and echo $sys
      end | sudo sh -c 'read -r sys && nix-env -p /nix/var/nix/profiles/system --set "$sys" && "$sys"/bin/switch-to-configuration switch && /etc/deploy-gc'
    '' + lib.optionalString remote ''
      and ssh ${mux} ${ssh} sudo -n /etc/deploy-gc
    '';
    # nde <host>: boot-deploy the flake host of that name to that remote machine. Same single eval + root as ns, then
    # the build host pushes it (target substitutes what it can: cache.nixos.org first, build host for its own builds),
    # and one tty ssh does the one sudo prompt: set the profile, install the bootloader entry, start the target's gc
    nde = ''
      set -l sys (${bh}nix build --out-link ${roots}/$argv[1] --print-out-paths ${top "$argv[1]"})
    '' + (if remote then ''
      and ssh ${mux} ${ssh} env "NIX_SSHOPTS='-i /home/${user}/.ssh/id_deploy -o IdentitiesOnly=yes'" nix copy -s --to ssh://${user}@$argv[1] $sys
    '' else ''
      and env NIX_SSHOPTS="${mux}" nix copy -s --to ssh://${user}@$argv[1] $sys # same master as the ssh below
    '') + ''
      and ${bh}sudo -n /etc/deploy-gc # build host: drop that host's previous build
      and ssh -t ${mux} ${user}@$argv[1] "sudo sh -c 'nix-env -p /nix/var/nix/profiles/system --set $sys && $sys/bin/switch-to-configuration boot && /etc/deploy-gc'"
    '';
  };
  # fetch: system info on every non-tmux shell start, ssh included; sshd's "Last login" line is noise, off
  environment.etc."fish/functions/fetch.fish".text = "function fetch\n${builtins.readFile ../scripts/fetch.fish}\nend\n";
  services.openssh.settings.PrintLastLog = false;
  programs.fish.interactiveShellInit = lib.mkMerge [ (lib.mkAfter "set -q TMUX; or fetch") ''complete -c cdp -f -a "(__proj_dirs)"'' (lib.mkBefore ''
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
