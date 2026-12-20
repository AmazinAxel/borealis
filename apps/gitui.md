# gitui and git

gitui is the git TUI; git itself is set up here (desktops only, servers have none).

## Shell

| Command | Runs |
| --- | --- |
| `g [project]` | gitui, in `~/Projects/<project>` if given |
| `ga` | `git add -A` |
| `gc` / `gcm msg` | commit (editor, with diff) / commit with message |
| `gac` / `gacm msg` | add everything, then commit / commit with message |
| `gp` / `gl` / `glr` | push / pull / pull with rebase |
| `gsy` | pull with rebase, then push only if ahead |
| `gs` / `gsp` | stash / stash pop |
| `gd` / `gdh` | diff / diff against HEAD |
| `gu` | unstage everything |
| `guc` | undo the last commit (keeps the changes) |

In Helix, **Ctrl + G** opens gitui on the current repo.

## gitui

| Keys | Action |
| --- | --- |
| 1–5 | Status, Log, Files, Stashing, Stashes tabs |
| Tab / Shift + Tab | Next / previous tab |
| ↑↓ / ←→ | Move / switch pane |
| Enter | Stage or unstage (status), open (log) |
| a | Stage all |
| D | Discard changes |
| c | Commit (opens Helix with `Ctrl + E` in the message box) |
| p / Shift + P | Push / force push |
| f / Shift + F | Pull / fetch |
| b | Branches |
| ? | Every key in the current view |
| Esc / q | Back / quit |

## Logins

HTTPS credentials come from pass, entry `git/<host>`: token on the first line, `username: <name>` on another. A push that asks for a login stores it there. Hosts without gpg-agent fall back to a 0600 file in `~/.local/share/git`.

Defaults: `main` branch, `push.autoSetupRemote`, `rebase.autoStash`.
