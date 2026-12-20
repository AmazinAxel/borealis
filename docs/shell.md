# Shell and terminal

fish is the shell on every host; foot is the desktop terminal (**Mod + Enter**). Desktop terminals start in tmux: see [tmux](/docs/borealis/tmux).

## foot

- Iosevka Nerd Font, Nord palette; light/dark follows **Mod + B** (Flurry signals the foot server).
- Runs as a server, so new windows (`footclient`) open instantly.
- Ctrl + Backspace deletes a word, also inside tmux.
- Ctrl + Shift + C / V copy and paste; Ctrl + + / - / 0 zoom.

## Projects

| Command | Does |
| --- | --- |
| `cdp [project]` | cd into `~/Projects/<project>` |
| `h [project]` | [Helix](/docs/borealis/helix) there |
| `g [project]` | [gitui](/docs/borealis/gitui) there |
| `c` / `cr` / `cq` / `cqr [project]` | [Claude](/docs/borealis/claude) there |

All of them complete project names.

## Nix

| Command | Runs |
| --- | --- |
| `n` | `nix` |
| `nb` | `nix build` |
| `nd` | `nix develop` |
| `nfu` | `nix flake update` |
| `nfc` | `nix flake check` |
| `nsp pkg... -c cmd args` | one-off command with packages ([deploying](/docs/borealis/deploying#nsp)) |
| `nde [flags] [host...]` | deploy ([deploying](/docs/borealis/deploying)) |

## System

| Command | Does |
| --- | --- |
| `fetch` | System summary; runs at the start of every shell outside tmux |
| `m` | [System monitor](/docs/borealis/m) |
| `t [name]` / `tk name` | Attach or create / kill a tmux session |
| `sudo persist-prune` | List what in `/persist` nothing uses anymore, then delete it after a `y` |
| `dns-portal` / `dns-portal off` | Relax strict DNS-over-TLS so a captive portal loads / restore it (reboot restores too) |
| `mesh-*` | Mesh management, see [mesh](/docs/borealis/mesh) |

ssh keeps one connection per host open for 30 minutes, so repeated ssh, nde and nsp calls skip the handshake.
