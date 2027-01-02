# Borealis: guide for AI agents

You are helping a user set up or customize their own NixOS flake built on Borealis. Read this file first, then fetch only the doc pages you need. Never edit Borealis itself: all changes go in the user's flake.

Docs (raw markdown, fetch one at a time): `https://raw.githubusercontent.com/AmazinAxel/polar/main/borealis/content/borealis/<path>`
Flurry (the desktop shell) docs: `https://raw.githubusercontent.com/AmazinAxel/polar/main/borealis/content/flurry/<path>`

## New setup

```fish
mkdir -p ~/Projects/flake; cd ~/Projects/flake
nix flake init -t github:AmazinAxel/borealis
nixos-generate-config --show-hardware-config > hardware-configuration.nix
git init; git add -A   # flakes only see git-tracked files
```

Then edit `host.nix`: `borealis.user` (required), `networking.hostName`, `time.timeZone`, git name/email. The `nixosConfigurations` name in `flake.nix` should match the hostname. The account starts locked: before the first deploy, the user must put the output of `mkpasswd` in `users.users.<user>.initialHashedPassword` (or set a `hashedPasswordFile`), or no password login works at all (console, greeter, sudo).

```fish
sudo nixos-rebuild switch --flake .#nixos   # first time only; afterward: nde
```

## Structure of the user's flake

- `flake.nix`: one `nixosConfigurations.<host>` per machine. `modules` = one profile + apps + `hardware-configuration.nix` + host files.
- Profiles (pick exactly one): `desktop`, `laptop`, `headless` (servers), `arm`, `pi`, `default`. Page: `docs/profiles.md`.
- Apps: add `borealis.nixosModules.<name>` to `modules`. List: `docs/apps.md`.
- Borealis options (`borealis.*`): `docs/options.md`. Mesh options: `apps/mesh.md`.
- Flurry settings: `home-manager.users.<user>.programs.flurry.settings.*`. Page: flurry `docs/building-with-flurry.md`, under Settings.
- Any other home-manager config: `home-manager.users.<user>.<option>`. Normal NixOS options work as usual.

## Rules that save time

- Every host wipes `/` on every boot; only `/persist` survives (`hardware-configuration.nix` must mount it with `neededForBoot = true`). App modules already persist their own data. To keep something else: `environment.persistence."/persist".directories = [ "/path" ];` (or `.users.<user>.directories` for home paths). The password hash is persisted automatically.
- To override a Borealis default, set the option in the user's flake; use `lib.mkForce` if it conflicts.
- New files must be `git add`ed (or `git add -N`) before building.
- Deploy with `nde` (this host), `nde host1 host2`, `nde -s` (switch now), `nde -l` (with your own checkouts of borealis and flurry next to the flake, to try a change before pushing it). Page: `docs/deploying.md`.
- Check a change without building: `nix eval .#nixosConfigurations.<host>.config.<option>`.
- One-off tools: `nsp <package...> -c <command> <args>`.
- Desktop-included apps (yazi, tmux, gitui, Helix, Zen, GNOME Text Editor) come with the profile; each has a page in `apps/<name>.md`. Keybinds: `https://raw.githubusercontent.com/AmazinAxel/polar/main/borealis/src/lib/keybinds.ts` (for people: <https://borealis.amazinaxel.com/keybinds>), shell shortcuts: `docs/shell.md`.

## Page index

Borealis: `README.md`, `docs/{profiles,options,apps,deploying,shell}.md`, `apps/{yazi,tmux,gitui,helix,zen,gnome-text-editor,desktop-apps,claude,mesh,pass-sync,wallpaper-optimize,bluetooth-audio,printing,valent,m}.md`

Flurry: `README.md`, `docs/{building-with-flurry,menus,sideview}.md` (building-with-flurry: install, commands, settings, system setup)
