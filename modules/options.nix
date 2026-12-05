{ lib, config, ... }: {
  options.borealis = {
    user = lib.mkOption { type = lib.types.str; };
    flake = lib.mkOption { # ns target
      type = lib.types.str;
      default = "/home/${config.borealis.user}/Projects/flake";
    };
    tailnet = lib.mkOption { # private overlay interfaces (tailscale, wireguard mesh): ssh and tailnet-only services open here
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    buildHost = lib.mkOption { # ns, nde, nsp build here over ssh instead of locally
      type = lib.types.nullOr lib.types.str;
      default = null;
    };
  };
  config = lib.mkIf (config.borealis.buildHost != null) (lib.mkMerge [
    # build host serves its store over http (zstd, parallel) for ns/nsp; paths carry the daemon's signatures
    (lib.mkIf (config.borealis.buildHost == config.networking.hostName) {
      services.harmonia.cache.enable = true; # [::]:5000
      # rooted host builds (gcroots/hosts) also keep their build-time deps already here (toolchains, vendored crates,
      # sources): a changed local package rebuilds without refetching them; dropped once no root needs them
      nix.settings.keep-outputs = true;
      networking.firewall.interfaces = lib.genAttrs config.borealis.tailnet (_: { allowedTCPPorts = [ 5000 ]; });
    })
    (lib.mkIf (config.borealis.buildHost != config.networking.hostName) {
      nix.settings = {
        extra-substituters = [ "http://${config.borealis.buildHost}:5000" ]; # harmonia, priority 50: after cache.nixos.org (40), so CDN for public paths, build host only for its own builds
        connect-timeout = 5; # build host asleep/away: give up fast instead of curl's 300s
      };
      # ns, nde and nsp evaluate on the build host: no nixpkgs source (~210M), registry entry or nixos-rebuild here
      system.disableInstallerTools = true;
      nixpkgs.flake.setFlakeRegistry = false;
    })
  ]);
}
