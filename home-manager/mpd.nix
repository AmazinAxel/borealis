{ config, lib, ... }: {
  services.mpd = {
    enable = true;
    network.startWhenNeeded = true; # faster login
    musicDirectory = config.xdg.userDirs.music;
    playlistDirectory = config.xdg.userDirs.music;
    extraConfig = ''
      restore_paused "yes"
      metadata_to_use	"artist,album,title,track,name,date"
      audio_output {
        type "pipewire"
        name "Main Output"
      }
    '';
  };

  # it decodes files that others chose (the NAS): no network (its sockets are systemd's), and of the home and /run/user
  # only the music, its own folder and PipeWire
  systemd.user.services.mpd = {
    Unit.After = [ "pipewire.socket" ];
    Service = {
      # no HM mkdir (both folders are persisted): with two processes in a user unit the second can't join the first's network
      # namespace, and systemd only logs that and leaves mpd on the network
      ExecStartPre = lib.mkForce [ ];
      PrivateNetwork = true; PrivateTmp = true; PrivateDevices = true; ProtectSystem = "strict"; ProtectHome = "tmpfs";
      TemporaryFileSystem = "/persist";
      BindReadOnlyPaths = [ config.services.mpd.musicDirectory "-%t/pipewire-0" ];
      BindPaths = [ config.services.mpd.dataDir "%t/systemd/notify" ];
      NoNewPrivileges = true; RestrictNamespaces = true; SystemCallArchitectures = "native"; SystemCallFilter = "@system-service";
    };
  };
}
