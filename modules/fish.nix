{ config, lib, pkgs, ... }: let
  nord = import ../nord.nix;
  inherit (config.borealis) buildHost user flake deploy;
  host = config.networking.hostName;
  remote = buildHost != null && buildHost != host;
  nixpkgsRev = if config.system.nixos.revision != null then config.system.nixos.revision else "nixos-unstable"; # nsp fallback
  ssh = "${user}@${buildHost}";
  roots = "/nix/var/nix/gcroots/hosts"; # on the build host (base.nix): one root per host, repointed each deploy
  bh = lib.optionalString remote "ssh ${ssh} "; # prefix: run on the build host
  rq = lib.optionalString remote "\\'"; # fish \': a literal ', quoting a build-host arg for the sh that ssh runs it in
  job = "sh -c '\"$@\" || : > \"$0\"' $fail/$h"; # nde: one parallel step; a failure leaves $fail/<host>
  copy = if remote then "ssh ${ssh} env \"NIX_SSHOPTS='-i /home/${user}/.ssh/id_deploy -o IdentitiesOnly=yes'\" nix copy -s --to ssh://${user}@$h"
    else "nix copy -s --to ssh://${user}@$h"; # same master as the activation ssh (ssh_config below)
  # nde, as root: set the profile, switch in a transient unit (as nixos-rebuild does: survives a dropped ssh or terminal), gc.
  # The switch gets a low CPU and IO weight: on a busy host (players on a Playboard one) it yields rather than lag them
  activate = sys: "nix-env -p /nix/var/nix/profiles/system --set ${sys} && systemd-run --collect --pipe --quiet --service-type=exec --unit=nixos-switch -p CPUWeight=20 -p IOWeight=20 -E LOCALE_ARCHIVE -E NIXOS_INSTALL_BOOTLOADER ${sys}/bin/switch-to-configuration $act && /etc/deploy-gc$rb";
in {
  # shell aliases (NixOS's ls, ll, l, any environment.shellAliases): each an autoloaded /etc/fish/functions file running the
  # same `alias` on first use, not an alias call per interactive start (~4ms for the three, the first loads alias.fish).
  # Only the fish module's mkDefault copies are dropped: programs.fish.shellAliases set elsewhere still run at start and win
  imports = [ ({ config, lib, ... }: let
    aliases = removeAttrs (lib.filterAttrs (_: v: v != null) config.environment.shellAliases) (lib.attrNames config.programs.fish.shellFunctions);
  in {
    programs.fish.shellAliases = lib.mapAttrs (_: _: lib.mkOverride 999 null) aliases;
    environment.etc = lib.mapAttrs' (n: v: lib.nameValuePair "fish/functions/${n}.fish" { text = "alias ${n} ${lib.escapeShellArg v}\n"; }) aliases;
  }) ];

  # one ssh master per host for 30m, shared by every ssh of the user (nde, nsp, nix copy, interactive): a handshake +
  # login is ~1s each. Other users (root, nix-daemon) have no /run/user dir: plain connections. Keepalives drop a dead
  # master (path gone) within 15s instead of leaving new sessions hanging on it; first, before any `Match host` block
  programs.ssh.extraConfig = lib.mkBefore ''
    Match localuser ${user}
      ControlMaster auto
      ControlPath /run/user/%i/ssh-%C
      ControlPersist 30m
    Match all
      ServerAliveInterval 5
      ServerAliveCountMax 3
  '';
  # after a suspend every master's tcp is dead: drop them now, not 15s into the next ssh
  powerManagement.resumeCommands = "${pkgs.procps}/bin/pkill -u ${user} -f '^ssh: /run/user/[0-9]+/ssh-.*\\[mux\\]$' || true";

  environment.systemPackages = [ (pkgs.writeShellApplication {
    # nsp a b [-c cmd args] -> nix shell nixpkgs#a nixpkgs#b [-c cmd args]; a real binary so every shell (and claude) can run it
    # remote: build on the build host (eval there too: no local eval, no .drv upload), copy only the runtime closure here
    name = "nsp";
    checkPhase = ''${pkgs.stdenv.shellDryRun} "$target"''; # bash -n, not shellcheck: haskell's closure out of every host's eval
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
      # one ssh master (ssh_config below): handshake + login is ~1s, the warm remote eval ~0.1s
      batch=(); [[ -t 0 ]] || batch=(-o BatchMode=yes) # tty: ask the key passphrase once (AddKeysToAgent caches it); scripts/claude fail fast
      if out=$(ssh "''${batch[@]}" ${ssh} nix build --no-link --print-out-paths "''${refs[@]}"); then
        mapfile -t paths <<<"$out"
        nix-store -r --no-gc-warning "''${paths[@]}" >/dev/null # the daemon substitutes: CDN for public paths, then each build host cache path (direct, relay)
        exec nix shell "''${paths[@]}" "''${run[@]}"
      fi
      # build host out of reach (away, or Claude's sandbox: no ssh): evaluate here, at this system's own nixpkgs
      # (no registry entry here, so by revision: the source is fetched once, then nix's cache has it)
      echo "nsp: build host unreachable, evaluating here" >&2
      exec nix shell "''${refs[@]/#nixpkgs#/github:NixOS/nixpkgs/${nixpkgsRev}#}" "''${run[@]}"
    '' else ''
      exec nix shell "''${refs[@]}" "''${run[@]}"
    '');
  })
  # completions for cdp and nde: in a vendor_completions.d dir (on fish_complete_path), loaded on the first tab after
  # the command, not a complete call each at every interactive start
  (pkgs.runCommandLocal "fish-completions" { } ''
    mkdir -p $out/share/fish/vendor_completions.d; cd $_
    echo 'complete -c cdp -f -a "(__proj_dirs)"' > cdp.fish
    printf '%s\n' 'complete -c nde -f -a "(__fish_print_hostnames)"' 'complete -c nde -s s -d "switch live"' \
      'complete -c nde -s a -d "all hosts"' 'complete -c nde -s r -d "reboot after"' 'complete -c nde -s n -d "no reboot"' 'complete -c nde -s u -d "pull, update flake.lock first"' > nde.fish
  '') ];

  # every fish host, HM or not (headless servers have no HM): nord colors and the powerline prompt
  # autoloaded from /etc/fish/functions, only parsed when the prompt first draws
  environment.etc."fish/functions/fish_prompt.fish".text = ''
    function fish_prompt
      # one pass over $PWD's dirs, no command substitution per level (each is a pipe round trip): the deepest repo (a .git
      # dir, or a worktree's or submodule's .git file) with the path inside it, and $PWD as prompt_pwd -D 4 shows it
      set -l p ""
      set -l root
      set -l rel
      set -l dir ""
      for c in (string match -ra '[^/]+' -- $PWD)
        set p $p/$c
        if test -f $p/.git/HEAD; or test -f $p/.git
          set root $p
          set rel $c
        else
          set -a rel $c
        end
        if test "$p" = "$HOME"
          set dir '~'
        else
          set -a dir $c
        end
      end
      set -l branch
      if set -q root[1]
        set dir (string join / -- $rel)
        set -l git $root/.git
        if test -f $git # "gitdir: <path>", absolute or relative to the checkout
          read -d ' ' git git < $git
          string match -q '/*' -- $git; or set git $root/$git
        end
        set -l ref
        test -f $git/HEAD; and read -d / ref ref branch < $git/HEAD # ref: refs/heads/<branch>; detached: a bare hash
        # names from the repo (its dirs, HEAD) may hold terminal escapes: drop control characters, as below
        if string match -qr '[[:cntrl:]]' -- "$dir$branch"
          set dir (string replace -ra '[[:cntrl:]]' "" -- $dir)
          set branch (string replace -ra '[[:cntrl:]]' "" -- $branch)
        end
      else if set -q fish_prompt_pwd_dir_length
        set dir (prompt_pwd -D 4)
      else # prompt_pwd -D 4, from the dirs above: ~ for $HOME, no control characters, all but the last 4 dirs cut to 1 char
        test "$PWD" = "$HOME"; and set dir '~'
        string match -qr '[[:cntrl:]]' -- $PWD; and set dir (string replace -ra '[[:cntrl:]]' "" -- $dir)
        set -q dir[5]; and set dir (string replace -r '^(\.?[^/])[^/]*$' '$1' -- $dir[1..-5]) $dir[-4..-1]
        set dir (string join / -- $dir)
        test -n "$dir"; or set dir /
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
    n = "nix";
    nfu = "nix flake update";
    nb = "nix build";
    nd = "nix develop";
    nfc = "nix flake check";
  } // lib.mapAttrs (_: body: { inherit body; }) {
    cdp = "cd ~/Projects/\"$argv[1]\"";
    __cdp_arg = "if set -q argv[1]; cdp $argv[1]; end";
    __proj_dirs = "set -l d ~/Projects/(commandline -ct)*/; set -q d[1]; and string replace -- ~/Projects/ '' $d"; # one call, not one per dir; no match: no stdin read
    # nde [-a] [-s] [-r] [-u] [-n] [host...]: deploy those flake hosts (default: this one; -a every borealis.deploy host) in parallel; each its
    # borealis.deploy action (boot entry when unset), or for all: -s switches live, -r reboots after, -n never reboots (each host its switch or boot entry); unreachable ones skipped, named at the end.
    # -u pulls the flake repo and updates its flake.lock first (no push). No nixos-rebuild, no python:
    # 1. every prompt first: per target its ssh master (key passphrase, host key; reused by every
    #    later step) and sudo password (checked now, kept in this function, fed over stdin at the end, never in argv), then this host's sudo
    # 2. one nix build of all hosts (one eval, nixpkgs shared; a clean tree's eval cache skips it) in one call (with -u's
    #    pull and update), on the build host when remote (its checkout of the flake is the source, dirty tree included),
    #    each rooted at ${roots}/<host> so no gc can race it
    # 3. copies in parallel (targets substitute what they can: cache.nixos.org first, build host for its own builds;
    #    none to the build host itself), all finished before any activation, so a target that is the build host can't
    #    restart its daemon under another host's copy
    # 4. activations in parallel, each in a transient unit (as nixos-rebuild does: a dropped ssh or terminal can't kill
    #    it half way); this host last, so its own switch or reboot can't cut the others' ssh. -r reboots from a 1s timer
    #    so ssh exits cleanly first. This host's root shell is started before the build and waits on the pipe for its
    #    system path: a re-auth after a long build would stop at pam_fprintd, which ignores piped passwords
    # deploy-gc returns at once (background unit, base.nix) on each target and once on the build host. fish can't
    # background a block or get a job's status, so each parallel step is one sh that leaves $fail/<host> on failure
    nde = ''
      argparse a s r u n -- $argv; or return 1
      set -l hosts $argv; set -q _flag_a; and set -a hosts ${toString (lib.attrNames deploy)}
      set hosts (path sort -u -- $hosts); set -q hosts[1]; or set hosts ${host}
      set -l others (string match -v -- ${host} $hosts)
      set -l pws
      set -l online # targets that answered; the rest are skipped and named at the end
      set -l offline
      # key passphrase first and locally, before any network wait: only if a target has no live ssh master and the agent is empty
      set -l cold
      set -l bhs${lib.optionalString remote " ${buildHost}"} # remote build host: its master opened up front too
      for h in $others $bhs; ssh -O check ${user}@$h 2>/dev/null; or set -a cold $h; end
      if set -q cold[1]
        ssh-add -l >/dev/null 2>&1
        if test $status -eq 1; ssh-add -q; or return; end
      end
      # two or more ssh to make (targets, a cold build host): all at once, each opening its master if cold (~1s handshake +
      # login) and checking a target's sudo in that same round trip; one sh, which prints each target's status in order.
      # BatchMode: one that needs a prompt (a new host key) fails here quietly and asks in the serial steps below
      set -l sst
      if set -q others[2]; or set -q cold[2]
        set -l extra; for h in $bhs; contains -- $h $cold; and not contains -- $h $others; and set extra $h; end
        set sst (sh -c 'n=$1; shift; i=0
          for d; do i=$((i+1)); c=true; [ $i -le $n ] && c="sudo -n true 2>/dev/null"
            ssh -n -o BatchMode=yes -o ConnectTimeout=5 "$d" "$c" 2>/dev/null & eval "p$i=\$!"; done
          i=0; for d; do i=$((i+1)); eval "wait \$p$i"; s=$?; [ $i -gt $n ] || echo $s; done' sh (count $others) ${user}@$others ${user}@$extra)
      end
      # a live master (just opened above, or kept from earlier) needs no round trip
      for h in $bhs; contains -- $h $others; or ssh -O check ${user}@$h 2>/dev/null; or ssh ${user}@$h true; or return; end
      set -l j 0
      for h in $others
        set j (math $j + 1)
        set -l pw ""
        set -l s $sst[$j]
        if test "$s" = "" -o "$s" = 255
          # one round trip: opens the master and checks sudo; 255 = ssh failed. Remote args go as one string: ssh joins
          # argv with spaces, so a bare "" arg (-p "") would vanish and sudo would take the next flag as its prompt
          ssh -o ConnectTimeout=5 ${user}@$h 'sudo -n true 2>/dev/null'
          set s $status
        end
        switch $s
          case 0
          case 255; set -a offline $h; continue
          case '*'
            stty -echo </dev/tty # fish read draws its own echo (● with -s), so read via head with tty echo off
            printf "[sudo: authenticate] Password for ${user}@$h: " >/dev/tty; set pw (head -n1 </dev/tty)
            set -l st $status; stty echo </dev/tty; echo
            test $st -eq 0; or return
            printf '%s\n' $pw | ssh ${user}@$h "sudo -S -p ''' -v"; or return
        end
        set -a pws "$pw"
        set -a online $h
      end
      set others $online
      set hosts (for h in $hosts; contains -- $h $offline; or echo $h; end)
      set -l off; set -q offline[1]; and set off (string join ", " -- $offline)" "(set -q offline[2]; and echo are; or echo is)" offline"
      if not set -q hosts[1]; echo $off >&2; return 1; end
      set -l self (contains -i -- ${host} $hosts) # index of this host, if deployed
      # per host: -s/-r for all, else its borealis.deploy default (boot when unset)
      set -l acts; set -l rbs
      for h in $hosts
        set -l d (string replace -f -- "$h=" "" ${lib.concatStringsSep " " (lib.mapAttrsToList (h: a: "${h}=${a}") deploy)}); set -q d[1]; or set d boot
        if set -q _flag_s; or set -q _flag_r
          set d boot; set -q _flag_s; and set d switch; set -q _flag_r; and set -a d reboot
        end
        set -q _flag_n; and set d (string match -v -- reboot $d) # -n: switch or boot, the reboot left to the caller
        set -l act boot; contains switch $d; and set act switch; set -a acts $act
        if contains reboot $d; set -a rbs " && systemd-run --on-active=1 --quiet /run/current-system/sw/bin/systemctl reboot"; else; set -a rbs ""; end
      end
      set -l reader cat # this host: its root shell, asked last so sudo's timestamp can't lapse during the targets' prompts
      if set -q self[1]
        sudo -v; or return
        set -l act $acts[$self]; set -l rb $rbs[$self]
        set reader sudo sh -c "read -r sys && { [ \"\$sys\" = same ] || { ${activate "\\\"\\$sys\\\""}; }; }"
      end
      set -l fail (mktemp -d)
      begin
        # one build-host call: -u first git pulls its checkout (as gl: a merge pull, fine with local edits) and updates its
        # flake.lock; then one nix build of every host's system (one eval, nixpkgs shared; a clean tree's flake eval cache
        # skips it), $tmp* rooting it (no gc race) until each host's root is repointed; prints the systems in host order
        set -l tmp ${roots}/.new-${host}-$fish_pid
        set -l run "echo Deploying... >&2 && o=\$(nix build --print-out-paths --out-link $tmp "(string join ' ' -- ${flake}#nixosConfigurations.$hosts.config.system.build.toplevel)") && set -- \$o"
        if set -q _flag_u; echo "Pulling..." >&2; set run "git -C ${flake} pull -q && nix flake update --flake ${flake} && $run"; end
        set -l i 0
        for h in $hosts; set i (math $i + 1); set run "$run && ln -sfn \''${$i} ${roots}/$h"; end
        set -l syss (${bh}sh -c ${rq}"$run; s=\$?; rm -f $tmp $tmp-*; [ \$s = 0 ] && echo \"\$o\"; exit \$s"${rq})
        if test (count $syss) != (count $hosts) # eval or build failed: nothing deploys
          for h in $hosts; true >$fail/$h; end
        else
          set -l pids # this deploy's jobs: a bare wait would also wait on the shell's other background jobs
          set -l i 0
          set -l cps # each target's system profile and running system, all in parallel over the open masters
          for h in $others; ssh -o BatchMode=yes ${user}@$h "readlink -f /nix/var/nix/profiles/system /run/current-system" </dev/null >$fail/.cur-$h 2>/dev/null &; set -a cps $last_pid; end
          set -q cps[1]; and wait $cps
          for h in $hosts
            set i (math $i + 1)
            # already its system (profile, and running too unless a boot deploy without reboot): no copy, activation or reboot
            set -l cur; if test $h = ${host}; set cur (readlink -f /nix/var/nix/profiles/system /run/current-system); else; set cur (cat $fail/.cur-$h 2>/dev/null); end
            if test "$cur[1]" = $syss[$i]; and begin; test "$cur[2]" = $syss[$i]; or test $acts[$i] = boot -a -z "$rbs[$i]"; end
              true >$fail/.same-$h; echo "$h: unchanged, skipped" >&2; continue
            end
            if test $h = ${host}
    '' + lib.optionalString remote ''
              ${job} nix-store -r --no-gc-warning $syss[$i] >/dev/null &; set -a pids $last_pid # daemon substitution: CDN, then borealis.buildHostCaches in order
    '' + ''
            else if test $h != "${toString buildHost}"
              ${job} ${copy} $syss[$i] >&2 &; set -a pids $last_pid
            end
          end
          set -q pids[1]; and wait $pids
          ${bh}sudo -n /etc/deploy-gc </dev/null >&2 & # the build host's gc, beside the activations
          set pids $last_pid
          set -l j 0
          set i 0
          for h in $hosts
            set i (math $i + 1)
            test $h = ${host}; and continue
            set j (math $j + 1)
            test -e $fail/$h; and continue
            test -e $fail/.same-$h; and continue
            set -l act $acts[$i]; set -l rb $rbs[$i]
            printf '%s\n' $pws[$j] | ${job} ssh ${user}@$h "sudo -S -p ''' sh -c '${activate "$syss[$i]"}'" >&2 &; set -a pids $last_pid
          end
          wait $pids
          if set -q self[1]; and not test -e $fail/${host}; test -e $fail/.same-${host}; and echo same; or echo $syss[$self]; end
        end
      end | $reader
      set -l st $pipestatus
      set -q self[1]; and test $st[2] -ne 0; and true >$fail/${host}
      set -l bad $fail/*
      set -q off[1]; and echo $off >&2
      rm -r $fail
      if set -q bad[1]
        echo "Deployment of "(path basename -- $bad | string join ", ")" failed" >&2
        return 1
      end
      echo "Deploy finished" >&2
    '';
  };
  # fetch: system info on every non-tmux shell start, ssh included; sshd's "Last login" line is noise, off
  # its one external command, GNU stat by store path: ~0.5ms less per shell than base.nix's uutils multicall on PATH
  environment.etc."fish/functions/fetch.fish".text = "function fetch\n${builtins.replaceStrings [ "stat -f " ] [ "${pkgs.coreutils}/bin/stat -f " ]
    (builtins.readFile ../scripts/fetch.fish)}\nend\n";
  services.openssh.settings.PrintLastLog = false;
  programs.fish.interactiveShellInit = lib.mkMerge [ (lib.mkAfter "set -q TMUX; or fetch") (lib.mkBefore ''
    set fish_greeting
    set fish_color_command cyan
    set fish_color_quote green
    set fish_color_redirection cyan
    set fish_color_end normal
    set fish_color_error red
    set fish_color_param normal
    set fish_color_comment brblack
    set fish_color_match cyan
    set fish_color_search_match cyan
    set fish_color_operator cyan
    set fish_color_escape yellow
    set fish_color_cwd cyan
    set fish_color_autosuggestion brblack
    set fish_color_user normal
    set fish_color_host cyan
    set fish_color_cancel magenta
    set fish_pager_color_prefix yellow
    set fish_pager_color_completion normal
    set fish_pager_color_description blue
    set fish_pager_color_progress brred
    set fish_pager_color_secondary normal
  '') ];
}
