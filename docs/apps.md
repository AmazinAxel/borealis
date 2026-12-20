# Apps

Apps are opt-in modules, each available as `borealis.nixosModules.<name>`. A module sets up the app, its config and what it keeps across reboots, so adding one is one line:

```nix
modules = [
  borealis.nixosModules.desktop
  borealis.nixosModules.discord
  borealis.nixosModules.mesh
];
```

Servers can import any of them; desktop-only config is skipped there.

## Included with desktop

Every desktop gets these:

| App | What |
| --- | --- |
| [yazi](/docs/borealis/yazi) | terminal file manager |
| [tmux](/docs/borealis/tmux) | terminal multiplexer with sway-style keys; sessions survive reboots |
| [gitui](/docs/borealis/gitui) | git TUI, plus git, its shell shortcuts and pass logins |
| [Helix](/docs/borealis/helix) | editor |
| [Zen](/docs/borealis/zen) | browser, with PassFF for passwords |
| [GNOME Text Editor](/docs/borealis/gnome-text-editor) | floating notepad |

The shell, terminal and shell shortcuts are in [Shell and terminal](/docs/borealis/shell).

## Desktop apps

| Module | What |
| --- | --- |
| [`aseprite`](/docs/borealis/desktop-apps#aseprite) | pixel art editor, Nord theme |
| [`discord`](/docs/borealis/desktop-apps#discord) | Discord, about 530 MB smaller |
| [`filezilla`](/docs/borealis/desktop-apps#filezilla) | FTP/SFTP client |
| [`flashprint`](/docs/borealis/desktop-apps#flashprint) | FlashForge slicer |
| [`kicad`](/docs/borealis/desktop-apps#kicad) | PCB design |
| [`libreoffice`](/docs/borealis/desktop-apps#libreoffice) | office suite |
| [`prismlauncher`](/docs/borealis/desktop-apps#prism-launcher) | Minecraft launcher, themed |
| [`spicetify`](/docs/borealis/desktop-apps#spotify-spicetify) | themed Spotify |
| [`thunderbird`](/docs/borealis/desktop-apps#thunderbird) | mail |
| [`vscode`](/docs/borealis/desktop-apps#vs-code) | VS Code |
| [`valent`](/docs/borealis/valent) | KDE Connect, for your phone |

## System

| Module | What |
| --- | --- |
| [`mesh`](/docs/borealis/mesh) | WireGuard network between your hosts and phones, with a VPN |
| [`pass-sync`](/docs/borealis/pass-sync) | safe sync for your password store |
| [`wallpaper-optimize`](/docs/borealis/wallpaper-optimize) | makes wallpapers load instantly |
| [`bluetooth-audio`](/docs/borealis/bluetooth-audio) | earbuds without stray input events; two outputs at once |
| [`printing`](/docs/borealis/printing) | printing over the network |
| [`m`](/docs/borealis/m) | small system monitor, a btop replacement |
| [`bun`](/docs/borealis/desktop-apps#bun) | the Bun runtime |
| [`skript`](/docs/borealis/desktop-apps#skript) | Skript highlighting in Helix |
| [`dns-strict`](/docs/borealis/desktop-apps#dns-strict) | encrypted DNS with no fallback, for servers |
| [`playit`](/docs/borealis/desktop-apps#playit) | playit.gg tunnel agent |
| [`xfs-slim`](/docs/borealis/desktop-apps#xfs-slim) | XFS drive support, about 180 MB smaller |
| [`server-hardening`](/docs/borealis/desktop-apps#server-hardening) | extra hardening for internet-facing servers |

## Claude

| Module | What |
| --- | --- |
| [`claude`](/docs/borealis/claude) | Claude Code with a statusline, shortcuts and skills |
| [`claude-caps`](/docs/borealis/claude#caps-lock-claude-caps) | Caps Lock as the Claude button: its LED shows waiting sessions |
