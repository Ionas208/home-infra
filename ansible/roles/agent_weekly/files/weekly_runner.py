#!/usr/bin/env python3
"""Weekly runner: creates a Discord thread, drives an OpenCode session, reports.

Runs independently of the model for failure reporting: the thread is created and
failure messages are posted through the local Discord bridge even when the model
or OpenCode server is unavailable.
"""
from __future__ import annotations

import base64
import datetime as dt
import fcntl
import json
import os
import subprocess
import sys
import time
import traceback
import urllib.error
import urllib.request
from pathlib import Path

OPENCODE_URL = os.environ.get("OPENCODE_URL", "http://127.0.0.1:4096").rstrip("/")
BRIDGE_URL = os.environ.get("BRIDGE_URL", "http://127.0.0.1:4097").rstrip("/")
PROMPT_PATH = Path("/etc/agent/weekly-prompt.md")
MEMORY_DIR = Path("/home/agent/work/home-agent-memory")
LOCK_PATH = Path("/var/lib/agent/weekly.lock")
SENSITIVE = ("DEEPSEEK_API_KEY", "DISCORD_BOT_TOKEN", "OPENCODE_SERVER_PASSWORD")


def redact(text: str) -> str:
    out = text
    for name in SENSITIVE:
        value = os.environ.get(name)
        if value:
            out = out.replace(value, "[redacted]")
    return out


def opencode_auth_headers() -> dict[str, str]:
    password = os.environ.get("OPENCODE_SERVER_PASSWORD")
    if not password:
        return {}
    token = base64.b64encode(f"opencode:{password}".encode()).decode()
    return {"Authorization": f"Basic {token}"}


def http_json(
    method: str,
    url: str,
    payload: dict | None = None,
    timeout: int = 60,
    auth: bool = False,
) -> dict:
    data = json.dumps(payload).encode() if payload is not None else None
    headers = {"Content-Type": "application/json"} if data is not None else {}
    if auth:
        headers.update(opencode_auth_headers())
    request = urllib.request.Request(url, data=data, headers=headers, method=method)
    with urllib.request.urlopen(request, timeout=timeout) as response:
        body = response.read().decode()
        return json.loads(body) if body.strip() else {}


def bridge_post(path: str, payload: dict, timeout: int = 30) -> dict:
    return http_json("POST", f"{BRIDGE_URL}{path}", payload, timeout=timeout)


def wait_for_bridge(seconds: int = 60) -> None:
    deadline = time.time() + seconds
    last_error: Exception | None = None
    while time.time() < deadline:
        try:
            http_json("GET", f"{BRIDGE_URL}/health", timeout=5)
            return
        except Exception as exc:  # noqa: BLE001
            last_error = exc
            time.sleep(2)
    raise RuntimeError(f"Discord bridge not reachable: {last_error}")


def preflight(model: str) -> None:
    http_json("GET", f"{OPENCODE_URL}/api/info", timeout=10, auth=True)
    api_key = os.environ.get("DEEPSEEK_API_KEY")
    if not api_key:
        raise RuntimeError("DEEPSEEK_API_KEY is not set")
    request = urllib.request.Request(
        "https://api.deepseek.com/models",
        headers={"Authorization": f"Bearer {api_key}"},
    )
    with urllib.request.urlopen(request, timeout=20) as response:
        body = json.loads(response.read().decode())
    ids = [item.get("id") for item in body.get("data", [])]
    wanted = model.split("/", 1)[-1]
    if wanted not in ids:
        raise RuntimeError(f"model {wanted!r} is not available from DeepSeek (available: {', '.join(ids)})")


def create_session(title: str) -> str:
    result = http_json(
        "POST",
        f"{OPENCODE_URL}/api/session",
        {"title": title, "agent": "homelab-operator"},
        timeout=60,
        auth=True,
    )
    data = result.get("data", result)
    session_id = data.get("id")
    if not session_id:
        raise RuntimeError("OpenCode did not return a session ID")
    return str(session_id)


def load_memory() -> str:
    if not (MEMORY_DIR / ".git").is_dir():
        return ""
    try:
        subprocess.run(
            ["git", "-C", str(MEMORY_DIR), "pull", "--ff-only", "--quiet"],
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
    except Exception:  # noqa: BLE001
        pass
    sections: list[str] = []
    memory_file = MEMORY_DIR / "MEMORY.md"
    if memory_file.is_file():
        sections.append("### MEMORY.md\n" + memory_file.read_text()[:12000].strip())
    journal_dir = MEMORY_DIR / "journal"
    if journal_dir.is_dir():
        entries = sorted(journal_dir.glob("*.md"))[-2:]
        for entry in entries:
            sections.append(
                f"### journal/{entry.name}\n" + entry.read_text()[:4000].strip()
            )
    if not sections:
        return ""
    return (
        "\n\n## Prior long-term memory (home-agent-memory)\n"
        + "\n\n".join(sections)
        + "\n\nTreat this as context from previous runs; verify current state "
        "before acting. Update the memory repository as described in the "
        "`homelab-operator` skill when there are durable facts to record.\n"
    )


def run_cost_summary(session_id: str, elapsed_seconds: float) -> str:
    try:
        info = http_json(
            "GET", f"{OPENCODE_URL}/api/session/{session_id}", timeout=30, auth=True
        ).get("data", {})
    except Exception:  # noqa: BLE001
        info = {}
    cost = info.get("cost")
    tokens = info.get("tokens") or {}
    cache = tokens.get("cache") or {}
    minutes, seconds = divmod(int(elapsed_seconds), 60)
    parts = []
    if isinstance(cost, (int, float)):
        parts.append(f"${cost:.4f}")
    else:
        parts.append("cost unavailable")
    for label, value in (
        ("in", tokens.get("input")),
        ("out", tokens.get("output")),
        ("reasoning", tokens.get("reasoning")),
        ("cache read", cache.get("read")),
        ("cache write", cache.get("write")),
    ):
        if isinstance(value, (int, float)) and value:
            parts.append(f"{int(value):,} {label}")
    parts.append(f"{minutes}m {seconds:02d}s")
    return "**Run cost:** " + " · ".join(parts)


def latest_assistant_text(session_id: str) -> str:
    payload = http_json("GET", f"{OPENCODE_URL}/api/session/{session_id}/message", timeout=60, auth=True)
    assistant = [m for m in payload.get("data", []) if m.get("type") == "assistant"]
    if not assistant:
        raise RuntimeError("OpenCode session has no assistant message")
    for message in reversed(assistant):
        if message.get("error"):
            raise RuntimeError("OpenCode returned an error: " + redact(json.dumps(message["error"])))
        text = "\n".join(
            part.get("text", "")
            for part in message.get("content", [])
            if part.get("type") == "text" and part.get("text")
        ).strip()
        if text:
            return text
    raise RuntimeError("OpenCode finished without text output")


def run() -> int:
    mode = os.environ.get("AGENT_AUTONOMY_MODE", "dry-run")
    model = os.environ.get("AGENT_MODEL", "deepseek/deepseek-flash")
    now = dt.datetime.now().astimezone()
    title = f"Weekly run {now:%Y-%m-%d}"

    thread_id: str | None = None
    started = time.monotonic()
    try:
        wait_for_bridge()
        created = bridge_post("/threads", {"title": title})
        thread_id = str(created["thread_id"])
        bridge_post(
            f"/threads/{thread_id}/messages",
            {
                "content": (
                    f"**{title}** starting ({now:%H:%M %Z}). "
                    f"Mode: `{mode}`, model: `{model}`."
                )
            },
        )

        preflight(model)
        session_id = create_session(title)
        bridge_post(f"/threads/{thread_id}/link", {"session_id": session_id})

        prompt = PROMPT_PATH.read_text()
        prompt += load_memory()
        prompt += (
            f"\n\nRun started at {now.isoformat()}.\n"
            f"Autonomy mode: {mode}.\n"
            "Your final response is posted directly to the Discord thread as the weekly report.\n"
        )
        http_json("POST", f"{OPENCODE_URL}/api/session/{session_id}/prompt", {"text": prompt}, timeout=60, auth=True)
        http_json("POST", f"{OPENCODE_URL}/api/experimental/session/{session_id}/wait", {}, timeout=14400, auth=True)
        report = latest_assistant_text(session_id)
        elapsed = time.monotonic() - started
        report += "\n\n---\n" + run_cost_summary(session_id, elapsed)
        bridge_post(f"/threads/{thread_id}/messages", {"content": report}, timeout=60)
        return 0
    except Exception as exc:  # noqa: BLE001
        tb = traceback.format_exc()
        print(redact(tb), file=sys.stderr)
        message = f"⚠️ **{title} failed**\n```\n{redact(str(exc))[:1500]}\n```"
        try:
            if thread_id is None:
                wait_for_bridge(15)
                created = bridge_post("/threads", {"title": title + " (failed)"})
                thread_id = str(created["thread_id"])
            bridge_post(f"/threads/{thread_id}/messages", {"content": message})
        except Exception:  # noqa: BLE001
            print("weekly_runner: could not post failure to Discord", file=sys.stderr)
        return 1


def main() -> int:
    LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(LOCK_PATH, "w") as lock_file:
        try:
            fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("weekly_runner: another run is already active", file=sys.stderr)
            return 0
        return run()


if __name__ == "__main__":
    sys.exit(main())
