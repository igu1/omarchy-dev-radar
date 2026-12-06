#!/usr/bin/env python3
"""Dev Radar data source: local dev servers and Docker containers as JSON.

Usage: radar.py [--all] [--brief]
  --all    include high/ephemeral ports and desktop apps (browsers, chat apps)
  --brief  skip Docker (cheap call used for the bar count)

Everything printed is plain data; the QML side renders it as plain text.
"""
import json
import os
import re
import shutil
import subprocess
import sys

# Desktop apps that open listening sockets but are not things you run while coding.
IGNORE = {
    "chrome", "chromium", "firefox", "brave", "spotify", "discord", "slack",
    "steam", "signal-desktop", "telegram-desktop", "zoom", "kdeconnectd",
    "localsend", "syncthing", "Xwayland", "pipewire", "wireplumber",
}
EPHEMERAL = 32768
MAX_ITEMS = 40
UID = os.getuid()


def clip(value, n=80):
    value = str(value or "")
    return value if len(value) <= n else value[: n - 1] + "…"


def run(cmd, timeout=2.5):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
        return out.returncode, out.stdout
    except (OSError, subprocess.TimeoutExpired):
        return 1, ""


def proc_info(pid):
    base = f"/proc/{pid}"
    try:
        if os.stat(base).st_uid != UID:
            return None
        with open(base + "/comm") as f:
            comm = f.read().strip()
        with open(base + "/cmdline", "rb") as f:
            cmdline = f.read().replace(b"\0", b" ").decode(errors="replace").strip()
        cwd = os.readlink(base + "/cwd")
    except OSError:
        return None
    home = os.path.expanduser("~")
    project = os.path.basename(cwd.rstrip("/")) if cwd not in ("/", home) else ""
    return {"name": comm, "cmd": cmdline, "cwd": cwd.replace(home, "~", 1), "project": project}


def servers(show_all):
    code, out = run(["ss", "-H", "-ltnp"])
    if code != 0:
        return []
    seen = {}
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 5:
            continue
        local = parts[3]
        m = re.search(r":(\d+)$", local)
        pm = re.search(r'pid=(\d+)', line)
        if not m or not pm:
            continue  # sockets of other users show no pid
        port, pid = int(m.group(1)), int(pm.group(1))
        if not show_all and port >= EPHEMERAL:
            continue
        key = (port, pid)
        if key in seen:
            continue
        info = proc_info(pid)
        if not info:
            continue
        if not show_all and info["name"].lower() in IGNORE:
            continue
        host = local[: local.rfind(":")].strip("[]")
        public = host in ("0.0.0.0", "::", "*")
        seen[key] = {
            "port": port,
            "pid": pid,
            "name": clip(info["name"], 24),
            "project": clip(info["project"], 32),
            "cwd": clip(info["cwd"], 120),
            "cmd": clip(info["cmd"], 160),
            "public": public,
        }
    return sorted(seen.values(), key=lambda s: s["port"])[:MAX_ITEMS]


def containers():
    if not shutil.which("docker"):
        return "missing", []
    code, out = run(["docker", "ps", "--format", "{{json .}}"], timeout=3)
    if code != 0:
        return "stopped", []
    items = []
    for line in out.splitlines()[:MAX_ITEMS]:
        try:
            c = json.loads(line)
        except ValueError:
            continue
        cid = str(c.get("ID", ""))
        if not re.fullmatch(r"[0-9a-f]{6,64}", cid):
            continue
        items.append({
            "id": cid,
            "name": clip(c.get("Names"), 40),
            "image": clip(c.get("Image"), 60),
            "status": clip(c.get("Status"), 40),
            "ports": clip(c.get("Ports"), 80),
        })
    return "running", items


# ---------------------------------------------------------------- vibe coding

# Executable name -> display name for AI coding agents.
AGENTS = {
    "claude": "Claude Code", "codex": "Codex", "opencode": "OpenCode",
    "aider": "Aider", "gemini": "Gemini", "cursor-agent": "Cursor Agent",
    "amp": "Amp", "goose": "Goose", "crush": "Crush", "qwen": "Qwen Code",
    "copilot": "Copilot", "kiro-cli": "Kiro", "droid": "Droid",
}
# Script paths that identify an agent started through node / bun / python.
AGENT_SCRIPTS = {
    "claude-code": "claude", "@openai/codex": "codex", "opencode": "opencode",
    "gemini-cli": "gemini", "aider": "aider", "@sourcegraph/amp": "amp",
    "qwen-code": "qwen", "@github/copilot": "copilot",
}
RUNTIMES = {"node", "bun", "deno", "python", "python3"}
# Helper processes an agent spawns that are not a coding session.
HELPER_ARGS = {"mcp", "mcp-server", "--chrome-native-host", "app-server", "daemon"}


def read_proc(pid):
    base = f"/proc/{pid}"
    try:
        if os.stat(base).st_uid != UID:
            return None
        with open(base + "/cmdline", "rb") as f:
            argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
        with open(base + "/stat") as f:
            ppid = int(f.read().rsplit(")", 1)[1].split()[1])
        cwd = os.readlink(base + "/cwd")
    except (OSError, ValueError, IndexError):
        return None
    return {"argv": argv, "ppid": ppid, "cwd": cwd}


def agent_of(argv):
    if not argv:
        return None
    exe = os.path.basename(argv[0])
    if exe in AGENTS:
        rest = argv[1:]
    elif exe in RUNTIMES and len(argv) > 1:
        script = argv[1]
        exe = next((a for k, a in AGENT_SCRIPTS.items() if k in script), None)
        if os.path.basename(script) in AGENTS:
            exe = os.path.basename(script)
        if not exe:
            return None
        rest = argv[2:]
    else:
        return None
    if rest and rest[0] in HELPER_ARGS or any(a in HELPER_ARGS for a in rest[:2]):
        return None
    return exe


def git_info(path):
    code, out = run(["git", "-C", path, "status", "--porcelain=v1", "-b"], timeout=1.5)
    if code != 0:
        return None
    lines = out.splitlines()
    branch = ""
    if lines and lines[0].startswith("## "):
        head = lines[0][3:]
        branch = head.split("...")[0].replace("No commits yet on ", "")
        lines = lines[1:]
    return {"branch": clip(branch, 40), "changed": len(lines)}


def windows_by_pid():
    code, out = run(["hyprctl", "clients", "-j"], timeout=1.5)
    try:
        return {int(c["pid"]): c["address"] for c in json.loads(out) if c.get("pid")} if code == 0 else {}
    except (ValueError, KeyError, TypeError):
        return {}


def window_for(pid, procs, windows):
    for _ in range(12):  # walk up to the terminal that owns the session
        if pid in windows:
            return windows[pid]
        info = procs.get(pid) or read_proc(pid)
        if not info or info["ppid"] <= 1:
            return ""
        pid = info["ppid"]
    return ""


def agents(full):
    procs = {}
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            info = read_proc(int(entry))
            if info:
                procs[int(entry)] = info
    found = {}
    for pid, info in procs.items():
        agent = agent_of(info["argv"])
        if not agent:
            continue
        parent = procs.get(info["ppid"])
        if parent and agent_of(parent["argv"]) == agent:
            continue  # a worker of an agent already counted
        key = (agent, info["cwd"])
        if key not in found:
            found[key] = {"pid": pid, "agent": agent, "cwd": info["cwd"]}
    home = os.path.expanduser("~")
    windows = windows_by_pid() if full else {}
    items = []
    for a in sorted(found.values(), key=lambda a: (a["agent"], a["cwd"])):
        cwd = a["cwd"]
        item = {
            "pid": a["pid"],
            "agent": AGENTS.get(a["agent"], a["agent"]),
            "project": clip(os.path.basename(cwd.rstrip("/")) if cwd not in ("/", home) else "~", 32),
            "cwd": clip(cwd.replace(home, "~", 1), 120),
            "path": cwd if len(cwd) < 4096 and os.path.isdir(cwd) else "",
        }
        if full:
            item["git"] = git_info(cwd)
            address = window_for(a["pid"], procs, windows)
            item["window"] = address if re.fullmatch(r"0x[0-9a-f]+", str(address)) else ""
        items.append(item)
    return items[:MAX_ITEMS]


def installed_agents():
    return [{"cmd": exe, "name": name} for exe, name in AGENTS.items() if shutil.which(exe)]


def main():
    args = set(sys.argv[1:])
    full = "--brief" not in args
    data = {"servers": servers("--all" in args), "agents": agents(full)}
    if full:
        data["docker"], data["containers"] = containers()
        data["installed"] = installed_agents()
    print(json.dumps(data))


if __name__ == "__main__":
    main()
