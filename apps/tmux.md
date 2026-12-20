# tmux

Terminal multiplexer, part of every desktop. It has no prefix: **Alt** does inside tmux what **Super** does in sway. Panes act like sway windows and tmux windows act like workspaces.

## Shell

| Command | Action |
| --- | --- |
| `t` | New session |
| `t name` | Attach to `name`, or create it |
| `tk name...` | Kill sessions |

Both complete session names. Sessions are saved whenever their layout changes (and on every `cd`), and come back after a reboot with the same windows, panes and directories. yazi, m and nvim are restarted; Claude resumes with `--continue`; any other command is only typed back in, not run.

## Panes

| Keys | Action |
| --- | --- |
| Alt + Enter | Split (along the pane's longer side) in the same directory |
| Alt + ←↓↑→ / H J K L | Focus pane |
| Alt + Shift + direction | Swap with the pane in that direction |
| Alt + Q | Close pane |
| Alt + F | Zoom pane |
| Alt + R | Resize mode: direction keys by 5, any other key leaves |

## Windows

| Keys | Action |
| --- | --- |
| Alt + 1–9 | Go to window, creating it if missing |
| Ctrl + Alt + ←↑ / H K | Previous window (stops at the first) |
| Ctrl + Alt + →↓ / L J | Next window (creates one past the last) |
| Ctrl + Alt + Shift + direction | Move the pane to the previous/next window |
| Alt + scroll | Previous/next window |
| Ctrl + Alt + scroll | Move the pane to the previous/next window |
| Alt + Tab | Last window |

## Sessions and popups

| Keys | Action |
| --- | --- |
| Alt + Space | Pick a session/window from a tree |
| Alt + , | Rename session |
| Alt + = | Scratch session in a popup (press again to hide) |
| Alt + N | yazi in a popup |
| Alt + Shift + N | root yazi in a popup |

## Copy mode

**Alt + V** enters vi copy mode: `v` starts a selection, `y` copies it to the clipboard and leaves. Mouse selection works too.

## Notes

- Over ssh, the status line shows the host name first.
- The Flurry launcher lists local sessions and those on the hosts in Flurry's [`tmuxHosts`](/docs/flurry/settings#apps); picking one attaches.
