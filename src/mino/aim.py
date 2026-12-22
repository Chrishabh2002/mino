"""Where a pixel click really goes.

A model points at a small control (a checkbox, a close button, a toolbar
icon) with an error of several screenshot pixels, about as much as the control
is wide. The turn's element table says exactly where the controls are, so a
click that lands on the rim of one, or just beside one, is put on it.

The rules keep this from turning a click into another one:

- A click already on a control stays on that control. It is only moved off the
  rim, never over to a neighbour.
- A control can sit inside another target: the close button in a tab, the star
  in a list row. A click beside the inner one takes it only away from the middle
  of the outer one, where a click meant for the outer one goes.
- A click on text or on a picture means that thing.
- Between two controls, the nearer one must be clearly nearer. Otherwise the
  click stays where the model put it, and the model hears what was near.
- While a menu, sheet or dialog is open, only what is in it is a candidate.

The brain aims before the safety gate reads the line, so the gate judges the
control the click will land on.
"""

from __future__ import annotations

from .elements import ACTIONABLE, ElementTable

# What a person would call a control. Rows and cells hold controls: their own
# body is a target too.
CONTAINERS = frozenset({"AXRow", "AXCell"})
CONTROLS = frozenset(ACTIONABLE) - CONTAINERS
# Inside these the exact spot matters: a value along a track, a place in a
# text, the upper or the lower arrow. A click on one is never moved.
EXACT_SPOT = frozenset({"AXSlider", "AXIncrementor", "AXTextArea"})

# How far beside a control still counts as meant for it, as a share of the
# frame's long edge: a model's error grows with the picture it looked at, not
# with the size of the control. 9 px of a 1280 px frame, 13 px of a 1920 px one.
MISS = 0.007
# How much nearer than the next control the nearest one must be, in reaches.
CLEARLY = 0.5
# How far from the middle of a tab or a row a click is no longer meant for it.
OFF_CENTRE = 3
# How far around a click that did nothing to look for what was meant.
NEARBY = 0.03


def reach(table: ElementTable) -> float:
    return MISS * max(table.width, table.height)


def contains(el: dict, x: float, y: float) -> bool:
    return el["x"] <= x < el["x"] + el["w"] and el["y"] <= y < el["y"] + el["h"]


def gap(el: dict, x: float, y: float) -> float:
    """Distance in pixels from a point to the element; 0 inside it."""
    dx = max(el["x"] - x, 0, x - (el["x"] + el["w"] - 1))
    dy = max(el["y"] - y, 0, y - (el["y"] + el["h"] - 1))
    return (dx * dx + dy * dy) ** 0.5


def encloses(outer: dict, inner: dict) -> bool:
    return (
        outer["x"] <= inner["x"]
        and outer["y"] <= inner["y"]
        and outer["x"] + outer["w"] >= inner["x"] + inner["w"]
        and outer["y"] + outer["h"] >= inner["y"] + inner["h"]
    )


def hit(table: ElementTable, x: float, y: float) -> dict | None:
    """The smallest element under a point, or None."""
    under = [(el["w"] * el["h"], n, el) for n, el in table.elements.items() if contains(el, x, y)]
    return min(under, key=lambda u: (u[0], u[1]))[2] if under else None


def _axis(at: int, start: int, size: int, margin: float, centre_below: float) -> int:
    """One coordinate, moved as little as needed to sit inside the control:
    the middle of a small one, else at least `margin` from its edges."""
    if size <= centre_below:
        return start + size // 2
    m = int(min(size / 4, margin))
    return max(start + m, min(start + size - 1 - m, at))


def _onto(table: ElementTable, el: dict, x: int, y: int, *, centre: bool) -> tuple[int, int] | None:
    """The point on `el` for a click at x, y; None when something else that
    takes clicks is on top of it there."""
    r = reach(table)
    small = 3 * r if centre else 0
    to = (_axis(x, el["x"], el["w"], r / 2, small), _axis(y, el["y"], el["h"], r / 2, small))
    if not (0 <= to[0] < table.width and 0 <= to[1] < table.height):
        return None
    top = hit(table, *to)
    if top is el or (top is not None and top.get("role") not in ACTIONABLE and encloses(el, top)):
        return to  # the control itself, or its own label or icon
    return None


def _candidates(table: ElementTable, x: int, y: int, within: float) -> list[tuple[float, int, int, dict]]:
    """Enabled controls at most `within` pixels from a point, nearest first
    (of two in the same place, the smaller)."""
    # An open menu or dialog covers what is behind it, which stays listed.
    layered = any(el.get("layer") for el in table.elements.values())
    out = []
    for n, el in table.elements.items():
        if el["role"] not in CONTROLS or el.get("enabled") is False or (layered and not el.get("layer")):
            continue
        d = gap(el, x, y)
        if d <= within:
            out.append((d, el["w"] * el["h"], n, el))
    return sorted(out, key=lambda c: c[:3])


def aim(table: ElementTable, x: int, y: int, *, beside: bool = True) -> tuple[int, int, dict] | None:
    """Where a click at x, y should go and the control it is for, or None to
    leave it as the model wrote it. `beside`: also take a near miss."""
    on = hit(table, x, y)
    role = on["role"] if on is not None else None
    if role in EXACT_SPOT:
        return None
    found = _beside(table, on, x, y) if beside else None
    if found is not None and found["role"] not in EXACT_SPOT:
        to = _onto(table, found, x, y, centre=True)
        if to is not None:
            return (*to, found)
    if role in CONTROLS:
        to = _onto(table, on, x, y, centre=False)
        if to is not None and to != (x, y):
            return (*to, on)
    return None


def _beside(table: ElementTable, on: dict | None, x: int, y: int) -> dict | None:
    """The control a click that landed on `on` (None: on nothing) just
    missed, when there is exactly one it can have been meant for."""
    r = reach(table)
    near = _candidates(table, x, y, 2 * r)
    if on is not None:
        outer = on
        if on["role"] in CONTAINERS:
            rows = [el for el in table.elements.values() if el["role"] == "AXRow" and contains(el, x, y)]
            outer = min(rows, key=lambda el: el["w"] * el["h"], default=on)
        elif on["role"] not in CONTROLS:
            return None  # text or a picture: it may well be what was meant
        middle = (outer["x"] + outer["w"] / 2, outer["y"] + outer["h"] / 2)
        if max(abs(x - middle[0]), abs(y - middle[1])) < OFF_CENTRE * r:
            return None
        near = [c for c in near if c[3] is not on and encloses(outer, c[3])]
    if not near or near[0][0] > r:
        return None
    d, _, _, el = near[0]
    if any(other - d < CLEARLY * r and not encloses(rival, el) for other, _, _, rival in near[1:]):
        return None  # it could be either
    return el


def nearby(table: ElementTable, x: int, y: int, limit: int = 3) -> list[tuple[int, dict]]:
    """The controls around a click that did nothing, nearest first, for the
    model to pick from by number."""
    found = _candidates(table, x, y, NEARBY * max(table.width, table.height))
    return [(n, el) for _, _, n, el in found[:limit]]
