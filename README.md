# Dev Radar

A compact developer menu bar item for the [Omarchy](https://omarchy.org/) shell, built
for vibe coding: keep an eye on your AI agents, pull requests, repos, dev servers and
containers from one `</>` icon.

The bar shows how many agents and dev servers are running, and **lights up when an
agent has finished and is waiting for you**. Click it (or press `Super + Shift + D`
after adding the shortcut below) for a panel of folding sections. Each one sums
itself up in a single line when folded and opens by itself when something needs you.

| Section | What you see | Actions |
|---|---|---|
| **AI agents** | Every running coding agent (Claude Code, Codex, OpenCode, Cursor Agent, Amp, Crush, Qwen Code, Copilot, Aider, Gemini, Goose, Kiro, Droid): project, working / idle / *waiting for you*, git branch and changes, uptime, CPU, memory | Focus its terminal · review its changes in lazygit |
| **Pull requests** | Your open PRs and reviews requested from you, most urgent first, with CI ✓ ✗ ◷ and review state | Open in the browser · +N more on GitHub |
| **Repos** | Git repos in your projects folder with uncommitted, unpushed or unpulled work | Pull (fast-forward) · Push · lazygit |
| **Dev servers** | Local ports your processes listen on: port, process, project, **LAN** when reachable from your network. Find a port or process by typing | Open · copy URL (right-click: LAN URL) · show its terminal · stop |
| **Docker & databases** | Postgres, MySQL, Redis and MongoDB status; running containers grouped by Compose project | Follow logs · restart · stop |
| **New session** | Every installed agent CLI, and your recent repos as targets | Start an agent in a new terminal in the chosen project |

Stop and restart ask for a second click within 4 seconds. Right-click the bar icon to
open btop.

### How "waiting for you" works

Agents don't report their state, so Dev Radar watches the CPU time of each agent's
process tree. An agent that worked for 10 seconds or more and then went quiet for
8 seconds is waiting for you, unless its terminal is the window you're already
looking at. You get a desktop notification and the bar icon turns your theme's
urgent color until you open the panel; the row stays marked until you focus the
agent or it starts working again.

## Install

```bash
omarchy plugin add https://github.com/igu1/omarchy-dev-radar --enable
```

If the widget doesn't appear in the bar, place it and restart the shell:

```bash
omarchy bar put eesa.devradar
omarchy restart shell
```

Optional keyboard shortcut, in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + SHIFT + D", "Dev Radar", { panel = "eesa.devradar" })
```

Update later with `omarchy plugin update eesa.devradar`.

### Manual install

```bash
git clone https://github.com/igu1/omarchy-dev-radar ~/.config/omarchy/plugins/eesa.devradar
omarchy-shell shell rescanPlugins
omarchy plugin enable eesa.devradar
omarchy bar put eesa.devradar
```

## Settings

Set with `omarchy bar set eesa.devradar <key> <value> --json`, or on the widget's
entry in `~/.config/omarchy/shell.json`:

| Key           | Default  | What it does |
|---------------|----------|--------------|
| `showCount`   | `true`   | Show the agents + servers count next to the icon |
| `notify`      | `true`   | Desktop notification when an agent is waiting for you |
| `interval`    | `5`      | Bar refresh in seconds while the panel is closed (every 2 s while open) |
| `projectsDir` | `~/Work` | Folder scanned for git repos (two levels deep) and where new sessions start |
| `github`      | `120`    | Refresh pull requests at most every N seconds; `0` turns GitHub off |
| `demo`        | `false`  | Sample data with actions disabled, for screenshots |

```json
{ "id": "eesa.devradar", "projectsDir": "~/Code", "github": 300 }
```

## Network use

The only network access is the pull request section: one `gh api graphql` call made
with your existing `gh` login, once when the shell starts and then at most every
`github` seconds while the panel is open. Set `github` to `0` to turn it off. Dev Radar never runs `git fetch`;
ahead/behind counts are against your last fetch.

## Requirements

- Omarchy with the Quickshell-based `omarchy-shell`
- `python3`, `ss` (iproute2), `git`, `hyprctl`
- Optional: `gh` (pull requests), `docker`, `lazygit`, `btop`, `wl-copy`,
  `notify-send`, and any AI coding agent CLIs

## How it works

`radar.py` reads `/proc`, `ss -ltnp`, `git status`, `docker ps`, `hyprctl clients`
and `gh api graphql`, and prints JSON. CPU samples, the repo scan (every 15 s) and
pull requests are cached in `~/.cache/devradar/state.json`, so the bar's refresh
stays cheap (~0.15 s). `Panel.qml` renders everything as plain text. Only your own
user's processes are shown, and every action runs as an argument list with
validated PIDs, ports, container IDs and URLs, never through a shell.

## Languages

English, Spanish, German, French, Brazilian Portuguese, Japanese and Simplified
Chinese, following the language picked in Omarchy's setup. Add one by copying
`i18n/en.json` to `i18n/<code>.json` (codes as in Omarchy's
`default/i18n/locales.json`) and translating the values.

## Files

```
manifest.json   Plugin manifest (id: eesa.devradar) and settings schema
Panel.qml       Bar icon and dropdown panel
radar.py        Data source: agents, servers, repos, pull requests, Docker, databases
i18n/*.json     Translations
```

## License

MIT
