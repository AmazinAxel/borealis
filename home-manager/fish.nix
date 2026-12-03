{ lib, pkgs, osConfig, ... }: let
  inherit (osConfig.borealis) buildHost user;
  remote = buildHost != null && buildHost != osConfig.networking.hostName;
  inherit (osConfig.borealis) flake;
  ssh = "${user}@${buildHost}";
  cache = "http://${buildHost}:5000"; # harmonia (options.nix); signatures checked on copy
in {
  programs.fish = {
    enable = true;
    # autoloaded functions instead of shellAliases, which run `alias` on every shell start
    functions = lib.mapAttrs (_: cmd: { body = "${cmd} $argv"; wraps = cmd; }) {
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
    } // {
      gcm = ''git commit -m "$argv"'';
      gacm = ''git add -A && git commit -m "$argv"'';
      gsy = "git pull --rebase; and git push"; # sync: pull, then push
      cdp = "cd ~/Projects/$argv[1]";
      __cdp_arg = "if set -q argv[1]; cdp $argv[1]; end";
      fetch = builtins.readFile ../scripts/fetch.fish; # in-process, shell start even thru ssh
      # ns: switch this host, then gc (/etc/deploy-gc); remote: the build host's checkout of the flake is the
      # source (dirty tree included), so this machine needs no repo. One sudo up front holds a root shell that waits on
      # the pipe for the system path: a re-auth after a long build would stop at pam_fprintd, which ignores piped passwords
      ns = ''
        sudo -v; or return
        echo "Updating..." >&2
      '' + (if remote then ''
        begin
          set -l sys (ssh ${ssh} nix build --no-link --print-out-paths ${flake}#nixosConfigurations.${osConfig.networking.hostName}.config.system.build.toplevel)
          and nix copy --from ${cache} $sys
          and echo $sys
        end | sudo sh -c 'read -r sys && nix-env -p /nix/var/nix/profiles/system --set "$sys" && "$sys"/bin/switch-to-configuration switch && /etc/deploy-gc'
      '' else ''
        sudo sh -c 'nixos-rebuild switch --flake ${flake} && /etc/deploy-gc'
      '');
      # nde <host>: boot-deploy the flake host of that name to that remote machine, then gc it (local: ns)
      nde = if remote then ''
        ssh -t ${ssh} env NIX_SSHOPTS='-i /home/${user}/.ssh/id_deploy -o IdentitiesOnly=yes' nixos-rebuild boot --flake ${flake}#$argv[1] --target-host ${user}@$argv[1] --use-substitutes --sudo --ask-sudo-password --no-reexec # eval+build on the build host; target pulls from its substituters (harmonia first), ssh push only for the rest
        and ssh ${user}@$argv[1] sudo -n /etc/deploy-gc # passwordless rule for just this (base.nix)
      '' else ''
        set -lx NIX_SSHOPTS -o ControlMaster=auto -o ControlPath=$XDG_RUNTIME_DIR/nde-%C -o ControlPersist=60 # one ssh login for the whole deploy
        nixos-rebuild boot --flake ${flake}#$argv[1] --target-host ${user}@$argv[1] --use-substitutes --sudo --ask-sudo-password --no-reexec # remote sudo needs the password, no ssh tty to prompt on
        and ssh $NIX_SSHOPTS ${user}@$argv[1] sudo -n /etc/deploy-gc
      '';
      __proj_dirs = "for d in ~/Projects/(commandline -ct)*/; string replace ~/Projects/ '' $d; end";
    };
    interactiveShellInit = ''
      set -q TMUX; or fetch
      complete -c cdp -f -a "(__proj_dirs)"
    '';
  };
}
