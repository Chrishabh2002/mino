"""OpenRouter: one key, most models. Any model id OpenRouter lists works,
e.g. openrouter:google/gemini-3.1-flash-lite or openrouter:qwen/qwen2.5-vl-72b-instruct.

Reasoning is off by default for latency. Some models cannot turn it off
(OpenRouter lists them with `reasoning.mandatory`: gemini-3.5-flash-lite,
gemini-3.8-flash and the Gemini 4 models, among others) and answer HTTP 400
"Reasoning is mandatory". Then the request is sent once more with the lowest
effort they all accept (`low`), its text excluded, and `max_tokens` raised by
REASONING_HEADROOM: reasoning tokens count against `max_tokens`, so without it
a 600-token turn can spend everything thinking and return no command. The
provider remembers it for later turns. After a mistake the planner asks for
more thought (`think`): that request allows reasoning at `low`, or `medium` for
a model that always reasons, and goes back to the plain one when refused.
"""

from __future__ import annotations

from typing import AsyncIterator, Sequence

from .base import Frame, Message, ProviderError, ToolSpec
from .openai_compatible import OpenAICompatibleProvider

# Reasoning tokens a mandatory-reasoning model may spend at effort "low" on
# top of the turn's own max_tokens. Billed only when used.
REASONING_HEADROOM = 2048
MANDATORY_REASONING = {"effort": "low", "exclude": True}
HARD_HEADROOM = 8192  # the same at "medium"


def reasoning_mandatory(exc: ProviderError) -> bool:
    """OpenRouter refused `reasoning: {enabled: false}` for this model."""
    text = str(exc)
    return text.startswith("HTTP 400 from ") and "reasoning is mandatory" in text.lower()


def reasoning_refused(exc: ProviderError) -> bool:
    """A 400 about the reasoning setting itself: this model takes none."""
    text = str(exc)
    return text.startswith("HTTP 400 from ") and "reasoning" in text.lower()


class OpenRouterProvider(OpenAICompatibleProvider):
    vendor = "openrouter"
    # Set after OpenRouter said reasoning cannot be disabled for this model.
    reasoning_required = False
    # More thought for this request (`think`), until the model refuses it.
    hard = False
    hard_refused = False

    def think(self, effort: str) -> None:
        self.hard = effort == "hard" and not self.hard_refused

    def headers(self) -> dict[str, str]:
        if not self._key:
            raise ProviderError("no OpenRouter API key (set OPENROUTER_API_KEY)")
        h = super().headers()
        h["x-title"] = "Mino"
        return h

    def payload(self, messages: list[Message], images: Sequence[Frame], max_tokens: int) -> dict:
        if self.hard:
            effort, room = ("medium", HARD_HEADROOM) if self.reasoning_required else ("low", REASONING_HEADROOM)
            p = super().payload(messages, images, max_tokens + room)
            p["reasoning"] = {"effort": effort, "exclude": True}
        elif self.reasoning_required:
            p = super().payload(messages, images, max_tokens + REASONING_HEADROOM)
            p["reasoning"] = dict(MANDATORY_REASONING)
        else:
            p = super().payload(messages, images, max_tokens)
            # Keep latency low: no reasoning tokens unless the model requires them.
            p["reasoning"] = {"enabled": False}
        p["usage"] = {"include": True}
        return p

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        try:
            async for text in super().stream(messages, images=images, tools=tools, max_tokens=max_tokens):
                yield text
            return
        except ProviderError as exc:
            # An HTTP 400 comes before any text, so nothing was yielded yet.
            if self.hard and reasoning_refused(exc):
                self.hard, self.hard_refused = False, True
            elif self.reasoning_required or not reasoning_mandatory(exc):
                raise
            else:
                self.reasoning_required = True
        async for text in super().stream(messages, images=images, tools=tools, max_tokens=max_tokens):
            yield text


async def list_models(base_url: str = "https://openrouter.ai/api/v1") -> list[dict]:
    """Public model list (no key needed)."""
    from ._http import client

    resp = await client(base_url).get(f"{base_url}/models")
    resp.raise_for_status()
    return resp.json().get("data", [])


def create(model: str, config) -> OpenRouterProvider:
    return OpenRouterProvider(model, config.api_key("openrouter"), config.base_url("openrouter"))
