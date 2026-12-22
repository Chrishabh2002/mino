"""Resolve a spoken target ("the search field", "the second result") to a point.

Order, cheapest first:
1. the accessibility tree from the client, when one control clearly is it by
   name (zero model cost, a few ms);
2. the planner's model, which sees the screen and the list of controls
   (pick.py): names alone took "first video" for the menu entry "Your videos";
3. without such a model: the best name, then a grounding model on the newest
   frame (configurable: Gemini computer use, any vision model through a
   provider spec, or a local MLX/LM Studio server through
   `openai-compatible:` / `lmstudio:`).

The live model never sends raw coordinates it is unsure of: it names the
target and this module finds it.
"""

from __future__ import annotations

import asyncio
import re
import time
from dataclasses import dataclass, replace
from typing import TYPE_CHECKING, Any, Awaitable, Callable, Mapping

from ..brain.judge import cannot_see
from ..capture.effect import effect
from ..capture.ring import FrameRing
from ..commands import POINTER, Command, parse_line
from ..elements import ElementStore, ElementTable
from ..providers.base import Message
from ..types import Frame

if TYPE_CHECKING:
    from .pick import Pick

TEXT_ROLES = {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"}
BUTTON_ROLES = {
    "AXButton",
    "AXMenuButton",
    "AXPopUpButton",
    "AXLink",
    "AXCheckBox",
    "AXRadioButton",
    "AXTab",
    "AXMenuItem",
}
ROLE_WORDS: dict[str, set[str]] = {
    "field": TEXT_ROLES,
    "box": TEXT_ROLES,
    "input": TEXT_ROLES,
    "textbox": TEXT_ROLES,
    "searchbox": TEXT_ROLES,
    "bar": TEXT_ROLES,
    "button": BUTTON_ROLES,
    "link": {"AXLink"},
    "checkbox": {"AXCheckBox"},
    "tab": {"AXTab", "AXRadioButton"},
    "menu": {"AXMenuItem", "AXMenuButton", "AXPopUpButton", "AXMenuBarItem"},
}
ORDINALS = {
    "first": 1,
    "1st": 1,
    "second": 2,
    "2nd": 2,
    "third": 3,
    "3rd": 3,
    "fourth": 4,
    "4th": 4,
    "fifth": 5,
    "5th": 5,
    "sixth": 6,
    "6th": 6,
    "seventh": 7,
    "eighth": 8,
    "ninth": 9,
    "tenth": 10,
    "last": -1,
}
STOP = {
    "the",
    "a",
    "an",
    "on",
    "in",
    "of",
    "to",
    "at",
    "for",
    "please",
    "that",
    "this",
    "it",
    "one",
    "item",
    "element",
    "named",
    "called",
    "labeled",
    "with",
    "list",
    "page",
    "screen",
    "window",
    "click",
    "open",
    "press",
    "tap",
}
INTERACTIVE = (
    TEXT_ROLES | BUTTON_ROLES | {"AXCell", "AXRow", "AXMenuBarItem", "AXDisclosureTriangle", "AXImage", "AXStaticText"}
)


# Below this an element is not clearly the one asked for. One of two words
# matching (0.5) is not enough: "YouTube history" is not the "History" menu.
MATCH_THRESHOLD = 0.6
SURE = 0.95  # from here on a name alone may decide (sure_match)


def words(text: str) -> list[str]:
    out = []
    for w in re.findall(r"[a-z0-9]+", text.lower()):
        out.append(w[:-1] if len(w) > 3 and w.endswith("s") and not w.endswith("ss") else w)
    return out


# Words for a kind of thing, not for one thing: there are many on the page,
# and the control with the word in its name is a menu entry or a filter.
KINDS = set(
    words(
        "video song track result post photo image picture email mail message chat product article story reel "
        "short playlist channel file folder row card comment icon logo thing option entry tile thumbnail "
        "gaana gana gaane chiz cheez wala wali"
    )
)


@dataclass
class Found:
    x: int
    y: int
    label: str
    via: str  # "ax" | "grounder:<name>"
    ms: float
    score: float = 1.0
    role: str = ""
    element: dict | None = None  # the control it is, when it is a listed one

    def as_dict(self) -> dict[str, Any]:
        return {"x": self.x, "y": self.y, "label": self.label, "via": self.via, "ms": round(self.ms, 1)}


def describe(c: dict) -> str:
    name = next((c[k] for k in ("title", "label", "placeholder", "id") if c.get(k)), "")
    return f"{c.get('role', '')} '{name}'".strip()


def word_match(want: str, have: str) -> float:
    """How well one word of an element's name answers one word the user said.

    Exact, or the same word with another ending. Never a short word inside a
    longer one: "you" starts "youtube", and counting that made "YouTube" match
    "For you", "Thank you" and every message with "you" in it, as well as a
    real YouTube button did. The click then went to whichever was higher up."""
    if want == have:
        return 1.0
    short, long = sorted((want, have), key=len)
    if not long.startswith(short):
        return 0.0
    if len(short) >= 4 and len(short) >= 0.6 * len(long):
        return 0.9  # "setting" / "settings", "download" / "downloaded"
    if short == want and len(want) >= 3:
        return 0.8  # said short: "doc" for "Documents"
    return 0.0


def _name_words(c: dict) -> list[str]:
    return words(" ".join(str(c.get(k) or "") for k in ("title", "label", "placeholder", "id")))


def score_candidate(target_words: list[str], roles: set[str] | None, c: dict) -> float:
    role = c.get("role", "")
    names = _name_words(c)
    value = words(str(c.get("value") or ""))
    # What a field holds is text someone wrote, not the field's name: a draft
    # that mentions YouTube is a weak match for "YouTube".
    value_weight = 0.5 if role in TEXT_ROLES and names else 1.0
    if not target_words:
        s = 0.6 if roles else 0.0
    elif "".join(target_words) in {*names, "".join(names)}:
        s = 1.0  # "you tube" for "YouTube", and the other way round
    else:
        hit = sum(
            max(
                max((word_match(w, x) for x in names), default=0.0),
                value_weight * max((word_match(w, x) for x in value), default=0.0),
            )
            for w in target_words
        )
        s = hit / len(target_words)
    if roles:
        s = s + 0.3 if role in roles else s * 0.5
    if role == "AXStaticText":
        s *= 0.8
    elif role not in INTERACTIVE:
        s *= 0.6
    if c.get("w", 1) <= 0 or c.get("h", 1) <= 0:
        s = 0.0
    return min(s, 1.0)


def _exactness(target_words: list[str], c: dict) -> float:
    """1.0 when the element is called just what was said, less for each extra
    word in its name: "YouTube" over "YouTube Premium offer"."""
    names = _name_words(c) or words(str(c.get("value") or ""))
    if not target_words or not names:
        return 0.0
    if "".join(target_words) in ("".join(names), *names[:1]) and len(names) <= len(target_words):
        return 1.0
    return min(1.0, len(target_words) / len(names))


def match_ax(target: str, candidates: list[dict], threshold: float = MATCH_THRESHOLD) -> tuple[dict, float] | None:
    """Best AX candidate for a description, with ordinals ("second result").
    None when nothing on screen clearly is that: the caller asks the decision
    model or the grounder, or says it was not found, and never clicks a guess."""
    toks = words(target)
    ordinal = next((ORDINALS[t] for t in toks if t in ORDINALS), None)
    roles: set[str] | None = None
    for t in toks:
        if t in ROLE_WORDS:
            roles = (roles or set()) | ROLE_WORDS[t]
    content = [t for t in toks if t not in STOP and t not in ORDINALS and t not in ROLE_WORDS]
    scored = [(score_candidate(content, roles, c), c) for c in candidates]
    scored = [(s, c) for s, c in scored if s > 0]
    if not scored:
        return None
    best = max(s for s, _ in scored)
    if best < threshold:
        return None
    if ordinal is None:
        # Equal matches: what sits in an open menu, popover, sheet or dialog
        # wins (it is on top; the one behind may be covered), then the one
        # named most like what was said, then the higher.
        s, c = max(
            scored,
            key=lambda sc: (sc[0], bool(sc[1].get("layer")), _exactness(content, sc[1]), -sc[1].get("y", 0)),
        )
        return c, s
    # Ordinals: among good matches, keep the most common role (rows of
    # results rather than the heading that also says "results"), then count
    # in reading order.
    group = [(s, c) for s, c in scored if s >= best - 0.15]
    counts: dict[str, int] = {}
    for _, c in group:
        counts[c.get("role", "")] = counts.get(c.get("role", ""), 0) + 1
    role = max(counts, key=lambda r: (counts[r], r in INTERACTIVE and r != "AXStaticText"))
    group = sorted(
        (c for _, c in group if c.get("role", "") == role), key=lambda c: (round(c.get("y", 0) / 8), c.get("x", 0))
    )
    if not group:
        return None
    i = len(group) - 1 if ordinal == -1 else ordinal - 1
    if i >= len(group):
        return None
    return group[i], best


def _content(target: str) -> list[str]:
    """The words of a target that can be part of a name."""
    return [t for t in words(target) if t not in STOP and t not in ORDINALS and t not in ROLE_WORDS]


def _called(target: str, c: dict) -> bool:
    """The element is called exactly that: "Sign in" for "sign in button"."""
    toks = words(target)
    said = {"".join(toks), "".join(t for t in toks if t not in ROLE_WORDS and t != "the"), "".join(_content(target))}
    return any("".join(words(str(c.get(k) or ""))) in said - {""} for k in ("title", "label", "placeholder"))


def _raw_name(text: str) -> str:
    return " ".join(str(text or "").split()).casefold()


def vague(target: str) -> bool:
    """A place in a list ("second result") or only a kind of thing ("video"):
    no name says which one is meant."""
    toks = words(target)
    content = _content(target)
    return any(t in ORDINALS for t in toks) or not content or all(t in KINDS for t in content)


def _same_spot(a: dict, b: dict) -> bool:
    """One control listed twice, such as a link and the button inside it."""

    def holds(outer: dict, inner: dict) -> bool:
        x, y = inner.get("x", 0) + inner.get("w", 0) / 2, inner.get("y", 0) + inner.get("h", 0) / 2
        return outer.get("x", 0) <= x <= outer.get("x", 0) + outer.get("w", 0) and outer.get("y", 0) <= y <= outer.get(
            "y", 0
        ) + outer.get("h", 0)

    return holds(a, b) or holds(b, a)


def sure_match(target: str, candidates: list[dict]) -> tuple[dict, float] | None:
    """The one element that clearly is the target by its name alone, or None.

    Clearly: it is called just that, or nearly, and nothing else on screen is
    as good a match. Everything else is a guess, and a guess clicked the wrong
    thing: "first video" the menu entry "Your videos", "video" the filter
    "Videos"."""
    if vague(target):
        wanted = _raw_name(target)
        named = [c for c in candidates if wanted in {_raw_name(c.get(k)) for k in ("title", "label", "placeholder")}]
        named = [c for c in named if c.get("w", 0) > 0 and c.get("h", 0) > 0]
        return (named[0], 1.0) if len(named) == 1 else None
    m = match_ax(target, candidates)
    if m is None or m[1] < SURE:
        return None
    best, score = m
    content = _content(target)
    roles: set[str] = set()
    for t in words(target):
        roles |= ROLE_WORDS.get(t, set())
    rivals = [
        c
        for c in candidates
        if c is not best and score_candidate(content, roles or None, c) >= SURE and not _same_spot(best, c)
    ]
    if bool(best.get("layer")):
        rivals = [c for c in rivals if c.get("layer")]  # what is behind an open menu or dialog is no rival
    if _called(target, best):
        return m if not any(_called(target, c) for c in rivals) else None
    return m if not rivals and _exactness(content, best) > 0.5 else None


def _by_name(target: str, candidates: list[dict], typing: bool) -> tuple[dict, float] | None:
    """`sure_match`; with text to type, among the fields first: "Email" is
    the field, not the label of that name next to it."""
    fields = [c for c in candidates if c.get("role") in TEXT_ROLES] if typing else []
    return (sure_match(target, fields) if fields else None) or sure_match(target, candidates)


def _same_control(a: dict, b: dict) -> bool:
    return all(a.get(k) == b.get(k) for k in ("role", "title", "label", "placeholder", "id")) and all(
        abs(a.get(k, 0) - b.get(k, 0)) <= 4 for k in ("x", "y")
    )


class ProviderGrounder:
    """Ask a vision model for one `click X Y` line on the newest frame.

    Works with `gemini-computer-use:<model>` (native computer-use actions on
    a 0-999 grid, mapped back to frame pixels by the adapter), any provider
    that takes images, and local servers (MLX via `mlx_vlm.server` or LM
    Studio) through `openai-compatible:` / `lmstudio:` specs.
    """

    def __init__(self, spec: str, config):
        from ..providers import get_provider

        self.spec = spec
        self.provider = get_provider(spec, config)
        self.name = spec
        self.calls = 0
        self.input_tokens = 0
        self.output_tokens = 0

    async def locate(self, target: str, frame: Frame) -> tuple[int, int] | None:
        from ..capture.gate import fit_jpeg
        from ..commands import GRID, NORM1000, coordinate_space, grid_to_frame, rescale

        grid = coordinate_space(self.provider) == NORM1000  # e.g. Gemini models point on a 0-1000 grid
        full = (frame.width, frame.height)
        if not grid:
            # Vendors shrink a large picture before the model sees it, and its
            # pixels are then not the frame's.
            jpeg, w, h = fit_jpeg(frame.jpeg, *full, 1280)
            frame = replace(frame, jpeg=jpeg, width=w, height=h)
        units = (
            f"on a 0-{GRID} grid (0 0 top-left, {GRID} {GRID} bottom-right)"
            if grid
            else f"in screenshot pixels (the screenshot is {frame.width}x{frame.height})"
        )
        prompt = (
            f"Click the center of: {target}.\n"
            f'Reply with exactly one line `click X Y` {units}, or `say "not found"` if it is not visible.'
        )
        msgs = [
            Message("system", "You are a GUI grounding model. Output one command line only."),
            Message("user", prompt),
        ]
        text = ""
        self.calls += 1
        async for chunk in self.provider.stream(msgs, images=[frame], max_tokens=200):
            text += chunk
        t = getattr(self.provider, "timing", None)
        self.input_tokens += getattr(t, "input_tokens", 0) or 0
        self.output_tokens += getattr(t, "output_tokens", 0) or 0
        for line in text.splitlines():
            if grid:
                p = parse_line(line, width=GRID + 1, height=GRID + 1)
                p = grid_to_frame(p, frame.width, frame.height) if isinstance(p, Command) else p
            else:
                p = parse_line(line, width=frame.width, height=frame.height)
            if isinstance(p, Command) and p.verb in POINTER and "x" in p.args:
                p = rescale(p, (frame.width, frame.height), full)
                return int(p.args["x"]), int(p.args["y"])
        return None


AxQuery = Callable[[], Awaitable[list[dict] | None]]
AX_POLL_S = 0.25
MAX_LOOKS = 2  # at the screen per target: the second one only when it changed


class Resolver:
    """Tiers: a name that clearly is it (free, ms) -> the picker, a model that
    sees the screen and the numbered controls. Without a picker, or when it
    gave no answer: the best name -> a choice question over the numbered AX
    table (Decisions API, text only) -> pixel grounder on the frame."""

    def __init__(
        self,
        ax_query: AxQuery | None,
        grounder: ProviderGrounder | None,
        frame: Callable[[], Frame | None],
        chooser=None,
        max_choices: int = 40,
        *,
        elements: ElementStore | None = None,
        ring: FrameRing | None = None,
        picker=None,
    ):
        self.ax_query = ax_query
        self.elements = elements
        self.ring = ring  # a changed frame wakes a pending AX retry
        self.grounder = grounder
        self.frame = frame
        # A Decider; None disables the choice tier. The offline one is none:
        # it counts shared words, which the name match already did.
        self.chooser = None if cannot_see(chooser) else chooser
        self.picker = picker  # pick.ElementPicker
        self.request: Callable[[], str] = lambda: ""  # what the user said, for the picker
        # What one look found for the next lines of a batch (look_up), and the
        # frame it was found on.
        self._ahead: dict[str, Pick | None] = {}
        self._ahead_on: Frame | None = None
        self.max_choices = max_choices
        self.stats = {"ax": 0, "picked": 0, "ax_choice": 0, "grounder": 0, "miss": 0}

    def _found(self, c: dict, via: str, t0: float, score: float) -> Found:
        return Found(
            int(c["x"] + c["w"] / 2),
            int(c["y"] + c["h"] / 2),
            describe(c),
            via,
            (time.perf_counter() - t0) * 1000,
            score,
            c.get("role", ""),
            c,
        )

    async def _choose(self, target: str, cands: list[dict]) -> dict | None:
        from ..decide.base import Question

        usable = [c for c in cands if c.get("w", 0) > 0 and c.get("h", 0) > 0][: self.max_choices]
        if not usable:
            return None
        # Reading order, numbered, so "second" and "below X" are answerable.
        usable.sort(key=lambda c: (round(c.get("y", 0) / 8), c.get("x", 0)))
        options = [
            f"{i + 1}. {describe(c)}" + (f" = {c['value'][:40]!r}" if c.get("value") else "")
            for i, c in enumerate(usable)
        ]
        options.append("none of these")
        q = Question(
            name="target",
            kind="choice",
            instructions=f"Elements of the app on screen, in reading order (top to bottom). Which one does the user mean by: {target!r}?",
            options=options,
        )
        try:
            async with asyncio.timeout(6):
                answers = await self.chooser.decide([q])
        except Exception:
            return None
        a = answers[0] if answers else None
        if a is None or not a.choice or a.choice == "none of these":
            return None
        p = (a.probabilities or {}).get(a.choice, a.confidence if a.confidence is not None else 1.0)
        if p is not None and p < 0.4:
            return None
        return usable[options.index(a.choice)] if a.choice in options else None

    async def _matching_table(self, target: str, previous: ElementTable | None) -> None:
        while True:
            previous = await self.elements.next_table(previous)
            if match_ax(target, list(previous.elements.values())):
                return

    async def _wait_for_retry(self, target: str, previous: ElementTable | None, delay: float, seq: int) -> None:
        """Wait up to `delay` for a reason to query AX again: a pushed table
        that matches (never act on its coordinates) or a changed screen frame
        after `seq` (public #71: the control usually appears with the frame,
        so the retry runs then instead of at the end of a fixed delay)."""
        waits = []
        if self.elements is not None:
            waits.append(self._matching_table(target, previous))
        if self.ring is not None:
            waits.append(self.ring.wait_for(lambda f: f.seq > seq and f.changed, timeout=delay))
        if not waits:
            await asyncio.sleep(delay)
            return
        tasks = [asyncio.ensure_future(w) for w in waits]
        try:
            # The table can be truncated or the client may not push one: the delay still bounds the wait.
            await asyncio.wait(tasks, timeout=delay, return_when=asyncio.FIRST_COMPLETED)
        finally:
            for t in tasks:
                t.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    async def _pick(self, target: str, frame: Frame, cands: list[dict], t0: float, typing: bool) -> Found | None:
        # Only a picker that is told so knows that text goes there next.
        p = await self.picker.pick(target, frame, cands, self.request(), **({"typing": True} if typing else {}))
        return None if p is None else self._picked(p, target, t0)

    def _picked(self, p: Pick, target: str, t0: float) -> Found:
        ms = (time.perf_counter() - t0) * 1000
        self.stats["picked"] += 1
        el = p.element
        return Found(p.x, p.y, describe(el) if el else target, "picked", ms, 0.9, el.get("role", "") if el else "", el)

    async def look_up(self, targets: Mapping[str, bool]) -> None:
        """Before a batch: find all its targets in one look instead of one look
        each, those that no name decides. {target: text goes there}. `find`
        then takes them, if the screen still has them where they were."""
        self._ahead, self._ahead_on = {}, None
        frame = self.frame() if self.picker is not None else None
        if frame is None or len(targets) < 2:
            return
        cands = await self.ax_query() if self.ax_query is not None else None
        open_ones = {t: typing for t, typing in targets.items() if not _by_name(t, cands or [], typing)}
        if len(open_ones) < 2:
            return
        try:
            self._ahead = await self.picker.pick_all(open_ones, frame, cands or [], self.request())
        except Exception:  # each one is looked for by itself then
            return
        self._ahead_on = frame

    def _from_ahead(self, target: str, cands: list[dict], t0: float) -> Found | None:
        pick, seen = self._ahead.pop(target, None), self._ahead_on
        if pick is None or seen is None:
            return None  # not on the screen then: it may be by now
        if pick.element is None:
            now = self.frame()
            return None if now is None or self._other_screen(seen, now) else self._picked(pick, target, t0)
        here = next((c for c in cands if _same_control(pick.element, c)), None)
        return None if here is None else self._picked(replace(pick, element=here), target, t0)

    async def find(self, target: str, *, wait_s: float = 1.5, typing: bool = False) -> Found | None:
        """The place of a target, retrying briefly: it may be about to appear.
        `typing`: text goes there next, so a field is meant and not its label."""
        t0 = time.perf_counter()
        deadline = t0 + wait_s
        cands: list[dict] | None = None
        looking = self.picker is not None
        looked: Frame | None = None  # what the picker was last shown
        looks = 0
        while True:
            # A table can arrive while the client is answering ax.query.
            previous = self.elements.latest if self.elements is not None else None
            seq = self.ring.seq if self.ring is not None else 0  # a frame during the query wakes the retry
            cands = await self.ax_query() if self.ax_query is not None else None
            if cands and (m := _by_name(target, cands, typing)):
                self.stats["ax"] += 1
                return self._found(m[0], "ax", t0, m[1])
            if target in self._ahead and (ahead := self._from_ahead(target, cands or [], t0)):
                return ahead
            frame = self.frame() if looking else None
            if frame is not None and looks < MAX_LOOKS and (looked is None or self._other_screen(looked, frame)):
                looks, looked = looks + 1, frame
                try:
                    found = await self._pick(target, frame, cands or [], t0, typing)
                except Exception:  # no answer: the names have to do
                    looking = False
                else:
                    if found is not None:
                        return found
            if cands and (m := match_ax(target, cands)):
                # Without a picker the best name decides, as far as it can.
                # With one that did not answer, only a name, never a place in
                # a list. One that says it is not there is believed.
                if self.picker is None or ((not looking or self.frame() is None) and not vague(target)):
                    self.stats["ax"] += 1
                    return self._found(m[0], "ax", t0, m[1])
            remaining = deadline - time.perf_counter()
            if remaining <= 0:
                # The page went on loading while the picker looked: once more.
                newest = self.frame() if looking and looked is not None and looks < MAX_LOOKS else None
                if newest is None or not self._other_screen(looked, newest):
                    break
                continue
            if cands is None and not looking:  # nothing that could change its mind
                break
            await self._wait_for_retry(target, previous, min(AX_POLL_S, remaining), seq)
        if looking and looked is not None:
            self.stats["miss"] += 1
            return None  # someone who sees the screen says it is not there
        if cands and self.chooser is not None:
            c = await self._choose(target, cands)
            if c is not None:
                self.stats["ax_choice"] += 1
                return self._found(c, "ax+choice", t0, 0.8)
        frame = self.frame()
        if self.grounder is not None and frame is not None:
            try:
                async with asyncio.timeout(15):
                    pt = await self.grounder.locate(target, frame)
            except Exception:
                pt = None
            if pt:
                self.stats["grounder"] += 1
                return Found(
                    pt[0], pt[1], target, f"grounder:{self.grounder.name}", (time.perf_counter() - t0) * 1000, 0.7
                )
        self.stats["miss"] += 1
        return None

    @staticmethod
    def _other_screen(a: Frame, b: Frame) -> bool:
        """Frame `b` shows something that `a` did not: worth another look."""
        if a.seq == b.seq:
            return False
        did = effect(a, b)
        return did is None or not (did.nothing or did.tiny)
