# borealis map

Opinionated NixOS + home-manager base others import. Public repo: no private info, no hardcoded user/paths. Shell lives in `~/Projects/flurry`, Alec's hosts in `~/Projects/snowflake`.

## Wiring
- `flake.nix`: `nixosModules.{default,desktop,laptop,arm,pi}` profiles (desktop, laptop, arm include HM; default and pi do not; impermanence is in `base`); `base` sets `_module.args.borealis = inputs`. Upstream modules (HM, impermanence, lanzaboote) are imported in flake.nix, keyed, since `imports` can't use module args. `templates.default`.
- `modules/options.nix`: `borealis.user` (required), `borealis.flake` (default `~/Projects/flake`, used by `nde`), `borealis.buildHostCaches` (harmonia URLs non-build hosts substitute from, in order; mesh appends `<buildHost>-relay`). `borealis.deploy.<host>` = boot/switch/reboot: nde default per host, `-a` = all of them; unreachable targets skipped and named at the end. Use `config.borealis.user`, never a literal name.
- `modules/base.nix`: every host (sysctl, networkd/iwd, nix settings); imports `hardening.nix` (zero-cost hardening, sudo-rs, ssh key-only).
- `modules/desktop.nix`: cachyos kernel, lanzaboote, sway, gpg-agent (pinentry = flurry's `pinentry-flurry`), `screenshot`, fonts (`home-manager/fonts.nix`), HM `dconf.settings` compiled into a system dconf DB; imports `tmpfs-root.nix` + `apps/{yazi,tmux,gitui (also git + its aliases; servers have none),helix,zen,gnome-text-editor}.nix` (every desktop; Win+N types `f ` in tmux) (HM via flake profile), HM `home-manager/home.nix`.
- `modules/laptop.nix`: desktop + bluetooth + tlp, HM `home-manager/laptop.nix`.
- `modules/tmpfs-root.nix`: tmpfs `/`, impermanence `/persist`; used by desktop + `arm.nix` (generic aarch64 extlinux SD device: Pi, handheld). `pi.nix` = arm + headless + Pi wifi/LED/no-bt. `headless.nix` (`nixosModules.headless`, servers): closure trims, perl forbidden, python-free fish copy, server-only hardening. `fish.nix` (every host): nord fish colors + prompt system-wide, so HM-less servers get them too, plus aliases and `nde`/`nsp`. `slim.nix`: remote-deploy trims shared by arm + headless (no mime, fish completions). Hosts with a remote `buildHost` drop installer tools + nixpkgs registry/source (`options.nix`); no NIX_PATH anywhere; HM mirrors them in `home-manager.nix`.
- `apps/<name>.nix`: opt-in NixOS modules, auto-exported as `nixosModules.<name>`. Each bundles package, HM config (`home-manager.users.${user}`) and persistence for one app; flake.nix adds HM only to apps whose file sets `home-manager.users`, so HM-less servers can import the rest.
- `modules/home-manager.nix`: HM settings, `useGlobalPkgs`, passes `borealis` to HM, mirrors the system trims (man, mime, systemctl).

## home-manager/
One file per program, all imported in `home.nix`. `sway/{sway,keybinds}.nix`, `flurry.nix` (enables flurry). Paths via `config.home.homeDirectory` / `config.xdg.userDirs`.

## Other
- `nord.nix`: palette. `scripts/`: fish utils (fetch: every fish host via modules/fish.nix; persist-prune); gc + trim after every nde: `/etc/deploy-gc` in base.nix starts the background `deploy-gc` unit (passwordless sudo rule), on the target and the build host. nde (`nde [-s] [-r] [-u] [host...]`; several hosts in parallel): no nixos-rebuild; one `nix build` of all hosts (one eval), each rooted at `/nix/var/nix/gcroots/hosts/<host>` (build host keeps exactly each host's latest closure, keep-outputs keeps its build deps), nix-env --set + switch-to-configuration; one shared ssh master (`$XDG_RUNTIME_DIR/ssh-%C`, also nsp).
- `apps/claude.nix`: Claude Code's bubblewrap sandbox is enforced from `/etc/claude-code/managed-settings.json` (above user/project settings): no unsandboxed commands, secrets and agent/dbus/tmux sockets hidden, strict network allowlist (add hosts in user settings' `sandbox.network.allowedDomains`), Edit/Write denied where code runs later. `--dangerously-skip-permissions` relies on it. git runs automatically (yazi, statusline) only under `~/Projects`.
- Verify from snowflake: `nix eval --no-write-lock-file --override-input borealis git+file:///home/alec/Projects/borealis .#nixosConfigurations.<host>.config.<changed option>`.

## Accepted risks
- Unreviewed input updates: `nde -u` (pull + `nix flake update` on the build host, then deploy) and the weekly lock auto-merge activate every input's newest commit as root on every host, single-maintainer inputs included (cachyos kernel overlay, zen, spicetify, Pi modules, helix, rust-overlay). Accepted: the owner trusts these inputs.
- Mesh relay: on wg1 the hub can forge a trusted host's relay address, so it can reach sshd (key login still required) unless `borealis.mesh.trustRelay = false`, which also ends ssh from off the LAN.
