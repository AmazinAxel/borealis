# Zen

The default browser (and PDF viewer). **Mod + E** opens it.

## Passwords (PassFF)

Logins come from the pass store through PassFF.

| Keys | Action |
| --- | --- |
| Ctrl + Y | PassFF menu: search, Enter fills the login and submits |

Nothing fills on page load (that would ask for the gpg passphrase on every site), and PassFF asks before filling a login on a domain that doesn't match the entry. Flurry's **Mod + P** is the other way in.

## Search

Bing is the default. `@nix query` searches MyNixOS.

## Behavior

- Theme follows the system light/dark setting.
- Compact mode hides the toolbar until hovered.
- Middle click never pastes or loads a URL; scrolling over tabs switches them.
- Link popups ("Little Zen") and the PassFF popup float.
- DNS over HTTPS first (enables encrypted SNI), falling back to the system resolver so captive portals still load.
- Everything else (extensions, bookmarks) comes from Mozilla sync; `~/.config/zen` persists.
