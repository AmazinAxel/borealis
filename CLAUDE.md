# borealis

Opinionated NixOS + home-manager base that other flakes import. **Public repo**: no private info, no hardcoded user or paths (`config.borealis.user`, `config.home.homeDirectory`). The shell is `~/Projects/flurry`; Alec's hosts are `~/Projects/snowflake`. `AGENTS.md` is for agents of people *using* borealis, not for work on it.

## Layout
- `flake.nix`: profiles `nixosModules.{default,pc,desktop,laptop,headless,arm,pi}`, plus every `apps/<name>.nix` as `nixosModules.<name>`. Upstream modules (HM, impermanence, lanzaboote) are imported here, keyed: `imports` can't use module args; other files get the inputs as `borealis`. HM comes with desktop, laptop and arm, and with app files that set `home-manager.users`; servers have none.
- `modules/options.nix`: all `borealis.*` options, documented there. `base.nix` (+ `hardening.nix`, `tmpfs-root.nix`, `fish.nix`): every host. `pc.nix` (x86 with Secure Boot: kernel, lanzaboote, zero-cost hardening; also a headless PC) > `desktop.nix` > `laptop.nix`. `headless.nix`: servers (closure trims, no perl). `arm.nix` > `pi.nix`. `slim.nix`: trims for arm + headless.
- `apps/`: one opt-in app per file: package, HM config, persistence. Always on desktops: yazi, tmux, gitui (also git itself), helix, zen, gnome-text-editor, nts (time), dns-portal (strict DNS-over-TLS).
- `home-manager/`: one file per program, imported in `home.nix`. `nord.nix`: palette. `contain.nix`: runs a desktop app in bwrap with only its own folders (keys, agents, sway IPC and systemd out of reach); use it for every app that runs strangers' code or files. `ci/`: stub hosts the CI evaluates.

## Rules
- `/` is tmpfs on every host, only `/persist` survives: anything with state needs a persistence entry. Impermanence applies its `mode` only on creation; `tmpfs-root.nix` puts every `0700` one right at boot, any other mode or owner needs its own tmpfiles `z` rule. Of `~/.ssh` only `borealis.sshKeys` and `known_hosts` persist.
- Any host may be remote or headless. Before sandboxing a service, run its binary under the exact restrictions (`ProcSubset=pid`, for one, also hides `/proc/self/net`).
- No NIX_PATH, no nixpkgs registry on hosts with a remote `buildHost`, no nixos-rebuild: deploys are `nde`.
- Trims are mirrored between system and HM (`modules/home-manager.nix`): change both.

## Subsystems
- **nde / nsp** (`modules/fish.nix`): one `nix build` for all hosts on the build host, each result rooted at `/nix/var/nix/gcroots/hosts/<host>`, then profile + `switch-to-configuration` over one shared ssh master. `/nix/var/nix/nde-pending` on a host: its last activation didn't finish, the next nde redoes it. Afterwards `/etc/deploy-gc` (passwordless sudo) starts gc + trim.
- **Mesh** (`apps/mesh.nix`): WireGuard `wg0` direct, `wg1` hub relay, `wgx` exit. `wgautomesh.patch`: hosts compare which network they are on over the relay, then handshake directly; no LAN broadcast, no gossip port outside the mesh. Post-quantum layers: `mesh.presharedKeys`, and `mesh.rosenpass` on top (`mesh-rosenpass.sh`). Read `borealis-site/content/borealis/apps/mesh.md` before changing it. Preshared key rollout: push, then `boot` + reboot all, never `switch`.
- **Desktop** (`modules/desktop.nix`): CachyOS kernel, lanzaboote, sway, gpg-agent with flurry's pinentry. Sway binds are `nop flurry <cmd>`; those flurry accepts while locked get `--locked` (`home-manager/sway/keybinds.nix`, `app.rs` `request`).
- **Claude** (`apps/claude.nix`): runs unsandboxed and unprompted by design; the managed settings only deny reading secrets and editing files that execute later. Git runs automatically (yazi, statusline) only under `~/Projects`, behind a config check.
- **CI**: evaluation only, actions pinned by commit. The weekly flake.lock PR merges once `ci.yml` passes on that commit.

## Accepted risks (don't re-report)
- Claude Code on the laptops runs unsandboxed, unprompted and with every folder trusted, on purpose. Whatever steers it (a repo's hooks, text it reads) acts as the user: the managed denies only stop accidents.
- Input updates reach every host unreviewed and run as root (`nde -u`, weekly lock merge), single-maintainer inputs included.
- lantian's binary cache is trusted for the CachyOS kernel.
- On wg1 the hub can forge any trusted peer's relay address. As a trusted host it reaches only sshd and Rosenpass; as a trusted phone, whose only way in is the hub, every port a trusted host opens on the mesh. sshd's key login and each service's own login still apply; give phones `trusted` only if you accept that.

## Verify
From snowflake, only the option you changed: `nix eval --no-write-lock-file --override-input borealis git+file:///home/alec/Projects/borealis .#nixosConfigurations.<host>.config.<option>`. `git add -N` new files first.
