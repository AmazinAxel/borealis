{ config, lib, pkgs, ... }: let
  nord = (import ../nord.nix).hex;
  c = v: ''Some("${v}")'';
in {
<<<<<<< Updated upstream
=======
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
>>>>>>> Stashed changes
  # Rust git TUI; commits open $EDITOR (helix)
  home-manager.users.${config.borealis.user}.programs.gitui = {
    enable = true;
    theme = with nord; ''
      (
        selected_tab: ${c nord8},
        command_fg: ${c nord4},
        selection_bg: ${c nord2},
        selection_fg: ${c nord6},
        cmdbar_bg: ${c nord1},
        cmdbar_extra_lines_bg: ${c nord1},
        disabled_fg: ${c nord3},
        diff_line_add: ${c nord14},
        diff_line_delete: ${c nord11},
        diff_file_added: ${c nord14},
        diff_file_removed: ${c nord11},
        diff_file_moved: ${c nord15},
        diff_file_modified: ${c nord13},
        commit_hash: ${c nord15},
        commit_time: ${c nord9},
        commit_author: ${c nord14},
        danger_fg: ${c nord11},
        push_gauge_bg: ${c nord10},
        push_gauge_fg: ${c nord0},
        tag_fg: ${c nord13},
        branch_fg: ${c nord8},
      )
    '';
  };
}
