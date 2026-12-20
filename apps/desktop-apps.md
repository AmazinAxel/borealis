# Desktop apps

The smaller opt-in apps, plus a few system modules [at the end](#other-modules). The apps start from the Flurry launcher (**Mod + Space**) and keep their settings across reboots.

## aseprite

Pixel art editor with the Nord theme selected on first start. Keys are aseprite's own (`B` pencil, `E` eraser, `G` fill, `Ctrl + Z` undo; Edit → Keyboard Shortcuts lists them).

## Discord

Plain Discord, without the FHS environment (~530 MB smaller). Log in once; the session persists.

## FileZilla

FTP/SFTP client. Saved sites persist (and Claude can't read them). For hosts you own, yazi's sftp (`g` + key, see [yazi](/docs/borealis/yazi)) is usually faster.

## FlashPrint

FlashForge's slicer: load a model, slice, send to the printer over the network or save the G-code.

## KiCad

PCB design. Runs with the plain Adwaita GTK theme. Libraries and settings persist.

## LibreOffice

Office suite: Writer, Calc, Impress.

## Prism Launcher

Minecraft launcher, Nord theme, Ore UI icons, Java 25 only (current Minecraft). It floats, closes when a game launches and quits when the game stops. Older versions need an older JDK added in the instance settings.

## Spotify (spicetify)

Spotify with the Hazy theme and extensions: auto-skip videos, ad block, keyboard shortcuts, AI band blocker, better shuffle, sidebar hiding, no podcasts. Flurry controls it as an MPRIS player: **Ctrl + Mod + S** play/pause, **Ctrl + Mod + D / A** next/previous, scroll on the status menu's media card for its volume.

## Thunderbird

Mail. Profile persists.

## VS Code

Nord theme with Nix, Svelte, ESLint, Markdown (lint + shortcuts), CSV, GitHub Actions, Live Server, Remote SSH and Live Share extensions. Updates are off (Nix installs it); Claude Code opens in the panel.

## Other modules

Modules without a page of their own.

### bun

The Bun JavaScript runtime.

### skript

Syntax highlighting and indentation for Skript (Minecraft scripting) files in [Helix](/docs/borealis/helix).

### dns-strict

Encrypted DNS with no fallback: if the DNS server can't be reached securely, nothing resolves. Servers get it from the `headless` profile. Don't add it to a laptop: Wi-Fi login pages (captive portals) would never load. Desktops already use encrypted DNS, with `dns-portal` to get past login pages (see [Shell and terminal](/docs/borealis/shell#system)).

### playit

The [playit.gg](https://playit.gg) tunnel agent without its GUI, for hosting game servers from behind a router. It restarts forever if it stops.

### xfs-slim

Support for XFS drives, about 180 MB smaller than the standard setup.

### server-hardening

Extra hardening for internet-facing servers on shared hardware (VPS), at a small speed cost. Use it with the `headless` profile and `tmpfs-root`.
