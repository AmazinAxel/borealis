{ config, lib, pkgs, ... }: let
  nord = import ../nord.nix;
  inherit (config.borealis) buildHost user flake deploy;
  host = config.networking.hostName;
  remote = buildHost != null && buildHost != host;
  nixpkgsRev = config.system.nixos.revision; # nsp fallback: null = no fallback
  ssh = "${user}@${buildHost}";
  roots = "/nix/var/nix/gcroots/hosts"; # on the build host (base.nix): one root per host, repointed each deploy
  bh = lib.optionalString remote "ssh ${ssh} "; # prefix: run on the build host
  rq = lib.optionalString remote "\\'"; # fish \': a literal ', quoting a build-host arg for the sh that ssh runs it in
  job = "sh -c '\"$@\" || : > \"$0\"' $fail/$h"; # nde: one parallel step; a failure leaves $fail/<host>
  # its own master, and never in the agent (alecpc-style hosts set AddKeysToAgent, and ssh offers an agent's key before a
  # locked file): hosts may allow id_deploy only `nix-store --serve`, which a later plain ssh must not land on
  # both without -s: nde adds it (the target fetches what it can from its own caches, the build host sends the rest)
  copy = if remote then "ssh ${ssh} env \"NIX_SSHOPTS='-i /home/${user}/.ssh/id_deploy -o IdentitiesOnly=yes -o AddKeysToAgent=no -o ControlPath=/run/user/%i/ssh-deploy-%C'\" nix copy --to \"ssh://${user}@$h?compress=true\""
    else "nix copy --to \"ssh://${user}@$h?compress=true\""; # same master as the activation ssh (ssh_config below)
  # LAN first: with a direct mesh link to the build host (apps/mesh.nix routes it in table 77 only while one is up, off the
  # home LAN rarely) nix asks its cache before the CDN, so what it already downloaded isn't downloaded again. Any other time: CDN first
  nearCache = "http://${buildHost}:5000?priority=30"; # cache.nixos.org is 40
  nearArgs = pkgs.writeShellScript "near-cache-args" ''
    read -r ip _ < <(${pkgs.getent}/bin/getent ahostsv4 ${buildHost})
    [[ $ip && $(${pkgs.iproute2}/bin/ip route show table 77 "$ip" 2>/dev/null) ]] && printf '%s\n' --option extra-substituters '${nearCache}'
    exit 0
  '';
  localInputs = toString (lib.mapAttrsToList (n: d: "${n}=${d}") config.borealis.localInputs); # nde -l
  ownCheckout = config.borealis.localInputs.borealis or ""; # nde -U
  wan = lib.attrNames (lib.filterAttrs (_: p: !p.lan) (config.borealis.mesh.peers or { })); # never on the LAN (a VPS), even with a direct link
  # nde, as root: set the profile, switch in a transient unit (survives a dropped ssh), gc. Low weights so a busy host's players don't lag.
  # ${pending} exists until all of it worked: a failed or cut-off activation is redone by the next nde, not "unchanged"
  pending = "/nix/var/nix/nde-pending";
  activate = sys: "touch ${pending} && nix-env -p /nix/var/nix/profiles/system --set ${sys} && systemd-run --collect --pipe --quiet --service-type=exec --unit=nixos-switch -p CPUWeight=20 -p IOWeight=20 -E LOCALE_ARCHIVE -E NIXOS_INSTALL_BOOTLOADER ${sys}/bin/switch-to-configuration $act && rm ${pending} && /etc/deploy-gc$rb";
in {
  # environment.shellAliases as autoloaded functions instead of an alias call per shell start (~4ms)
  imports = [ ({ config, lib, ... }: let
    aliases = removeAttrs (lib.filterAttrs (_: v: v != null) config.environment.shellAliases) (lib.attrNames config.programs.fish.shellFunctions);
  in {
    programs.fish.shellAliases = lib.mapAttrs (_: _: lib.mkOverride 999 null) aliases;
    environment.etc = lib.mapAttrs' (n: v: lib.nameValuePair "fish/functions/${n}.fish" { text = "alias ${n} ${lib.escapeShellArg v}\n"; }) aliases;
  }) ];

  nix.settings.trusted-substituters = lib.mkIf remote [ nearCache ]; # nsp and nde pass it as the user

  # one ssh master per host for 30m (a handshake + login is ~1s); keepalives drop a dead master within 15s
  programs.ssh.extraConfig = lib.mkBefore ''
    Match localuser ${user}
      ControlMaster auto
      ControlPath /run/user/%i/ssh-%C
      ControlPersist 30m
    Match all
      ServerAliveInterval 5
      ServerAliveCountMax 3
      # known_hosts is a bind mount or symlink (tmpfs-root.nix): ssh learning a host's other keys renames a new file over it,
      # which fails with two errors per connection, or swaps the symlink for a tmpfs file lost at reboot
      UpdateHostKeys no
  '';
  # after a suspend every master's tcp is dead: drop them now, not 15s into the next ssh
  powerManagement.resumeCommands = "${pkgs.procps}/bin/pkill -u ${user} -f '^ssh: /run/user/[0-9]+/ssh-.*\\[mux\\]$' || true";

  environment.systemPackages = [ (pkgs.writeShellApplication {
    # nsp a b [-c cmd args] -> nix shell nixpkgs#a nixpkgs#b [-c cmd args]; remote: built on the build host
    name = "nsp";
    checkPhase = ''${pkgs.stdenv.shellDryRun} "$target"''; # bash -n, not shellcheck: haskell's closure out of every host's eval
    runtimeInputs = lib.optional remote pkgs.openssh;
    text = ''
      refs=()
      while (( $# )); do
        case $1 in
          -c) shift; break ;;
          # ssh joins the names into one line for the build host's shell
          *[!A-Za-z0-9._+-]*) echo "nsp: bad package name: $1" >&2; exit 2 ;;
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
        for p in "''${paths[@]}"; do [[ $p == /nix/store/* ]] || { echo "nsp: bad build host output: $p" >&2; exit 1; }; done
        mapfile -t near < <(${nearArgs})
        nix-store -r --no-gc-warning "''${near[@]}" "''${paths[@]}" >/dev/null # the daemon substitutes: the build host on the LAN, else CDN for public paths, then each build host cache path (direct, relay)
        # what runs here comes from cache.nixos.org, not from the build host's word; its own builds (unfree, changed) ask first
        if ! nix store verify --no-contents --recursive --sigs-needed 1 --option trusted-public-keys ${lib.findFirst (lib.hasPrefix "cache.nixos.org-1:") "" config.nix.settings.trusted-public-keys} "''${paths[@]}" 2>/dev/null; then
          echo "nsp: built on ${buildHost}, not signed by cache.nixos.org: ''${refs[*]}" >&2
          [[ -t 0 ]] && read -rp "run it anyway? [y/N] " ok && [[ $ok == [yY] ]] || exit 1
        fi
        exec nix shell "''${paths[@]}" "''${run[@]}"
      fi
      # build host out of reach (away): evaluate here, at this system's own nixpkgs
      # (no registry entry here, so by revision: the source is fetched once, then nix's cache has it)
      echo "nsp: build host unreachable, evaluating here" >&2
      ${if nixpkgsRev == null then ''echo "nsp: no nixos revision to evaluate at" >&2; exit 1'' else ''exec nix shell "''${refs[@]/#nixpkgs#/github:NixOS/nixpkgs/${nixpkgsRev}#}" "''${run[@]}"''}
    '' else ''
      exec nix shell "''${refs[@]}" "''${run[@]}"
    '');
  })
  # completions loaded on first tab, not at every shell start
  (pkgs.runCommandLocal "fish-completions" { } ''
    mkdir -p $out/share/fish/vendor_completions.d; cd $_
    echo 'complete -c cdp -f -a "(__proj_dirs)"' > cdp.fish
    printf '%s\n' 'complete -c nde -f -a "(__fish_print_hostnames)"' 'complete -c nde -s s -d "switch live"' \
      'complete -c nde -s a -d "all hosts"' 'complete -c nde -s b -d "boot entry, no switch"' 'complete -c nde -s r -d "reboot after"' 'complete -c nde -s n -d "no reboot"' 'complete -c nde -s u -d "pull, update flake.lock first"' 'complete -c nde -s U -d "the same, and nixpkgs, kernel, browser... through borealis"' 'complete -c nde -s l -d "try local borealis, flurry"' > nde.fish
  '') ];

  # nord powerline prompt for every fish host, HM or not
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
    nb = "nix build";
    nd = "nix develop";
    nfc = "nix flake check";
  } // {
    # gh's token for this one command (GitHub API: 60 requests/h without, 5000 with); no gh or no login: without
    nfu = {
      body = ''
        command -q gh; and set -l t (gh auth token 2>/dev/null)
        set -q t[1]; and set -lx NIX_CONFIG "access-tokens = github.com=$t"
        nix flake update $argv
      '';
      modifiers.wraps = "nix flake update";
    };
  } // lib.mapAttrs (_: body: { inherit body; }) {
    cdp = "cd ~/Projects/\"$argv[1]\"";
    __cdp_arg = "if set -q argv[1]; cdp $argv[1]; end";
    __proj_dirs = "set -l d ~/Projects/(commandline -ct)*/; set -q d[1]; and string replace -- ~/Projects/ '' $d"; # one call, not one per dir; no match: no stdin read
    # nde [-a] [-s] [-b] [-r] [-u] [-U] [-l] [-n] [host...]: deploy hosts in parallel (default: this one; -a: every borealis.deploy host).
    # Each gets its borealis.deploy action (boot when unset); -s switch, -b boot entry where it would switch, -r reboot after, -n never reboot, -u pull and update first.
    # -U: -u, but first the same for the borealis checkout next to it: nixpkgs, home-manager, the kernel and the browser are
    # pinned in borealis' flake.lock, which -u alone doesn't move. It has to be on main with nothing of its own to push.
    # -l: build borealis.localInputs' checkouts on the build host (uncommitted changes too) instead of what flake.lock pins; the next
    # nde without it goes back to the pins.
    # 1. every prompt up front (ssh masters, sudo passwords fed over stdin later)
    # 2. one nix build of all hosts, on the build host when remote, rooted at ${roots}/<host>
    # 3. all copies in parallel, finished before any activation
    # 4. activations in parallel in transient units, this host last. Its root shell starts before the build: a re-auth
    #    after a long build would stop at pam_fprintd
    nde = ''
      argparse -x l,u -x l,U a s b r u U l n -- $argv; or return 1
      set -q _flag_U; and set _flag_u -u
      for h in $argv; string match -qr -- '^[A-Za-z0-9._-]+$' $h; or begin; echo "nde: bad host: $h" >&2; return 1; end; end
      set -l hosts $argv; set -q _flag_a; and set -a hosts ${toString (lib.attrNames deploy)}
      set hosts (path sort -u -- $hosts); set -q hosts[1]; or set hosts ${host}
      set -l others (string match -v -- ${host} $hosts)
      set -l pws
      set -l online # targets that answered; the rest are skipped and named at the end
      set -l offline
      # key passphrase first, only when a master is cold and the agent empty
      set -l cold
      set -l bhs${lib.optionalString remote " ${buildHost}"} # remote build host: its master opened up front too
      for h in $others $bhs; ssh -O check ${user}@$h 2>/dev/null; or set -a cold $h; end
      if set -q cold[1]
        ssh-add -l >/dev/null 2>&1
        if test $status -eq 1; ssh-add -q; or return; end
      end
      # two or more ssh: all at once, each opening its master and checking sudo; one needing a prompt retries below
      set -l sst
      if set -q others[2]; or set -q cold[2]
        set -l extra; for h in $bhs; contains -- $h $cold; and not contains -- $h $others; and set extra $h; end
        set sst (sh -c 'n=$1; shift; i=0; e=$(mktemp -d)
          for d; do i=$((i+1)); c=true; [ $i -le $n ] && c="sudo -n true 2>/dev/null"
            ssh -n -o BatchMode=yes -o ConnectTimeout=5 "$d" "$c" 2>"$e/$i" & eval "p$i=\$!"; done
          i=0; for d; do i=$((i+1)); eval "wait \$p$i"; s=$?; [ $s = 255 ] && grep -qE "connect to host|Could not resolve" "$e/$i" && s=254; [ $i -gt $n ] || echo $s; done; rm -r "$e"' sh (count $others) ${user}@$others ${user}@$extra)
      end
      # a live master (just opened above, or kept from earlier) needs no round trip
      for h in $bhs; contains -- $h $others; or ssh -O check ${user}@$h 2>/dev/null; or ssh ${user}@$h true; or return; end
      set -l j 0
      for h in $others
        set j (math $j + 1)
        set -l pw ""
        set -l s $sst[$j]
        if test "$s" = "" -o "$s" = 255
          # opens the master and checks sudo; 255 = ssh failed
          ssh -o ConnectTimeout=5 ${user}@$h 'sudo -n true 2>/dev/null'
          set s $status
        end
        switch $s
          case 0
          case 254; set -a offline $h; continue # unreachable in the parallel probe: no serial retry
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
        set -q _flag_b; and set d (string match -v -- switch $d) # -b: live at the next boot; reboot hosts still reboot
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
        # one build-host call: -u pull and update, then one build of every system, rooted until each host's root is repointed; the build holds an idle inhibitor so idle suspend never cuts it (a host without polkit refuses one: built without)
        set -l tmp ${roots}/.new-${host}-$fish_pid
        set -l v "v=" # extra nix arguments, set on the build host: -l finds its checkouts there
        if set -q _flag_l; set v "v=--no-write-lock-file; for p in ${localInputs}; do d=\''${p#*=}; if [ -e \$d/flake.nix ]; then v=\"\$v --override-input \''${p%%=*} git+file://\$d\"; echo \"\''${p%%=*}: \$d \$(git -C \$d status -sb | head -n 1) \$(git -C \$d diff --quiet HEAD || echo + uncommitted changes)\"; else echo \"\''${p%%=*}: no checkout at \$d, using the pin\"; fi; done >&2"; end
        set -l run "$v && echo Deploying... >&2 && o=\$(\$i nix build \$v --print-out-paths --out-link $tmp "(string join ' ' -- ${flake}#nixosConfigurations.$hosts.config.system.build.toplevel)") && set -- \$o"
        set -l upd "{ t=\$(gh auth token 2>/dev/null) || t=; } && NIX_CONFIG=\"\''${t:+access-tokens = github.com=\$t}\" nix flake update"
        if set -q _flag_u; echo "Pulling..." >&2; set run "git -C ${flake} pull -q --ff-only && $upd --flake ${flake} && $run"; end
        if set -q _flag_U; set run "{ cd ${ownCheckout} && [ \$(git branch --show-current) = main ] && git pull -q --ff-only && [ \$(git rev-list --count @{u}..) = 0 ] && git diff --quiet HEAD -- flake.lock && $upd && { git diff --quiet HEAD -- flake.lock || { git commit -qm \"chore: flake lock update\" -- flake.lock && GIT_TERMINAL_PROMPT=0 git push -q; }; } || { echo \"nde: nothing deployed: ${ownCheckout} must be on main, up to date, with nothing unpushed and its flake.lock unchanged\" >&2; false; }; } && $run"; end
        set -l i 0
        for h in $hosts; set i (math $i + 1); set run "$run && ln -sfn \''${$i} ${roots}/$h"; end
        # built: commit and push the new flake.lock (only that file, and no push along with other unpushed commits). Left
        # uncommitted it would block the next pull once main has another. Never fails the deploy
        if set -q _flag_u; set run "$run && { cd ${flake} && { git diff --quiet HEAD -- flake.lock || { git commit -qm \"chore: flake lock update\" -- flake.lock && [ \$(git rev-list --count @{u}..) = 1 ] && GIT_TERMINAL_PROMPT=0 git push -q; }; } || echo nde: flake.lock not pushed, see git status in ${flake}; } >&2"; end
        set -l syss (${bh}sh -c ${rq}"i=\"systemd-inhibit --what=idle --who=nde --why=building\"; \$i true 2>/dev/null || i=; $run; s=\$?; rm -f $tmp $tmp-*; [ \$s = 0 ] && echo \"\$o\"; exit \$s"${rq})
        for s in $syss; string match -qr -- '^/nix/store/[0-9a-z]{32}-[A-Za-z0-9._+?=-]+$' $s; or begin; echo "nde: bad store path from build host" >&2; set syss; break; end; end
        if test (count $syss) != (count $hosts) # eval or build failed: nothing deploys
          for h in $hosts; true >$fail/$h; end
        else
          set -l pids # this deploy's jobs: a bare wait would also wait on the shell's other background jobs
          set -l i 0
          set -l cps # each target's system profile and running system, all in parallel over the open masters
          for h in $others; ssh -o BatchMode=yes ${user}@$h "readlink -f /nix/var/nix/profiles/system /run/current-system; readlink -e ${pending}" </dev/null >$fail/.cur-$h 2>/dev/null &; set -a cps $last_pid; end
          set -q cps[1]; and wait $cps
          set -l direct (${bh}ip route show table 77 </dev/null 2>/dev/null | string match -r '^\S+') # hosts the build host reaches directly (nearCache)
          for h in $hosts
            set i (math $i + 1)
            # already its system (profile, and running too unless a boot deploy without reboot; no activation pending): no copy, activation or reboot
            set -l cur; if test $h = ${host}; set cur (readlink -f /nix/var/nix/profiles/system /run/current-system; readlink -e ${pending}); else; set cur (cat $fail/.cur-$h 2>/dev/null); end
            if test "$cur[1]" = $syss[$i]; and not set -q cur[3]; and begin; test "$cur[2]" = $syss[$i]; or test $acts[$i] = boot -a -z "$rbs[$i]"; end
              true >$fail/.same-$h; echo "$h: unchanged, skipped" >&2; continue
            end
            if test $h = ${host}
    '' + lib.optionalString remote ''
              ${job} nix-store -r --no-gc-warning (${nearArgs}) $syss[$i] >/dev/null &; set -a pids $last_pid # daemon substitution: the build host on the LAN, else CDN, then borealis.buildHostCaches in order
    '' + ''
            else if test $h != "${toString buildHost}"
              # on the LAN the build host sends everything; if that fails (a path signed by a retired key, which the CDN may have) or away: -s
              set -l near; set -l ip (getent ahostsv4 $h | string match -r '^\S+')
              contains -- "$ip[1]" $direct; and not contains -- $h ${toString wan}; and set near '"$@" || '
              sh -c "$near"'"$@" -s || : > "$0"' $fail/$h ${copy} $syss[$i] >&2 &; set -a pids $last_pid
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
  # fetch on every shell start; in tmux only in a new session's first pane (pane_pid: not in shells nested in it). GNU stat by store path: ~0.5ms faster than the uutils multicall on PATH
  environment.etc."fish/functions/fetch.fish".text = "function fetch\n${builtins.replaceStrings [ "stat -f " ] [ "${pkgs.coreutils}/bin/stat -f " ]
    (builtins.readFile ../scripts/fetch.fish)}\nend\n";
  services.openssh.settings.PrintLastLog = false;
  programs.fish.interactiveShellInit = lib.mkMerge [ (lib.mkAfter ''
    if not set -q TMUX; or test "$(tmux display -p -t "$TMUX_PANE" '#{session_windows} #{window_panes} #{pane_pid}' 2>/dev/null)" = "1 1 $fish_pid"; fetch; end
  '') (lib.mkBefore ''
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
