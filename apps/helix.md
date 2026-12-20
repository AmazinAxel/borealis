# Helix

Modal text editor and the default `$EDITOR` (git commits, gitui) and opener for code and plain text. Start it with `h [project]`: cd into `~/Projects/<project>` and open Helix there.

Helix's own keys all work; Borealis adds familiar shortcuts on top.

## Added keys (every mode)

| Keys | Action |
| --- | --- |
| Ctrl + S | Save (and back to normal mode) |
| Ctrl + Q | Quit |
| Ctrl + Z / Ctrl + Shift + Z | Undo / redo |
| Ctrl + V | Paste from the clipboard |
| Ctrl + R | Reload the file from disk |
| Ctrl + ← → | Previous / next word |
| Tab / Shift + Tab | Indent / unindent (Tab in insert mode inserts a tab) |
| Alt + Tab | Last accessed file |
| Ctrl + Tab | Buffer picker |

## Normal and select mode

| Keys | Action |
| --- | --- |
| Ctrl + C | Copy the selection to the clipboard |
| c | Toggle comment (replaces change: use `d i` instead) |
| Space f | File picker in the current directory |
| Space F | File picker at the workspace root |
| Space m | Move (rename) the file: edit the prefilled path |
| Space o | Copy the file into the current directory and open the copy |
| Space x | Delete the file and close it |
| Space b n / N | Next / previous git change |
| Space b r | Revert the change under the cursor |
| Space D | Whole-file diff against HEAD in a split |
| Ctrl + G | Save all, open gitui, reload everything when it exits |

## Behavior

- **Workspace trust**: nothing runs in a new folder (language servers, `.helix/` config) until you trust it from the prompt or with `:workspace-trust`. Grants survive reboots.
- Theme follows the system: `nord-night` dark, `iceberg-light` light.
- Search is never case sensitive. The file picker shows hidden and ignored files.
- Trailing whitespace and extra final newlines are trimmed on save.
- Markdown runs marksman and the harper grammar checker, and is formatted with prettier on save.
- Soft wrap, indent guides and inlay hints are on; only errors show inline.
