{ config, ... }: {
  # only non-defaults; battery stats are on by default
  home-manager.users.${config.borealis.user}.programs.btop = {
    enable = true;
    settings = {
      color_theme = "nord";
      theme_background = false;
      vim_keys = true;
      rounded_corners = false;
      save_config_on_exit = false; # read-only HM symlink
      log_level = "ERROR";

      update_ms = 1000;
      clock_format = "%H:%M"; # no per-second redraw
      show_gpu_info = "Off"; # skip nvml/rocm probing at startup

      proc_cpu_graphs = false;
      proc_filter_kernel = true;
      mem_graphs = false; # bars only
      swap_disk = false; # swap shown once, in mem
    };
  };
}
