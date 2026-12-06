{ config, pkgs, ... }: {
  # only non-defaults; battery stats are on by default
  home-manager.users.${config.borealis.user}.programs.btop = {
    enable = true;
    package = pkgs.btop.overrideAttrs (old: {
      # on every resize, start from the configured boxes and hide net, mem, then cpu
      # until the rest fits; they come back once there's room (proc alone needs 40x12)
      fitBoxes = ''
        static string full_boxes, fitted_boxes;
        if (boxes != fitted_boxes) full_boxes = boxes; // first run or toggled with 1-4
        boxes = full_boxes;
        for (const string drop : {"net", "mem", "cpu"}) {
          const auto need = Term::get_min_size(boxes);
          if (Term::width >= need.at(0) and Term::height >= need.at(1)) break;
          string next;
          for (const auto& b : ssplit(boxes)) if (b != drop) next += (next.empty() ? "" : " ") + b;
          if (next.empty()) break;
          boxes = next;
        }
        fitted_boxes = boxes;
        if (boxes != Config::getS("shown_boxes") and Config::set_boxes(boxes)) Config::set("shown_boxes", boxes);
        auto min_size = Term::get_min_size(boxes);
      '';
      # sed brackets are bytewise in the build's C locale, so multibyte glyphs use \| alternation
      postPatch = (old.postPatch or "") + ''
        sed -i \
          -e '/Symbols::title_\(left\|right\)\(_down\)\?\s*=/s/"\(┐\|┌\|┘\|└\)"/" "/' \
          -e '/Symbols::left\s*=/s/"←"/"<"/; /Symbols::right\s*=/s/"→"/">"/' \
          -e 's/▲/↑/g; s/▼/↓/g' \
          -e 's/if (mem_size == 1) mem_meter += 6;/if (mem_size == 1) mem_meter = max(0, mem_width - 13);/' \
          -e 's/rjust(humanized, (mem_size > 1 ? 9 : 7))/rjust(humanized, 9)/' \
          -e 's/int min_width = 36, min_height = 10;/int min_width = 30, min_height = 10;/' \
          -e 's/int min_width = 44, min_height = 16;/int min_width = 40, min_height = 12;/' \
          -e 's/if (cy < b_height - 1 and cc <= b_columns) {/if (false) {/; s/b_columns) + 4/b_columns) + 3/; s/int max_row = b_height - 3;/int max_row = b_height - 2;/' \
          -e "/+ 'm' + Theme::c(\"title\") + \"enu\"/d; /mouse_mappings\[\"m\"\]/d" \
          -e "/+ 'p' + Theme::c(\"title\") + \"reset \"/,/title_right;/d; /mouse_mappings\[\"p\"\]/d" \
          src/btop_draw.cpp
        sed -i \
          -e 's/is_in(key, "escape", "m")/false/; s/is_in(key, "f2", "o")/false/' \
          src/btop_input.cpp
        substituteInPlace src/btop.cpp \
          --replace-fail 'auto min_size = Term::get_min_size(boxes);' "$fitBoxes"
      '';
    });
    settings = {
      color_theme = "nord";
      theme_background = false;
      vim_keys = true;
      rounded_corners = false;
      save_config_on_exit = false; # read-only HM symlink
      log_level = "ERROR";

      update_ms = 1000;
      clock_format = ""; # no clock
      background_update = false; # don't redraw behind menus
      show_gpu_info = "Off"; # skip nvml/rocm probing at startup

      proc_cpu_graphs = false;
      proc_filter_kernel = true;
      mem_graphs = false; # bars only
      swap_disk = false; # swap shown once, in mem
      base_10_sizes = true; # GB like disk labels and ISPs, not GiB
      swap_upload_download = true; # upload on top
      temp_scale = "fahrenheit";
      show_coretemp = false; # package temp is enough
      disable_presets = "All"; # p key off; button removed by the patch
    };
  };
}
