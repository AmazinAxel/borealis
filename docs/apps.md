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

yazi, tmux, gitui (plus git and its aliases), helix, Zen and GNOME Text Editor are imported by the desktop profile already.

## Desktop apps

| Module | What |
| --- | --- |
| `aseprite` | pixel art editor, Nord theme |
| `discord` | Discord without the FHS env (~530M smaller) |
| `filezilla` | FTP/SFTP client |
| `flashprint` | FlashForge slicer |
| `kicad` | PCB design |
| `libreoffice` | office suite |
| `prismlauncher` | Minecraft launcher, themed |
| `spicetify` | themed Spotify |
| `thunderbird` | mail |
| `vscode` | VS Code |
| `valent` | KDE Connect, ports open on the mesh only |

## System

| Module | What |
| --- | --- |
| `mesh` | WireGuard mesh between hosts. See [Mesh preshared keys](/docs/borealis/mesh) |
| `bluetooth-audio` | earbuds without stray input events |
| `printing` | CUPS; add printers with `lpadmin ... -m everywhere` |
| `dns-strict` | strict DNS for hosts that never meet a captive portal |
| `m` | tiny C system monitor, a btop replacement |
| `bun` | the Bun runtime |

## Claude

| Module | What |
| --- | --- |
| `claude` | Claude Code with a statusline and managed settings |
| `claude-caps` | Caps Lock as the Claude button: its LED shows waiting sessions |
