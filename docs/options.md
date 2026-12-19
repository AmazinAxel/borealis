# Options

All Borealis options live under `borealis.*`, defined in `modules/options.nix`.

## borealis.user

`string`, required. The login user. Modules use `config.borealis.user`; never hardcode a name.

## borealis.flake

`string`, default `/home/<user>/Projects/flake`. The flake `nde` builds.

## borealis.deploy

`attrsOf (enum [ "boot" "switch" "reboot" ])`, default `{ }`. The default `nde` action per host when neither `-s` nor `-r` is given. `nde -a` deploys every host named here.

```nix
borealis.deploy = { desktop = "switch"; server = "boot"; pi = "reboot"; };
```

## borealis.buildHost

`null or string`, default `null`. Host that builds for everyone over ssh. On the build host itself this enables a harmonia binary cache on port 5000 (opened on the mesh interfaces) and `keep-outputs`, so rebuilds reuse toolchains and sources. Every other host substitutes from it after cache.nixos.org.

## borealis.buildHostCaches

`listOf string`, default `[ ]`. Extra harmonia URLs tried in order. The build host's own URL is prepended automatically.

## borealis.meshInterfaces

`listOf string`, default `[ ]`. WireGuard interfaces where ssh and mesh-only services open. Set by the [mesh](/docs/borealis/mesh) app.
