# yazi

Terminal file manager, part of every desktop. Open it with **Mod + N** (a new foot window), **Mod + Shift + N** for root, or **Alt + N** inside tmux (a popup in the pane's directory). It also opens when Flurry's clipboard shows a file (Ctrl + N) and for folder reminders.

The layout is parent / current / preview with square borders and no status bar. Hidden files start hidden: `.` toggles them.

## Moving around

| Keys | Action |
| --- | --- |
| j k / ↓ ↑ | Move |
| h / ← | Parent directory |
| l / → / Enter | Enter the directory, or open the file |
| g g / G | Top / bottom |
| g h | Home |
| g q | Fuzzy-pick a `~/Projects` folder (enters once one match is left) |
| g r | Root of the current git repo |
| g v | Files changed in this git repo |
| g + host key | Home directory on a `borealis.yaziHosts` host, over sftp |
| M | USB drives (`/run/media/system`) |
| E | Eject the USB drive you're on or hovering |
| / | Find in the listing (n / N next / previous) |
| F | Smart filter: narrows the listing, enters once one match is left |

## Files

| Keys | Action |
| --- | --- |
| Space | Select (and move down) |
| v | Visual select; Ctrl + O jumps to the other end |
| y | Yank (copy); also puts the files on the clipboard for GUI apps |
| x | Cut |
| p | Paste into the hovered directory, else here |
| Ctrl + V | Save clipboard image/video/audio as `clip-<time>.<ext>` |
| d / D | Trash / delete permanently |
| a | Create (end with `/` for a directory) |
| r | Rename |
| c m | chmod the selection |
| C | Compress with ouch |
| c a a / p / h / l | Archive the selection: plain / password / password + encrypted header / pick level |
| o / O | Open / open with |

Archives preview their contents; opening one offers **Extract here**.

## View

| Keys | Action |
| --- | --- |
| T | Maximize the preview |
| Ctrl + P | Hide the preview |
| + / - | Zoom the image preview |
| . | Show hidden files |

## Tabs

| Keys | Action |
| --- | --- |
| t t | New tab in the hovered directory |
| 1–9 | Switch tab, creating it if missing |
| [ ] | Previous / next tab |

Press `~` or F1 for yazi's full key list. Esc closes any input in one press (no vi normal mode).

## Remote hosts

```nix
borealis.yaziHosts = { p = "permabox"; }; # g p opens permabox's home
```

Hosts are reached by name over ssh, logged into as `borealis.user`, keys from the agent. No FUSE mount and no daemon.

## Notes

- git status signs only appear under `~/Projects`, because a repo's own `.git/config` can run programs.
- The preview cache is kept in `~/.cache/yazi` across reboots.
