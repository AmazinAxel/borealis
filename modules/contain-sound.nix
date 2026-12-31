# The sound server for apps in contain.nix (all but those with `sound = "full"`): a pipewire-pulse of its own, which refuses every
# recording stream, so no microphone and no other app's sound through a sink's monitor. The ordinary one can't tell them
# apart: its rules match what a client says about itself. Started with the first such app
{ config, lib, pkgs, ... }: let
  conf = pkgs.writeText "contain-sound.conf" ''
    context.spa-libs = { audio.convert.* = audioconvert/libspa-audioconvert support.* = support/libspa-support }
    context.modules = [
      { name = libpipewire-module-rt args = { nice.level = -11 rtportal.enabled = false } flags = [ ifexists nofail ] }
      { name = libpipewire-module-protocol-native }
      { name = libpipewire-module-client-node }
      { name = libpipewire-module-adapter }
      { name = libpipewire-module-metadata }
      { name = libpipewire-module-protocol-pulse }
    ]
    pulse.properties = { server.address = [ "unix:native" ] pulse.allow-module-loading = false }
    # set or not set: one of the two is true of every client, whatever properties it sends (an empty match matches none)
    pulse.rules = [ { matches = [ { pulse.server.type = null } { pulse.server.type = "!null" } ] actions = { quirks = [ block-record-stream ] } } ]
  '';
in lib.mkIf config.services.pipewire.pulse.enable {
  systemd.user.sockets.contain-sound = {
    wantedBy = [ "sockets.target" ];
    unitConfig.ConditionUser = "!root";
    socketConfig = { ListenStream = "%t/contain-sound/native"; DirectoryMode = "0700"; SocketMode = "0600"; Priority = 6; };
  };
  systemd.user.services.contain-sound = {
    description = "PulseAudio server for sandboxed apps: playing only";
    requires = [ "contain-sound.socket" ];
    bindsTo = [ "pipewire.service" ];
    wants = [ "wireplumber.service" ];
    after = [ "pipewire.service" "wireplumber.service" ];
    unitConfig.ConditionUser = "!root";
    environment.PULSE_RUNTIME_PATH = "%t/contain-sound"; # where it looks for its socket, not the ordinary server's folder
    serviceConfig = {
      ExecStart = "${config.services.pipewire.package}/bin/pipewire -c ${conf}";
      Restart = "on-failure"; Slice = "session.slice";
      LockPersonality = true; MemoryDenyWriteExecute = true; NoNewPrivileges = true; RestrictNamespaces = true;
      SystemCallArchitectures = "native"; SystemCallFilter = "@system-service";
    };
  };
}
