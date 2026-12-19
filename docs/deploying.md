# Deploying

`nde` deploys one or more hosts from your flake. It replaces `nixos-rebuild`.

```fish
nde [-a] [-s] [-r] [-u] [-n] [host...]
```

With no hosts it deploys this one.

| Flag | Effect |
| --- | --- |
| `-a` | every host in [`borealis.deploy`](/docs/borealis/options) |
| `-s` | switch now |
| `-r` | reboot after |
| `-n` | never reboot |
| `-u` | pull and `nix flake update` first |

Without `-s`/`-r`, each host gets its `borealis.deploy` action, or `boot` when unset.

## What happens

1. Every prompt up front: ssh connections and sudo passwords. Nothing asks again mid-deploy.
2. One `nix build` of all hosts (a single evaluation), on the build host if one is set. Each closure is rooted at `/nix/var/nix/gcroots/hosts/<host>`.
3. All copies in parallel, finished before anything activates.
4. Activations in parallel in transient systemd units, so a dropped ssh connection doesn't kill them. This host goes last.

Unreachable hosts are skipped and listed at the end. Afterward a background unit garbage-collects and trims the store on each target and on the build host.

## nsp

`nsp pkg... -c cmd args` runs a one-off command with packages, built on the build host when there is one.

```fish
nsp ripgrep -c rg TODO
```
