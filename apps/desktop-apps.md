# Desktop apps

The smaller opt-in apps. All start from the Flurry launcher (**Mod + Space**) and keep their settings across reboots.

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

## System modules

- `dns-strict`: DNS-over-TLS with the certificate checked and no fallback, and nothing but resolved may send plain DNS off the box. For servers and home boxes only (`headless` imports it): a captive portal would leave the host with no DNS. Roaming desktops already use strict DoT with `dns-portal` as the escape hatch.
- `bun`: the Bun JavaScript runtime.
