"""The screen as a numbered list, for the Live model.

A live model sees the screen as a small, soft video: it can tell a list of
songs from a form, but not read a 13 px label, and it cannot point. The app
already reads every control of the app in front (elements.py), exact names and
places included. The model gets that list, and acts on a control by its number.
Nothing has to be found by name then, which cost a look by another model
(3 to 7 seconds) and was wrong when the name was.

The app numbers each of its lists afresh. Here a control keeps its number for
the whole session: a call written against the list from two steps ago means the
one that is called the same (and, of several, the one next to the same thing),
or none at all.
"""

from __future__ import annotations

from collections import defaultdict
from dataclasses import dataclass

from ..commands import element_describe, element_name, element_role, quote
from ..elements import ElementTable

TEXT_ROLES = {"AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "field", "combobox"}
# One part of a date (its day, its month), or a number with arrows: digits go
# in as into a field, and what it held gives way by itself.
DIGITS_ROLE = "AXIncrementor"
MAX_LINES = 120
MAX_CHANGED = 50
MAX_NAME = 70
MAX_VALUE = 60
FULL_VALUE = 110  # a value this long may have been cut by the app: it says nothing about its end
SAME_PLACE_PX = 4
MAX_KNOWN = 5000


def signature(el: dict) -> tuple:
    """What a control is called, as the app checks it before it acts: its
    value (typed text) and its place are not part of it."""
    return (el.get("role", ""), *(str(el.get(k) or "") for k in ("title", "label", "placeholder", "id")))


def center(el: dict) -> tuple[float, float]:
    return el["x"] + el["w"] / 2, el["y"] + el["h"] / 2


def _apart(a: dict, b: dict) -> float:
    """Distance, with a different row further away than a different column."""
    (ax, ay), (bx, by) = center(a), center(b)
    return abs(ax - bx) + 4 * abs(ay - by)


def is_field(el: dict | None) -> bool:
    return el is not None and (el.get("role") in TEXT_ROLES or el.get("role") == DIGITS_ROLE)


def _plain(text: object) -> str:
    return "".join(ch for ch in str(text or "").casefold() if ch.isalnum())


def shows(el: dict, text: str) -> bool | None:
    """Whether a field holds the text that was typed into it. None: its value
    does not say (an editor, a very long text, nothing to compare)."""
    want, value = _plain(text)[:20], str(el.get("value") or "")
    if not want:
        return None
    if want in _plain(value):
        return True
    # A date part may read "January" or "1" where "01" was typed.
    return None if len(value) >= FULL_VALUE or el.get("role") in ("AXTextArea", DIGITS_ROLE) else False


@dataclass(frozen=True)
class Listed:
    """One control, as the newest list of the app has it."""

    number: int  # what the model calls it
    table: ElementTable
    n: int  # its number in that list, for the app
    el: dict

    def describe(self) -> str:
        return f"#{self.number} {element_describe(self.el)}"


class ScreenList:
    def __init__(self) -> None:
        self.table: ElementTable | None = None
        self.now: dict[int, Listed] = {}
        self._numbers: dict[tuple, int] = {}  # which control -> its number
        self._last = 0
        self._shown: dict[int, str] = {}  # what the model was told about each

    def update(self, table: ElementTable) -> None:
        """Take over a new list from the app."""
        if table is self.table:
            return
        if len(self._numbers) > MAX_KNOWN:
            self._numbers.clear()  # the numbers go on from where they are
        self.table, self.now = table, {}
        for key, (n, el) in self._keys(table).items():
            if key not in self._numbers:
                self._last += 1
                self._numbers[key] = self._last
            number = self._numbers[key]
            self.now[number] = Listed(number, table, n, el)

    @staticmethod
    def _keys(table: ElementTable) -> dict[tuple, tuple[int, dict]]:
        """What makes each control that control: its role and names. When
        several share them (twenty "More" buttons), also the nearest thing with
        a name of its own and where the control is from there. Its place on the
        screen would not do: after scrolling by a row, the button at the same
        place belongs to something else."""
        same: dict[tuple, list[tuple[int, dict]]] = defaultdict(list)
        for n, el in table.elements.items():
            same[signature(el)].append((n, el))
        alone = [group[0][1] for sig, group in same.items() if len(group) == 1 and element_name(group[0][1])]
        keys: dict[tuple, tuple[int, dict]] = {}
        for sig, group in same.items():
            if len(group) == 1:
                keys[sig] = group[0]
                continue
            for n, el in group:
                beside = min(alone, key=lambda a, el=el: _apart(a, el), default=None)
                if beside is None:  # nothing to tell it by: the number is good for this list only
                    keys[(sig, table.table, n)] = (n, el)
                    continue
                (x, y), (bx, by) = center(el), center(beside)
                keys[(sig, signature(beside), round((x - bx) / 8), round((y - by) / 8))] = (n, el)
        return keys

    def get(self, number: int) -> Listed | None:
        return self.now.get(number)

    def known(self, number: int) -> bool:
        """The model was given this number once, even if the control is gone."""
        return 0 < number <= self._last

    def find(self, el: dict) -> Listed | None:
        """The listed control that is this element (from another reading of the
        same app): the same names, at the same place."""
        sig, (x, y) = signature(el), center(el)
        for item in self.now.values():
            if signature(item.el) != sig:
                continue
            ix, iy = center(item.el)
            if abs(ix - x) <= SAME_PLACE_PX and abs(iy - y) <= SAME_PLACE_PX:
                return item
        return None

    # ------------------------------------------------------------ as text
    def line(self, item: Listed) -> str:
        """`#12 button "Search" @512,80`, the place on a 0-1000 grid."""
        el, t = item.el, item.table
        name, value = element_name(el), str(el.get("value") or "")
        out = f"#{item.number} {element_role(el)}"
        if name:
            out += " " + quote(name[:MAX_NAME])
        elif el.get("ancestor"):
            out += " in " + quote(str(el["ancestor"])[:MAX_NAME])
        if value and value != name:
            out += " = " + quote(value[:MAX_VALUE])
        elif is_field(el) and not value:
            out += " (empty)"
        if el.get("enabled") is False:
            out += " (disabled)"
        if el.get("layer"):
            out += f" (in open {el['layer']})"
        x, y = center(el)
        return f"{out} @{round(x * 1000 / max(1, t.width))},{round(y * 1000 / max(1, t.height))}"

    def _worth(self) -> list[Listed]:
        """What is worth a line: something with a name or a value, or a field.
        The app lists what is in an open menu or dialog first, then controls,
        then text."""
        keep = (
            i
            for i in self.now.values()
            if element_name(i.el) or i.el.get("value") or i.el.get("ancestor") or is_field(i.el)
        )
        return list(keep)[:MAX_LINES]

    def lines(self) -> list[str]:
        """The whole list."""
        items = self._worth()
        self._shown = {i.number: self.line(i) for i in items}
        return list(self._shown.values())

    def news(self) -> dict:
        """What the model does not know yet: `controls` (the whole list) when
        most of it is new, else `controls_changed`, else nothing."""
        items = self._worth()
        new = [i for i in items if self._changed(i)]
        if not new:
            return {}
        if len(new) * 2 >= len(items):
            return {"controls": self.lines()}
        told = {i.number: self.line(i) for i in new[:MAX_CHANGED]}
        self._shown.update(told)
        return {"controls_changed": list(told.values())}

    def _changed(self, item: Listed) -> bool:
        """New to the model, or not as it was told: another value, or moved by
        more than a hair."""
        before, now = self._shown.get(item.number), self.line(item)
        if before is None or before == now:
            return before is None
        (was, _, at), (is_, _, here) = before.rpartition(" @"), now.rpartition(" @")
        return was != is_ or any(abs(int(a) - int(b)) > 5 for a, b in zip(at.split(","), here.split(",")))
