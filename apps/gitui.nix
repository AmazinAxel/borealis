{ config, ... }: let
  nord = (import ../nord.nix).hex;
  c = v: ''Some("${v}")'';
in {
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
