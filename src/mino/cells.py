"""A table written in one `type` line, cell by cell into a spreadsheet.

Models fill a sheet with `press tab` after every cell and forget the end of the
row: the second row then lands beside the first one. With the table in one line
(`type "Item\\tQty\\nChairs\\t12"`) the keys follow from the text: Tab to the
next cell, Return to the first cell of the next row, as in Excel, Numbers and
Google Sheets. Each key is a line of its own, so the gate reads every one.
"""

from __future__ import annotations

from .commands import Command, quote


def is_table(text: str) -> bool:
    """Rows of cells with tabs between them. Tabs that only indent (code,
    an outline) are no table."""
    rows = [r for r in text.replace("\r\n", "\n").split("\n") if r.strip()]
    inner = ["\t" in r.lstrip("\t") for r in rows]
    return any(inner) and all(cells or not r.startswith("\t") for r, cells in zip(rows, inner))


def spread(cmd: Command) -> list[Command]:
    """`cmd`, or one line per key when it types a table."""
    if cmd.verb not in ("type", "el_type") or not is_table(cmd.args["text"]):
        return [cmd]
    rows = cmd.args["text"].replace("\r\n", "\n").rstrip("\n").split("\n")
    out: list[Command] = []

    def key(name: str) -> None:
        out.append(Command("press", {"keys": [name]}, f"press {name}", cmd.index))

    for i, row in enumerate(rows):
        for j, cell in enumerate(row.split("\t")):
            if j:
                key("tab")
            if i == 0 and j == 0 and cmd.verb == "el_type":
                n = cmd.args["el"]
                if cell:
                    out.append(Command("el_type", {**cmd.args, "text": cell}, f"type #{n} {quote(cell)}", cmd.index))
                else:
                    where = {k: v for k, v in cmd.args.items() if k != "text"}
                    out.append(Command("el_press", where, f"press #{n}", cmd.index))
            elif cell:
                out.append(Command("type", {"text": cell}, f"type {quote(cell)}", cmd.index))
        # One row alone is left open: the model writes its own Return after it.
        if len(rows) > 1 or cmd.args["text"].endswith("\n"):
            key("return")
    return out
