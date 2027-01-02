{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    rust-overlay = { # one copy for helix + lanzaboote
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
    lanzaboote = {
      url = "github:nix-community/lanzaboote";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        pre-commit.follows = ""; # for development only
        rust-overlay.follows = "rust-overlay";
      };
    };
    nix-cachyos-kernel = {
      url = "github:xddxdd/nix-cachyos-kernel/release";
      inputs = {
        flake-compat.follows = "";
        flake-parts.inputs.nixpkgs-lib.follows = "nixpkgs"; # lib from the nixpkgs we already have, not a nixpkgs.lib tarball
        # nixpkgs stays its own: the pinned overlay must match the kernels cached on lantian
      };
    };

    nixos-raspberrypi = { # pi.nix: only its firmware-partition bootloader and config.txt modules, by path (kernel stays nixpkgs, cached)
      url = "github:nvmd/nixos-raspberrypi";
      flake = false; # its own nixpkgs, vendor kernel and installer inputs are never used
    };

    # shell
    flurry = {
      url = "github:AmazinAxel/flurry";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # apps
    helix = { # helix.cachix never has our grammar override, so it builds here anyway: no second nixpkgs to fetch/eval
      url = "github:helix-editor/helix";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        rust-overlay.follows = "rust-overlay";
      };
    };
    spicetify-nix = {
      url = "github:Gerg-L/spicetify-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zen-browser = {
      url = "github:0xc000022070/zen-browser-flake";
      inputs = {
        nixpkgs.follows = "nixpkgs";
        home-manager.follows = "home-manager";
      };
    };
  };

  outputs = inputs: let
    inherit (inputs.nixpkgs) lib;
    keyed = name: imports: { key = "borealis/${name}"; inherit imports; };
    persist = keyed "impermanence" [ inputs.impermanence.nixosModules.impermanence ];
    base = { key = "borealis"; _module.args.borealis = inputs; imports = [ persist ./modules/base.nix ]; };
    hm = keyed "home-manager" [ inputs.home-manager.nixosModules.home-manager ./modules/home-manager.nix ];
    lanzaboote = keyed "lanzaboote" [ (inputs.lanzaboote + "/nix/modules/lanzaboote.nix") ({ pkgs, lib, ... }: {
      # its flake module builds lzbt from nixpkgs.legacyPackages: a second nixpkgs instance evaluated per desktop
      # (~0.65M thunks). Same nixpkgs (follows), same packages expression, the host's pkgs.
      boot.lanzaboote.package = lib.mkDefault (import (inputs.lanzaboote + "/nix/packages") {
        inherit pkgs;
        inherit (inputs) rust-overlay;
        crane = inputs.lanzaboote.inputs.crane.mkLib pkgs;
      }).lzbt;
    }) ];
    profile = imports: { imports = [ base hm ] ++ imports; };
  in {
    nixosModules = {
      default = base;
      pc = { imports = [ base lanzaboote ./modules/pc.nix ]; }; # x86 with Secure Boot, no desktop; part of desktop
      desktop = profile [ lanzaboote ./modules/desktop.nix ];
      laptop = profile [ lanzaboote ./modules/laptop.nix ];
      arm = profile [ ./modules/arm.nix ];
      pi = { imports = [ base ./modules/pi.nix (inputs.nixos-raspberrypi + "/modules/system/boot/loader/raspberrypi") (inputs.nixos-raspberrypi + "/modules/configtxt-config.nix") ]; }; # headless: no HM
      headless = keyed "headless" [ ./modules/headless.nix ]; # servers: minimal closure + hardening, included in pi
    } // lib.mapAttrs' (file: _: let app = lib.removeSuffix ".nix" file; in # opt-in apps
      # hm (keyed, so imported once) only for apps that configure through it: tmux, mesh... keep servers HM-less
      lib.nameValuePair app (keyed app (lib.optional (lib.hasInfix "home-manager.users" (builtins.readFile ./apps/${file})) hm ++ [ ./apps/${file} ]))
    ) (lib.filterAttrs (file: _: lib.hasSuffix ".nix" file) (builtins.readDir ./apps)); # skip sources next to their app (m.c)

    templates.default = {
      path = ./templates/default;
      description = "Borealis template";
    };
  };
}
