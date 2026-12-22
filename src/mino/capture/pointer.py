"""The mouse pointer, drawn onto a picture for a model that only gets pictures.

Frames from the app come without the pointer: drawn in by the capture, it
covered what it pointed at, and every move made the screen look changed. The
app sends its place with each frame instead (`media.frame.meta.cursor`). A
planner reads it as text; a Live model gets it drawn here, so "click this"
still shows what the user points at.
"""

from __future__ import annotations

from dataclasses import replace
from io import BytesIO

from PIL import Image, ImageDraw

from ..types import Frame

# The usual arrow, tip at 0,0, for a picture 1280 px wide.
ARROW = ((0, 0), (0, 17), (4, 13.5), (6.8, 20), (9.6, 18.8), (6.9, 12.5), (12.2, 12.2))


def point_in(value, width: int, height: int) -> list[int] | None:
    """A `cursor` value as [x, y] inside a frame of this size, or None."""
    if not (isinstance(value, list) and len(value) == 2 and all(type(v) is int for v in value)):
        return None
    x, y = value
    return [x, y] if 0 <= x < width and 0 <= y < height else None


def with_pointer(f: Frame, at) -> Frame:
    """The frame with the pointer drawn at `at` (frame pixels)."""
    if at is None:
        return f
    try:
        with Image.open(BytesIO(f.jpeg)) as im:
            img = im.convert("RGB")
    except OSError:
        return f
    # The picture may be smaller than the size the frame keeps for coordinates.
    x, y = at[0] * img.width / max(1, f.width), at[1] * img.height / max(1, f.height)
    k = max(1.0, max(img.size) / 1280) if not f.meta.get("crop") else 1.0
    shape = [(x + dx * k, y + dy * k) for dx, dy in ARROW]
    draw = ImageDraw.Draw(img)
    draw.polygon(shape, fill=(0, 0, 0))
    draw.line([*shape, shape[0]], fill=(255, 255, 255), width=max(1, round(1.6 * k)), joint="curve")
    buf = BytesIO()
    img.save(buf, "JPEG", quality=80)
    return replace(f, jpeg=buf.getvalue())
