# Getting started

Borealis is an opinionated NixOS + home-manager base. Your flake imports one of its profiles, adds a few lines of host config, and gets a full sway desktop (or a trimmed server) with impermanence, hardening and the Flurry shell.

## Create a flake

```fish
mkdir -p ~/Projects/flake; cd ~/Projects/flake
nix flake init -t github:AmazinAxel/borealis
nixos-generate-config --show-hardware-config > hardware-configuration.nix
```

The template gives you `flake.nix` and `host.nix`:

```nix
# flake.nix
modules = [
  borealis.nixosModules.laptop # or desktop
  # borealis.nixosModules.discord # apps!
  ./hardware-configuration.nix
  ./host.nix
];
```

```nix
# host.nix
{
  borealis.user = "me"; # first login password "nixos", change with passwd
  networking.hostName = "nixos";
  time.timeZone = "UTC";
  programs.git.config.user = { name = "Me"; email = "me@example.com"; };
}
```

## Set the essentials

- `borealis.user`: the one login user. Required.
- `borealis.flake`: path of your flake, used by [`nde`](/docs/borealis/deploying). Defaults to `~/Projects/flake`.
- Pick a [profile](/docs/borealis/profiles) and any [apps](/docs/borealis/apps).

## Persist your password

Desktop profiles boot with a tmpfs `/`: anything outside `/persist` is gone on reboot. After changing your password with `passwd`, make sure the hash survives, or you are back to `nixos` on the next boot.

## Rebuild

The first switch is a normal one:

```fish
sudo nixos-rebuild switch --flake .#nixos
```

After that, deploy with `nde`. See [Deploying](/docs/borealis/deploying).
