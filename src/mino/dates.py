"""A whole date typed into one part of a date field.

A browser lists a date field as its day, month and year, each a control of its
own. Models write `type #42 "15/01/2027"` into one of them all the same; the
year then took all the digits. Such a line is spread over the three parts.
"""

from __future__ import annotations

import datetime
import re

from .commands import Command, element_name

PART_ROLE = "AXIncrementor"
PARTS = ("day", "month", "year")
MONTHS = ("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
_YEAR_FIRST = re.compile(r"(\d{4})[-/. ](\d{1,2})[-/. ](\d{1,2})")
_YEAR_LAST = re.compile(r"(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4})")
_DAY_NAME = re.compile(r"(\d{1,2})(?:st|nd|rd|th)?[-/. ]*([a-z]{3,9})\.?,?[-/. ]*(\d{4})")
_NAME_DAY = re.compile(r"([a-z]{3,9})\.? *(\d{1,2})(?:st|nd|rd|th)?,? *(\d{4})")


def _month(name: str) -> int | None:
    full = [datetime.date(2000, m, 1).strftime("%B").lower() for m in range(1, 13)]
    return next((i for i, m in enumerate(full, 1) if name[:3] == MONTHS[i - 1] and m.startswith(name[:9])), None)


def read_date(text: str, day_first: bool = True) -> datetime.date | None:
    """The date `text` is, or None. `day_first` settles 05/06/2027."""
    s = " ".join(text.lower().split())
    if m := _YEAR_FIRST.fullmatch(s):
        y, mo, d = map(int, m.groups())
    elif m := _YEAR_LAST.fullmatch(s):
        a, b, y = map(int, m.groups())
        if (day_first and b <= 12) or a > 12:
            d, mo = a, b
        else:
            mo, d = a, b
    elif (m := _DAY_NAME.fullmatch(s)) and (found := _month(m[2])):
        d, mo, y = int(m[1]), found, int(m[3])
    elif (m := _NAME_DAY.fullmatch(s)) and (found := _month(m[1])):
        mo, d, y = found, int(m[2]), int(m[3])
    else:
        return None
    try:
        return datetime.date(y, mo, d)
    except ValueError:
        return None


def _part(el: dict) -> tuple[str, str] | None:
    """("month", "First delivery date") for the control "Month First delivery date"."""
    if el.get("role") != PART_ROLE:
        return None
    head, _, rest = element_name(el).partition(" ")
    return (head.lower(), rest.strip()) if head.lower() in PARTS else None


def spread(cmd: Command, table) -> list[Command]:
    """`cmd`, or one `type` line per part when it types a whole date into one."""
    if cmd.verb != "el_type" or table is None or (own := _part(cmd.args["element"])) is None:
        return [cmd]
    n = cmd.args["el"]
    near: dict[str, int] = {}
    # The parts beside this one: a page may ask for two dates of one name.
    for k, el in sorted(table.elements.items(), key=lambda kv: abs(kv[0] - n)):
        if (p := _part(el)) and p[1] == own[1]:
            near.setdefault(p[0], k)
    if set(near) != set(PARTS):
        return [cmd]
    x = {p: table.elements[k]["x"] for p, k in near.items()}
    date = read_date(cmd.args["text"], day_first=x["day"] < x["month"])
    if date is None:
        return [cmd]
    digits = {"day": f"{date.day:02d}", "month": f"{date.month:02d}", "year": f"{date.year:04d}"}
    return [
        Command(
            "el_type",
            {**cmd.args, "el": near[p], "element": table.elements[near[p]], "text": digits[p]},
            f'type #{near[p]} "{digits[p]}"',
            cmd.index,
        )
        for p in sorted(PARTS, key=x.__getitem__)
    ]
