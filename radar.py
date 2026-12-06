#!/usr/bin/env python3
"""Dev Radar data source. Prints one JSON object.

Usage: radar.py [--brief] [--all] [--demo] [--projects DIR] [--github SECONDS]
  --brief          agents and dev servers only (the cheap call behind the bar icon)
  --all            include high/ephemeral ports and desktop apps in dev servers
  --demo           print made-up sample data (for screenshots)
  --projects DIR   folder scanned for git repos (default ~/Work)
  --github N       refresh pull requests at most every N seconds; 0 turns GitHub off

Agent activity is measured from CPU time of each agent's process tree between
calls, kept in $XDG_CACHE_HOME/devradar/state.json. Everything printed is plain
data; the QML side renders it as plain text.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import time

UID = os.getuid()
HOME = os.path.expanduser("~")
HZ = os.sysconf("SC_CLK_TCK")
NOW = time.time()
MAX_ITEMS = 40
EPHEMERAL = 32768
CACHE_DIR = os.path.join(os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache"), "devradar")
STATE_FILE = os.path.join(CACHE_DIR, "state.json")

BUSY_CPU = 2.0     # % of one core; idle agent TUIs sit well under 1%
BUSY_HOLD = 8      # seconds an agent stays "working" after its last busy sample
REPO_TTL = 15      # seconds between git scans of the projects folder

# Desktop apps that open listening sockets but are not things you run while coding.
IGNORE = {
    "chrome", "chromium", "firefox", "brave", "spotify", "discord", "slack",
    "steam", "signal-desktop", "telegram-desktop", "zoom", "kdeconnectd",
    "localsend", "syncthing", "xwayland", "pipewire", "wireplumber",
}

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

# Local databases and brokers: (name, port, binaries that mean it is installed).
SERVICES = [
    ("Postgres", 5432, ("postgres", "pg_ctl")),
    ("MySQL", 3306, ("mysqld", "mariadbd")),
    ("Redis", 6379, ("redis-server", "valkey-server")),
    ("MongoDB", 27017, ("mongod",)),
]


# ---------------------------------------------------------------- helpers

def clip(value, n=80):
    value = str(value if value is not None else "")
    return value if len(value) <= n else value[: n - 1] + "…"


def run(cmd, timeout=2.5, cwd=None):
    try:
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, cwd=cwd,
                             env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"})
        return out.returncode, out.stdout
    except (OSError, subprocess.TimeoutExpired):
        return 1, ""


def tilde(path):
    return path.replace(HOME, "~", 1) if path.startswith(HOME) else path


def project_of(cwd):
    return os.path.basename(cwd.rstrip("/")) if cwd not in ("/", HOME) else "~"


def load_state():
    try:
        with open(STATE_FILE) as f:
            data = json.load(f)
            return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save_state(state):
    try:
        os.makedirs(CACHE_DIR, exist_ok=True)
        tmp = f"{STATE_FILE}.{os.getpid()}"
        with open(tmp, "w") as f:
            json.dump(state, f)
        os.replace(tmp, STATE_FILE)
    except OSError:
        pass


# ---------------------------------------------------------------- processes

def read_proc(pid):
    base = f"/proc/{pid}"
    try:
        if os.stat(base).st_uid != UID:
            return None
        with open(base + "/stat") as f:
            fields = f.read().rsplit(")", 1)[1].split()
        with open(base + "/cmdline", "rb") as f:
            argv = [a.decode(errors="replace") for a in f.read().split(b"\0") if a]
        cwd = os.readlink(base + "/cwd")
    except (OSError, ValueError, IndexError):
        return None
    return {
        "argv": argv,
        "ppid": int(fields[1]),
        "ticks": int(fields[11]) + int(fields[12]),
        "start": int(fields[19]),
        "cwd": cwd,
    }


def all_procs():
    procs = {}
    for entry in os.listdir("/proc"):
        if entry.isdigit():
            info = read_proc(int(entry))
            if info:
                procs[int(entry)] = info
    children = {}
    for pid, info in procs.items():
        children.setdefault(info["ppid"], []).append(pid)
    return procs, children


def tree(pid, children):
    out, stack = [], [pid]
    while stack and len(out) < 500:
        p = stack.pop()
        out.append(p)
        stack.extend(children.get(p, []))
    return out


def rss_mb(pids):
    total = 0
    for p in pids:
        try:
            with open(f"/proc/{p}/status") as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        total += int(line.split()[1])
                        break
        except (OSError, ValueError):
            pass
    return round(total / 1024)


def system_uptime():
    try:
        with open("/proc/uptime") as f:
            return float(f.read().split()[0])
    except (OSError, ValueError):
        return 0.0


def hypr_windows():
    """pid -> window address, and the focused window address."""
    windows, active = {}, ""
    code, out = run(["hyprctl", "clients", "-j"], timeout=1.5)
    if code == 0:
        try:
            windows = {int(c["pid"]): c["address"] for c in json.loads(out) if c.get("pid")}
        except (ValueError, KeyError, TypeError):
            pass
    code, out = run(["hyprctl", "activewindow", "-j"], timeout=1.5)
    if code == 0:
        try:
            active = str(json.loads(out).get("address", ""))
        except (ValueError, AttributeError):
            pass
    return windows, active


def window_for(pid, procs, windows):
    for _ in range(12):  # walk up to the terminal that owns the process
        if pid in windows:
            address = str(windows[pid])
            return address if re.fullmatch(r"0x[0-9a-f]+", address) else ""
        info = procs.get(pid)
        if not info or info["ppid"] <= 1:
            return ""
        pid = info["ppid"]
    return ""


# ---------------------------------------------------------------- agents

def agent_of(argv):
    if not argv:
        return None
    exe = os.path.basename(argv[0])
    if exe in AGENTS:
        rest = argv[1:]
    elif exe in RUNTIMES and len(argv) > 1:
        script = argv[1]
        exe = os.path.basename(script) if os.path.basename(script) in AGENTS else \
            next((a for k, a in AGENT_SCRIPTS.items() if k in script), None)
        if not exe:
            return None
        rest = argv[2:]
    else:
        return None
    if any(a in HELPER_ARGS for a in rest[:2]):
        return None
    return exe


def git_status(path, timeout=1.5):
    code, out = run(["git", "-C", path, "status", "--porcelain=v1", "-b"], timeout=timeout)
    if code != 0:
        return None
    lines = out.splitlines()
    branch, ahead, behind, upstream = "", 0, 0, False
    if lines and lines[0].startswith("## "):
        head = lines.pop(0)[3:]
        name, _, rest = head.partition("...")
        branch = name.replace("No commits yet on ", "")
        upstream = bool(rest)
        m = re.search(r"ahead (\d+)", head)
        ahead = int(m.group(1)) if m else 0
        m = re.search(r"behind (\d+)", head)
        behind = int(m.group(1)) if m else 0
    return {"branch": clip(branch, 40), "changed": len(lines), "ahead": ahead,
            "behind": behind, "upstream": upstream}


def agents(procs, children, windows, active, state, full):
    found = {}
    for pid, info in procs.items():
        agent = agent_of(info["argv"])
        if not agent:
            continue
        parent = procs.get(info["ppid"])
        if parent and agent_of(parent["argv"]) == agent:
            continue  # a worker of an agent already counted
        key = (agent, info["cwd"])
        if key not in found or pid < found[key][0]:
            found[key] = (pid, agent)

    cpu_state = state.get("cpu", {}) if isinstance(state.get("cpu"), dict) else {}
    next_cpu = {}
    up = system_uptime()
    items = []
    for (agent, cwd), (pid, _) in sorted(found.items(), key=lambda kv: (kv[0][0], kv[0][1])):
        members = tree(pid, children)
        ticks = {str(p): procs[p]["ticks"] for p in members if p in procs}
        prev = cpu_state.get(str(pid)) or {}
        busy, cpu = False, 0.0
        if prev.get("ticks") and prev.get("t"):
            dt = max(0.5, NOW - float(prev["t"]))
            # Only pids present both times count, so a tool that just exited
            # doesn't read as negative work; a new child process is work.
            delta = sum(max(0, t - prev["ticks"].get(p, t)) for p, t in ticks.items())
            cpu = delta / HZ / dt * 100
            busy = cpu >= BUSY_CPU or any(p not in prev["ticks"] for p in ticks)
        last_busy = NOW if busy else float(prev.get("lastBusy", 0))
        busy_start = float(prev.get("busyStart", NOW if busy else 0))
        if busy and not (NOW - float(prev.get("lastBusy", 0)) < BUSY_HOLD):
            busy_start = NOW  # a new burst of work
        working = NOW - last_busy < BUSY_HOLD
        next_cpu[str(pid)] = {"ticks": ticks, "t": NOW, "lastBusy": last_busy, "busyStart": busy_start}

        window = window_for(pid, procs, windows)
        item = {
            "pid": pid,
            "agent": AGENTS.get(agent, agent),
            "project": clip(project_of(cwd), 32),
            "cwd": clip(tilde(cwd), 120),
            "path": cwd if len(cwd) < 4096 and os.path.isdir(cwd) else "",
            "state": "working" if working else "waiting",
            "streak": round(max(0, last_busy - busy_start)) if busy_start else 0,
            "idle": round(NOW - last_busy) if last_busy else -1,
            "uptime": round(max(0, up - procs[pid]["start"] / HZ)),
            "cpu": round(cpu, 1),
            "window": window,
            "focused": bool(window) and window == active,
        }
        if full:
            item["mem"] = rss_mb(members)
            item["git"] = git_status(cwd)
        items.append(item)
    state["cpu"] = next_cpu
    return items[:MAX_ITEMS]


def installed_agents():
    return [{"cmd": exe, "name": name} for exe, name in AGENTS.items() if shutil.which(exe)]


# ---------------------------------------------------------------- dev servers

def listening():
    code, out = run(["ss", "-H", "-ltnp"])
    rows = []
    if code != 0:
        return rows
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 5:
            continue
        local = parts[3]
        m = re.search(r":(\d+)$", local)
        if not m:
            continue
        pm = re.search(r"pid=(\d+)", line)
        rows.append((int(m.group(1)), int(pm.group(1)) if pm else 0, local[: local.rfind(":")].strip("[]")))
    return rows


def servers(rows, procs, windows, show_all, full):
    seen = {}
    for port, pid, host in rows:
        if not pid or pid not in procs or (not show_all and port >= EPHEMERAL):
            continue  # sockets of other users show no pid
        info = procs[pid]
        name = os.path.basename(info["argv"][0]) if info["argv"] else "?"
        try:
            with open(f"/proc/{pid}/comm") as f:
                name = f.read().strip() or name
        except OSError:
            pass
        if not show_all and name.lower() in IGNORE:
            continue
        key = (port, pid)
        if key in seen:
            seen[key]["public"] = seen[key]["public"] or host in ("0.0.0.0", "::", "*")
            continue
        seen[key] = {
            "port": port,
            "pid": pid,
            "name": clip(name, 24),
            "project": clip(project_of(info["cwd"]), 32),
            "cwd": clip(tilde(info["cwd"]), 120),
            "cmd": clip(" ".join(info["argv"]), 160),
            "public": host in ("0.0.0.0", "::", "*"),
            "window": window_for(pid, procs, windows) if full else "",
        }
    return sorted(seen.values(), key=lambda s: s["port"])[:MAX_ITEMS]


def lan_ip():
    code, out = run(["ip", "-4", "-o", "route", "get", "1.1.1.1"], timeout=1)
    m = re.search(r"\bsrc (\d+\.\d+\.\d+\.\d+)", out) if code == 0 else None
    return m.group(1) if m else ""


def services(rows):
    ports = {port for port, _, _ in rows}
    out = []
    for name, port, bins in SERVICES:
        up = port in ports
        if up or any(shutil.which(b) for b in bins):
            out.append({"name": name, "port": port, "up": up})
    return out


# ---------------------------------------------------------------- repos

def repos(projects_dir, state):
    cache = state.get("repos") if isinstance(state.get("repos"), dict) else {}
    if cache.get("dir") == projects_dir and NOW - float(cache.get("t", 0)) < REPO_TTL:
        return cache.get("data", [])
    found = []
    try:
        level1 = sorted(os.scandir(projects_dir), key=lambda e: e.name)
    except OSError:
        level1 = []
    for entry in level1:
        if not entry.is_dir() or entry.name.startswith("."):
            continue
        if os.path.exists(os.path.join(entry.path, ".git")):
            found.append(entry.path)
            continue
        try:  # one level deeper, e.g. ~/Work/<org>/<repo>
            for sub in os.scandir(entry.path):
                if sub.is_dir() and os.path.exists(os.path.join(sub.path, ".git")):
                    found.append(sub.path)
        except OSError:
            pass
        if len(found) >= MAX_ITEMS:
            break
    data = []
    for path in found[:MAX_ITEMS]:
        status = git_status(path, timeout=2)
        if not status:
            continue
        try:
            mtime = max(os.path.getmtime(os.path.join(path, ".git", f)) for f in ("HEAD", "index")
                        if os.path.exists(os.path.join(path, ".git", f)))
        except (OSError, ValueError):
            mtime = 0
        data.append({"name": clip(os.path.basename(path), 32), "path": path, "cwd": clip(tilde(path), 120),
                     "mtime": round(mtime), **status})
    data.sort(key=lambda r: -r["mtime"])
    state["repos"] = {"t": NOW, "dir": projects_dir, "data": data}
    return data


# ---------------------------------------------------------------- GitHub

PR_QUERY = """
query {
  mine: search(query: "is:pr is:open archived:false author:@me sort:updated-desc", type: ISSUE, first: 8) { nodes { ...pr } }
  review: search(query: "is:pr is:open archived:false review-requested:@me sort:updated-desc", type: ISSUE, first: 8) { nodes { ...pr } }
}
fragment pr on PullRequest {
  number title url isDraft reviewDecision
  repository { nameWithOwner }
  commits(last: 1) { nodes { commit { statusCheckRollup { state } } } }
}
"""
CHECK_STATES = {"SUCCESS", "FAILURE", "ERROR", "PENDING", "EXPECTED"}
REVIEW_STATES = {"APPROVED", "CHANGES_REQUESTED", "REVIEW_REQUIRED"}


def pr_item(node):
    if not isinstance(node, dict) or not node.get("url"):
        return None
    url = str(node["url"])
    if not re.fullmatch(r"https://github\.com/[\w.-]+/[\w.-]+/pull/\d+", url):
        return None
    try:
        check = node["commits"]["nodes"][0]["commit"]["statusCheckRollup"]["state"]
    except (KeyError, IndexError, TypeError):
        check = None
    return {
        "repo": clip((node.get("repository") or {}).get("nameWithOwner", ""), 48),
        "number": int(node.get("number") or 0),
        "title": clip(node.get("title"), 120),
        "url": url,
        "draft": node.get("isDraft") is True,
        "checks": check if check in CHECK_STATES else "",
        "review": node.get("reviewDecision") if node.get("reviewDecision") in REVIEW_STATES else "",
    }


def pull_requests(refresh, state):
    if refresh <= 0:
        return {"state": "off", "mine": [], "review": []}
    cache = state.get("prs") if isinstance(state.get("prs"), dict) else {}
    if NOW - float(cache.get("t", 0)) < refresh and cache.get("data"):
        return cache["data"]
    if not shutil.which("gh"):
        data = {"state": "missing", "mine": [], "review": []}
    else:
        code, out = run(["gh", "api", "graphql", "-f", "query=" + PR_QUERY], timeout=8)
        try:
            payload = json.loads(out)["data"] if code == 0 else None
        except (ValueError, KeyError, TypeError):
            payload = None
        if payload is None:
            data = {"state": "error", "mine": [], "review": []}
        else:
            data = {
                "state": "ok",
                "mine": [p for p in (pr_item(n) for n in (payload.get("mine") or {}).get("nodes", [])) if p],
                "review": [p for p in (pr_item(n) for n in (payload.get("review") or {}).get("nodes", [])) if p],
            }
    state["prs"] = {"t": NOW, "data": data}
    return data


# ---------------------------------------------------------------- Docker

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
        labels = dict(kv.split("=", 1) for kv in str(c.get("Labels", "")).split(",") if "=" in kv)
        items.append({
            "id": cid,
            "name": clip(c.get("Names"), 40),
            "project": clip(labels.get("com.docker.compose.project", ""), 32),
            "service": clip(labels.get("com.docker.compose.service", ""), 32),
            "image": clip(c.get("Image"), 60),
            "status": clip(c.get("Status"), 40),
            "ports": clip(c.get("Ports"), 80),
        })
    items.sort(key=lambda c: (c["project"] == "", c["project"], c["service"] or c["name"]))
    return "running", items


# ---------------------------------------------------------------- demo

def demo(full):
    data = {
        "agents": [
            {"pid": 101, "agent": "Claude Code", "project": "storefront", "cwd": "~/Work/storefront", "path": "",
             "state": "waiting", "streak": 95, "idle": 12, "uptime": 2700, "cpu": 0.4, "mem": 412, "window": "",
             "focused": False, "git": {"branch": "feat/checkout", "changed": 7, "ahead": 2, "behind": 0, "upstream": True}},
            {"pid": 102, "agent": "Codex", "project": "api", "cwd": "~/Work/api", "path": "",
             "state": "working", "streak": 40, "idle": 0, "uptime": 860, "cpu": 6.3, "mem": 238, "window": "",
             "focused": False, "git": {"branch": "main", "changed": 2, "ahead": 0, "behind": 0, "upstream": True}},
        ],
        "servers": [
            {"port": 3000, "pid": 201, "name": "node", "project": "storefront", "cwd": "~/Work/storefront",
             "cmd": "next dev", "public": False, "window": ""},
            {"port": 5173, "pid": 202, "name": "node", "project": "dashboard", "cwd": "~/Work/dashboard",
             "cmd": "vite --host", "public": True, "window": ""},
            {"port": 8000, "pid": 203, "name": "python3", "project": "api", "cwd": "~/Work/api",
             "cmd": "uvicorn app:app --reload", "public": False, "window": ""},
        ],
    }
    if full:
        data.update({
            "demo": True,
            "lan": "192.168.1.20",
            "installed": [{"cmd": c, "name": AGENTS[c]} for c in ("claude", "codex", "opencode", "gemini")],
            "repos": [
                {"name": "storefront", "path": "", "cwd": "~/Work/storefront", "mtime": 3, "branch": "feat/checkout",
                 "changed": 7, "ahead": 2, "behind": 0, "upstream": True},
                {"name": "dotfiles", "path": "", "cwd": "~/Work/dotfiles", "mtime": 2, "branch": "main",
                 "changed": 0, "ahead": 0, "behind": 3, "upstream": True},
                {"name": "api", "path": "", "cwd": "~/Work/api", "mtime": 1, "branch": "main",
                 "changed": 2, "ahead": 0, "behind": 0, "upstream": True},
            ],
            "prs": {"state": "ok", "mine": [
                {"repo": "acme/storefront", "number": 482, "title": "Checkout: Apple Pay and saved cards",
                 "url": "https://github.com/acme/storefront/pull/482", "draft": False, "checks": "FAILURE", "review": "CHANGES_REQUESTED"},
                {"repo": "acme/api", "number": 91, "title": "Rate limit the public endpoints",
                 "url": "https://github.com/acme/api/pull/91", "draft": False, "checks": "SUCCESS", "review": "APPROVED"},
            ], "review": [
                {"repo": "acme/dashboard", "number": 57, "title": "Dark mode for charts",
                 "url": "https://github.com/acme/dashboard/pull/57", "draft": False, "checks": "PENDING", "review": "REVIEW_REQUIRED"},
            ]},
            "docker": "running",
            "containers": [
                {"id": "a1b2c3d4e5f6", "name": "storefront-db-1", "project": "storefront", "service": "db",
                 "image": "postgres:17", "status": "Up 2 hours (healthy)", "ports": "5432->5432/tcp"},
                {"id": "b2c3d4e5f6a1", "name": "storefront-cache-1", "project": "storefront", "service": "cache",
                 "image": "redis:7", "status": "Up 2 hours", "ports": "6379->6379/tcp"},
            ],
            "services": [{"name": "Postgres", "port": 5432, "up": True}, {"name": "Redis", "port": 6379, "up": True},
                         {"name": "MySQL", "port": 3306, "up": False}],
        })
    return data


# ---------------------------------------------------------------- main

def option(args, name, default):
    if name in args:
        i = args.index(name)
        if i + 1 < len(args):
            return args[i + 1]
    return default


def main():
    args = sys.argv[1:]
    full = "--brief" not in args
    if "--demo" in args:
        print(json.dumps(demo(full)))
        return
    projects_dir = os.path.expanduser(option(args, "--projects", "~/Work"))
    try:
        github = int(option(args, "--github", "120"))
    except ValueError:
        github = 120

    state = load_state()
    procs, children = all_procs()
    windows, active = hypr_windows()
    rows = listening()
    data = {
        "agents": agents(procs, children, windows, active, state, full),
        "servers": servers(rows, procs, windows, "--all" in args, full),
    }
    if full:
        data["lan"] = lan_ip()
        data["installed"] = installed_agents()
        data["services"] = services(rows)
        data["docker"], data["containers"] = containers()
        data["repos"] = repos(projects_dir, state)
        data["prs"] = pull_requests(github, state)
    save_state(state)
    print(json.dumps(data))


if __name__ == "__main__":
    main()
