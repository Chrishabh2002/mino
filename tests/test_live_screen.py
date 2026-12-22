"""Live sees the screen as a numbered list (live/screen.py) and acts by number.

The user's reports: "it cannot see the screen properly, it keeps clicking the
wrong place". Live got its pictures at the lowest detail, no list of controls,
and clicked by name: a model had to look for each one (3 to 14 seconds in the
log), and text went wherever the keyboard was.

Offline: an app is played here (`App`), no model, no real input.
"""

import asyncio
import sys
from types import SimpleNamespace

import pytest

from mino.brain.judge import MAX_READ_CHARS, READ_PROMPT, Judge
from mino.brain.prompt import DROP_DOWN_HINT
from mino.commands import Command, parse_line
from mino.config import Config
from mino.draw import ALL_DRAW_VERBS
from mino.elements import parse_table
from mino.live.agent import HAND_OVER, IN_FIELD, NO_LIST, NOBODY_READS, SELECT_ALL, TOOLS, LiveAgent, why_not
from mino.live.base import LiveEvent
from mino.live.fake import FakeLiveBackend
from mino.live.gemini import SHARP, GeminiLiveBackend
from mino.live.pick import ElementPicker
from mino.live.resolve import Found, Resolver
from mino.live.screen import MAX_CHANGED, ScreenList, shows
from mino.providers.gemini_live import GeminiLiveSession, ProviderError
from mino.server.session import Session
from mino.types import Frame
from brain_host import as_brain_host
from test_elements import client, send, until
from test_second_look import NO, Eyes, Talk, picture

W, H = 1280, 831


def el(role, title="", x=100, y=100, w=80, h=20, **kw):
    return dict(role=role, **({"title": title} if title else {}), x=x, y=y, w=w, h=h, **kw)


def table(els, name="t1", seq=1, first=1):
    """`first`: the app numbers each of its lists afresh."""
    return parse_table(
        dict(table=name, frame_seq=seq, frame=[W, H], elements=[dict(e, n=n) for n, e in enumerate(els, first)])
    )


FORM = [
    el("AXStaticText", "Email", 100, 100),
    el("AXTextField", "Email", 200, 100, 300),
    el("AXTextField", "Name", 200, 140, 300),
    el("AXButton", "Sign up", 200, 180),
]


class App:
    """The Mac app and the program in front of it: it runs lines on its
    controls, and sends a frame and a new list after each."""

    def __init__(self, els, **agent):
        self.els = [dict(e) for e in els]
        self.sent: list[str] = []  # as the app gets them: its own numbers
        self.did: list[str] = []  # what that came to: "press Sign up"
        self.focus = None
        self.selected = False
        self.after = lambda line, on: None  # what the page does next
        self.refuse: list[str] = []  # errors for the next lines on a control
        self.count = 0
        s = self.s = Session(Config(provider="fake:x", decider="local", grounder=""))
        s.mode, s.screen_elements, s.local = "drive", True, False
        s.elements.fresh_only = True
        self.push()
        s.live_act = self.live_act

        async def effect():
            return {"screen": "part of the screen changed"}

        s.live_effect = effect
        self.agent = LiveAgent(s, Talk(), agent.pop("resolver", None), None, **agent)

    def push(self):
        self.count += 1
        f = Frame(picture(), W, H, self.s.clock.now() + 0.3)
        self.s.ring.push(f)
        self.s.elements.put(table(self.els, f"t{self.count}", self.s.ring.newest().seq, first=self.count * 10))

    async def live_act(self, lines, table=None):
        if len(lines) > 1 or parse_line(lines[0], width=W, height=H, elements=table).verb in ALL_DRAW_VERBS:
            self.sent += lines
            return [f"{line} (ok)" for line in lines]
        (line,) = lines
        self.sent.append(line)
        cmd = parse_line(line, width=W, height=H, elements=table)
        assert isinstance(cmd, Command), (line, cmd)
        on = cmd.args.get("element")
        if on is not None:
            if self.refuse:
                self.push()
                return [f"{line} (error: {self.refuse.pop(0)})"]
            now = next((e for e in self.els if all(e.get(k) == on.get(k) for k in ("role", "title", "x", "y"))), None)
            if now is None:
                self.push()
                return [f"{line} (error: stale_target: frame)"]
            on = now
        what = cmd.verb.removeprefix("el_")
        if cmd.verb == "el_type" or cmd.verb == "type":
            field = on if on is not None else self.focus
            if field is not None:
                field["value"] = ("" if self.selected else field.get("value", "")) + cmd.args["text"]
            self.focus, self.selected = field, False
            self.did.append(f"type {cmd.args['text']} > {field['title'] if field else 'nowhere'}")
        else:
            self.did.append(f"{what} {on['title']}" if on is not None else line)
            if on is not None:
                self.focus = on if on["role"] == "AXTextField" else None
            self.selected = line == SELECT_ALL
        self.after(line, on)
        self.push()
        return [f"{line} (ok)"]


def run(app, *calls):
    """Tool calls one after the other: [("act", lines) | ("look", question)]."""

    async def go():
        try:
            return [await getattr(app.agent, f"tool_{name}")(arg) for name, arg in calls]
        finally:
            await app.s.close()

    return asyncio.run(go())


# ------------------------------------------------------------ stable numbers


def numbers(screen):
    return {f"{i.el['role']} {i.el['title']}": n for n, i in screen.now.items()}


def test_a_control_keeps_its_number_when_the_app_numbers_afresh():
    screen = ScreenList()
    screen.update(table(FORM))
    first = numbers(screen)
    moved = [dict(e, y=e["y"] + 40) for e in reversed(FORM)]
    screen.update(table([el("AXButton", "Close", 5, 5), *moved], "t2", first=50))
    now = numbers(screen)
    assert {k: now[k] for k in first} == first and now["AXButton Close"] not in first.values()
    assert (
        screen.get(first["AXButton Sign up"]).n != first["AXButton Sign up"]
    )  # the app's own number for it is another one


def test_a_number_never_moves_on_to_another_control():
    screen = ScreenList()
    rows = [
        [el("AXStaticText", f"Mail {i}", 100, 100 * i), el("AXButton", "Delete", 600, 100 * i)] for i in range(1, 6)
    ]
    screen.update(table([e for row in rows for e in row]))
    second = next(n for n, i in screen.now.items() if i.el["title"] == "Delete" and i.el["y"] == 200)
    # Scrolled up by one row: where the second one was is the third one now.
    scrolled = [dict(e, y=e["y"] - 100) for row in rows[1:] for e in row]
    screen.update(table(scrolled, "t2"))
    assert screen.get(second).el["y"] == 100
    gone = [dict(e, y=e["y"] - 200) for row in rows[2:] for e in row]
    screen.update(table(gone, "t3"))
    assert screen.get(second) is None and screen.known(second) and not screen.known(999)


def test_several_that_nothing_tells_apart_have_numbers_for_one_list_only():
    twins = [el("AXButton", "More", 10, y) for y in (10, 50)]
    screen = ScreenList()
    screen.update(table(twins))
    first = set(screen.now)
    screen.update(table(twins, "t2"))
    assert len(first) == 2 and not first & set(screen.now)


def test_the_list_as_the_model_reads_it():
    screen = ScreenList()
    screen.update(
        table(
            [
                el("AXTextField", "Search", 600, 73, 80, value="old"),
                el("AXTextField", x=600, y=173, placeholder="City"),
                el("AXButton", "Send", 0, 0, enabled=False),
                el("AXButton", x=600, y=400, ancestor="Message actions"),
                el("AXMenuItem", "Copy", 600, 500, layer="menu"),
                el("AXGroup", x=600, y=600),
            ]
        )
    )
    assert screen.lines() == [
        '#1 textfield "Search" = "old" @500,100',
        '#2 textfield "City" (empty) @500,220',
        '#3 button "Send" (disabled) @31,12',
        '#4 button in "Message actions" @500,493',
        '#5 menuitem "Copy" (in open menu) @500,614',
    ]


def test_only_what_is_new_is_told_again():
    rows = [el("AXButton", f"Row {i}", 10, 20 * i) for i in range(1, 11)]
    screen = ScreenList()
    screen.update(table(rows))
    assert len(screen.news()["controls"]) == 10 and screen.news() == {}
    screen.update(table([*(dict(r, y=r["y"] + 2) for r in rows), el("AXButton", "Undo", 400, 400)], "t2"))
    assert screen.news() == {"controls_changed": [screen.line(screen.get(11))]}
    screen.update(table([dict(rows[0], value="on"), *rows[1:]], "t3"))
    assert screen.news() == {"controls_changed": ['#1 button "Row 1" = "on" @39,36']}
    screen.update(table([dict(r, y=r["y"] + 300) for r in rows], "t4"))
    assert len(screen.news()["controls"]) == 10  # scrolled: everything is somewhere else
    many = [el("AXButton", f"N {i}", 10 * (i % 12), 5 * i, 8, 4) for i in range(130)]
    screen.update(table(many, "t5"))
    screen.lines()
    screen.update(table([dict(e, value="x") if i < 55 else e for i, e in enumerate(many)], "t6"))
    assert len(screen.news()["controls_changed"]) == MAX_CHANGED


@pytest.mark.parametrize(
    "role, value, text, want",
    [
        ("AXTextField", "a@b.co", "a@b.co", True),
        ("AXTextField", "98765 43210", "9876543210", True),
        ("AXTextField", "", "hello", False),
        ("AXTextField", "other", "hello", False),
        ("AXTextField", "x" * 115, "hello", None),
        ("AXTextArea", "", "hello", None),
        ("AXTextArea", "say hello", "hello", True),
        ("AXTextField", "", "...", None),
        ("AXTextField", "नमस्ते", "नमस्ते", True),
    ],
)
def test_whether_a_field_shows_the_text(role, value, text, want):
    assert shows({"role": role, "value": value}, text) is want


# ------------------------------------------------------------------- acting


def test_a_form_goes_into_its_fields_by_number_and_is_checked_before_it_is_sent():
    app = App(FORM)
    look, out = run(app, ("look", ""), ("act", ['type #2 "a@b.co"', 'type #3 "Asha"', "press #4"]))
    assert look["controls"][1] == '#2 textfield "Email" (empty) @273,132'
    assert app.did == ["type a@b.co > Email", "type Asha > Name", "press Sign up"]
    assert out["ok"] and out["done"] == [
        'type #2 textfield "Email" "a@b.co" (ok)',
        'type #3 textfield "Name" "Asha" (ok)',
        'press #4 button "Sign up" (ok)',
    ]
    assert out["screen"] and '#2 textfield "Email" = "a@b.co" @273,132' in str(out)
    # The app got the numbers of its own newest list each time.
    assert app.sent[0] == 'type #11 "a@b.co"' and app.sent[1] == 'type #22 "Asha"' and app.sent[2] == "press #33"


def test_text_that_did_not_arrive_stops_before_the_form_is_sent():
    app = App(FORM)

    def lost(line, on):
        if "Asha" in line:
            on["value"] = ""

    app.after = lost
    out = run(app, ("look", ""), ("act", ['type #2 "a@b.co"', 'type #3 "Asha"', "press enter"]))[1]
    assert not out["ok"] and 'textfield "Name" should show "Asha" but is empty' in out["error"]
    assert "Email" not in out["error"] and app.did == ["type a@b.co > Email", "type Asha > Name"]


def test_a_field_that_never_says_what_it_holds_stops_once():
    app = App(FORM)
    app.after = lambda line, on: on is not None and on.update(value="")
    first, second = run(app, *[("look", ""), ("act", ['type #2 "hi"', "press enter"])] * 2)[1::2]
    assert not first["ok"] and second["ok"] and app.did[-1] == "press enter"


def test_the_last_field_of_an_act_is_checked_too():
    app = App(FORM)
    out = run(app, ("look", ""), ("act", ['type #2 "hi"']))[1]
    assert out["ok"] and out["typed"] == IN_FIELD
    app = App(FORM)
    app.after = lambda line, on: on.update(value="an old one")
    out = run(app, ("look", ""), ("act", ['type #2 "hi"']))[1]
    assert not out["ok"] and 'shows "an old one"' in out["error"] and out["done"]


def test_old_text_in_a_one_line_field_is_replaced():
    app = App([el("AXTextField", "Search", value="old song"), el("AXTextArea", "Note", 100, 300, value="Dear ")])
    out = run(app, ("look", ""), ("act", ['type #1 "lofi"', 'type #2 "Asha"']))[1]
    assert app.els[0]["value"] == "lofi" and app.els[1]["value"] == "Dear Asha"
    assert SELECT_ALL in app.sent and len(out["done"]) == 2


@pytest.mark.parametrize(
    "calls",
    [
        [["press #2", 'type "hi"']],
        [["click #2", 'type "hi"']],
        [["press #2"], ['type "hi"']],
        [['press "#2"', 'type "hi"']],
        [['click #2 "Email"', "type: hi"]],
        [["focus #2", 'type "hi"']],
    ],
)
def test_text_after_a_click_on_a_field_goes_into_that_field(calls):
    app = App(FORM)
    out = run(app, ("look", ""), *[("act", lines) for lines in calls])[-1]
    assert out["ok"], out
    assert app.els[1]["value"] == "hi" and app.sent[-1].startswith("type #")


def test_text_is_not_sent_to_a_field_that_was_left():
    app = App(FORM)
    run(app, ("look", ""), ("act", ["press #2", "press tab", 'type "Asha"']))
    assert app.sent[-1] == 'type "Asha"'  # wherever tab went


def test_a_control_that_moved_on_the_way_is_pressed_where_it_is_now():
    app = App(FORM)

    async def go():
        await app.agent.tool_look()
        for e in app.els:  # a banner came in; the app's next list is not here yet
            e["y"] += 60
        out = await app.agent.tool_act(["press #4"])
        await app.s.close()
        return out

    out = asyncio.run(go())
    assert out["ok"] and app.did == ["press Sign up"] and len(app.sent) == 2


def test_the_parts_of_a_date_take_digits():
    parts = [
        el("AXIncrementor", f"{part} Delivery", 100 + 30 * i, 300, value="3") for i, part in enumerate(("Day", "Month"))
    ]
    app = App(parts)

    def after(line, on):  # Chrome shows "1" where "01" was typed
        parts[0 if "15" in line else 1]["value"] = "15" if "15" in line else "1"

    app.after = after
    out = run(app, ("look", ""), ("act", ['type #1 "15"', 'type #2 "01"']))[1]
    assert out["ok"], out
    assert [line.split()[0] for line in app.sent] == ["type", "type"]  # nothing to select: digits replace a part


def test_a_control_that_is_gone_disabled_or_made_up_is_not_pressed():
    app = App([*FORM, el("AXButton", "Pay", 400, 400, enabled=False)])

    async def go():
        await app.agent.tool_look()
        app.els = [e for e in app.els if e["title"] != "Sign up"] + [el("AXButton", "Next", 200, 500)]
        app.push()
        outs = [await app.agent.tool_act([line]) for line in ("press #4", "press #99", "press #5", "type #1 'x'")]
        await app.s.close()
        return outs

    gone, made_up, off, label = asyncio.run(go())
    assert "#4 is not on the screen any more" in gone["error"] and any("Next" in c for c in gone["controls_changed"])
    assert "there is no #99" in made_up["error"]
    assert "disabled" in off["error"] and "not a text field" in label["error"]
    assert app.sent == []


def test_a_refusal_says_what_to_do_and_what_there_is(capfd):
    app = App(FORM)
    app.refuse = ["focus_failed"]
    app.after = None
    out = run(app, ("look", ""), ("act", ['type #2 "secret words"', "press enter"]))[1]
    assert not out["ok"] and "nothing was typed" in out["hint"] and len(app.sent) == 1
    log = capfd.readouterr().err
    assert "Live: type did not run (focus_failed)" in log and "secret" not in log and "Email" not in log


@pytest.mark.parametrize(
    "status, why",
    [
        ("press #3 (error: stale_target: frame)", "stale_target"),
        ("press #3 (denied: risk 1.00 (not confirmed))", "denied, not confirmed"),
        ("press #3 (denied: private name)", "denied"),
        ("busy: another action is running (task stop to cancel it)", "busy"),
        ("no result", "no result"),
        ("", "no result"),
        ('press #3 (error: No app "Secret" here)', "error"),
    ],
)
def test_the_log_says_why_without_a_word_from_the_screen(status, why):
    assert why_not(status) == why


def test_pointer_lines_and_drawings_take_numbers():
    app = App(FORM)
    app.agent.resolver = SimpleNamespace(find=None)
    act, draw, bad = run(
        app,
        ("look", ""),
        ("act", ["double #4", "scroll #4 0 5", 'double @"#4"']),
        ("draw", ['label #4 "press #2 here"', "box #4", "circle #4 30"]),
        ("draw", ["circle #77 30"]),
    )[1:]
    assert act["ok"] and app.sent[:3] == ["double 240 190", "scroll 240 190 0 5", "double 240 190"]
    assert draw["ok"] and [line.split(" #")[0] for line in app.sent[3:]] == [
        'label 240 190 "press',
        "box 200 180 80 20",
        "circle 240 190 30",
    ]
    assert "there is no #77" in bad["error"]


def test_a_place_read_off_the_list_is_not_clicked():
    app = App(FORM)
    out = run(app, ("look", ""), ("act", ["click 273 132"]))[1]
    assert not out["ok"] and "#12" in out["error"] and app.sent == []


# --------------------------------------------------------- by name, as before


def test_a_named_target_that_is_listed_is_pressed_as_that_control():
    async def find(target, **kw):
        asked.append((target, kw))
        e = FORM[1] if "email" in target.lower() else FORM[3]
        return Found(e["x"] + 5, e["y"] + 5, "x", "ax", 1.0, element=dict(e))

    asked = []
    app = App(FORM, resolver=SimpleNamespace(find=find))
    out = run(app, ("act", ['click @"Email"', 'type "a@b.co"', 'click @"sign up button"']))[0]
    assert out["ok"] and app.did == ["type a@b.co > Email", "press Sign up"]
    assert asked == [("Email", {"typing": True}), ("sign up button", {})]


def test_a_found_thing_that_is_not_listed_is_clicked_where_it_was_seen():
    async def find(target, **kw):
        return Found(640, 400, target, "picked", 1.0)

    app = App(FORM, resolver=SimpleNamespace(find=find))
    ref, out = run(app, ("find", "the red dot"), ("act", ['click @"the red dot"', "click @t1"]))
    assert ref["ref"] == "t1" and out["ok"] and app.sent == ["click 640 400"] * 2


def test_find_gives_the_number_of_a_listed_control():
    async def find(target, **kw):
        return Found(210, 190, "button 'Sign up'", "ax", 1.0, element=dict(FORM[3]))

    app = App(FORM, resolver=SimpleNamespace(find=find))
    found = run(app, ("find", "register"))[0]
    assert found["ref"] == "#4"


def picking(*replies, els=FORM, frames=None):
    eyes = Eyes(*replies)
    shots = frames or [Frame(picture(), W, H, 0.0, seq=1)]

    async def ax():
        return [dict(e) for e in els]

    return Resolver(ax, None, lambda: shots[0], picker=ElementPicker(eyes)), eyes, shots


def test_the_names_of_a_form_are_found_in_one_look():
    async def go():
        r, eyes, _ = picking("A: #2\nB: none\nC: #4")
        await r.look_up({"where the mail goes": True, "phone": True, "finish": False, "Name": True})
        first = await r.find("where the mail goes", typing=True)
        last = await r.find("finish")
        name = await r.find("Name", typing=True)
        return eyes, first, last, name

    eyes, first, last, name = asyncio.run(go())
    assert len(eyes.asked) == 1 and first.element["title"] == "Email" and last.element["title"] == "Sign up"
    assert name.via == "ax"  # a plain name needs no look
    text = eyes.asked[0][0][1].content
    assert (
        "A: where the mail goes (Mino will type there)" in text
        and "C: finish" in text
        and "Name" not in text.split("Controls")[0]
    )


def test_what_one_look_found_is_dropped_when_it_moved_or_was_not_there():
    async def go():
        els = [dict(e) for e in FORM]
        r, eyes, shots = picking("A: #2\nB: 500 500\nC: none", "#2", "none", els=els)
        await r.look_up({"where the mail goes": True, "a red dot": False, "phone": False})
        for e in els:
            e["y"] += 50
        shots[0] = Frame(picture("white"), W, H, 1.0, seq=2)
        moved = await r.find("where the mail goes", typing=True, wait_s=0)
        dot = await r.find("a red dot", wait_s=0)
        return len(eyes.asked), moved.y, dot

    assert asyncio.run(go()) == (3, 160, None)


def test_the_label_next_to_a_field_is_not_typed_into():
    async def go():
        r, eyes, _ = picking("none")
        return await r.find("Email", typing=True), eyes.asked

    found, asked = asyncio.run(go())
    assert found.role == "AXTextField" and not asked


def test_only_the_page_as_it_is_now_is_looked_at_ahead():
    app = App(FORM)
    seen = []

    async def look_up(targets):
        seen.append(targets)

    app.agent.resolver = SimpleNamespace(look_up=look_up)

    async def go():
        for batch in (
            ('click @"a"', 'type "x"', 'click @"b"', 'type "y"', 'click @"go"', 'click @"next page"'),
            ('open "YouTube"', 'click @"a"', 'click @"b"'),
            ('click @"a"', 'type "x"'),
            ("press #1", 'type "@"'),
        ):
            await app.agent._look_ahead(batch)
        await app.s.close()

    asyncio.run(go())
    assert seen == [{"a": True, "b": True, "go": False}]


# ------------------------------------------------------------------- looking


def test_look_reads_the_screen_to_answer_a_question():
    eyes = Eyes("The total is ₹1,240. #4 pays it.")
    app = App(FORM, judge=Judge(eyes))
    app.s.state = {"frontmost_app": "Safari"}
    out = run(app, ("look", "what is the total?"))[0]
    assert out["answer"] == "The total is ₹1,240. #4 pays it." and out["front_app"] == "Safari"
    (system, user), images = eyes.asked[0]
    assert system.content == READ_PROMPT and "what is the total?" in user.content
    assert '#4 button "Sign up"' in user.content and images[0].width == W


def test_look_without_a_list_or_a_reader_says_so():
    app = App(FORM)
    app.s.screen_elements = False
    out = run(app, ("look", "what is this?"))[0]
    assert out == {"ok": True, "note": NO_LIST, "answer": NOBODY_READS}
    app = App(FORM, judge=Judge(Eyes(RuntimeError("no"))))
    assert run(app, ("look", "what is this?"))[0]["answer"] == NOBODY_READS


def test_a_long_answer_is_cut_and_cannot_pose_as_a_note():
    async def go():
        return await Judge(Eyes("a\nb " * 900)).read("x", Frame(picture(), W, H, 0.0))

    assert asyncio.run(go()).startswith("a b a b") and len(asyncio.run(go())) <= MAX_READ_CHARS


def test_an_old_list_of_another_app_is_not_shown_as_the_screen_now():
    app = App(FORM)

    async def go():
        app.s.ring.push(Frame(picture("white"), W, H, app.s.clock.now() + 1))  # no list for it yet
        t = await app.s.live_table(timeout=0.05)
        await app.s.close()
        return t

    assert asyncio.run(go()) is None


def test_the_second_check_hands_the_job_to_the_planner():
    app = App(FORM, judge=Judge(Eyes(NO)))
    a = app.agent

    async def go():
        a.user_text = "play lofi"
        for _ in range(3):
            a.ran.append("press #4 (ok)")
            a._start_recheck("done")
            if a._recheck is not None:
                await asyncio.gather(a._recheck, return_exceptions=True)
        await app.s.close()

    asyncio.run(go())
    told = a.backend.told
    assert len(told) == 2 and HAND_OVER not in told[0] and told[1].endswith(HAND_OVER)
    assert 'textfield "Email"' in a.judge.provider.asked[0][0][1].content  # it gets the names and values too


def test_live_offers_look():
    assert TOOLS[0].name == "look" and "required" not in TOOLS[0].parameters


# ----------------------------------------------------------------- the wire


def test_a_number_from_live_reaches_the_app_with_its_own_list():
    from test_elements import FIELD, SEARCH, payload

    async def go():
        async with client() as (ws, s):
            await send(ws, "ax.elements", **payload(FIELD, SEARCH))
            await asyncio.sleep(0.05)
            old = s.elements.latest
            await send(ws, "ax.elements", **payload(SEARCH, table="t2"))
            await asyncio.sleep(0.05)
            work = asyncio.create_task(s.live_act(['type #1 "Jev"'], table=old))
            c = (await until(ws, "computer.commands"))["cmds"][0]
            await send(ws, "computer.command.results", results=[dict(cmd_id=c["cmd_id"], at=1, ok=True)])
            return c, await work

    c, out = asyncio.run(go())
    assert c["line"] == 'type #1 "Jev"' and c["element"]["table"] == "t1" and out == ['type #1 "Jev" (ok)']


# ----------------------------------------------------------------- the eyes


def test_live_gets_sharp_pictures_and_thinks_a_little():
    b = GeminiLiveBackend(api_key="k")
    assert b.config.media_resolution == SHARP == "MEDIA_RESOLUTION_HIGH"
    assert b.model != "gemini-live-1" or b.config.thinking_level == "LOW"
    assert GeminiLiveBackend(model="gemini-4-live", api_key="k").config.thinking_level is None
    assert GeminiLiveBackend(model="gemini-live-1", api_key="k", thinking_level=None).config.thinking_level is None


@pytest.mark.parametrize(
    "refusals, left",
    [
        ([], ("LOW", SHARP)),
        (["Gemini Live WebSocket closed (code=1007, reason=media_resolution is not supported)"], ("LOW", None)),
        (["Gemini Live WebSocket closed (code=1007, reason=Request contains an invalid argument.)"], (None, SHARP)),
        (["Gemini Live setup error: INVALID_ARGUMENT"] * 2, (None, None)),
    ],
)
def test_a_model_that_refuses_a_setting_is_asked_again_without_it(monkeypatch, refusals, left):
    tried = []

    async def connect(self):
        tried.append(self.config)
        if len(tried) <= len(refusals):
            raise ProviderError(refusals[len(tried) - 1])

    monkeypatch.setattr(GeminiLiveSession, "connect", connect)
    b = GeminiLiveBackend(model="gemini-live-1", api_key="k")
    asyncio.run(b.connect("x", ()))
    assert (b.config.thinking_level, b.config.media_resolution) == left and len(tried) == len(refusals) + 1


@pytest.mark.parametrize(
    "why",
    [
        "Gemini Live WebSocket closed (code=1007, reason=API key not valid. Please pass a valid API key.)",
        "Gemini Live WebSocket closed (code=1011, reason=You exceeded your current quota)",
        "Gemini Live setup error: INVALID_ARGUMENT",
    ],
)
def test_any_other_failure_is_still_a_failure(monkeypatch, why):
    tries = []

    async def connect(self):
        tries.append(1)
        raise ProviderError(why)

    monkeypatch.setattr(GeminiLiveSession, "connect", connect)
    with pytest.raises(ProviderError):
        asyncio.run(GeminiLiveBackend(model="gemini-live-1", api_key="k").connect("x", ()))
    assert len(tries) == (3 if "setup error" in why else 1)


# ------------------------------------------------------------ the language


def test_live_remembers_the_language_of_the_user():
    app = App(FORM)
    a = app.agent

    async def go():
        heard = []
        for text in ("youtube kholo", "okay", "please open the settings now"):
            await a._on_event(LiveEvent("activity", active=True))
            await a._on_event(LiveEvent("transcript_in", text=text, final=True))
            heard.append(a.language)
        await app.s.close()
        return heard

    assert asyncio.run(go()) == ["hi", "hi", "en"]


def test_the_question_in_live_is_asked_in_that_language():
    from mino.server.dispatch import WireGate

    app = App(FORM)
    gate = WireGate(app.s, None)
    assert gate.spoken_language() == "en"
    app.s.live = app.agent
    app.agent.language = "hi"
    assert gate.spoken_language() == "hi"
    app.s.live = None
    asyncio.run(app.s.close())


def test_the_select_all_key_is_the_computers_own():
    assert SELECT_ALL == ("press cmd+a" if sys.platform == "darwin" else "press ctrl+a")


DRINKS = [
    dict(role="AXPopUpButton", title="Favourite drink", value="Choose", x=50, y=300, w=200, h=30),
    dict(role="AXButton", title="Save draft", x=50, y=400, w=100, h=30),
]


def test_a_drop_down_is_chosen_with_real_keys_in_one_act():
    async def run():
        app = App(DRINKS)
        await app.agent.tool_look()
        numbers = {i.el["title"]: i.number for i in app.agent.screen.now.values()}
        out = await app.agent.tool_act([f"press #{numbers['Favourite drink']}", 'type "Coffee"', "press enter"])
        assert out["ok"], out
        assert [line.split()[0] for line in app.sent] == ["press", "type", "press"]
        assert app.sent[1:] == ['type "Coffee"', "press enter"]  # into the menu, not into a numbered field
        await app.s.close()

    asyncio.run(run())


@pytest.mark.parametrize(
    "mode, system, told", [("drive", "macos", True), ("drive", "windows", False), ("dry-run", "macos", False)]
)
def test_the_planner_hears_how_to_choose_in_a_drop_down(monkeypatch, mode, system, told):
    as_brain_host(monkeypatch, system)

    async def run():
        s = Session(Config(provider="fake:x", decider="local", grounder=""))
        s.local, s.mode, s.platform = False, mode, system
        assert (DROP_DOWN_HINT in s.brain(planning=True).hints) is told
        assert DROP_DOWN_HINT not in s.brain().hints
        await s.close()

    asyncio.run(run())


@pytest.mark.parametrize("mode", ["drive", "background"])
def test_live_hears_it_too_where_it_types_with_real_keys(mode):
    async def run():
        app, backend = App(DRINKS), FakeLiveBackend()
        app.s.mode = mode
        agent = LiveAgent(app.s, backend, None, None)
        await agent.start()
        await agent.close()
        assert (DROP_DOWN_HINT in backend.system) is (mode == "drive" and sys.platform == "darwin")
        await app.s.close()

    asyncio.run(run())
