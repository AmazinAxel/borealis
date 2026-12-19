# Keybinds

Sway keybinds set by Borealis (`home-manager/sway/keybinds.nix`, plus `apps/zen.nix` and `apps/claude-caps.nix`). **Mod** is the Super key. Most actions go to Flurry as `nop flurry <cmd>`; see the [Flurry keybinds](/docs/flurry/keybinds) for what each window does once open.

## Windows and workspaces

| Keys | Action |
| --- | --- |
| Mod + ←↓↑→ / H J K L | Focus window |
| Mod + Shift + ←↓↑→ / H J K L | Move window |
| Ctrl + Mod + ←↑ / H K | Previous workspace (1–9) |
| Ctrl + Mod + →↓ / L J | Next workspace (1–9) |
| Ctrl + Mod + Shift + direction | Move window to previous/next workspace |
| Mod + scroll | Previous/next workspace |
| Ctrl + Mod + scroll | Move window to previous/next workspace |
| Mod + Tab | Last workspace |
| Mod + F | Toggle floating |
| F11 | Toggle fullscreen |
| Mod + Q | Close window |
| Mod + R | Resize mode (H J K L / arrows by 10px, Esc or Enter to leave) |
| Mod + - | Send window to scratchpad |
| Mod + = | Show scratchpad |

## Apps

| Keys | Action |
| --- | --- |
| Mod + Enter | Terminal |
| Mod + N | File manager (yazi) |
| Mod + Shift + N | File manager as root |
| Mod + E | Browser (Zen) |

## Claude (Caps Lock)

The Caps Lock LED shows waiting Claude sessions: off for none, on for one, blinking for 2 or more.

| Keys | Action |
| --- | --- |
| Caps Lock | Jump to the oldest waiting session, else the last prompted |
| Ctrl + Caps Lock | New session (`c`) |
| Shift + Caps Lock | Resume a session (`cr`) |
| Mod + Caps Lock | New quick session: Haiku, limited tools (`cq`) |
| Mod + Shift + Caps Lock | Resume a quick session (`cqr`) |

## Flurry

| Keys | Action |
| --- | --- |
| Mod + Space | Launcher |
| Mod + V | Clipboard history |
| Mod + P | Passwords |
| Ctrl + Mod + P | Save a password |
| Mod + Z | Status menu |
| Ctrl + Mod + C | Calendar |
| Ctrl + Mod + Z | Bluetooth menu |
| Ctrl + Mod + X | Wi-Fi menu |
| Mod + X | Close menu |
| Mod + Shift + S / Power key | Power menu |
| Mod + Shift + R | Recorder (stops recording if one is running) |
| Print | Screenshot |
| Mod + Y | Color picker |
| Mod + I | Random wallpaper |
| Mod + B | Toggle dark/light theme |
| Mod + O | Toggle dim |
| Mod + S | Toggle streaming mode |
| Mod + T | Toggle focus mode |
| Mod + Esc | Cancel break |

## Notifications

| Keys | Action |
| --- | --- |
| Mod + C | Close the oldest notification |
| Mod + M | Oldest notification: 1st action |
| Ctrl + Mod + M | Oldest notification: 2nd action |
| Shift + Mod + M | Oldest notification: 3rd action |

## Sideview

| Keys | Action |
| --- | --- |
| Ctrl + Mod + Q | Plan page |
| Ctrl + Mod + W | Assistant page |
| Ctrl + Mod + E | Custom page |
| Ctrl + Mod + R | Close sideview |
| Ctrl + Mod + Tab | Hide, or reopen the last page |
| Mod + A | Toggle focus |
| Mod + G | Toggle size |

## Media

| Keys | Action |
| --- | --- |
| Volume up / down | System volume |
| Mute | Mute |
| Shift + Volume up / down (or Shift + F7 / F6) | Music (MPD) volume |
| Brightness up / down | Brightness |
| Mod + / | Music: play/pause |
| Ctrl + Mod + . / , | Music: next/previous track |
| Mod + > / < | Music: next/previous playlist |
| Ctrl + Mod + S | Player (MPRIS): play/pause |
| Ctrl + Mod + D / A | Player (MPRIS): next/previous |

Flurry toggles fire once when held; volume, brightness and workspace steps repeat.

## Laptop

| Keys | Action |
| --- | --- |
| Mod + D (side mouse key) | Screenshot |
