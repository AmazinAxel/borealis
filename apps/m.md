# m

Small C system monitor replacing btop. Run `m` in a terminal. Everything is fixed: Nord colors, °F, base-10 sizes, 1 second updates.

## Boxes

| Key | Box |
| --- | --- |
| 1 | CPU |
| 2 | Memory and disks |
| 3 | Network |
| 4 | Processes |
| 5 | GPU (off until toggled) |

Boxes that don't fit the terminal drop out (processes, network, GPU, memory, in that order; the box toggled on last goes first).

## Processes

| Keys | Action |
| --- | --- |
| j k / ↓ ↑ | Move |
| d u / PgDn PgUp | Page |
| g G / Home End | First / last |
| Enter | Details of the selected process |
| h l / ← → | Sort column |
| r | Reverse the sort |
| e | Cycle view: tree, cgroups, list |
| / | Filter (Enter keeps it, Esc clears it) |
| s | Signal menu (j k pick, Enter sends) |
| t | SIGTERM |
| K | SIGKILL (y confirms) |
| Esc | Close details, then deselect |
| q / Ctrl + C | Quit |

The cgroups view lists each cgroup with its processes, the kernel's accounting for it and the min/max since first seen.
