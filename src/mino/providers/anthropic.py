"""Anthropic Messages API (streaming SSE) over httpx."""

from __future__ import annotations

from typing import AsyncIterator, Sequence

from ._http import sse_json
from .base import Frame, Message, ProviderError, StreamTiming, ToolSpec

API_VERSION = "2023-06-01"
# Thinking tokens count toward max_tokens, so a model that always thinks gets
# this much room on top of the turn's own budget; unused room costs nothing.
THINKING_HEADROOM = 2048
# The same above the lowest effort.
HARD_HEADROOM = 8192


def default_thinking(model: str) -> dict:
    """The request fields for the least thinking `model` allows (Claude API
    docs, 2026-12-19). The current models think before every answer unless
    told otherwise, which a loop of short screen steps waits for each time.

    Haiku 5.5 and Sonnet 5 turn it off with `disabled`; Sonnet 5.5 rejects
    that and takes `between_tools` (Mino sends it no tools, so it never
    thinks); Opus 5 and 5.5, Fable and Mythos always think here, so they get
    the lowest effort. Earlier models don't think unless asked, and an unknown
    name keeps its own default."""
    if model.startswith("claude-sonnet-5-5"):
        return {"thinking": {"type": "between_tools"}}
    if model.startswith(("claude-haiku-5", "claude-sonnet-5")):
        return {"thinking": {"type": "disabled"}}
    if model.startswith(("claude-opus-5", "claude-fable-5", "claude-mythos-5")):
        return {"output_config": {"effort": "low"}}
    return {}


def hard_thinking(model: str) -> dict:
    """The fields for a step after a mistake: these models may think first,
    at medium effort. Earlier and unknown models keep `default_thinking`."""
    if model.startswith(("claude-haiku-5", "claude-sonnet-5", "claude-opus-5", "claude-fable-5", "claude-mythos-5")):
        return {"output_config": {"effort": "medium"}}
    return default_thinking(model)


def build_payload(
    model: str, messages: list[Message], images: Sequence[Frame], max_tokens: int, thinking: dict | None = None
) -> dict:
    system = "\n\n".join(m.content for m in messages if m.role == "system")
    convo: list[dict] = []
    for m in messages:
        if m.role == "system":
            continue
        convo.append({"role": m.role, "content": [{"type": "text", "text": m.content}]})
    if images:
        if not convo or convo[-1]["role"] != "user":
            convo.append({"role": "user", "content": []})
        blocks = [
            {"type": "image", "source": {"type": "base64", "media_type": f.mime, "data": f.b64()}} for f in images
        ]
        # Images before the text of the last user turn, as Anthropic recommends.
        convo[-1]["content"] = blocks + convo[-1]["content"]
    payload = {"model": model, "max_tokens": max_tokens, "messages": convo, "stream": True}
    if system:
        payload["system"] = system
    if thinking:
        payload.update(thinking)
        if "output_config" in thinking:
            hard = thinking["output_config"].get("effort") != "low"
            payload["max_tokens"] = max_tokens + (HARD_HEADROOM if hard else THINKING_HEADROOM)
    return payload


def _drop_thinking(payload: dict, exc: ProviderError, max_tokens: int) -> bool:
    """After an HTTP 400 that names these fields, send the turn once more
    without them: a gateway or a model renamed since may not know them."""
    text = str(exc).lower()
    if exc.status != 400 or not any(word in text for word in ("thinking", "output_config", "effort")):
        return False
    had = [payload.pop(key, None) for key in ("thinking", "output_config")]
    # The model may now think at its own default: leave room for it.
    payload["max_tokens"] = max_tokens + THINKING_HEADROOM
    return any(had)


class AnthropicProvider:
    supports_images = True
    supports_audio_in = False

    def __init__(self, model: str, api_key: str | None, base_url: str):
        self.model = model
        self.name = f"anthropic:{model}"
        self._key = api_key
        self.base_url = base_url
        self.thinking = default_thinking(model)
        self._may_think = True  # until the server refuses the fields
        self.timing = StreamTiming()

    def think(self, effort: str) -> None:
        if self._may_think:
            self.thinking = hard_thinking(self.model) if effort == "hard" else default_thinking(self.model)

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        if not self._key:
            raise ProviderError("no Anthropic API key (set ANTHROPIC_API_KEY)")
        self.timing = StreamTiming()
        headers = {"x-api-key": self._key, "anthropic-version": API_VERSION, "content-type": "application/json"}
        payload = build_payload(self.model, messages, images, max_tokens, self.thinking)
        try:
            # Nothing was yielded before an HTTP error, so this turn can start over.
            async for text in self._events(headers, payload):
                yield text
            return
        except ProviderError as exc:
            if not _drop_thinking(payload, exc, max_tokens):
                raise
        self.timing = StreamTiming()
        async for text in self._events(headers, payload):
            yield text
        self.thinking, self._may_think = {}, False

    async def _events(self, headers: dict[str, str], payload: dict) -> AsyncIterator[str]:
        done = False
        async for ev in sse_json(
            f"{self.base_url}/messages",
            headers=headers,
            payload=payload,
            timing=self.timing,
            base_url=self.base_url,
            model_spec=self.name,
            last_event="message_stop",
        ):
            kind = ev.get("type")
            if kind == "content_block_delta":
                delta = ev.get("delta")
                if not isinstance(delta, dict):
                    raise ProviderError("Anthropic sent an invalid content block delta")
                if delta.get("type") != "text_delta":
                    continue
                text = delta.get("text")
                if not isinstance(text, str):
                    raise ProviderError("Anthropic sent an invalid content block delta")
                if text:
                    self.timing.mark_token()
                    yield text
            elif kind == "message_start":
                usage = ev.get("message", {}).get("usage", {})
                self.timing.input_tokens = usage.get("input_tokens")
            elif kind == "message_delta":
                self.timing.output_tokens = ev.get("usage", {}).get("output_tokens")
                stop = (ev.get("delta") or {}).get("stop_reason")
                if stop == "max_tokens":
                    self.timing.truncated = True
                elif stop == "refusal":
                    # HTTP 200 with little or no text: said plainly, or the
                    # task would look like it silently did nothing.
                    raise ProviderError("Claude declined this request (its own safety check). Try other words.")
            elif kind == "error":
                raise ProviderError(f"Anthropic error: {ev.get('error', {}).get('type', 'unknown')}")
            elif kind == "message_stop":
                # The last event (sse_json stops here): no return, so the reply
                # is read to its end and the connection serves the next turn.
                self.timing.mark_done()
                done = True
        if not done:
            raise ProviderError("Anthropic stream ended before message_stop")


def create(model: str, config) -> AnthropicProvider:
    return AnthropicProvider(model, config.api_key("anthropic"), config.base_url("anthropic"))
