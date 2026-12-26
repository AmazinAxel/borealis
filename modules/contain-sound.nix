# The sound server apps in contain.nix get (`sound = "play"`): they play, set their own volume and see the devices, but any
# recording stream is refused: no microphone, and no other app's sound through a sink's monitor. A pipewire-pulse of its
# own, since PipeWire's rules match what a client says about itself: here one rule covers every client. Started with
# the first such app
{ config, lib, pkgs, ... }: lib.mkIf config.services.pipewire.pulse.enable (let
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
    pulse.properties = { server.address = [ "unix:contain-sound" ] pulse.allow-module-loading = false }
    pulse.rules = [ { matches = [ { } ] actions = { quirks = [ block-record-stream ] } } ]
  '';
in {
  systemd.user.sockets.contain-sound = {
    wantedBy = [ "sockets.target" ];
    socketConfig = { ListenStream = "%t/contain-sound"; SocketMode = "0600"; Priority = 6; };
  };
  systemd.user.services.contain-sound = {
    description = "PipeWire PulseAudio, playing only";
    requires = [ "contain-sound.socket" ];
    bindsTo = [ "pipewire.service" ];
    wants = [ "wireplumber.service" ];
    after = [ "pipewire.service" "wireplumber.service" ];
    serviceConfig = {
      ExecStart = "${config.services.pipewire.package}/bin/pipewire -c ${conf}";
      Restart = "on-failure"; Slice = "session.slice";
      LockPersonality = true; MemoryDenyWriteExecute = true; NoNewPrivileges = true; RestrictNamespaces = true;
      SystemCallArchitectures = "native"; SystemCallFilter = "@system-service";
    };
  };
})
