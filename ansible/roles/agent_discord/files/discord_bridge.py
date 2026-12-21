#!/usr/bin/env python3
"""Discord bot + local bridge between report threads and OpenCode sessions.

The runner and the bridge share a loopback-only HTTP API on 127.0.0.1:4097.
Incoming Discord messages in a linked thread are forwarded to the matching
OpenCode session; replies are posted back into the thread.
"""
from __future__ import annotations

import asyncio
import base64
import json
import logging
import os
import sys
from pathlib import Path

import aiohttp
from aiohttp import web
import discord

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("agent-discord-bridge")

TOKEN = os.environ["DISCORD_BOT_TOKEN"]
CHANNEL_ID = int(os.environ["DISCORD_CHANNEL_ID"])
ALLOWED_USER_ID = int(os.environ["DISCORD_ALLOWED_USER_ID"])
OPENCODE_URL = os.environ.get("OPENCODE_URL", "http://127.0.0.1:4096").rstrip("/")
BRIDGE_HOST = "127.0.0.1"
BRIDGE_PORT = int(os.environ.get("BRIDGE_PORT", "4097"))
STATE_FILE = Path(os.environ.get("BRIDGE_STATE_FILE", "/var/lib/agent-bridge/links.json"))

SENSITIVE_ENV = ("DEEPSEEK_API_KEY", "DISCORD_BOT_TOKEN", "OPENCODE_SERVER_PASSWORD")
SECRET_REPLACEMENTS = [os.environ[k] for k in SENSITIVE_ENV if os.environ.get(k)]

intents = discord.Intents.default()
intents.message_content = True
client = discord.Client(intents=intents)
ready_event = asyncio.Event()
thread_locks: dict[str, asyncio.Lock] = {}
links: dict[str, str] = {}


def redact(text: str) -> str:
    out = text
    for value in SECRET_REPLACEMENTS:
        if value:
            out = out.replace(value, "[redacted]")
    return out


def load_links() -> None:
    global links
    try:
        if STATE_FILE.is_file():
            data = json.loads(STATE_FILE.read_text())
            if isinstance(data, dict):
                links = {str(k): str(v) for k, v in data.items()}
    except Exception as exc:  # noqa: BLE001
        log.warning("could not load links file: %s", exc)
        links = {}


def save_links() -> None:
    try:
        STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
        tmp = STATE_FILE.with_suffix(".tmp")
        tmp.write_text(json.dumps(links, indent=2, sort_keys=True) + "\n")
        os.chmod(tmp, 0o600)
        tmp.replace(STATE_FILE)
    except Exception as exc:  # noqa: BLE001
        log.warning("could not save links file: %s", exc)


def split_message(text: str, limit: int = 1900) -> list[str]:
    text = text.strip() or "(empty response)"
    chunks: list[str] = []
    while len(text) > limit:
        cut = text.rfind("\n", 0, limit)
        if cut < limit // 2:
            cut = limit
        chunks.append(text[:cut].rstrip())
        text = text[cut:].lstrip()
    if text:
        chunks.append(text)
    return chunks


async def send_chunks(target, text: str) -> None:
    for chunk in split_message(text):
        await target.send(chunk, allowed_mentions=discord.AllowedMentions.none())


async def get_thread(thread_id: int) -> discord.Thread:
    channel = client.get_channel(thread_id)
    if channel is None:
        channel = await client.fetch_channel(thread_id)
    if not isinstance(channel, discord.Thread):
        raise RuntimeError("channel is not a thread")
    return channel


async def create_thread(title: str) -> discord.Thread:
    await asyncio.wait_for(ready_event.wait(), timeout=30)
    channel = client.get_channel(CHANNEL_ID)
    if channel is None:
        channel = await client.fetch_channel(CHANNEL_ID)
    title = title[:95]
    if isinstance(channel, discord.ForumChannel):
        thread = await channel.create_thread(
            name=title,
            auto_archive_duration=10080,
            content="Weekly run thread",
        )
    elif isinstance(channel, discord.TextChannel):
        thread = await channel.create_thread(
            name=title,
            type=discord.ChannelType.public_thread,
            auto_archive_duration=10080,
        )
    else:
        raise RuntimeError("configured Discord channel is neither text nor forum")
    return thread


def opencode_headers() -> dict[str, str]:
    password = os.environ.get("OPENCODE_SERVER_PASSWORD")
    if not password:
        return {}
    token = base64.b64encode(f"opencode:{password}".encode()).decode()
    return {"Authorization": f"Basic {token}"}


async def opencode_post(path: str, payload: dict | None = None, timeout: int = 60) -> dict:
    url = f"{OPENCODE_URL}{path}"
    to = aiohttp.ClientTimeout(total=timeout)
    async with aiohttp.ClientSession(timeout=to) as session:
        async with session.post(url, json=payload or {}, headers=opencode_headers()) as resp:
            body = await resp.text()
            if resp.status < 200 or resp.status >= 300:
                raise RuntimeError(f"OpenCode {path} returned HTTP {resp.status}: {body[:300]}")
            if not body.strip():
                return {}
            try:
                return json.loads(body)
            except json.JSONDecodeError:
                return {"raw": body}


async def opencode_get(path: str, timeout: int = 60) -> dict:
    url = f"{OPENCODE_URL}{path}"
    to = aiohttp.ClientTimeout(total=timeout)
    async with aiohttp.ClientSession(timeout=to) as session:
        async with session.get(url, headers=opencode_headers()) as resp:
            body = await resp.text()
            if resp.status < 200 or resp.status >= 300:
                raise RuntimeError(f"OpenCode {path} returned HTTP {resp.status}: {body[:300]}")
            return json.loads(body) if body.strip() else {}


def message_ids(messages_payload: dict) -> set[str]:
    return {str(m.get("id")) for m in messages_payload.get("data", []) if m.get("id")}


def assistant_texts(messages_payload: dict, exclude_ids: set[str]) -> list[str]:
    replies: list[str] = []
    for message in messages_payload.get("data", []):
        if message.get("type") != "assistant":
            continue
        if str(message.get("id")) in exclude_ids:
            continue
        if message.get("error"):
            replies.append(f"OpenCode error: {redact(json.dumps(message['error']))}")
            continue
        text = "\n".join(
            part.get("text", "")
            for part in message.get("content", [])
            if part.get("type") == "text" and part.get("text")
        ).strip()
        if text:
            replies.append(text)
    return replies


async def forward_to_opencode(session_id: str, text: str, timeout: int = 7200) -> str:
    before = message_ids(await opencode_get(f"/api/session/{session_id}/message"))
    await opencode_post(f"/api/session/{session_id}/prompt", {"text": text})
    await opencode_post(f"/api/experimental/session/{session_id}/wait", timeout=timeout)
    after = await opencode_get(f"/api/session/{session_id}/message")
    replies = assistant_texts(after, before)
    if not replies:
        raise RuntimeError("OpenCode finished without an assistant reply")
    return replies[-1]


async def handle_user_reply(message: discord.Message, session_id: str) -> None:
    thread_id = str(message.channel.id)
    lock = thread_locks.setdefault(thread_id, asyncio.Lock())
    async with lock:
        ack = None
        try:
            ack = await message.channel.send("Working…", allowed_mentions=discord.AllowedMentions.none())
            reply = await forward_to_opencode(session_id, message.content)
            await ack.delete()
            ack = None
            await send_chunks(message.channel, reply)
        except Exception as exc:  # noqa: BLE001
            log.exception("failed handling Discord reply")
            error = f"Failed to run that request: {redact(str(exc))}"
            try:
                if ack is not None:
                    await ack.edit(content=error[:1900])
                else:
                    await send_chunks(message.channel, error)
            except Exception:  # noqa: BLE001
                log.exception("failed posting error to Discord")


@client.event
async def on_ready() -> None:
    ready_event.set()
    log.info("Discord bot connected as %s", client.user)


@client.event
async def on_message(message: discord.Message) -> None:
    if message.author.bot:
        return
    if message.author.id != ALLOWED_USER_ID:
        return
    if not isinstance(message.channel, discord.Thread):
        return
    if message.channel.parent_id != CHANNEL_ID:
        return
    session_id = links.get(str(message.channel.id))
    if not session_id:
        return
    if not message.content.strip():
        await send_chunks(message.channel, "I can only read text messages in this thread.")
        return
    asyncio.create_task(handle_user_reply(message, session_id))


async def handle_health(_: web.Request) -> web.Response:
    return web.json_response({"ok": True, "bot_ready": ready_event.is_set()})


async def handle_create_thread(request: web.Request) -> web.Response:
    data = await request.json()
    title = str(data.get("title") or "Weekly run")
    thread = await create_thread(title)
    return web.json_response({"thread_id": str(thread.id), "title": thread.name})


async def handle_link(request: web.Request) -> web.Response:
    thread_id = request.match_info["thread_id"]
    data = await request.json()
    session_id = str(data["session_id"])
    links[thread_id] = session_id
    save_links()
    return web.json_response({"ok": True})


async def handle_post_message(request: web.Request) -> web.Response:
    thread_id = request.match_info["thread_id"]
    data = await request.json()
    content = str(data.get("content") or "")
    thread = await get_thread(int(thread_id))
    await send_chunks(thread, content)
    return web.json_response({"ok": True})


app = web.Application()
app.router.add_get("/health", handle_health)
app.router.add_post("/threads", handle_create_thread)
app.router.add_post("/threads/{thread_id}/link", handle_link)
app.router.add_post("/threads/{thread_id}/messages", handle_post_message)


async def main() -> None:
    load_links()
    runner = web.AppRunner(app)
    await runner.setup()
    site = web.TCPSite(runner, BRIDGE_HOST, BRIDGE_PORT)
    await site.start()
    log.info("bridge listening on %s:%s", BRIDGE_HOST, BRIDGE_PORT)
    try:
        await client.start(TOKEN)
    finally:
        await runner.cleanup()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
