# Dev Radar

A compact developer menu bar item for the [Omarchy](https://omarchy.org/) shell.

One `</>` icon in the bar, with a count of what you have running. Click it for:

- **AI agents** – every running coding agent (Claude Code, Codex, OpenCode, Cursor Agent,
  Amp, Crush, Qwen Code, Copilot, Aider, Gemini, Goose, Kiro, Droid) with its project,
  git branch and number of changed files.
  - **Focus** jumps to the agent's terminal window.
  - **Review** opens `lazygit` in that project to see what the agent changed.
- **Dev servers** – local ports your own processes are listening on, with the process
  and project folder. **Open** opens `http://localhost:<port>`; **Stop** ends the process.
  Servers bound to all interfaces are tagged **LAN**. Hover for the full command.
- **Docker** – running containers with **Stop**, or a note when the daemon is off.
- **New session** – one button per installed agent; opens it in a new terminal in your
  projects folder.
- **Show all ports** (include browsers and high/ephemeral ports) and **Activity** (btop).

Stop actions ask for a second click within 4 seconds. Right-click the bar icon to open btop.

## Install

```bash
omarchy plugin add https://github.com/igu1/omarchy-dev-radar --enable
```

If the widget doesn't appear in the bar, place it and restart the shell:

```bash
omarchy bar put eesa.devradar
omarchy restart shell
```

### Manual install

```bash
git clone https://github.com/igu1/omarchy-dev-radar ~/.config/omarchy/plugins/eesa.devradar
omarchy-shell shell rescanPlugins
omarchy plugin enable eesa.devradar
omarchy bar put eesa.devradar
```

## Settings

Set these on the widget's entry in `~/.config/omarchy/shell.json`:

| Key           | Default  | What it does                                   |
|---------------|----------|------------------------------------------------|
| `showCount`   | `true`   | Show the agents + servers count next to the icon |
| `interval`    | `5`      | Bar refresh in seconds while the panel is closed |
| `projectsDir` | `~/Work` | Folder that **New session** agents start in    |

```json
{ "id": "eesa.devradar", "projectsDir": "~/Code", "interval": 10 }
```

## Requirements

- Omarchy with the Quickshell-based `omarchy-shell`
- `python3`, `ss` (iproute2), `git`
- Optional: `docker`, `lazygit`, `btop`, any of the AI coding agent CLIs

## How it works

`radar.py` reads `/proc`, `ss -ltnp`, `git status` and `docker ps` and prints JSON.
`Panel.qml` polls it (every `interval` seconds while closed, every 2 seconds while open)
and renders everything as plain text. Only processes owned by your user are shown, and
actions run as argument lists with validated PIDs, ports and container IDs – never
through a shell.

## Files

```
manifest.json   Plugin manifest (id: eesa.devradar)
Panel.qml       Bar icon and dropdown panel
radar.py        Data source: agents, dev servers, Docker
i18n/en.json    English strings (add other languages as i18n/<code>.json)
```

## License

MIT
