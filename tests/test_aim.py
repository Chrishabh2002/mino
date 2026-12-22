"""Clicks meant for a small control land on it, and the safety gate reads the
control they land on."""

import asyncio
import io

import pytest
from PIL import Image

from mino.aim import aim, nearby
from mino.capture.gate import fit_jpeg
from mino.commands import Command, parse_line, rescale
from mino.config import Config
from mino.elements import ElementStore, parse_table
from mino.instant import Intent, plan
from mino.live.agent import LiveAgent
from mino.providers.base import Message, ProviderError
from mino.providers.gemini import GeminiProvider, build_payload
from mino.server.session import planner_frame_edge
from mino.types import Frame

from brain_host import as_brain_host
from test_brain import DISPLAY, make

W, H = 1280, 720


@pytest.fixture(autouse=True)
def _mac_brain(monkeypatch):
    as_brain_host(monkeypatch, "macos")


def el(n, role, x, y, w, h, name="", **kw):
    return dict(n=n, role=role, title=name, x=x, y=y, w=w, h=h, **kw)


def table(*els, size=(W, H), seq=0, name="t1"):
    return parse_table(dict(table=name, frame_seq=seq, frame=list(size), elements=list(els)))


CLOSE = el(1, "AXButton", 600, 300, 12, 12, "Close")


# ------------------------------------------------------------- where it goes
@pytest.mark.parametrize("x, y", [(596, 306), (606, 295), (616, 306), (606, 317), (595, 296)])
def test_a_near_miss_goes_to_the_middle_of_a_small_control(x, y):
    to = aim(table(CLOSE), x, y)
    assert to[:2] == (606, 306) and to[2]["title"] == "Close"


def test_a_click_on_the_rim_moves_inside_and_one_well_inside_stays():
    t = table(CLOSE)
    assert aim(t, 600, 300)[:2] == (603, 303)
    assert aim(t, 606, 306) is None and aim(t, 604, 307) is None


def test_a_wide_field_keeps_the_place_along_it():
    t = table(el(1, "AXTextField", 100, 50, 400, 16, "Search"))
    assert aim(t, 380, 45)[:2] == (380, 58)


def test_far_away_is_left_alone():
    assert aim(table(CLOSE), 640, 306) is None
    assert aim(table(), 640, 306) is None


def test_between_two_controls_only_the_clearly_nearer_one():
    t = table(el(1, "AXButton", 100, 100, 16, 16, "Bold"), el(2, "AXButton", 124, 100, 16, 16, "Italic"))
    assert aim(t, 116, 108)[2]["title"] == "Bold"
    assert aim(t, 119, 108) is None and aim(t, 120, 108) is None


def test_a_click_on_one_control_never_moves_to_its_neighbour():
    t = table(el(1, "AXButton", 100, 100, 16, 16, "Archive"), el(2, "AXButton", 116, 100, 16, 16, "Delete"))
    assert aim(t, 115, 108)[2]["title"] == "Archive"


def test_text_and_pictures_are_targets_of_their_own():
    for role in ("AXStaticText", "AXImage"):
        assert aim(table(CLOSE, el(2, role, 613, 295, 80, 20, "Draft 2")), 614, 306) is None


def test_the_close_button_in_a_tab_but_not_from_the_middle_of_the_tab():
    tab, x = el(1, "AXRadioButton", 100, 4, 130, 20, "Inbox"), el(2, "AXButton", 212, 9, 10, 10, "Close tab")
    assert aim(table(tab, x), 208, 14)[2]["title"] == "Close tab"
    assert aim(table(tab, x), 165, 14) is None  # the tab itself
    narrow, x = el(1, "AXRadioButton", 100, 4, 40, 20, "Inbox"), el(2, "AXButton", 124, 9, 10, 10, "Close tab")
    assert aim(table(narrow, x), 121, 14) is None  # as near to the middle of the tab


def test_a_star_in_a_list_row_takes_a_near_miss_the_row_gets_the_rest():
    row, cell = el(1, "AXRow", 200, 100, 800, 28, "Mail 1"), el(2, "AXCell", 240, 100, 760, 28, "Subject")
    star = el(3, "AXButton", 222, 108, 12, 12, "Star")
    t = table(row, cell, star)
    assert aim(t, 238, 114)[:2] == (228, 114)  # on the row
    assert aim(t, 241, 114) is None or aim(t, 241, 114)[2]["title"] == "Star"  # on the cell beside it
    assert aim(t, 600, 114) is None
    # Never into another row.
    below = el(4, "AXButton", 222, 130, 12, 12, "Star 2")
    assert aim(table(row, cell, below), 228, 126) is None


def test_the_exact_spot_matters_on_a_slider_and_in_a_long_text():
    for role in ("AXSlider", "AXIncrementor", "AXTextArea"):
        t = table(el(1, role, 100, 100, 200, 14, "Volume"))
        assert aim(t, 100, 100) is None and aim(t, 150, 97) is None


def test_disabled_controls_and_those_behind_an_open_menu_are_not_candidates():
    assert aim(table(dict(CLOSE, enabled=False)), 596, 306) is None
    item = el(2, "AXMenuItem", 620, 280, 120, 18, "Rename", layer="menu")
    assert aim(table(CLOSE, item), 596, 306) is None
    assert aim(table(CLOSE, item), 680, 278)[2]["title"] == "Rename"


def test_a_control_under_the_aimed_spot_stops_it():
    # Something else that takes clicks lies on the middle of the control.
    t = table(el(1, "AXButton", 600, 300, 20, 20, "Share"), el(2, "AXButton", 606, 306, 8, 8, "Delete"))
    assert aim(t, 597, 310) is None


def test_the_reach_grows_with_the_picture():
    sharp = table(el(1, "AXButton", 900, 450, 18, 18, "Close"), size=(1920, 1080))
    assert aim(sharp, 889, 459)[:2] == (909, 459)  # 11 px off: 7 px of a 1280 px frame


def test_nearby_lists_the_nearest_first():
    t = table(CLOSE, el(2, "AXButton", 640, 300, 12, 12, "Pin"), el(3, "AXButton", 900, 300, 12, 12, "Far"))
    assert [n for n, _ in nearby(t, 630, 306)] == [2, 1]


# --------------------------------------------------------------- in a run
def brain_with(script, *els, size=(W, H), **cfg):
    brain, provider, backend, decider = make(script, max_turns=3, **cfg)
    brain.ring.push(Frame(b"\xff\xd8jpeg", *size, brain.clock.now(), display=DISPLAY))
    brain.elements = ElementStore()
    if els:
        brain.elements.put(table(*els, size=size, seq=99))
    return brain, provider, backend


def clicks(backend):
    return [(round(e.x), round(e.y)) for e in backend.posted if e.kind == "mouse_down"]


def test_the_click_of_a_turn_is_aimed_before_the_gate_reads_it():
    brain, provider, backend = brain_with(
        ["click 590 300\n", 'done "ok"\n'], el(1, "AXButton", 596, 294, 12, 12, "Pin note")
    )
    seen = []
    real = brain.gate.assess

    async def assess(cmd, *a, **k):
        seen.append((cmd.raw, [t.get("title") for t in k.get("targets", []) if t]))
        return await real(cmd, *a, **k)

    brain.gate.assess = assess
    asyncio.run(brain.run("pin the note"))
    assert seen[0] == ("click 602 300 left", ["Pin note"])
    assert clicks(backend) == [(round(602.5 * 1512 / 1280), round(300.5 * 982 / 720))]


def test_a_near_miss_on_a_risky_control_is_judged_as_that_control():
    brain, _, backend = brain_with(
        ["click 590 300\n", 'done "ok"\n'], el(1, "AXButton", 596, 294, 12, 12, "Delete account")
    )
    asked = []

    async def confirm(cmd, *a, **k):
        asked.append(cmd.raw)
        return False

    brain.gate.live, brain.gate.confirm = True, confirm
    asyncio.run(brain.run("tidy up"))
    assert asked == ["click 602 300 left"] and clicks(backend) == []


def test_a_right_click_beside_a_control_stays_where_it_is():
    brain, _, backend = brain_with(["click 590 300 right\n", 'done "ok"\n'], el(1, "AXButton", 596, 294, 12, 12, "Pin"))
    asyncio.run(brain.run("open the menu here"))
    assert clicks(backend) == [(round(590.5 * 1512 / 1280), round(300.5 * 982 / 720))]


def test_a_table_that_comes_after_the_prompt_still_aims_the_click():
    brain, provider, backend = brain_with(["click 590 300\n", 'done "ok"\n'])
    late = table(el(1, "AXButton", 596, 294, 12, 12, "Pin"), seq=99)
    brain.elements.fresh_only = True
    real = provider.stream

    def stream(*a, **k):
        brain.elements.put(late)  # it was still being read when the model was asked
        return real(*a, **k)

    provider.stream = stream
    asyncio.run(brain.run("pin it"))
    assert '"Pin"' not in str(provider.calls[0]["messages"][1].content)
    assert clicks(backend)[0] == (round(602.5 * 1512 / 1280), round(300.5 * 982 / 720))


def test_a_table_of_an_older_frame_never_moves_a_click():
    brain, _, backend = brain_with(["click 590 300\n", 'done "ok"\n'])
    brain.elements.fresh_only = True
    brain.elements.put(table(el(1, "AXButton", 596, 294, 12, 12, "Pin"), seq=0))
    asyncio.run(brain.run("pin it"))
    assert clicks(backend) == [(round(590.5 * 1512 / 1280), round(300.5 * 982 / 720))]


def test_a_click_that_hit_nothing_is_told_what_was_near():
    els = [el(1, "AXButton", 560, 294, 12, 12, "Bold"), el(2, "AXButton", 584, 294, 12, 12, "Italic")]
    brain, provider, _ = brain_with(["click 578 300\n", 'say "hm"\n'], *els, dry_run=False, app_response_timeout_s=0.05)
    asyncio.run(brain.run("make it bold"))
    told = provider.calls[1]["messages"][1].content
    assert "It hit no listed control. Nearest: " in told
    assert '#1 button "Bold"' in told and '#2 button "Italic"' in told


# ------------------------------------------------------------------- zooms
def test_a_zoom_names_its_place_in_the_coordinates_the_model_writes():
    buf = io.BytesIO()
    Image.new("RGB", (W, H), "white").save(buf, "JPEG")
    brain, provider, _ = brain_with(["inspect 500 500 100 100\n", 'say "ok"\n'], coordinate_space="norm1000")
    brain.ring.push(Frame(buf.getvalue(), W, H, brain.clock.now(), display=DISPLAY))
    asyncio.run(brain.run("read it"))
    told = provider.calls[1]["messages"][1].content
    assert "inspect (500, 500, 600, 600)" in told and "0-1000 grid" in told and "pixel bounds" not in told


# ------------------------------------------------------------ sharper frames
def picture(w, h):
    buf = io.BytesIO()
    Image.new("RGB", (w, h), "white").save(buf, "JPEG")
    return buf.getvalue()


@pytest.mark.parametrize(
    "provider, kw, edge",
    [
        ("gemini:gemini-3.5-flash-lite", {}, 1920),
        ("google:gemini-4-argon", {}, 1920),
        ("gemini:gemini-2.5-flash", {}, None),  # takes no detail level per image
        ("anthropic:claude-haiku-5-5", {}, None),  # writes pixels
        ("ollama:qwen3-vl", {}, None),  # a local model: a larger picture is slower
        ("gemini:gemini-3.5-flash-lite", dict(pointer="dexter"), None),
        ("gemini:gemini-3.5-flash-lite", dict(coordinate_space="pixels"), None),
    ],
)
def test_only_a_planner_that_takes_the_detail_gets_sharper_frames(provider, kw, edge):
    assert planner_frame_edge(Config(provider=provider, **kw)) == edge


def test_the_detail_level_goes_with_screenshots_not_with_zooms():
    shot, zoom = Frame(b"a", 1920, 1080, 1.0), Frame(b"b", 640, 480, 1.0, label="inspect (1, 2, 3, 4)")
    parts = build_payload([Message("user", "go")], [shot, zoom], 100, None, detail=True)["contents"][0]["parts"]
    assert parts[0]["mediaResolution"] == {"level": "MEDIA_RESOLUTION_ULTRA_HIGH"}
    assert "mediaResolution" not in parts[1] and parts[2] == {"text": "go"}
    assert not GeminiProvider("gemini-2.5-flash", "k", "https://g.example").detail
    assert GeminiProvider("models/gemini-3.5-flash-lite", "k", "https://g.example").detail


@pytest.mark.parametrize(
    "why, refuses, left",
    [
        ("Media resolution is not supported for this model", {"detail"}, {"thinking"}),
        ("Request contains an invalid argument.", {"detail"}, {"thinking"}),
        ("Request contains an invalid argument.", {"thinking"}, {"detail"}),
        ("Request contains an invalid argument.", {"detail", "thinking"}, set()),
    ],
)
def test_a_model_that_refuses_a_setting_loses_only_that_one(monkeypatch, why, refuses, left):
    sent = []

    async def fake(url, *, payload, **_):
        has = {"detail"} if any("mediaResolution" in p for p in payload["contents"][0]["parts"]) else set()
        has |= {"thinking"} if "thinkingConfig" in payload["generationConfig"] else set()
        sent.append(has)
        if has & refuses:
            raise ProviderError(f"HTTP 400 from g.example: {why}", status=400)
        yield {"candidates": [{"content": {"parts": [{"text": "click 1 2\n"}]}}]}

    monkeypatch.setattr("mino.providers.gemini.sse_json", fake)
    provider = GeminiProvider("gemini-3.5-flash-lite", "k", "https://g.example")

    async def turn():
        out = provider.stream([Message("user", "go")], images=[Frame(b"a", 1920, 1080, 1.0)])
        return "".join([t async for t in out])

    assert asyncio.run(turn()) == "click 1 2\n"
    assert sent[0] == {"detail", "thinking"} and sent[-1] == left
    n = len(sent)
    assert asyncio.run(turn()) == "click 1 2\n"
    assert sent[n:] == [left]  # remembered: no failed request the next turn


def test_fit_jpeg_shrinks_only_what_is_too_large():
    jpeg = picture(1920, 1080)
    small, w, h = fit_jpeg(jpeg, 1920, 1080, 1280)
    assert (w, h) == (1280, 720) and Image.open(io.BytesIO(small)).size == (1280, 720)
    assert fit_jpeg(small, 1280, 720, 1280)[0] is small


@pytest.mark.parametrize(
    "line, want",
    [
        ("click 100 100", "click 150 150 left"),
        ("click 1279 719 right", "click 1919 1079 right"),
        ("drag 0 0 640 360", "drag 0 0 960 540"),
        ("inspect 10 10 100 50", "inspect 15 15 150 75"),
        ("scroll 640 360 0 300", "scroll 960 540 0 300"),  # an amount, not a place
        ('type "x"', 'type "x"'),
    ],
)
def test_pixels_of_a_smaller_picture_become_the_frames(line, want):
    cmd = parse_line(line, width=1280, height=720)
    out = rescale(cmd, (1280, 720), (1920, 1080))
    assert isinstance(out, Command) and out.raw == want and out.as_written == cmd.raw


def test_live_models_keep_the_usual_picture():
    f = Frame(picture(1920, 1080), 1920, 1080, 1.0, seq=4)
    sent = LiveAgent._video(f)
    assert Image.open(io.BytesIO(sent.jpeg)).size == (1280, 720)
    assert (sent.width, sent.height, sent.seq) == (1920, 1080, 4)  # coordinates stay the frame's
    small = Frame(picture(1280, 720), 1280, 720, 1.0)
    assert LiveAgent._video(small) is small


def test_a_page_of_scrolling_is_the_same_distance_in_a_sharper_frame():
    page = Intent("scroll", pages=1)
    assert plan(page, 1920, 1080, None)[0].split()[-1] == plan(page, 1280, 720, None)[0].split()[-1]
