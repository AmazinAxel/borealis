# Apps

Opt-in modules in `apps/`, each exported as `borealis.nixosModules.<name>`. One module bundles the package, its home-manager config and its `/persist` paths, so adding an app is one line:

```nix
modules = [
  borealis.nixosModules.desktop
  borealis.nixosModules.discord
  borealis.nixosModules.mesh
];
```

home-manager is only pulled in for apps that configure through it, so servers can import the rest without it.

## Included with desktop

Imported by the desktop profile already, each with a usage page:

| App | What |
| --- | --- |
| [yazi](/docs/borealis/yazi) | terminal file manager |
| [tmux](/docs/borealis/tmux) | prefixless, sway-style multiplexer; sessions survive reboots |
| [gitui](/docs/borealis/gitui) | git TUI, plus git, its shell aliases and pass logins |
| [Helix](/docs/borealis/helix) | editor |
| [Zen](/docs/borealis/zen) | browser, PassFF |
| [GNOME Text Editor](/docs/borealis/gnome-text-editor) | floating notepad |

The shell, foot and the fish helpers are in [Shell and terminal](/docs/borealis/shell).

## Desktop apps

| Module | What |
| --- | --- |
| [`aseprite`](/docs/borealis/desktop-apps#aseprite) | pixel art editor, Nord theme |
| [`discord`](/docs/borealis/desktop-apps#discord) | Discord without the FHS env (~530M smaller) |
| [`filezilla`](/docs/borealis/desktop-apps#filezilla) | FTP/SFTP client |
| [`flashprint`](/docs/borealis/desktop-apps#flashprint) | FlashForge slicer |
| [`kicad`](/docs/borealis/desktop-apps#kicad) | PCB design |
| [`libreoffice`](/docs/borealis/desktop-apps#libreoffice) | office suite |
| [`prismlauncher`](/docs/borealis/desktop-apps#prism-launcher) | Minecraft launcher, themed |
| [`spicetify`](/docs/borealis/desktop-apps#spotify-spicetify) | themed Spotify |
| [`thunderbird`](/docs/borealis/desktop-apps#thunderbird) | mail |
| [`vscode`](/docs/borealis/desktop-apps#vs-code) | VS Code |
| [`valent`](/docs/borealis/valent) | KDE Connect, ports open on the mesh only |

## System

| Module | What |
| --- | --- |
| `mesh` | WireGuard mesh between hosts. See [Mesh preshared keys](/docs/borealis/mesh) |
| [`bluetooth-audio`](/docs/borealis/bluetooth-audio) | earbuds without stray input events |
| [`printing`](/docs/borealis/printing) | CUPS over IPP Everywhere |
| [`dns-strict`](/docs/borealis/desktop-apps#system-modules) | strict DNS for hosts that never meet a captive portal |
| [`m`](/docs/borealis/m) | tiny C system monitor, a btop replacement |
| `bun` | the Bun runtime |
| `pass-sync` | pull the pass store taking only commits signed by `borealis.passSync.signers`; asks on a `.gpg-id` change |
| `wallpaper-optimize` | wallpapers into baseline JPEGs covering `borealis.wallpaperOptimize.size` (flurry loads them fastest); ImageMagick locked to JPEG/PNG/WebP |
| `skript` | Skript syntax highlighting in Helix |
| `playit` | playit agent without the GUI (~38M less), restarts forever |
| `xfs-slim` | XFS support with only the xfsprogs tools in use (~180M less) |
| `server-hardening` | extra hardening for internet-facing VPS hosts (with headless + tmpfs-root) |

## Claude

| Module | What |
| --- | --- |
| [`claude`](/docs/borealis/claude) | Claude Code with a statusline and managed settings |
| [`claude-caps`](/docs/borealis/claude#caps-lock-claude-caps) | Caps Lock as the Claude button: its LED shows waiting sessions |
