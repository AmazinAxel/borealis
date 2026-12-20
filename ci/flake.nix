# CI eval stubs (eval only, never built): the profiles and apps the template doesn't cover. A Pi mesh hub (pi =
# arm + headless) and an x86 headless server that is also the build host (mesh-enroll/mesh-psk functions), both with
# mesh preshared keys and Rosenpass on (dummy public keys in ./rosenpass-keys), so a flake.lock update that breaks
# them fails CI instead of merging.
# Local: nix eval --no-write-lock-file --override-input borealis git+file://$PWD --json "git+file://$PWD?dir=ci#drvPaths"
{
  inputs = {
    borealis.url = "github:AmazinAxel/borealis";
    nixpkgs.follows = "borealis/nixpkgs";
  };

  outputs = { nixpkgs, borealis, ... }: let
    key = c: "${builtins.substring 0 43 (builtins.hashString "sha256" c)}="; # dummy pubkeys: 44 base64-ish chars
    mesh = { name, ... }: {
      borealis = {
        user = "ci";
        flake = "/home/ci/flake";
        buildHost = "server";
        mesh = {
          hub = "hub";
          presharedKeys = 1;
          rosenpass = true;
          rosenpassKeys = ./rosenpass-keys; # phone has none: stays on the static key
          peers = {
            hub = { id = 1; pubkey = key "hub"; endpoints = { mesh = null; hub = "hub.example:51821"; exit = "hub.example:51822"; }; };
            server = { id = 2; pubkey = key "server"; openPorts = [ 443 ]; };
            desktop = { id = 3; pubkey = key "desktop"; trusted = true; };
            phone = { id = 4; pubkey = key "phone"; mobile = true; trusted = true; };
          };
        };
      };
      networking.hostName = name;
      time.timeZone = "UTC";
      services.openssh.enable = true;
      fileSystems."/persist" = { device = "/dev/disk/by-label/NIXOS_SD"; fsType = "ext4"; neededForBoot = true; };
    };
    host = name: system: modules: nixpkgs.lib.nixosSystem {
      specialArgs = { inherit name; };
      modules = [ mesh borealis.nixosModules.mesh { nixpkgs.hostPlatform = system; } ] ++ modules;
    };
  in rec {
    nixosConfigurations = {
      hub = host "hub" "aarch64-linux" [ borealis.nixosModules.pi {
        boot.loader.raspberry-pi.variant = "02";
        borealis.mesh.externalInterface = "wlan0";
      } ];
      server = host "server" "x86_64-linux" [ borealis.nixosModules.default borealis.nixosModules.headless {
        boot.loader.grub.devices = [ "/dev/vda" ];
        fileSystems."/" = { device = "/dev/vda1"; fsType = "ext4"; };
      } ];
    };
    drvPaths = builtins.mapAttrs (_: c: c.config.system.build.toplevel.drvPath) nixosConfigurations;
  };
}
