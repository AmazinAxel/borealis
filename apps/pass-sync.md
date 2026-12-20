# pass-sync

Syncs your [pass](https://www.passwordstore.org/) password store with its git remote, safely even when the remote is on a server you don't fully trust.

```fish
pass-sync
```

It pulls, then pushes your own commits. A pull is only accepted if every new commit is signed by one of your keys, so whoever controls the remote can't slip in changes. If a pull would change who your passwords are encrypted to (the `.gpg-id` file), it shows the change and asks first.

Flurry runs `pass-sync` on its own after you [save a password](/docs/flurry/menus#save-a-password-ctrl-mod-p).

## Setup

1. Add your key's fingerprint (40 characters, upper case, no spaces; see `gpg --fingerprint`):

   ```nix
   borealis.passSync.signers = [ "0123456789ABCDEF0123456789ABCDEF01234567" ];
   ```

2. After deploying, once on each host:

   ```fish
   pass init (cat ~/.password-store/.gpg-id)
   ```

   Until then, pass can show passwords but not save new ones.

New commits pass makes are signed with your key from then on. With no signers set, `pass-sync` refuses to pull.

If a pull is refused, inspect the remote's commits with `pass git log --show-signature HEAD..@{u}`.
