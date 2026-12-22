"""Google Gemini `streamGenerateContent` (SSE) over httpx."""

from __future__ import annotations

import re
from typing import AsyncIterator, Sequence

from ..redact import redact_provider_text
from ._http import sse_json
from .base import Frame, Message, ProviderError, StreamTiming, ToolSpec


def default_thinking(model: str) -> dict | None:
    """Lowest-latency thinking setting for a control loop.

    Gemini 2.x Flash takes `thinkingBudget: 0`; Gemini 3.x Flash (except 3.8)
    uses `thinkingLevel: minimal`; Gemini 4 models and `gemini-3.8-flash`
    reject `minimal` and support `low` as their lowest level. Gemini 2/3 Pro
    models keep defaults.
    """
    if model.startswith("gemini-helium"):  # no version in the name; thinks at "high" unless told
        return {"thinkingLevel": "minimal"}
    m = re.search(r"gemini-(\d+)(?:\.(\d+))?", model)
    major = int(m.group(1)) if m else 2
    minor = int(m.group(2)) if m and m.group(2) is not None else 0
    if major >= 4:
        if any(tag in model for tag in ("live", "image", "tts", "embedding", "decision")):
            return None
        return {"thinkingLevel": "low"}
    if "flash" not in model:
        return None
    if major < 3:
        return {"thinkingBudget": 0}
    if major == 3 and minor >= 8:
        return {"thinkingLevel": "low"}
    return {"thinkingLevel": "minimal"}


def thinking_for(model: str, effort: str) -> dict | None:
    """The thinking setting for a planner step ("step") or a step after a
    mistake ("hard"): one level above the fastest. At `minimal`, which is no
    thinking at all on a small model, it picked the wrong control and never
    noticed. None leaves the model at its own default (Pro models, which
    think on their own)."""
    base = default_thinking(model)
    if base is None:
        return None
    if "thinkingBudget" in base:
        return {"thinkingBudget": 512 if effort == "step" else 2048}
    return {"thinkingLevel": "low" if effort == "step" else "medium"}


# Gemini counts thinking tokens against maxOutputTokens: gemini-4-hydrogen at
# thinkingLevel low spent 53 to 183 of them on one planner turn, and with a
# budget below that it returned no text (finishReason MAX_TOKENS). A model
# that may think gets this much room on top of the turn's own max_tokens;
# unused room costs nothing.
THINKING_HEADROOM = 2048
# The same for `medium`, which spends several times as much.
HARD_HEADROOM = 8192
# The lowest output cap among current models (gemini-4-argon and -carbon).
MAX_OUTPUT_CAP = 32768


def output_budget(max_tokens: int, thinking: dict | None) -> int:
    """maxOutputTokens for a turn of `max_tokens` visible tokens. No headroom
    when thinking is off (thinkingBudget 0) or minimal; otherwise the model
    may think, at the level asked or at its own default."""
    if thinking and (thinking.get("thinkingBudget") == 0 or thinking.get("thinkingLevel") == "minimal"):
        return max_tokens
    room = HARD_HEADROOM if thinking and thinking.get("thinkingLevel") in ("medium", "high") else THINKING_HEADROOM
    return max(max_tokens, min(max_tokens + room, MAX_OUTPUT_CAP))


# The long edge of the screenshots a model that takes fine detail gets. A 16 px
# icon of a 1920 px screen is 10 blurred pixels at the usual 1280.
DETAIL_EDGE = 1920
# Twice the image tokens of the default (2240 against 1120): Google recommends
# this level for computer use. Per image only, Gemini 3 and newer
# (aistudio.google.com/docs/media-resolution).
FINE_DETAIL = {"level": "MEDIA_RESOLUTION_ULTRA_HIGH"}


def takes_fine_detail(model: str) -> bool:
    """This model accepts `mediaResolution` per image."""
    m = re.match(r"(?:models/)?gemini-(\d+)", model)
    return m is not None and int(m.group(1)) >= 3


def _image_part(f: Frame, detail: bool) -> dict:
    part: dict = {"inline_data": {"mime_type": f.mime, "data": f.b64()}}
    # A zoom is already enlarged: the default level reads it fine.
    if detail and not f.label.startswith("inspect"):
        part["mediaResolution"] = dict(FINE_DETAIL)
    return part


def build_payload(
    messages: list[Message], images: Sequence[Frame], max_tokens: int, thinking: dict | None, detail: bool = False
) -> dict:
    system = "\n\n".join(m.content for m in messages if m.role == "system")
    contents: list[dict] = []
    for m in messages:
        if m.role == "system":
            continue
        role = "model" if m.role == "assistant" else "user"
        contents.append({"role": role, "parts": [{"text": m.content}]})
    if images:
        if not contents or contents[-1]["role"] != "user":
            contents.append({"role": "user", "parts": []})
        parts = [_image_part(f, detail) for f in images]
        contents[-1]["parts"] = parts + contents[-1]["parts"]
    gen: dict = {"maxOutputTokens": output_budget(max_tokens, thinking), "temperature": 0.2}
    if thinking:
        gen["thinkingConfig"] = dict(thinking)
    payload: dict = {"contents": contents, "generationConfig": gen}
    if system:
        payload["systemInstruction"] = {"parts": [{"text": system}]}
    return payload


def _setting_refused(exc: ProviderError) -> bool:
    """A 400 that may be about a setting of the request. Not one about the
    key: no setting helps there."""
    # Only the prefix comes from the HTTP status. The error body or an SSE
    # error on a successful response can also mention "HTTP 400".
    text = str(exc)
    return text.startswith("HTTP 400 from ") and not re.search(r"api.?key", text, re.I)


def _lower_thinking_for_retry(payload: dict, exc: ProviderError, base: dict | None, max_tokens: int) -> bool:
    """A model that refuses the raised level gets its fastest one back, not
    its own default, which can think for many seconds."""
    gen = payload["generationConfig"]
    if not base or gen.get("thinkingConfig") in (None, base) or not _setting_refused(exc):
        return False
    gen["thinkingConfig"] = dict(base)
    gen["maxOutputTokens"] = output_budget(max_tokens, base)
    return True


def _drop_thinking_for_retry(payload: dict, exc: ProviderError) -> bool:
    """Retry a bad request once, reusing the frames encoded for this turn."""
    return _setting_refused(exc) and payload["generationConfig"].pop("thinkingConfig", None) is not None


def _drop_detail_for_retry(payload: dict, exc: ProviderError) -> bool:
    """The same for the image detail level, for a model that refuses it."""
    parts = [p for c in payload["contents"] for p in c["parts"]] if _setting_refused(exc) else []
    return any([p.pop("mediaResolution", None) is not None for p in parts])


class GeminiProvider:
    supports_images = True
    supports_audio_in = True  # via inline audio parts; the MVP streams text only
    # Gemini writes points on a 0-1000 grid whatever the prompt asks; the brain
    # converts them to the frame's pixels (commands.grid_to_frame).
    coordinate_space = "norm1000"

    def __init__(self, model: str, api_key: str | None, base_url: str, thinking: dict | None | str = "auto"):
        self.model = model.removeprefix("models/")
        self.name = f"gemini:{self.model}"
        self._key = api_key
        self.base_url = base_url
        # Flash models think by default; for a control loop latency matters more.
        self.thinking = default_thinking(self.model) if thinking == "auto" else thinking
        # The setting a refused raise goes back to, and whether think() may
        # still raise it (not after the caller fixed it or the model refused).
        self._base_thinking = self.thinking
        self._may_think = thinking == "auto"
        self.detail = takes_fine_detail(self.model)
        self.timing = StreamTiming()

    def think(self, effort: str) -> None:
        if self._may_think:
            self.thinking = thinking_for(self.model, effort)

    async def stream(
        self,
        messages: list[Message],
        *,
        images: Sequence[Frame] = (),
        tools: Sequence[ToolSpec] = (),
        max_tokens: int = 800,
    ) -> AsyncIterator[str]:
        if not self._key:
            raise ProviderError("no Gemini API key (set GEMINI_API_KEY)")
        url = f"{self.base_url}/models/{self.model}:streamGenerateContent?alt=sse"
        headers = {"x-goog-api-key": self._key, "content-type": "application/json"}
        self.timing = StreamTiming()
        payload = build_payload(messages, images, max_tokens, self.thinking, self.detail)
        lowered = False  # with the fastest thinking level instead of a raised one
        retried = False  # without the thinking setting
        plain = False  # without the image detail level
        while True:
            yielded = False
            try:
                async for ev in sse_json(
                    url,
                    headers=headers,
                    payload=payload,
                    timing=self.timing,
                    base_url=self.base_url,
                    model_spec=self.name,
                ):
                    if "error" in ev:
                        err = ev["error"] if isinstance(ev["error"], dict) else {}
                        status = err.get("status", "unknown")
                        detail = redact_provider_text(str(err.get("message") or ""))[:200]
                        # A busy server says so inside an HTTP 200 stream too:
                        # with its code this is a blip like any 503, tried again.
                        code = err.get("code")
                        raise ProviderError(
                            f"Gemini error: {status}" + (f": {detail}" if detail else ""),
                            status=code if type(code) is int else None,
                        )
                    for cand in ev.get("candidates", []):
                        for part in cand.get("content", {}).get("parts", []):
                            text = part.get("text")
                            if text and not part.get("thought"):
                                self.timing.mark_token()
                                # Any output rules out retrying the first request.
                                # Only a nonblank reply confirms the fallback.
                                if not yielded:
                                    yielded = not (lowered or retried or plain) or not text.isspace()
                                yield text
                        if cand.get("finishReason") == "MAX_TOKENS":
                            self.timing.truncated = True
                    usage = ev.get("usageMetadata")
                    if usage:
                        self.timing.input_tokens = usage.get("promptTokenCount")
                        self.timing.output_tokens = usage.get("candidatesTokenCount")
                        self.timing.thought_tokens = usage.get("thoughtsTokenCount")
            except ProviderError as exc:
                # One setting at a time, so a refusal of one does not cost the
                # other: the detail level when the error names it; else the
                # thinking setting, then the detail level instead of it, then
                # both.
                if yielded:
                    raise
                names_detail = re.search(r"media.?resolution", str(exc), re.I) is not None
                if names_detail and _drop_detail_for_retry(payload, exc):
                    plain = True
                elif _lower_thinking_for_retry(payload, exc, self._base_thinking, max_tokens):
                    lowered = True
                elif _drop_thinking_for_retry(payload, exc):
                    retried = True
                elif _drop_detail_for_retry(payload, exc):
                    plain = True
                    if again := self._base_thinking if lowered else self.thinking:
                        payload["generationConfig"]["thinkingConfig"] = dict(again)
                        retried = False
                else:
                    raise
                self.timing = StreamTiming()
                continue
            if lowered and yielded:
                self.thinking, self._may_think = self._base_thinking, False
            if retried and yielded:
                self.thinking, self._may_think = None, False
            if plain and yielded:
                self.detail = False
            self.timing.mark_done()
            return


def create(model: str, config) -> GeminiProvider:
    return GeminiProvider(model, config.api_key("gemini"), config.base_url("gemini"))
