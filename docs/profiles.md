# Profiles

Each host imports exactly one profile from `borealis.nixosModules`. They stack: laptop includes desktop, pi includes arm and headless.

| Profile | For | home-manager | Root |
| --- | --- | --- | --- |
| `default` | base of every host | no | disk |
| `desktop` | sway workstations | yes | tmpfs |
| `laptop` | desktop + bluetooth + tlp | yes | tmpfs |
| `arm` | generic aarch64 SD hosts (handhelds, Pi) | yes | tmpfs |
| `pi` | arm + headless + Pi wifi/LED, no bluetooth | no | tmpfs |
| `headless` | servers | no | disk |
| `tmpfs-root` | just the tmpfs `/` + `/persist` | no | tmpfs |

## default

Every host: sysctl tuning, systemd-networkd and iwd, nix settings, and zero-cost hardening (sudo-rs, key-only ssh). Fish with the Nord prompt and the `nde`/`nsp` helpers is set up system-wide, so even home-manager-less servers get it.

## desktop

The CachyOS kernel, lanzaboote secure boot, sway, gpg-agent with Flurry's pinentry, fonts, and the everyday apps: yazi, tmux, gitui, helix, Zen and GNOME Text Editor. home-manager config is compiled in, including dconf settings as a system database.

## laptop

Everything in desktop, plus bluetooth, tlp power management and laptop home-manager config.

## headless

For servers: closure trims, perl forbidden, a python-free fish, strict DNS and server-only hardening. No home-manager, so app modules that configure through it are skipped.

## Remote-built hosts

A host whose [`borealis.buildHost`](/docs/borealis/options) is another machine drops installer tools, the nixpkgs registry and source (~210M): it never evaluates anything itself.
