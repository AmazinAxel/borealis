{ lib, config, ... }: {
  options.borealis = {
    user = lib.mkOption { type = lib.types.str; };
    flake = lib.mkOption { # nde target
      type = lib.types.str;
      default = "/home/${config.borealis.user}/Projects/flake";
    };
    localInputs = lib.mkOption { # nde -l: input path in `flake` = its checkout on the build host; one that isn't there keeps its pin
      type = lib.types.attrsOf (lib.types.strMatching "/[A-Za-z0-9._/+-]+"); # goes through two shells unquoted
      default = lib.genAttrs' [ "borealis" "borealis/flurry" ] (i: lib.nameValuePair i "${dirOf config.borealis.flake}/${baseNameOf i}");
    };
    meshInterfaces = lib.mkOption { # the mesh's wireguard interfaces: ssh and mesh-only services open here
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    sshKeys = lib.mkOption { # ~/.ssh keys kept across reboots (each plus its .pub); the rest of ~/.ssh is tmpfs
      type = lib.types.listOf lib.types.str;
      default = [ "id_ed25519" ];
    };
    buildHostCaches = lib.mkOption { # the build host's harmonia: nix tries them in order
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    deploy = lib.mkOption { # nde: default action per host when no -s/-r; -a deploys every host named here
      type = lib.types.attrsOf (lib.types.enum [ "boot" "switch" "reboot" ]);
      default = { };
    };
    buildHost = lib.mkOption { # nde, nsp build here over ssh instead of locally
      type = lib.types.nullOr lib.types.str;
      default = null;
    };
    appHide = lib.mkOption { # folders under Documents the contained document apps (KiCad, LibreOffice, Thunderbird) don't see
      type = lib.types.listOf lib.types.str;
      default = [ ];
    };
    appFolders = lib.mkOption { # contained apps (contain.nix): more of the home they may write, e.g. kicad = [ "Projects/board" ]
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
    };
  };
  config = lib.mkIf (config.borealis.buildHost != null) (lib.mkMerge [
    # build host serves its store over http (zstd, parallel) for nde/nsp; paths carry the daemon's signatures
    (lib.mkIf (config.borealis.buildHost == config.networking.hostName) {
      services.harmonia.cache.enable = true; # [::]:5000
      systemd.services.harmonia.serviceConfig.MemoryMax = "3G"; # its worst case (every worker compressing) must not squeeze a build
      # rooted host builds (gcroots/hosts) also keep their build-time deps already here (toolchains, vendored crates,
      # sources): a changed local package rebuilds without refetching them; dropped once no root needs them
      nix.settings.keep-outputs = true;
      networking.firewall.interfaces = lib.genAttrs config.borealis.meshInterfaces (_: { allowedTCPPorts = [ 5000 ]; });
    })
    (lib.mkIf (config.borealis.buildHost != config.networking.hostName) {
      borealis.buildHostCaches = lib.mkBefore [ "http://${config.borealis.buildHost}:5000" ];
      nix.settings = {
        extra-substituters = config.borealis.buildHostCaches; # harmonia, priority 50: after cache.nixos.org (40), so CDN for public paths, build host only for its own builds (nde and nsp on the LAN: build host first, fish.nix)
        connect-timeout = 5; # build host asleep/away: give up fast instead of curl's 300s
      };
      # nde and nsp evaluate on the build host: no nixpkgs source (~210M), registry entry or nixos-rebuild here
      system.disableInstallerTools = true;
      nixpkgs.flake.setFlakeRegistry = false;
    })
  ]);
}
