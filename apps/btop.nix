{ config, pkgs, ... }: {
  # only non-defaults; battery stats are on by default
  home-manager.users.${config.borealis.user}.programs.btop = {
    enable = true;
    package = pkgs.btop.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./btop.patch ]; # what and why: see its header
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
