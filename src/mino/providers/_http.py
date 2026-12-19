"""Small shared HTTP helpers for adapters (httpx only, no vendor SDKs)."""

from __future__ import annotations

import asyncio
import json
import time
from typing import Any, AsyncIterator

import httpx

from ..config import _is_loopback
from ..redact import redact_provider_text
from .base import ProviderError, StreamTiming, parse_retry_after

DEFAULT_TIMEOUT = httpx.Timeout(connect=10.0, read=60.0, write=30.0, pool=10.0)
# A model server on this computer (Ollama, LM Studio, vLLM...) may need well
# over a minute before its first token on a modest GPU or the CPU, most of it
# reading a large screenshot (public #1225). Nothing is billed and nothing
# leaves the machine, so it gets longer; the task's own time limit
# (max_seconds) still ends a run that takes too long.
LOCAL_TIMEOUT = httpx.Timeout(connect=10.0, read=300.0, write=30.0, pool=10.0)


def timeout_for(url: str) -> httpx.Timeout:
    """LOCAL_TIMEOUT for a loopback server, DEFAULT_TIMEOUT for anything else."""
    try:
        host = httpx.URL(url).host
    except Exception:
        return DEFAULT_TIMEOUT
    return LOCAL_TIMEOUT if host and _is_loopback(host) else DEFAULT_TIMEOUT


USER_AGENT = "mino/0.1"
# How long an idle connection stays open for the next model turn. httpx drops
# one after 5 s, so any step that took longer (a page loading, a slow app)
# paid for DNS, TCP and TLS again. A server that closes sooner is fine: httpx
# notices and reconnects. Not much longer either: a connection the network
# dropped without a word (another Wi-Fi) looks open until a request times
# out on it. Between two requests warm() opens a new one instead.
KEEPALIVE_S = 30.0
# warm() leaves a service alone this long after it last touched it.
WARM_EVERY_S = 10.0
WARM_TIMEOUT = httpx.Timeout(5.0)
# The wall clock runs while the computer sleeps and the monotonic clock does
# not (macOS, Linux), so their difference grows by the time slept.
SLEPT_S = 5.0
DRAIN_S = 0.2  # read_to_end

# base URL -> (event loop, pooled client). An httpx.AsyncClient belongs to
# the loop that first used it (its pool holds loop-owned sockets and locks),
# so a client from a finished loop must never be handed to the next one: the
# CLI runs several asyncio.run() blocks in one process.
_clients: dict[str, tuple[asyncio.AbstractEventLoop, httpx.AsyncClient]] = {}
_clock_gap: dict[str, float] = {}  # base URL -> wall clock minus monotonic clock when last used
_warmed: dict[str, tuple[httpx.AsyncClient, float]] = {}  # base URL -> (the client warmed, when)


def _origin(url: str) -> str:
    """Keep local and remote pools separate without caching paths or query strings."""
    target = httpx.URL(url)
    return f"{target.scheme}://{target.netloc.decode('ascii')}"


def client(base_url: str = "") -> httpx.AsyncClient:
    """One pooled client per base URL and event loop so TLS sessions are reused.
    After the computer slept it starts over: the old connections are dead, but
    nothing told this side, and a request on one would wait for its timeout."""
    loop = asyncio.get_running_loop()
    entry = _clients.get(base_url)
    gap = time.time() - time.monotonic()
    slept = abs(gap - _clock_gap.get(base_url, gap)) > SLEPT_S
    _clock_gap[base_url] = gap
    if entry is None or entry[0] is not loop or entry[1].is_closed or slept:
        # Match doctor: a local model should not require NO_PROXY to be reachable.
        c = httpx.AsyncClient(
            timeout=timeout_for(base_url),
            headers={"user-agent": USER_AGENT},
            limits=httpx.Limits(max_connections=100, max_keepalive_connections=20, keepalive_expiry=KEEPALIVE_S),
            trust_env=not _is_loopback(httpx.URL(base_url).host),
        )
        _clients[base_url] = (loop, c)
    else:
        c = entry[1]
    return c


async def warm(base_url: str) -> bool:
    """Open the connection the next call to `base_url` will use, so the wait
    for DNS, TCP and TLS happens while the user is still speaking. Sends one
    HEAD for the server's front page: no key, no path, nothing the user said
    or sees. Whatever it answers is ignored, and so is any failure (the real
    call reports it). False when there was nothing to do: a server on this
    computer, or a connection opened moments ago."""
    try:
        url = httpx.URL(base_url)
        if url.scheme not in {"http", "https"} or not url.host or _is_loopback(url.host):
            return False
        c = client(base_url)
        last = _warmed.get(base_url)
        now = time.monotonic()
        if last and last[0] is c and now - last[1] < WARM_EVERY_S:
            return False
        _warmed[base_url] = (c, now)
        await c.head(_origin(base_url) + "/", timeout=WARM_TIMEOUT, follow_redirects=False)
        return True
    except Exception:
        _warmed.pop(base_url, None)
        return False


async def aclose_all() -> None:
    """Close this loop's pooled clients. Clients from another loop cannot be
    closed safely from here; they are dropped and reclaimed by the GC."""
    loop = asyncio.get_running_loop()
    for key in [k for k, (owner, _) in _clients.items() if owner is loop]:
        _warmed.pop(key, None)
        _clock_gap.pop(key, None)
        await _clients.pop(key)[1].aclose()


def _safe_error_text(body: bytes, limit: int = 400) -> str:
    """Error message only, with credentials scrubbed. Drops account ids and
    other echoed fields; keeps the error code when the body has one."""
    text = body.decode("utf-8", "replace")
    try:
        data = json.loads(text)
        err = data.get("error", data) if isinstance(data, dict) else data
        if isinstance(err, list) and err and isinstance(err[0], dict):
            err = err[0].get("error", err[0])
        if isinstance(err, dict):
            text = str(err.get("message") or err.get("type") or err.get("status") or err)
            code = err.get("code") or err.get("status")
            if isinstance(code, (str, int)) and str(code) not in text:
                # After the message, not before: "invalid_api_key: Incorrect..."
                # reads to redact() as "api_key: <value>" and loses a word.
                text = f"{text} ({code})"
        else:
            text = str(err)
    except (ValueError, AttributeError):
        pass
    # Scrub before cutting, so a key is never left half-visible at the limit.
    return redact_provider_text(text)[:limit]


async def read_to_end(lines: AsyncIterator[Any], limit_s: float = DRAIN_S) -> None:
    """Read what follows the last event a stream was read for. A connection
    goes back to the pool only once its reply was read to the end, and the end
    is usually already here. Not worth a long wait: past `limit_s` the
    connection is closed instead, and the next turn opens another."""
    try:
        async with asyncio.timeout(limit_s):
            async for _ in lines:
                pass
    except (TimeoutError, httpx.HTTPError):
        pass


async def _sse_data(resp: httpx.Response) -> AsyncIterator[str | None]:
    """Mark event boundaries with None, including a missing final blank line."""
    saw_data = False
    lines = resp.aiter_lines()
    async for line in lines:
        if not line:
            yield None
        elif line.startswith("data:"):
            data = line[5:].strip()
            if not data:
                continue
            saw_data = True
            if data == "[DONE]":
                yield None
                await read_to_end(lines)
                return
            yield data
    if not saw_data:
        kind = resp.headers.get("content-type", "").split(";")[0] or "no content type"
        raise ProviderError(f"{resp.url.host} sent no stream events (reply type {kind})")
    yield None


def model_not_found_hint(model_spec: str) -> str:
    """After a 404: which model Mino asked for, and where that name is
    set (public #1276: a config model that was not the one used)."""
    vendor = model_spec.partition(":")[0]
    return (
        f' Mino asked this server for the model "{model_spec}", from the `provider` setting.'
        " Pick a model the server has: in the app, Settings > Models; in ~/.config/mino/config.toml,"
        f' provider = "{vendor}:<model name>".'
    )


async def sse_json(
    url: str,
    *,
    headers: dict[str, str],
    payload: dict[str, Any],
    timing: StreamTiming | None = None,
    base_url: str = "",
    model_spec: str = "",
    last_event: str = "",
) -> AsyncIterator[dict[str, Any]]:
    """POST `payload` and yield each SSE `data:` JSON object as it arrives.
    `model_spec` ("ollama:qwen2.5vl:7b") is named when the server answers 404.
    `last_event`: the `type` that ends a reply when it is not "[DONE]"; nothing
    after it is yielded."""
    c = client(base_url or _origin(url))
    async with c.stream("POST", url, headers=headers, json=payload) as resp:
        if timing:
            timing.mark_headers()
        if resp.status_code >= 400:
            body = await resp.aread()
            text = f"HTTP {resp.status_code} from {httpx.URL(url).host}: {_safe_error_text(body)}"
            if resp.status_code == 404 and model_spec:
                text += model_not_found_hint(model_spec)
            raise ProviderError(
                text,
                status=resp.status_code,
                retry_after=parse_retry_after(resp.headers.get("retry-after")),
            )
        pending: list[str] = []
        stream = _sse_data(resp)
        async for data in stream:
            if data is None:
                if not pending:
                    continue
                raw = "\n".join(pending)
                pending.clear()
            elif pending:
                pending.append(data)
                continue
            else:
                # Some compatible servers omit separators between complete objects.
                raw = data
            try:
                event = json.loads(raw)
            except json.JSONDecodeError as exc:
                # Only an incomplete first line can continue after a newline.
                if data is not None and exc.pos == len(raw):
                    pending.append(data)
                continue
            if isinstance(event, dict):
                yield event
                if last_event and event.get("type") == last_event:
                    await read_to_end(stream)
                    return


async def post_json(
    url: str, *, headers: dict[str, str], payload: dict[str, Any], base_url: str = "", timeout: float | None = None
) -> dict[str, Any]:
    c = client(base_url or _origin(url))
    resp = await c.post(url, headers=headers, json=payload, timeout=timeout or timeout_for(url))
    if resp.status_code >= 400:
        raise ProviderError(
            f"HTTP {resp.status_code} from {httpx.URL(url).host}: {_safe_error_text(resp.content)}",
            status=resp.status_code,
            retry_after=parse_retry_after(resp.headers.get("retry-after")),
        )
    return resp.json()
