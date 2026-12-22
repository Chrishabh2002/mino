"""What the model has read on the screens it left, during one task.

The model sees only the current screen and its own short notes. Asked to copy
three codes from three pages, Gemini Flash-Lite noted the first one and made up
the other two. So the brain keeps the texts of each page: they come back with
every later turn, and a code that stands nowhere is questioned before it is
typed.
"""

from __future__ import annotations

import re
from collections.abc import Iterable

from ..commands import Command, element_name, element_role
from ..elements import ElementTable

MAX_PAGES = 6
PAGE_CHARS = 400
TEXT_CHARS = 80
# The address of a browser page tells pages apart; then the tab that is open.
# Not the "Address" field of a form.
_ADDRESS = re.compile(r"address and search|address bar|enter address|smart search", re.I)
# KX-4417, MH12AB1234: capitals and three digits in a row or more.
_CODE = re.compile(r"(?<![\w-])(?=[\w-]*[A-Z])(?=[\w-]*\d{3})[A-Z0-9][A-Z0-9-]{4,}(?![\w-])")
MAX_DOUBTS = 2


def _plain(text: str) -> str:
    return "".join(c for c in text.casefold() if c.isalnum())


def page_name(table: ElementTable) -> str:
    """What tells this page from the others, or "" (one page all along)."""
    tab = ""
    for el in table.elements.values():
        role, value = element_role(el), str(el.get("value") or "")
        if role in ("textfield", "combobox") and value and _ADDRESS.search(element_name(el)):
            return value
        if role in ("radiobutton", "tab") and value == "1" and not tab:
            tab = element_name(el)
    return tab


class PagesRead:
    def __init__(self, task: str = ""):
        self._pages: dict[str, list[str]] = {}
        self._seen = _plain(task)  # everything shown so far, letters and digits only
        self._doubts = 0

    def add(self, table: ElementTable | None, told: Iterable[str] = ()) -> str:
        """Remember the texts of the screen the model gets now; its name.
        `told`: what else it has from the user (spoken words, notes)."""
        self._note(*told)
        if table is None:
            return ""
        texts: list[str] = []
        controls = {element_name(el) for el in table.elements.values() if element_role(el) != "statictext"}
        for el in table.elements.values():
            name, value = element_name(el), str(el.get("value") or "")
            self._note(name, value)
            text = " ".join((value or name).split())[:TEXT_CHARS]
            if element_role(el) == "statictext" and text and text not in controls and text not in texts:
                texts.append(text)
        page = page_name(table)
        if page:
            self._pages.pop(page, None)  # the latest page last
            self._pages[page] = texts
            for old in list(self._pages)[:-MAX_PAGES]:
                del self._pages[old]
        return page

    def _note(self, *texts: str) -> None:
        for t in texts:
            p = _plain(t)
            if p and p not in self._seen:
                self._seen += " " + p

    def lines(self, now: str) -> list[str]:
        """The pages left behind, one line each. What stands on every page
        (its header) is left out; past the limit, texts with a number stay."""
        pages = list(self._pages.items())
        shared = set.intersection(*(set(t) for _, t in pages)) if len(pages) > 1 else set()
        out = []
        for page, texts in pages:
            texts = [t for t in texts if t not in shared]
            if page == now or not texts:
                continue
            if sum(len(t) + 3 for t in texts) > PAGE_CHARS:
                texts = [t for t in texts if any(c.isdigit() for c in t)] or texts
            line = ""
            for t in texts:
                if len(line) + len(t) + 3 > PAGE_CHARS:
                    break
                line += (" | " if line else "") + t
            out.append(f"{page[:TEXT_CHARS]}: {line}")
        return out

    def doubt(self, cmd: Command) -> str | None:
        """Why a typed code is questioned: neither the task nor any screen of
        it had it. Written once more it is typed (read in the picture, or made
        up because the user asked for that)."""
        if cmd.verb not in ("type", "el_type") or self._doubts >= MAX_DOUBTS or cmd.args["text"].startswith("="):
            return None
        new = [c for c in _CODE.findall(cmd.args["text"]) if _plain(c) not in self._seen]
        if not new:
            return None
        self._doubts += 1
        self._note(*new)
        return (
            f"{', '.join(new[:3])} stands neither in the task nor on any screen you were shown. Never make up a value: "
            "go to the page that shows it and copy it. If you did read it in the picture, write the line again"
        )
