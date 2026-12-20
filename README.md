# Borealis

Borealis is an opinionated NixOS base. Your flake imports one of its profiles, adds a few lines of host config, and gets a complete sway desktop or a trimmed-down server.

- **Desktop**: sway with the [Flurry](/docs/flurry) shell, a Nord theme everywhere, secure boot, and a set of preconfigured apps (yazi, tmux, gitui, Helix, Zen).
- **Impermanence**: desktops start fresh on every boot. Only what is meant to stay is kept, under `/persist`.
- **Hardening**: sudo-rs, ssh with keys only, strict DNS-over-TLS and sandboxed apps, with no speed cost.
- **Deploying**: `nde` builds every host in one go and deploys them in parallel, over a WireGuard mesh if you like.
- **Apps**: add one with one line. Each app module sets up the package, its config and what it keeps across reboots.

```fish
nix flake init -t github:AmazinAxel/borealis
```

Start with [Getting started](/docs/borealis/getting-started).

Using an AI agent? Point it at `https://raw.githubusercontent.com/AmazinAxel/borealis/main/AGENTS.md`.
