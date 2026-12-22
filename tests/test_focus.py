"""Aiming at the right thing, and knowing whether it was hit.

Reported by a user: "Mino does everything wrong, its focus is not right". Any
one-pixel difference used to count as "the screen changed" (the pointer that
moved to the click, a blinking caret, the clock), so a click that missed was
reported as one that worked. And in Live the control with the best matching
name was clicked: "first video" opened the menu entry "Your videos"."""

import asyncio
import json
from io import BytesIO
from types import SimpleNamespace
from unittest.mock import AsyncMock

import pytest
from PIL import Image, ImageDraw

from mino.audio.stt import GeminiTranscription
from mino.brain.prompt import system_prompt
from mino.capture.effect import NONE, PART, SCREEN, SPOT, effect
from mino.capture.pointer import point_in, with_pointer
from mino.config import Config
from mino.decide.fake import FakeDecider
from mino.decide.local import LocalDecider
from mino.live.agent import LITTLE_CHANGED
from mino.live.pick import ElementPicker, Unreadable, picker_for
from mino.live.resolve import Resolver, sure_match, vague
from mino.providers.base import ProviderError
from mino.providers.fake import FakeProvider
from mino.server.session import Session
from mino.types import Frame
from test_brain import _live
from test_second_look import Eyes, live_agent

W, H = 1280, 831


def page(*, caret=False, clock="10:41", checked=False, menu=False, video=0, other=False, pointer=None, letter=False):
    im = Image.new("RGB", (W, H), "white" if not other else "#203040")
    d = ImageDraw.Draw(im)
    d.rectangle([0, 0, W, 18], fill="#dddddd")
    d.text((W - 60, 4), clock, fill="black")
    for i in range(8):
        d.rectangle([80, 80 + i * 70, 460, 120 + i * 70], outline="gray")
        d.text((90, 90 + i * 70), f"Row {i} of the list", fill="black")
    if caret:
        d.rectangle([700, 300, 701, 314], fill="black")
    if letter:
        d.text((703, 301), "a", fill="black")
    if checked:
        d.rectangle([84, 164, 96, 176], fill="black")
    if menu:
        d.rectangle([500, 200, 760, 520], fill="#eeeeff", outline="black")
        d.text((510, 220), "Open\nSave\nClose", fill="black")
    if video:
        d.rectangle([820, 500, 1180, 700], fill=(video * 60 % 256, 90, 160))
    if pointer:
        x, y = pointer
        d.polygon([(x, y), (x, y + 18), (x + 12, y + 12)], fill="black")
    b = BytesIO()
    im.save(b, "JPEG", quality=75)
    return b.getvalue()


def shot(seq=0, **kw):
    return Frame(page(**kw), W, H, float(seq), seq=seq)


# ------------------------------------------------------------ what changed


@pytest.mark.parametrize(
    "after, clicks, kind, words",
    [
        ({}, [(90, 170)], NONE, "nothing on screen changed"),
        ({"caret": True}, [(90, 170)], NONE, "nothing on screen changed"),
        ({"clock": "10:42"}, [(90, 170)], NONE, "nothing on screen changed"),
        ({"clock": "10:42"}, [], NONE, "nothing on screen changed"),
        ({"caret": True}, [(702, 305)], SPOT, "only a small spot where you clicked changed"),
        ({"checked": True}, [(90, 170)], SPOT, "only a small spot where you clicked changed"),
        ({"checked": True}, [(900, 600)], NONE, "nothing on screen changed"),
        ({"letter": True}, [], SPOT, "only a tiny spot changed, no bigger than the text cursor"),
        ({"menu": True}, [(630, 210)], PART, "part of the screen changed (about 9%)"),
        ({"other": True}, [(90, 170)], SCREEN, "most of the screen changed"),
    ],
)
def test_the_effect_of_an_action_is_measured_on_the_pictures(after, clicks, kind, words):
    did = effect(shot(1), shot(2, **after), clicks)
    assert (did.kind, did.words()) == (kind, words)


def test_a_video_that_plays_on_is_not_the_effect_of_a_click_elsewhere():
    before, now = shot(2, video=2), shot(3, video=3)
    assert "already changing by itself" in effect(before, now, [(90, 170)], shot(1, video=1)).words()
    # Clicked on the video itself, or nothing moved before: it counts.
    assert not effect(before, now, [(1000, 600)], shot(1, video=1)).busy
    assert not effect(before, now, [(90, 170)], shot(1, video=2)).busy


def test_frames_that_cannot_be_compared_are_not_guessed_about():
    fake = Frame(b"\xff\xd8moved", W, H, 1.0, seq=9)
    assert effect(shot(1), fake) is None
    assert effect(shot(1), Frame(page(), 640, 416, 1.0, seq=9)).kind == SCREEN


def test_a_shared_window_has_no_menu_bar_to_ignore():
    a, b = shot(1), shot(2, clock="10:42")
    b.meta["region"] = [10, 10, 600, 400]
    assert effect(a, b).kind == SPOT


# ------------------------------------------------- a click that missed, Drive


def drive(script, *screens, **cfg):
    """A real-input run where each action leaves the next of `screens`."""
    brain, provider, backend, _ = _live(
        script, decider=FakeDecider({"risk": 0, "step_done": 0.9}), early_done_threshold=None, **cfg
    )
    first = brain.ring.newest()
    brain.ring.push(Frame(page(), W, H, first.t, display=first.display))
    run, left = brain.executor.execute, list(screens)

    async def execute(cmd, frame):
        res = await run(cmd, frame)
        if left:
            brain.ring.push(Frame(page(**left.pop(0)), W, H, brain.ring.newest().t, display=first.display))
        return res

    brain.executor.execute = execute
    return brain, provider


def said(provider, n):
    return provider.calls[n]["messages"][1].content


@pytest.mark.parametrize("screen", [{"clock": "10:42"}, {"caret": True}])
def test_a_click_that_missed_is_noticed_although_the_picture_differs(screen):
    brain, provider = drive(['click 900 600\ndone "opened"\n', 'done "opened"\n'], screen)
    asyncio.run(brain.run("open row 3"))
    assert "No visible screen change after click 900 600" in said(provider, 1)
    assert "Then nothing on screen changed" in said(provider, 1)


def test_the_next_turn_reads_how_much_changed_and_where():
    brain, provider = drive(
        ["click 90 170\n", "click 630 210\n", 'done "opened"\n'], {"checked": True}, {"checked": True, "menu": True}
    )
    steps = []
    brain.on_step = steps.append
    asyncio.run(brain.run("tick row 1 and open the menu"))
    steps = [s for s in steps if "planned in" not in s]  # where the time went: test_stop_reasons
    assert steps[0] == "turn 1: click: only a small spot where you clicked changed"
    assert "Then only a small spot where you clicked changed" in said(provider, 1)
    assert "Then part of the screen changed (about 9%)" in said(provider, 2)
    assert "No visible screen change" not in said(provider, 1) + said(provider, 2)


def test_the_same_click_that_only_moves_the_clock_is_stuck():
    brain, provider = drive("click 900 600\n", *({"clock": f"10:{n}"} for n in range(42, 50)))
    result = asyncio.run(brain.run("open row 3"))
    assert result.status == "stuck" and result.turns == 3


# ------------------------------------------------------------- the pointer


def test_the_pointer_comes_as_a_place_and_reaches_the_planner():
    async def run():
        s = Session(Config(provider="fake:x", decider="local"))
        try:
            s.ring.push(Frame(page(), W, H, s.clock.now()), seq=5)
            await s.receive(
                json.dumps({"type": "media.frame.meta", "data": {"seq": 5, "display": 1, "cursor": [640, 412]}})
            )
            return s.brain()._cursor_px(s.ring.newest())
        finally:
            await s.close()

    assert asyncio.run(run()) == (640, 412)


@pytest.mark.parametrize("value", [None, [1], [1, 2, 3], [1.5, 2], [True, 2], [-1, 2], [W, 2], [2, H], "1,2"])
def test_a_pointer_outside_the_frame_is_no_pointer(value):
    assert point_in(value, W, H) is None


def test_live_gets_the_pointer_drawn_where_it_is():
    clean = shot(1)
    pointed = with_pointer(clean, [600, 400])
    assert effect(clean, pointed, [(600, 400)]).near and (pointed.width, pointed.height) == (W, H)
    assert with_pointer(clean, None) is clean

    async def run():
        agent, _ = live_agent()
        try:
            f = shot(1)
            f.meta.update(cursor=[600, 400], meta_received=True)
            first = agent._picture(f)
            late = agent._picture(shot(2))  # its place has not arrived: where it was
            gone = shot(3)
            gone.meta["meta_received"] = True
            return f, first, late, agent._picture(gone)
        finally:
            await agent.s.close()

    f, first, late, gone = asyncio.run(run())
    assert first.jpeg != f.jpeg and late.jpeg == first.jpeg and gone.jpeg == page()


# ------------------------------------------------------- which one is meant


def el(role, name, x, y, w=120, h=30, **kw):
    return dict(role=role, title=name, x=x, y=y, w=w, h=h, **kw)


YOUTUBE = [
    el("AXLink", "Home", 10, 80),
    el("AXLink", "Shorts", 10, 120),
    el("AXLink", "Your videos", 10, 300),
    dict(role="AXTextField", placeholder="Search", x=400, y=30, w=400, h=30),
    el("AXButton", "Search", 800, 30, 60),
    el("AXButton", "Search with your voice", 870, 30, 40),
    el("AXButton", "Sign in", 1150, 30, 90),
    el("AXRadioButton", "Videos", 300, 80, 70),
    el("AXLink", "Kesariya - Full Song | Arijit Singh 4 minutes", 300, 140, 600, 60),
    el("AXLink", "Tum Hi Ho - Official Video 5 minutes", 300, 340, 600, 60),
]


def name_of(found):
    return (found or ({},))[0].get("title") or (found or ({},))[0].get("placeholder")


@pytest.mark.parametrize(
    "target, name",
    [
        ("search field", "Search"),
        ("Sign in button", "Sign in"),
        ("home", "Home"),
        ("videos", "Videos"),
        ("shorts", "Shorts"),
        ("Search with your voice", "Search with your voice"),
    ],
)
def test_a_name_that_clearly_is_it_needs_no_look(target, name):
    assert name_of(sure_match(target, YOUTUBE)) == name


@pytest.mark.parametrize(
    "target",
    [
        "first video",
        "second video",
        "video",
        "first song",
        "pehla gaana",
        "login button",
        "search",
        "last result",
        "song",
    ],
)
def test_a_guess_is_never_sure(target):
    assert sure_match(target, YOUTUBE) is None


def test_the_search_button_is_not_the_field_next_to_it():
    assert sure_match("search button", YOUTUBE)[0]["role"] == "AXButton"
    assert sure_match("search field", YOUTUBE)[0]["role"] == "AXTextField"


def test_what_is_on_top_wins_and_a_control_listed_twice_is_one():
    behind, dialog = el("AXButton", "Delete", 100, 100), el("AXButton", "Delete", 600, 400, layer="dialog")
    assert sure_match("delete button", [behind, dialog])[0] is dialog
    assert sure_match("delete button", [behind, el("AXButton", "Delete", 600, 400)]) is None
    link = el("AXLink", "Pricing", 100, 100)
    assert sure_match("pricing", [link, el("AXButton", "Pricing", 105, 102, 100, 24)]) is not None


def test_vague_targets():
    assert vague("first video") and vague("gaana") and vague("the second one") and vague("last email")
    assert not vague("Sign in") and not vague("Kesariya video")


def resolver(*replies, elements=YOUTUBE, frame=None, **kw):
    eyes = Eyes(*replies)
    eyes.coordinate_space = "norm1000"
    f = frame or shot(1)
    r = Resolver(AsyncMock(return_value=elements), None, lambda: f, picker=ElementPicker(eyes), **kw)
    return r, eyes


def listed(eyes, name):
    """The number the model was given for a control."""
    lines = eyes.asked[0][0][1].content.splitlines()
    return next(line.split()[0] for line in lines if name in line)


def test_first_video_is_the_one_the_screen_shows():
    r, eyes = resolver("none")
    r.request = lambda: "pehla wala video chalao"
    assert asyncio.run(r.find("first video", wait_s=0)) is None
    text = eyes.asked[0][0][1].content
    assert "pehla wala video chalao" in text and "Find: first video" in text
    number = listed(eyes, "Kesariya")
    r, eyes = resolver(number)
    found = asyncio.run(r.find("first video"))
    assert (found.x, found.y, found.via) == (600, 170, "picked") and "Kesariya" in found.label
    assert len(eyes.asked) == 1 and len(eyes.asked[0][1]) == 1  # one look, at one picture


def test_a_clear_name_never_asks():
    r, eyes = resolver("none")
    found = asyncio.run(r.find("Sign in button"))
    assert found.via == "ax" and found.x == 1195 and not eyes.asked


def test_a_point_for_what_is_not_listed():
    r, _ = resolver("500 500")
    found = asyncio.run(r.find("the red play triangle"))
    assert (found.x, found.y) == (640, 416)


def test_not_on_the_screen_is_never_clicked_by_name():
    """The old match would have clicked "Your videos"."""
    r, eyes = resolver("none")
    assert asyncio.run(r.find("first video", wait_s=0.05)) is None
    assert len(eyes.asked) == 1  # the screen did not change: no second look
    assert r.stats["miss"] == 1


def test_it_looks_once_more_when_the_page_came_meanwhile():
    async def run():
        frames = [shot(1), shot(2, other=True)]
        eyes = Eyes("none", "300 200")
        eyes.coordinate_space = "norm1000"
        r = Resolver(None, None, lambda: frames.pop(0) if len(frames) > 1 else frames[0], picker=ElementPicker(eyes))
        return await r.find("first video", wait_s=0), len(eyes.asked)

    found, asked = asyncio.run(run())
    assert found is not None and asked == 2


@pytest.mark.parametrize("reply", [ProviderError("no"), "I think it is the blue one", "#900"])
def test_without_an_answer_only_a_name_may_decide(reply):
    r, _ = resolver(reply)
    r.picker._sleep = AsyncMock()
    assert asyncio.run(r.find("first video", wait_s=0)) is None
    r, _ = resolver(reply, elements=[el("AXButton", "Play (k)", 300, 500), el("AXLink", "Share", 10, 10)])
    r.picker._sleep = AsyncMock()
    assert asyncio.run(r.find("play button", wait_s=0)).x == 360


def test_pixels_of_a_shrunk_picture_come_back_in_the_frames_own():
    async def run():
        b = BytesIO()
        Image.new("RGB", (2560, 1600), "white").save(b, "JPEG")
        eyes = Eyes("640 400")
        p = ElementPicker(eyes)
        pick = await p.pick("the triangle", Frame(b.getvalue(), 2560, 1600, 1.0), [el("AXLink", "Home", 200, 400)])
        sent = eyes.asked[0][1][0]
        return pick, (sent.width, sent.height), eyes.asked[0][0][1].content

    pick, size, text = asyncio.run(run())
    assert (pick.x, pick.y) == (1280, 800) and size == (1280, 800)
    assert '#1 link "Home" @130,207' in text  # its place in the picture the model got


def test_picks_are_read_strictly():
    p = ElementPicker(Eyes("x"))
    listed_, f = {1: el("AXLink", "Home", 10, 80)}, shot(1)
    assert p._read("#1", listed_, f, (1000, 1000)).element["title"] == "Home"
    assert p._read("The answer:\n#1", listed_, f, (1000, 1000)).x == 70
    assert p._read("none", listed_, f, (1000, 1000)) is None
    for bad in ("", "maybe", "#7", "1200 40"):
        with pytest.raises(Unreadable):
            p._read(bad, listed_, f, (1000, 1000))


def test_only_a_model_that_sees_picks_and_the_offline_checker_never_does():
    assert picker_for(FakeProvider("x")) is None and picker_for(Eyes("none")) is not None
    assert Resolver(None, None, lambda: None, chooser=LocalDecider()).chooser is None
    assert Resolver(None, None, lambda: None, chooser=FakeDecider({})).chooser is not None


# ---------------------------------------------------- between two Live lines


def test_a_target_is_looked_up_on_the_page_the_line_before_opened():
    async def run():
        agent, _ = live_agent(effect={"screen": "only a small spot where you clicked changed"})
        order = []
        agent.s.live_settle = AsyncMock(side_effect=lambda: order.append("settle"))

        async def find(target, **kw):
            order.append(target)
            return SimpleNamespace(x=10, y=10, via="ax", label=target)

        agent.resolver = SimpleNamespace(find=find)
        sent = agent.s.live_act

        async def live_act(lines):
            order.append(lines[0].split()[0])
            return await sent(lines)

        agent.s.live_act = live_act
        try:
            out = await agent.tool_act(['open "YouTube"', 'click @"search field"', 'type "lofi"', "press enter"])
        finally:
            await agent.s.close()
        return order, out

    order, out = asyncio.run(run())
    assert order == ["open", "settle", "search field", "click", "type", "press"]
    assert out["ok"] and out["hint"] == LITTLE_CHANGED


def test_live_says_how_much_the_screen_did():
    async def run(after, clicks=((90, 170),)):
        s = Session(Config(provider="fake:x", decider="local", app_response_timeout_s=0.01))
        s.mode = "drive"
        s.ring.push(Frame(page(), W, H, s.clock.now()))
        try:
            b = s.live_brain = s.brain()
            b._before, b._clicked = s.ring.newest(), list(clicks)
            b._seq_at_mutation, b._changes_at_mutation = s.ring.seq, s.ring.changes
            b._last_dispatch_t = s.clock.now()
            s.ring.push(Frame(page(**after), W, H, s.clock.now() + 0.01, changed=bool(after)))
            return (await s.live_effect())["screen"]
        finally:
            await s.close()

    assert asyncio.run(run({})) == "nothing changed"
    assert asyncio.run(run({"clock": "10:42"})) == "nothing changed"
    assert asyncio.run(run({"checked": True})) == "only a small spot where you clicked changed"
    assert asyncio.run(run({"other": True})) == "most of the screen changed"


def test_live_aims_on_no_held_frame():
    async def run():
        s = Session(Config(provider="fake:x", decider="local"))
        try:
            s.ring.push(Frame(page(), W, H, s.clock.now()))
            free = s.live_frame() is not None
            s.frames_held = "a password field"
            return free, s.live_frame()
        finally:
            s.frames_held = None
            await s.close()

    assert asyncio.run(run()) == (True, None)


def test_the_log_names_no_content(capfd):
    async def run():
        agent, _ = live_agent(effect={"screen": "changed"})
        agent.resolver = SimpleNamespace(
            find=AsyncMock(return_value=SimpleNamespace(x=9, y=9, via="picked", label="Sign in"))
        )
        try:
            await agent.tool_act(['click @"Priya Sharma"', 'type "my secret text"'])
        finally:
            await agent.s.close()

    asyncio.run(run())
    log = capfd.readouterr().err
    assert "target found by picked" in log and "click sent" in log and "type sent" in log
    assert "Priya" not in log and "secret" not in log and "Sign in" not in log


# ------------------------------------------------------------- what was said


def test_a_hinglish_request_is_not_forced_into_english():
    prompt = GeminiTranscription("", "key", "https://x", "en").prompt
    assert "mostly uses English and may mix in or switch to another language" in prompt
    assert "never translate" in prompt and "YouTube" in prompt
    assert "mostly speaks English, and may mix in" in system_prompt(language="en")
