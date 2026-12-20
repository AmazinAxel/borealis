# Claude

Claude Code with a statusline, managed settings and a few skills (`claude`), plus Caps Lock as a Claude button (`claude-caps`).

> Launchers run with `--dangerously-skip-permissions`: commands run without prompts and without a sandbox. Managed settings only block reading secrets (ssh, gpg, pass, browser profiles) and editing files that run code later (shell/app config, git hooks, editor and Claude settings).

## Shell

| Command | Starts |
| --- | --- |
| `c [project] [args]` | New session, in `~/Projects/<project>` if given |
| `cr [project]` | Resume a session |
| `cq [project]` | Quick session: Haiku, only Bash/Read/Edit/Write |
| `cqr [project]` | Resume a quick session |

## Keys inside Claude

No Alt bindings (tmux owns Alt).

| Keys | Action |
| --- | --- |
| Ctrl + Q | Cycle mode (normal, plan, auto-accept) |
| Ctrl + P | Model picker (Opus default; Sonnet, Haiku, Fable) |
| Ctrl + N | `/clear` |
| Ctrl + F | `/compact` |
| Ctrl + Y | `/resume` |
| Ctrl + B | `/btw` side question |
| Ctrl + O | Transcript with thinking |

Auto-compact is off: `/clear` (Ctrl + N) when the context fills. Selecting text copies it.

## Skills

| Command | Does |
| --- | --- |
| `/handoff` | Writes the session state to a per-project file |
| `/next` | Continues from the last handoff in a fresh session |
| `/optimize` | Full repo audit: security, bugs, structure, performance, bloat |

## Statusline

Left: vim mode, context as `[tokens/percent]` (yellow from 150k), and `+added/-deleted` lines when under `~/Projects`. Right: bars for the 5-hour and 7-day rate limits; the time until reset shows on the bar from 50% (5-hour) and 80% (7-day).

## Caps Lock (`claude-caps`)

The Caps Lock LED shows sessions waiting on you: off for none, on for one, blinking for two or more. Focusing a session's tmux pane clears it.

| Keys | Action |
| --- | --- |
| Caps Lock | Jump to the oldest waiting session, else the last one prompted |
| Ctrl + Caps Lock | New session (`c`) in a new terminal |
| Shift + Caps Lock | Resume (`cr`) |
| Mod + Caps Lock | New quick session (`cq`) |
| Mod + Shift + Caps Lock | Resume a quick session (`cqr`) |

A Caps session names its tmux session after the project as soon as `c` lands in it. Remote sessions report back over ssh for hosts listed in [`borealis.claudeCaps.sshHosts`](/docs/borealis/options#borealis-claudecaps-sshhosts) (interactive ssh only; their sshd needs `AllowStreamLocalForwarding` and `StreamLocalBindUnlink`). Caps Lock no longer toggles capitals.
