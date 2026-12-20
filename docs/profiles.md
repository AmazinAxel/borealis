# Profiles

Each host imports exactly one profile from `borealis.nixosModules`. They build on each other: laptop includes desktop, pi includes arm and headless.

| Profile | For | Wiped on boot |
| --- | --- | --- |
| `default` | the base of every host | no |
| `desktop` | sway workstations | yes |
| `laptop` | desktop + bluetooth + battery tuning | yes |
| `arm` | aarch64 devices booting from an SD card (handhelds, Raspberry Pi) | yes |
| `pi` | arm + headless, for a Raspberry Pi | yes |
| `headless` | servers | no |
| `tmpfs-root` | just the wipe-on-boot setup, to add to any other profile | yes |

On hosts that are wiped on boot, only `/persist` survives a reboot. Apps keep their own settings there already; see `sudo persist-prune` in [Shell and terminal](/docs/borealis/shell#system) to clean out leftovers.

## default

Every host: kernel and network tuning, systemd-networkd and iwd for networking, nix settings and hardening (sudo-rs, ssh with keys only). fish with the Nord prompt and the [`nde`/`nsp`](/docs/borealis/deploying) helpers is set up on every host, servers included.

## desktop

The CachyOS kernel, secure boot (lanzaboote), sway with [Flurry](/docs/flurry), Flurry's passphrase prompt for gpg, fonts, and the everyday apps: [yazi](/docs/borealis/yazi), [tmux](/docs/borealis/tmux), [gitui](/docs/borealis/gitui), [Helix](/docs/borealis/helix), [Zen](/docs/borealis/zen) and [GNOME Text Editor](/docs/borealis/gnome-text-editor).

## laptop

Everything in desktop, plus bluetooth, tlp power management and the [laptop keys](/docs/borealis/keybinds#laptop).

## arm

For aarch64 devices that boot from an SD card, like handhelds and the Raspberry Pi. Wiped on boot, with the desktop user setup.

## pi

A Raspberry Pi server: arm plus headless, with the Pi's Wi-Fi and LED set up and bluetooth off.

## headless

For servers: a smaller system (no Perl, no Python), strict DNS ([`dns-strict`](/docs/borealis/desktop-apps#dns-strict)) and server-only hardening. App modules that only configure desktop programs are skipped. Internet-facing VPS hosts can add [`server-hardening`](/docs/borealis/desktop-apps#server-hardening).

## Remote-built hosts

A host whose [`borealis.buildHost`](/docs/borealis/options#borealis-buildhost) is another machine never builds anything itself, so it leaves out the installer tools and the nixpkgs source (about 210 MB).
