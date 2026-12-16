"""Regional pixel diffing around a click point, excluding the cursor."""

from __future__ import annotations

from io import BytesIO

from PIL import Image, ImageChops

from ..commands import Command
from ..types import Frame

CLICK_VERBS = {"click", "double", "el_press"}


def click_target(cmd: Command) -> tuple[int, int, dict | None] | None:
    """Return `(x, y, element)` in frame pixels for a click command, or None."""
    if cmd.verb in ("click", "double"):
        return cmd.args["x"], cmd.args["y"], None
    if cmd.verb == "el_press":
        el = cmd.args.get("element")
        if isinstance(el, dict):
            return el["x"] + el["w"] // 2, el["y"] + el["h"] // 2, el
    return None


def click_region_box(
    x: int,
    y: int,
    width: int,
    height: int,
    *,
    element: dict | None = None,
    radius: int = 80,
) -> tuple[int, int, int, int]:
    """Return `(x0, y0, x1, y1)` around `(x, y)`, expanded for `element` if given."""
    x0, y0, x1, y1 = x - radius, y - radius, x + radius, y + radius
    if isinstance(element, dict):
        x0 = min(x0, element["x"] - 16)
        y0 = min(y0, element["y"] - 16)
        x1 = max(x1, element["x"] + element["w"] + 16)
        y1 = max(y1, element["y"] + element["h"] + 16)
    x0 = max(0, x0)
    y0 = max(0, y0)
    x1 = min(width, x1)
    y1 = min(height, y1)
    return x0, y0, max(x0 + 1, x1), max(y0 + 1, y1)


def _mask_cursor(crop: Image.Image, box: tuple[int, int, int, int], cursor: tuple[int, int] | None) -> None:
    """Zero a cursor-sized patch around `cursor` inside `crop` so pointer motion cannot register."""
    if cursor is None:
        return
    cx, cy = cursor
    bx0, by0, bx1, by1 = box
    mx0 = max(bx0, cx - 12) - bx0
    my0 = max(by0, cy - 12) - by0
    mx1 = min(bx1, cx + 28) - bx0
    my1 = min(by1, cy + 32) - by0
    if mx1 > mx0 and my1 > my0:
        crop.paste((0, 0, 0), (mx0, my0, mx1, my1))


def click_region_changed(
    before: Frame,
    after: Frame,
    point: tuple[int, int],
    *,
    element: dict | None = None,
    cursor_before: tuple[int, int] | None = None,
    cursor_after: tuple[int, int] | None = None,
    radius: int = 80,
    channel_threshold: int = 14,
) -> bool | None:
    """Compare `before` and `after` pixels in a region around `point`, excluding cursor.

    Returns None when either frame payload is not a decodable image (e.g. stub bytes in unit tests).
    """
    if not before.jpeg or not after.jpeg:
        return None
    if (before.width, before.height) != (after.width, after.height):
        return True
    try:
        with Image.open(BytesIO(before.jpeg)) as im_b, Image.open(BytesIO(after.jpeg)) as im_a:
            box = click_region_box(point[0], point[1], after.width, after.height, element=element, radius=radius)
            crop_b = im_b.convert("RGB").crop(box)
            crop_a = im_a.convert("RGB").crop(box)
    except Exception:
        return None
    _mask_cursor(crop_b, box, cursor_before)
    _mask_cursor(crop_b, box, cursor_after)
    _mask_cursor(crop_a, box, cursor_before)
    _mask_cursor(crop_a, box, cursor_after)
    diff = ImageChops.difference(crop_b, crop_a)
    r, g, b = diff.split()
    max_ch = ImageChops.lighter(ImageChops.lighter(r, g), b)
    hist = max_ch.histogram()
    changed_px = sum(hist[channel_threshold + 1 :])
    area = crop_b.width * crop_b.height
    min_pixels = min(4, max(1, area // 100))
    return changed_px >= min_pixels
