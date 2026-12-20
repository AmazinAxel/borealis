# Deploying

`nde` deploys one or more hosts from your flake. Use it instead of `nixos-rebuild`.

```fish
nde [-a] [-s] [-r] [-u] [-n] [host...]
```

With no hosts it deploys this one.

| Flag | Effect |
| --- | --- |
| `-a` | every host in [`borealis.deploy`](/docs/borealis/options#borealis-deploy) |
| `-s` | switch now |
| `-r` | reboot after |
| `-n` | never reboot |
| `-u` | pull your flake and update its inputs first |

Without `-s` or `-r`, each host does what `borealis.deploy` says for it, or `boot` (the new system starts on next reboot) when unset.

## What happens

1. Every prompt comes first: ssh connections and sudo passwords. Nothing asks again mid-deploy.
2. All hosts are built together, on the [build host](/docs/borealis/options#borealis-buildhost) if you have one.
3. Every host gets its new system before any of them switches.
4. All hosts switch at once, this one last. A dropped ssh connection doesn't interrupt a switch.

Unreachable hosts are skipped and listed at the end. Old generations are cleaned up in the background afterward.

## nsp

`nsp pkg... -c cmd args` runs a one-off command with some packages, without installing them (built on the build host when there is one). Pass package names, not command names.

```fish
nsp ripgrep -c rg TODO
```
