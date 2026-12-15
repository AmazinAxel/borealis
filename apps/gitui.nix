{ config, lib, pkgs, ... }: let
  nord = (import ../nord.nix).hex;
  c = v: ''Some("${v}")'';
in {
  # git itself lives here, not on every host: servers can't reach private repos (a host that needs git brings its own)
  programs.git = {
    enable = true;
    package = pkgs.gitMinimal;
    config = {
      init.defaultBranch = "main";
      credential.helper = "store --file=${config.users.users.${config.borealis.user}.home}/.local/share/git/credentials";
      push.autoSetupRemote = true;
      rebase.autoStash = true; # glr, gsy, nde -u, projects-sync: a dirty tree is stashed around the rebase instead of aborting it
    };
  };
  programs.fish.shellFunctions = lib.mapAttrs (_: cmd: { body = "${cmd} $argv"; modifiers.wraps = cmd; }) {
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
  } // lib.mapAttrs (_: body: { inherit body; }) {
    gcm = ''git commit -m "$argv"'';
    gacm = ''git add -A && git commit -m "$argv"'';
    gsy = "git pull --rebase -q; or return; test (git rev-list --count '@{u}..HEAD' 2>/dev/null; or echo 1) -gt 0; and git push -q"; # sync: pull, then push only if ahead (skips a no-op push round trip)
    g = "__cdp_arg $argv[1]; or return; gitui"; # g [project]: gitui there
  };
  programs.fish.interactiveShellInit = ''complete -c g -f -a "(__proj_dirs)"'';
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
