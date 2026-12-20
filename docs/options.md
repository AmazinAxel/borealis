# Options

Every Borealis setting lives under `borealis.*`. Mesh settings are on the [Mesh](/docs/borealis/mesh#setup) page.

## borealis.user

Text, required. Your login user.

## borealis.flake

Text, default `/home/<user>/Projects/flake`. Where your flake lives; [`nde`](/docs/borealis/deploying) builds it.

## borealis.deploy

Default `{ }`. What `nde` does on each host when you give neither `-s` nor `-r`: `"boot"`, `"switch"` or `"reboot"`. `nde -a` deploys every host named here.

```nix
borealis.deploy = { desktop = "switch"; server = "boot"; pi = "reboot"; };
```

## borealis.buildHost

Host name, default `null`. One machine that builds for all the others over ssh. It also serves what it built as a cache on port 5000 (over the [mesh](/docs/borealis/mesh) only) and keeps build tools around, so rebuilds are fast. Every other host downloads from it after cache.nixos.org.

## borealis.buildHostCaches

List of URLs, default `[ ]`. Extra caches to try after the build host's own.

## borealis.persistKeep

List of paths, default `[ ]`. Paths under `/persist` that `sudo persist-prune` must never offer to delete, for things you use in place there.

## borealis.yaziHosts

Default `{ }`. Hosts [yazi](/docs/borealis/yazi#remote-hosts) can open over sftp: `g` + key opens that host's home directory.

```nix
borealis.yaziHosts = { p = "server"; };
```

## borealis.claudeCaps.sshHosts

List of hosts, default `[ ]`. With [`claude-caps`](/docs/borealis/claude#caps-lock-claude-caps), Claude sessions on these hosts (over interactive ssh) also light the Caps Lock LED. Each host's sshd needs `AllowStreamLocalForwarding` and `StreamLocalBindUnlink` enabled.

## borealis.passSync.signers

List of GPG fingerprints, default `[ ]`. Used by [`pass-sync`](/docs/borealis/pass-sync).

## borealis.wallpaperOptimize.size

Default `{ width = 1920; height = 1080; }`. Your largest screen, in pixels. Used by [`wallpaper-optimize`](/docs/borealis/wallpaper-optimize).
