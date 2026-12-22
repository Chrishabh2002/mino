"""What an action did to the screen, measured on the two pictures.

"This frame differs from the last one" is not an answer: a caret that blinks
or the clock in the menu bar makes every frame differ. Taken as one, a click
that missed was reported as "the screen changed", to the planner and to Live,
and nothing ever noticed the miss. Here the picture before the action is
compared with the one after it, cell by cell, and the answer says how much
changed and whether that was where the click went.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from io import BytesIO

from PIL import Image, ImageChops

from ..types import Frame

NONE, SPOT, PART, SCREEN = "none", "spot", "part", "screen"

LUMA = 10  # what did not change is encoded the same: this only drops its noise next to a change
CELL = 16  # frame pixels per side of one compared cell
SPOT_SHARE = 0.004  # up to this share of the screen is a spot: a checkbox, a caret that moved
SCREEN_SHARE = 0.4
# The menu bar, as a share of the frame's height: its clock ticks and its
# icons blink, whatever was clicked.
MENU_BAR = 0.024
# How far from a click a change still is "where you clicked", of the long edge.
NEAR = 0.04


@dataclass(frozen=True)
class Effect:
    kind: str  # none | spot | part | screen
    share: float = 0.0  # of the screen
    near: bool | None = None  # something changed where a click went; None: no click
    busy: bool = False  # only where things were changing before the action too
    tiny: bool = False  # no bigger than a text cursor: it may just have blinked

    @property
    def nothing(self) -> bool:
        return self.kind == NONE

    def words(self) -> str:
        """For the model: "the screen changed" without the detail hides a miss."""
        if self.kind == NONE:
            return "nothing on screen changed"
        if self.busy:
            return "only an area that was already changing by itself (a video, a page still loading) changed"
        if self.tiny and self.near is None:
            return "only a tiny spot changed, no bigger than the text cursor"
        where = {None: "", True: " where you clicked", False: " away from where you clicked"}[self.near]
        if self.kind == SPOT:
            return f"only a small spot{where} changed"
        if self.kind == PART:
            return f"part of the screen changed (about {max(1, round(self.share * 100))}%)"
        return "most of the screen changed"


def _gray(frame: Frame) -> Image.Image | None:
    """The frame in gray at half size, decoded at that size (a few ms)."""
    try:
        with Image.open(BytesIO(frame.jpeg)) as im:
            im.draft("L", (max(1, frame.width // 2), max(1, frame.height // 2)))
            im = im.convert("L")
    except OSError:
        return None
    size = (max(1, frame.width // 2), max(1, frame.height // 2))
    return im if im.size == size else im.resize(size, Image.Resampling.BOX)


def changed_cells(a: Frame, b: Frame) -> set[tuple[int, int]] | None:
    """The cells (column, row) that differ between two frames of one size;
    None when they cannot be compared."""
    if (a.width, a.height) != (b.width, b.height):
        return None
    if a.jpeg == b.jpeg:
        return set()
    before, after = _gray(a), _gray(b)
    if before is None or after is None:
        return None
    diff = ImageChops.difference(before, after).point(lambda v: 255 if v > LUMA else 0)
    cells = diff.reduce(CELL // 2)  # one changed pixel of the 64 still shows
    cols = cells.width
    return {(i % cols, i // cols) for i, v in enumerate(cells.tobytes()) if v}


def _is_caret(cells: set[tuple[int, int]]) -> bool:
    """A blinking caret: one thin upright mark."""
    cols, rows = {c for c, _ in cells}, {r for _, r in cells}
    return len(cols) <= 2 and len(rows) <= 3 and max(cols) - min(cols) <= 1 and max(rows) - min(rows) <= 2


def effect(
    before: Frame,
    after: Frame,
    clicks: Sequence[tuple[int, int]] = (),
    earlier: Frame | None = None,
) -> Effect | None:
    """What changed from `before` to `after`. `clicks`: where the action
    clicked, in frame pixels. `earlier`: a frame from before `before`, with no
    action between the two, to tell what was changing by itself. None when the
    frames cannot be compared."""
    cells = changed_cells(before, after)
    if cells is None:
        # Another size: the display or the shared window changed.
        return Effect(SCREEN, 1.0) if (before.width, before.height) != (after.width, after.height) else None
    reach = NEAR * max(after.width, after.height)

    def by_a_click(cell: tuple[int, int]) -> bool:
        x, y = (cell[0] + 0.5) * CELL, (cell[1] + 0.5) * CELL
        return any(abs(x - cx) <= reach and abs(y - cy) <= reach for cx, cy in clicks)

    near = {c for c in cells if by_a_click(c)}
    if not after.meta.get("region"):  # a whole screen, with its menu bar
        top = MENU_BAR * after.height
        cells = {c for c in cells if c in near or (c[1] + 0.5) * CELL > top}
    tiny = bool(cells) and _is_caret(cells)
    # A click that only made a caret blink somewhere else did nothing. A key
    # that changed as little may have typed one letter: that is said instead.
    if not cells or (tiny and clicks and not near):
        return Effect(NONE, 0.0, False if clicks else None)
    share = len(cells) * CELL * CELL / max(1, after.width * after.height)
    kind = SPOT if share <= SPOT_SHARE else PART if share < SCREEN_SHARE else SCREEN
    busy = False
    if earlier is not None and not near and (moving := changed_cells(earlier, before)):
        # A whole page that loaded in between is not a video playing on one.
        if len(moving) * CELL * CELL < SCREEN_SHARE * after.width * after.height:
            around = {(c + dc, r + dr) for c, r in moving for dc in (-1, 0, 1) for dr in (-1, 0, 1)}
            busy = cells <= around
    return Effect(kind, min(1.0, share), bool(near) if clicks else None, busy, tiny)
