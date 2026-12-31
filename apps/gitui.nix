{ config, lib, pkgs, ... }: let
  nord = (import ../nord.nix).hex;
  c = v: ''Some("${v}")'';
  # https logins in pass (gpg-encrypted, synced with the store) instead of a plaintext file: entry git/<host>, the token
  # on its first line, "username: <name>" on another. get answers from it (pinentry if the agent is locked); store
  # saves a login only when it differs; erase does nothing (one refused push shouldn't delete a token)
  passHelper = pkgs.writeShellScript "git-credential-pass" ''
    declare -A in
    while IFS= read -r l && [[ $l ]]; do in[''${l%%=*}]=''${l#*=}; done
    h=''${in[host]:-}
    [[ ''${in[protocol]:-} == https && $h =~ ^[A-Za-z0-9][A-Za-z0-9.-]*(:[0-9]+)?$ ]] || exit 0 # a host is never a path into the store
    e=git/$h
    case $1 in
      get)
        out=$(${pkgs.pass}/bin/pass show "$e" 2>/dev/null) || exit 0
        { read -r pw; u=""; while read -r l; do [[ $l == username:* ]] && u=''${l#username:}; done; } <<<"$out"
        [[ ''${u# } ]] && printf 'username=%s\n' "''${u# }"
        printf 'password=%s\n' "$pw" ;;
      store)
        cur=$(${pkgs.pass}/bin/pass show "$e" 2>/dev/null)
        [[ ''${in[password]:-} && ''${cur%%$'\n'*} != "''${in[password]}" ]] || exit 0
        printf '%s\nusername: %s\n' "''${in[password]}" "''${in[username]:-}" | ${pkgs.pass}/bin/pass insert -m -f "$e" >/dev/null ;;
    esac
  '';
in {
  # git itself lives here, not on every host: servers can't reach private repos (a host that needs git brings its own)
  programs.git = {
    enable = true;
    package = pkgs.gitMinimal;
    config = {
      init.defaultBranch = "main";
      safe.bareRepository = "explicit"; # a bare repo nested in a checkout (its config can name programs) is ignored unless --git-dir
      core.fsmonitor = false;
      # desktops (gpg-agent, pass): pass; elsewhere (a build host, no secret store) the plaintext file, 0600
      credential.helper = if config.programs.gnupg.agent.enable then "${passHelper}"
        else "store --file=${config.users.users.${config.borealis.user}.home}/.local/share/git/credentials";
      push.autoSetupRemote = true;
      rebase.autoStash = true; # glr, gsy, nde -u, projects-sync: a dirty tree is stashed around the rebase instead of aborting it
    };
  };
  programs.fish.shellFunctions = lib.mapAttrs (_: cmd: { body = "${cmd} $argv"; modifiers.wraps = cmd; }) {
    ga = "git add -A";
    gcl = "git clone --filter=blob:none"; # full history, but old file versions only download when something reads them (needs network then)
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
  } // lib.mapAttrs (_: body: { inherit body; }) {
    gcm = ''git commit -m "$argv"'';
    gacm = ''git add -A && git commit -m "$argv"'';
    gsy = "git pull --rebase -q; or return; test (git rev-list --count '@{u}..HEAD' 2>/dev/null; or echo 1) -gt 0; and git push -q"; # sync: pull, then push only if ahead (skips a no-op push round trip)
    gacms = "gacm $argv && gsy"; # commit everything, then sync
    g = "__cdp_arg $argv[1]; or return; gitui"; # g [project]: gitui there
  };
  environment.persistence."/persist".users.${config.borealis.user}.directories = [ { directory = ".local/share/git"; mode = "0700"; } ]; # the plaintext file above; not on servers without this module
  environment.systemPackages = [ (pkgs.writeTextDir "share/fish/vendor_completions.d/g.fish" ''complete -c g -f -a "(__proj_dirs)"'') ]; # loaded on first tab, not every shell start
  # Rust git TUI; commits open $EDITOR (helix)
  home-manager.users.${config.borealis.user}.programs.gitui = {
    enable = true;
    # ANSI names on the default background (the terminal palette follows light/dark); nord hex only on its own bars
    theme = with nord; ''
      (
        selected_tab: Some("Cyan"),
        command_fg: ${c nord4},
        selection_bg: ${c nord2},
        selection_fg: ${c nord6},
        cmdbar_bg: ${c nord1},
        cmdbar_extra_lines_bg: ${c nord1},
        disabled_fg: Some("DarkGray"),
        diff_line_add: Some("Green"),
        diff_line_delete: Some("Red"),
        diff_file_added: Some("Green"),
        diff_file_removed: Some("Red"),
        diff_file_moved: Some("Magenta"),
        diff_file_modified: Some("Yellow"),
        commit_hash: Some("Magenta"),
        commit_time: Some("Cyan"),
        commit_author: Some("Green"),
        danger_fg: Some("Red"),
        push_gauge_bg: ${c nord10},
        push_gauge_fg: ${c nord0},
        tag_fg: Some("Yellow"),
        branch_fg: Some("Cyan"),
      )
    '';
  };
}
