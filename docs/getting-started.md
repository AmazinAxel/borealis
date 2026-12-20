# Getting started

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

- `borealis.user`: your login user. Required.
- `borealis.flake`: where your flake lives, used by [`nde`](/docs/borealis/deploying). Defaults to `~/Projects/flake`.
- Pick a [profile](/docs/borealis/profiles) and any [apps](/docs/borealis/apps). Every setting is listed in [Options](/docs/borealis/options).

## Persist your password

Desktop profiles wipe `/` on every boot: anything outside `/persist` is gone after a reboot. After changing your password with `passwd`, make sure the hash survives, or you are back to `nixos` on the next boot.

## Rebuild

The first switch is a normal one:

```fish
sudo nixos-rebuild switch --flake .#nixos
```

After that, deploy with `nde`. See [Deploying](/docs/borealis/deploying).

## Next

- [Keybinds](/docs/borealis/keybinds): the sway keys.
- [Shell and terminal](/docs/borealis/shell): the shell shortcuts.
- [Using Flurry](/docs/flurry/menus): the launcher, menus and lock screen.
