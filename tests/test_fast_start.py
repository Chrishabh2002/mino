"""What Mino does so a spoken request starts sooner: connections that stay open
and open early, models that don't think longer than a screen step needs, speech
to text with the key the user has, and early transcription with a cap."""

import asyncio
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from types import SimpleNamespace

import httpx
import pytest

from mino import warm
from mino.audio.early import CLOUD_RUNS, EarlyTranscriber, early_enabled, max_early_runs
from mino.audio.stt import GeminiTranscription
from mino.cli import GEMINI_STT, _config_from_args, build_parser, serve_notes
from mino.config import Config
from mino.providers import _http
from mino.providers._http import warm as real_warm  # before conftest replaces it
from mino.providers.anthropic import THINKING_HEADROOM, AnthropicProvider, build_payload, default_thinking
from mino.providers.base import Message, ProviderError
from mino.providers.gemini import default_thinking as gemini_thinking
from mino.providers.openai_responses import OpenAIResponses
from mino.providers.openrouter import OpenRouterProvider
from test_early_stt import RATE, CountingSTT, feed_all, quiet, voiced
from test_firstrun import _clear_keys

HOSTED = "https://brain.example/v1"


# ------------------------------------------------------------- connections
REPLIES = {
    "/responses": b'data: {"type":"response.output_text.delta","delta":"ok"}\n\n'
    b'data: {"type":"response.completed","response":{}}\n\n',
    "/messages": b'data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"ok"}}\n\n'
    b'data: {"type":"message_stop"}\n\n',
    "/chat/completions": b'data: {"choices":[{"delta":{"content":"ok"}}]}\n\ndata: [DONE]\n\n',
}


class _Server:
    """A local HTTP/1.1 server that counts connections and records requests."""

    def __enter__(self):
        outer = self
        self.connections, self.requests = 0, []
        self.hang, self.release = False, threading.Event()

        class Handler(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def setup(self):
                outer.connections += 1
                super().setup()

            def _reply(self, body=b""):
                outer.requests.append((self.command, self.path, {k.lower(): v for k, v in self.headers.items()}))
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.send_header("content-length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_HEAD(self):
                self._reply()

            def do_POST(self):
                self.rfile.read(int(self.headers.get("content-length", 0)))
                body = REPLIES[self.path.rsplit("/v1", 1)[-1]]
                if not outer.hang:
                    return self._reply(body)
                # The last event arrives, the end of the reply never does.
                outer.requests.append((self.command, self.path, {}))
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.send_header("content-length", str(len(body) + 1))
                self.end_headers()
                self.wfile.write(body)
                self.wfile.flush()
                outer.release.wait(10)

            def log_message(self, *args):
                pass

        self.http = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.url = f"http://127.0.0.1:{self.http.server_port}/v1"
        threading.Thread(target=self.http.serve_forever, daemon=True).start()
        return self

    def __exit__(self, *_):
        self.release.set()
        self.http.shutdown()
        self.http.server_close()


PROVIDERS = {
    "openai": lambda url: OpenAIResponses("gpt-test", api_key="test", base_url=url),
    "anthropic": lambda url: AnthropicProvider("claude-haiku-5-5", "test", url),
    "openrouter": lambda url: OpenRouterProvider("anthropic/claude-haiku-5.5", "test", url),
}


async def _turns(provider, n):
    out = []
    try:
        for _ in range(n):
            out.append("".join([t async for t in provider.stream([Message("user", "hi")])]))
    finally:
        await _http.aclose_all()
    return out


@pytest.mark.parametrize("name", PROVIDERS)
def test_the_steps_of_a_task_share_one_connection(name):
    """Each reply is read to its end: a connection left earlier is closed, and
    every step then paid for DNS, TCP and TLS again."""
    with _Server() as server:
        assert asyncio.run(_turns(PROVIDERS[name](server.url), 3)) == ["ok"] * 3
        assert len(server.requests) == 3 and server.connections == 1


@pytest.mark.parametrize("name", PROVIDERS)
def test_a_server_that_never_ends_its_reply_costs_a_moment_not_the_turn(name):
    with _Server() as server:
        server.hang = True
        started = time.monotonic()
        assert asyncio.run(_turns(PROVIDERS[name](server.url), 1)) == ["ok"]
        assert time.monotonic() - started < 5


def test_warming_opens_the_connection_the_request_then_uses(monkeypatch):
    """Nothing but the server's front page is asked for, without the key."""
    monkeypatch.setattr(_http, "_is_loopback", lambda host: False)  # the test server stands in for a hosted one

    async def run(url):
        try:
            assert await real_warm(url)
            assert not await real_warm(url)  # moments ago: nothing to do
            provider = OpenAIResponses("gpt-test", api_key="secret-key", base_url=url)
            async for _ in provider.stream([Message("user", "hi")]):
                pass
        finally:
            await _http.aclose_all()

    with _Server() as server:
        asyncio.run(run(server.url))
        (method, path, headers), (posted, _, _) = server.requests
        assert (method, path, posted) == ("HEAD", "/", "POST")
        assert "authorization" not in headers and "secret-key" not in str(headers)
        assert server.connections == 1


def test_warming_skips_this_computer_and_swallows_failures(monkeypatch):
    async def run():
        assert not await real_warm("http://127.0.0.1:11434/v1")
        assert not await real_warm("")
        assert not await real_warm("not a url")

        def refuse(request):
            raise httpx.ConnectError("no network")

        mock = httpx.AsyncClient(transport=httpx.MockTransport(refuse))
        monkeypatch.setattr(_http, "client", lambda url: mock)
        assert not await real_warm(HOSTED)
        assert HOSTED not in _http._warmed  # tried again next time
        await mock.aclose()

    asyncio.run(run())


def test_connections_are_not_reused_after_the_computer_slept(monkeypatch):
    """The monotonic clock stops during sleep, so the pool would think a dead
    connection is seconds old and a request on it would hang."""

    async def run():
        try:
            awake = _http.client(HOSTED)
            assert _http.client(HOSTED) is awake
            now = time.time
            monkeypatch.setattr(_http.time, "time", lambda: now() + 3600)
            after = _http.client(HOSTED)
            assert after is not awake
            assert _http.client(HOSTED) is after
        finally:
            await _http.aclose_all()

    asyncio.run(run())


def test_only_services_with_a_key_are_warmed(monkeypatch):
    _clear_keys(monkeypatch)
    cfg = Config(
        provider="anthropic:claude-haiku-5-5", decider="openai:gpt-6-luna", stt="openai:gpt-4o-mini-transcribe"
    )
    assert warm.addresses(cfg) == []
    monkeypatch.setenv("ANTHROPIC_API_KEY", "x")
    assert warm.addresses(cfg) == ["https://api.anthropic.com/v1"]
    monkeypatch.setenv("OPENAI_API_KEY", "x")  # speech and the safety check share one address
    assert warm.addresses(cfg) == ["https://api.openai.com/v1", "https://api.anthropic.com/v1"]
    assert warm.addresses(Config(provider="ollama:qwen3-vl", decider="local", stt="off")) == []


# ------------------------------------------------------------------ thinking
@pytest.mark.parametrize(
    "model, fields",
    [
        ("claude-haiku-5-5", {"thinking": {"type": "disabled"}}),
        ("claude-sonnet-5", {"thinking": {"type": "disabled"}}),
        ("claude-sonnet-5-5", {"thinking": {"type": "between_tools"}}),
        ("claude-opus-5-5", {"output_config": {"effort": "low"}}),
        ("claude-opus-5", {"output_config": {"effort": "low"}}),
        ("claude-fable-5-2", {"output_config": {"effort": "low"}}),
        ("claude-opus-4-8", {}),
        ("claude-haiku-4-5", {}),
        ("some-gateway-name", {}),
    ],
)
def test_claude_thinks_as_little_as_the_model_allows(model, fields):
    assert default_thinking(model) == fields
    payload = build_payload(model, [Message("user", "hi")], [], 600, default_thinking(model))
    assert {k: payload[k] for k in ("thinking", "output_config") if k in payload} == fields
    # Thinking counts toward max_tokens: a model that always thinks gets room.
    assert payload["max_tokens"] == 600 + (THINKING_HEADROOM if "output_config" in fields else 0)


def _claude(monkeypatch, replies):
    """A provider whose HTTP calls answer with `replies` in order; the payloads sent."""
    sent = []

    async def fake(url, *, payload, **_):
        sent.append({k: payload.get(k) for k in ("thinking", "output_config", "max_tokens")})
        reply = replies[len(sent) - 1]
        if isinstance(reply, Exception):
            raise reply
        for event in reply:
            yield event

    monkeypatch.setattr("mino.providers.anthropic.sse_json", fake)
    return AnthropicProvider("claude-haiku-5-5", "key", "https://api.anthropic.com/v1"), sent


def _text(provider):
    async def go():
        return "".join([t async for t in provider.stream([Message("user", "hi")], max_tokens=600)])

    return asyncio.run(go())


HELLO = [
    {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "click 1 2"}},
    {"type": "message_stop"},
]


def test_a_server_that_refuses_the_thinking_field_gets_the_turn_without_it(monkeypatch):
    refusal = ProviderError("HTTP 400 from gw.example: thinking: unknown field", status=400)
    provider, sent = _claude(monkeypatch, [refusal, HELLO, HELLO])
    assert _text(provider) == "click 1 2"
    assert [s["thinking"] for s in sent] == [{"type": "disabled"}, None]
    assert sent[1]["max_tokens"] == 600 + THINKING_HEADROOM
    assert _text(provider) == "click 1 2" and len(sent) == 3  # remembered: no second refusal
    assert sent[2]["thinking"] is None


def test_other_errors_are_not_retried(monkeypatch):
    for error in (
        ProviderError("HTTP 401 from api.anthropic.com: invalid x-api-key", status=401),
        ProviderError("HTTP 400 from api.anthropic.com: prompt is too long", status=400),
    ):
        provider, sent = _claude(monkeypatch, [error])
        with pytest.raises(ProviderError):
            _text(provider)
        assert len(sent) == 1


def test_a_declined_request_says_so(monkeypatch):
    events = [{"type": "message_delta", "delta": {"stop_reason": "refusal"}}, {"type": "message_stop"}]
    provider, _ = _claude(monkeypatch, [events])
    with pytest.raises(ProviderError, match="Claude declined this request"):
        _text(provider)


def test_gemini_helium_is_told_not_to_think_long():
    assert gemini_thinking("gemini-helium") == {"thinkingLevel": "minimal"}


@pytest.mark.parametrize(
    "model, reasoning, tokens",
    [("gpt-6-luna", None, 600), ("gpt-6.1-terra", None, 600), ("gpt-6.2-sol", {"effort": "low"}, 2648)],
)
def test_openai_models_that_always_think_get_low_effort_and_room(monkeypatch, model, reasoning, tokens):
    seen = []

    def handler(request):
        seen.append(__import__("json").loads(request.content))
        return httpx.Response(200, content=b'data: {"type":"response.completed","response":{}}\n\n')

    async def go():
        mock = httpx.AsyncClient(transport=httpx.MockTransport(handler))
        monkeypatch.setattr("mino.providers.openai_responses.client", lambda url: mock)
        async for _ in OpenAIResponses(model, api_key="x").stream([Message("user", "hi")], max_tokens=600):
            pass

    asyncio.run(go())
    assert (seen[0].get("reasoning"), seen[0]["max_output_tokens"]) == (reasoning, tokens)


# ------------------------------------------------------------------- speech
def test_a_gemini_key_alone_is_enough_to_talk(monkeypatch):
    """Google already gets the screen, so speech goes there too instead of
    push to talk waiting for the app's slower fallback."""
    _clear_keys(monkeypatch)
    monkeypatch.setenv("GEMINI_API_KEY", "x")
    cfg = Config(provider="gemini:gemini-3.1-flash-lite")
    notes = serve_notes(cfg)
    assert cfg.stt == GEMINI_STT and any(GEMINI_STT in n for n in notes)


def test_gemini_speech_is_not_used_behind_the_users_back(monkeypatch):
    _clear_keys(monkeypatch)
    monkeypatch.setenv("GEMINI_API_KEY", "x")
    # Another company's model is the planner: voice must not go to Google.
    monkeypatch.setenv("ANTHROPIC_API_KEY", "x")
    cfg = Config(provider="anthropic:claude-haiku-5-5")
    serve_notes(cfg)
    assert cfg.stt == "off"
    # An OpenAI key: the default keeps working.
    monkeypatch.setenv("OPENAI_API_KEY", "x")
    cfg = Config(provider="gemini:gemini-3.1-flash-lite")
    serve_notes(cfg)
    assert cfg.stt.startswith("openai:")
    # A speech model on this computer: the voice stays here.
    monkeypatch.delenv("OPENAI_API_KEY")
    monkeypatch.setattr("mino.audio.local_speech.downloaded", lambda exclude="": "parakeet:v3")
    cfg = Config(provider="gemini:gemini-3.1-flash-lite")
    serve_notes(cfg)
    assert cfg.stt == "off"


def test_gemini_transcription_does_not_think_and_has_room_for_hindi(monkeypatch):
    sent = {}

    async def post(url, *, json, **_):
        sent.update(json["generationConfig"])
        return httpx.Response(200, json={"candidates": [{"content": {"parts": [{"text": "youtube kholo"}]}}]})

    monkeypatch.setattr("mino.audio.stt.client", lambda url: SimpleNamespace(post=post))
    stt = GeminiTranscription("gemini-3.5-flash-lite", "x", "https://g.example/v1beta")
    assert asyncio.run(stt.transcribe(b"\0\0" * 100, 24000)) == "youtube kholo"
    assert sent["thinkingConfig"] == {"thinkingLevel": "minimal"} and sent["maxOutputTokens"] == 2048


def _serve_config(monkeypatch, tmp_path, *flags, toml=""):
    path = tmp_path / "config.toml"
    path.write_text(toml)
    return _config_from_args(build_parser().parse_args(["serve", "--config", str(path), *flags]))


def test_the_apps_early_speech_switch(monkeypatch, tmp_path):
    monkeypatch.delenv("MINO_STT_EARLY", raising=False)
    assert not early_enabled(_serve_config(monkeypatch, tmp_path))  # hosted speech: not by default
    assert early_enabled(_serve_config(monkeypatch, tmp_path, "--early-speech"))
    # What the user wrote in their config file wins.
    assert not early_enabled(_serve_config(monkeypatch, tmp_path, "--early-speech", toml='stt_early = "off"\n'))


def test_a_hosted_service_gets_only_a_few_early_runs():
    assert max_early_runs(Config(stt="openai:gpt-4o-mini-transcribe")) == CLOUD_RUNS
    assert max_early_runs(Config(stt="parakeet:v3")) is None

    async def run():
        stt = CountingSTT()
        early = EarlyTranscriber(stt, RATE, max_runs=CLOUD_RUNS)
        audio = bytearray()
        for _ in range(6):  # a thoughtful speaker: a pause after every few words
            for piece in (voiced(300), quiet(400)):
                audio.extend(piece)
                early.feed(piece, audio)
            await asyncio.sleep(0)
            await asyncio.sleep(0)
        assert len(stt.calls) == CLOUD_RUNS
        assert await early.take() is None  # said more since: the whole recording is transcribed

    asyncio.run(run())


def test_an_unlimited_recording_still_uses_its_early_run():
    async def run():
        early = EarlyTranscriber(CountingSTT(), RATE, max_runs=CLOUD_RUNS)
        feed_all(early, voiced(600), quiet(400))
        assert await early.take() == "search for jev"

    asyncio.run(run())
