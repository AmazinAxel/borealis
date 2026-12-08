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
      # shrink the cpu box to the cores box so no empty rows sit around it; mem/net/proc
      # size from Cpu::height and take the freed rows (unless cpu is the only box)
      fitCpu = ''
        if (Mem::shown or Net::shown or Proc::shown) {
          height = b_height + 2;
          y = cpu_bottom ? Term::height - height + 1 : 1;
        }
        b_y = y + ceil((double)(height - 2) / 2)'';
      # uptime keeps real spaces: trans() turns them into cursor skips that let the box line show through
      # sed brackets are bytewise in the build's C locale, so multibyte glyphs use \| alternation
      # proc list: Pid, Command, User out; Threads, State, CPU time in as width allows (time 45+, state 50+, threads 55+)
      # uptime sits centered on the core box bottom border, colored like the cpu name
      # without mem graphs, the 2-col mem box shrinks to its rows (swap: 11, else 7) and net takes the rest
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
          -e '/upstr = trans(upstr);/d; s/"up" + Mv::r(1) + upstr/"up " + upstr/' \
          -e "/+ 'm' + Theme::c(\"title\") + \"enu\"/d; /mouse_mappings\[\"m\"\]/d" \
          -e "/+ 'p' + Theme::c(\"title\") + \"reset \"/,/title_right;/d; /mouse_mappings\[\"p\"\]/d" \
          -e 's/#include <utility>/&\n#include <unistd.h>/' \
          -e 's/int user_size, thread_size, prog_size, cmd_size, tree_size;/int user_size, thread_size, prog_size, cmd_size, tree_size, state_size, time_size;/' \
          -e 's/user_size = (width < 75 ? 5 : 10);/user_size = 0; time_size = (width >= 45 ? 5 : -1); state_size = (width >= 50 ? 1 : -1);/' \
          -e 's/thread_size = (width < 75 ? - 1 : 4);/thread_size = (width >= 55 ? 4 : -1);/' \
          -e 's/prog_size = (width > 70 .*/prog_size = width - thread_size - state_size - time_size - 24;/' \
          -e 's/cmd_size = (width > 55 ? .*/cmd_size = -1;/; s/cmd_size += 5;/prog_size += 5;/' \
          -e 's/tree_size = width - user_size - thread_size - 23;/tree_size = width - thread_size - state_size - time_size - 24;/' \
          -e '/+ rjust("Pid:", 8) + /d; /+ rjust(to_string(p.pid), 8) + /d' \
          -e 's/+ (cmd_size > 0 ? ljust("Command:", cmd_size) : "") + . .;/;/' \
          -e 's/out += (thread_size > 0 ? Mv::l(4) + "Threads: " : "")/out += (thread_size > 0 ? rjust("Thr", thread_size) + " " : string{})/' \
          -e 's/+ ljust("User:", user_size) + . ./+ (state_size > 0 ? "S " : "") + (time_size > 0 ? rjust("Time", 5) + " " : string{})/' \
          -e 's#+ g_color + ljust((cmp_greater(p.user.size(), user_size).*#+ (state_size > 0 ? g_color + p.state + " " : string{}) + (time_size > 0 ? g_color + rjust([\&] { static const long tck = max(1L, sysconf(_SC_CLK_TCK)); const uint64_t secs = p.cpu_t / tck; return secs < 6000 ? fmt::format("{}:{:02}", secs / 60, secs % 60) : secs < 360000 ? fmt::format("{}h", secs / 3600) : fmt::format("{}d", secs / 86400); }(), 5) + " " : string{})#' \
          -e 's#out += Mv::to(y + (single_graph or not Config::getB("cpu_invert_lower") ? 1 : height - 2), x + 2)#out += Mv::to(b_y + b_height - 1, b_x + 1) + Theme::c("div_line") + Symbols::h_line * (b_width - 2) + Mv::to(b_y + b_height - 1, b_x + (b_width - (int)ulen(upstr) - 5) / 2)#' \
          -e 's#+ Theme::c("graph_text") + "up " + upstr;#+ Symbols::title_left + Theme::c("title") + "up " + upstr + Theme::c("div_line") + Symbols::title_right;#' \
          -e 's/x = (proc_left and Proc::shown) ? Term::width - width + 1: 1;/if (const bool sw = has_swap and not swap_disk; not mem_graphs and height - (sw ? 3 : 2) <= (sw ? 12 : 8)) height = min(height, sw ? 11 : 7);\n&/' \
          src/btop_draw.cpp
        sed -i \
          -e 's/is_in(key, "escape", "m")/false/; s/is_in(key, "f2", "o")/false/' \
          src/btop_input.cpp
        substituteInPlace src/btop.cpp \
          --replace-fail 'auto min_size = Term::get_min_size(boxes);' "$fitBoxes"
        substituteInPlace src/btop_draw.cpp \
          --replace-fail 'b_y = y + ceil((double)(height - 2) / 2)' "$fitCpu"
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
      disks_filter = "exclude=/nix /nix/var/nix/builds /boot"; # fstab noise: /persist bind, ram tmpfs, esp
      base_10_sizes = true; # GB like disk labels and ISPs, not GiB
      swap_upload_download = true; # upload on top
      temp_scale = "fahrenheit";
      show_coretemp = false; # package temp is enough
      disable_presets = "All"; # p key off; button removed by the patch
    };
  };
}
