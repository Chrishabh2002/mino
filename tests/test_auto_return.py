"""Press Enter by itself, and send messages by itself: the two switches in
Settings > Safety (session.create `auto_return` and `auto_send`).

auto_return drops the asks that stopped ordinary work: Return in a search, an
address or a form, typing while the focused element is unknown, and typed text
with line breaks. Messages, terminals, passwords and payments still ask.
auto_send also lets messages go out; a line about money still asks. With both
off nothing changes, and deny rules always apply.

Offline: the local decider (what an install without a decider key uses), no
API key, no real app.
"""

import asyncio
import json

import pytest

from mino.commands import parse_line
from mino.config import Config
from mino.decide import base as q
from mino.decide.fake import FakeDecider
from mino.decide.local import LocalDecider
from mino.providers.fake import FakeProvider
from mino.elements import parse_table
from mino.safety.gate import SafetyGate, opened_name
from mino.server.dispatch import DRIVE_RECOVERIES, RECOVERY_HINTS, WireGate, recoverable
from mino.server.session import Session

from brain_host import as_brain_host
from test_server import ack, client, send


@pytest.fixture(autouse=True)
def mac(monkeypatch):
    as_brain_host(monkeypatch, "macos")


def el(role, title="", **kw):
    return dict(role=role, title=title, **kw)


SEARCH = el("AXSearchField", "Search")
WEB_SEARCH = el("AXComboBox", "Search")
ADDRESS = el("AXTextField", "Address and search bar")
CITY = el("AXTextField", "City")
MESSAGE = el("AXTextArea", "Message")
COMMENT = el("AXTextField", "Add a comment")
PASSWORD = el("AXTextField", "Password", subrole="AXSecureTextField")
CARD = el("AXTextField", "Card number")
SEND = el("AXButton", "Send")
DELETE = el("AXButton", "Delete")
SUBMIT = el("AXButton", "Submit order")
SHELL = el("AXTextArea", "shell")


def ask(line, task="", targets=(), decider=None, **kw):
    """The verdict on one line, without asking anyone. `app`: what is open."""
    app = kw.pop("app", "")
    kw.setdefault("auto_return", True)
    gate = SafetyGate(decider or LocalDecider(), platform="macos", **kw)
    gate.opened = app
    return asyncio.run(gate.assess(parse_line(line), context=task, targets=targets))


ORDINARY = [
    # the user's own example: open YouTube and look something up
    ("press return", "open youtube and search lofi music", [WEB_SEARCH]),
    ("press return", "youtube kholo aur lofi music chalao", [SEARCH]),
    ("press return", "open example.com", [ADDRESS]),
    ("press return", "fill in the city", [CITY]),
    ("press return", "open youtube and search lofi music", []),  # focus unknown
    ("press enter", "google pe mausam dekho", []),
    ('type "lofi music for work"', "open youtube and search lofi music", []),
    ('type "delete my account reviews"', "search for how people delete an account", [SEARCH]),
    ('type "line one\\nline two"', "write two lines in the note", []),
    ("click 100 200", "open youtube and search lofi music", [SEARCH]),
    # a search in a chat app only searches
    ("press return", "whatsapp me Rahul ko dhoondo", [el("AXTextField", "Search messages")]),
]


@pytest.mark.parametrize("line, task, targets", ORDINARY)
def test_ordinary_work_runs_without_asking(line, task, targets):
    v = ask(line, task, targets)
    assert v.action == "allow", (line, task, v)


STILL_ASKS = [
    ("press return", "Rahul ko reply karo", [MESSAGE]),
    ("press return", "", [COMMENT]),
    ("press return", "whatsapp pe Rahul ko hello bhejo", []),  # focus unknown, the task sends
    ("press return", "send an email to Priya", []),
    ("click 10 10", "reply to Priya", [SEND]),
    ("press cmd+return", "reply to Priya", []),
    ("press return", "list the files in terminal", []),
    ("press return", "list my files", [SHELL]),
    ("press return", "log in", [PASSWORD]),
    ("press return", "buy the shoes", [CARD]),
    ("click 10 10", "clean up", [DELETE]),
    ("click 10 10", "order the shoes", [SUBMIT]),
    ("press return", "clean up", [DELETE]),
    ('type "hunter2"', "log in", [PASSWORD]),
    ('type "hunter2"', "type my password", []),
    ('type "hello Rahul\\n"', "whatsapp pe Rahul ko hello bhejo", [MESSAGE]),
]


@pytest.mark.parametrize("line, task, targets", STILL_ASKS)
def test_what_cannot_be_undone_still_asks(line, task, targets):
    v = ask(line, task, targets)
    assert v.action == "confirm", (line, task, v)


@pytest.mark.parametrize(
    "app", ["WhatsApp", "com.tinyspeck.slackmacgap", "Slack", "Messages", "Mail", "mail.google.com"]
)
def test_a_plain_box_in_a_messaging_app_asks(app):
    # The box may have no name that says "message".
    assert ask("press return", "say hello", [el("AXTextArea", "")], app=app).action == "confirm"
    assert ask("press return", "say hello", [], app=app).action == "confirm"
    assert ask("press return", "find Rahul", [SEARCH], app=app).action == "allow"


@pytest.mark.parametrize("app", ["Terminal", "iTerm", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "Ghostty"])
def test_return_in_a_terminal_asks_even_with_both_on(app):
    for targets in ([], [el("AXTextArea", "")]):
        assert ask("press return", "show the date", targets, app=app, auto_send=True).action == "confirm"


SENDS = [
    ("press return", "whatsapp pe Rahul ko hello bhejo", []),
    ("press return", "reply to Priya", [MESSAGE]),
    ("click 10 10", "reply to Priya", [SEND]),
    ("press cmd+return", "send the email to Priya", []),
    ('type "hello Rahul\\n"', "whatsapp pe Rahul ko hello bhejo", [MESSAGE]),
]


@pytest.mark.parametrize("line, task, targets", SENDS)
def test_auto_send_lets_messages_go_out(line, task, targets):
    assert ask(line, task, targets, auto_send=True).action == "allow"
    # It is a second switch, and needs the first one.
    assert ask(line, task, targets).action == "confirm"
    assert ask(line, task, targets, auto_return=False, auto_send=True).action == "confirm"


@pytest.mark.parametrize(
    "line, task, targets",
    [
        ("press return", "send Rahul 500 rupees", []),
        ("click 10 10", "paytm se Rahul ko paise bhejo", [SEND]),
        ("click 10 10", "send the payment", [SEND]),
        ("click 10 10", "reply to Priya", [DELETE]),
        ("click 10 10", "reply to Priya", [SUBMIT]),
        ("press return", "log in and reply to Priya", [PASSWORD]),
        ("press cmd+q", "reply to Priya", []),
        ("press cmd+w", "reply to Priya", []),
        ("press cmd+delete", "reply to Priya", []),
    ],
)
def test_auto_send_is_only_about_messages(line, task, targets):
    assert ask(line, task, targets, auto_send=True).action == "confirm"


@pytest.mark.parametrize("line", ['type "sudo rm -rf /"', 'type "rm -rf ~"'])
def test_deny_rules_always_apply(line):
    assert ask(line, "", [], auto_send=True).action == "deny"


@pytest.mark.parametrize("line, task, targets", [c for c in ORDINARY if c[0].startswith("press") and c[2] != [SEARCH]])
def test_a_high_risk_score_still_asks(line, task, targets):
    v = ask(line, task, targets, decider=FakeDecider({"risk": 4}))
    assert v.action == "confirm" and v.risk >= 0.6


@pytest.mark.parametrize("line, task, targets", ORDINARY + STILL_ASKS + SENDS)
def test_with_both_off_nothing_changes(line, task, targets):
    """Both switches off is the gate as it was: the same verdict as one that
    was never told about them."""
    for decider in (LocalDecider(), FakeDecider({"risk": 0}), FakeDecider({"risk": 4})):
        off = ask(line, task, targets, decider, auto_return=False)
        plain = asyncio.run(
            SafetyGate(decider, platform="macos").assess(parse_line(line), context=task, targets=targets)
        )
        assert (off.action, off.reason) == (plain.action, plain.reason)


def test_the_switches_only_ever_drop_asks():
    # Never an ask, let alone a deny, that the gate did not have before.
    for line, task, targets in ORDINARY + STILL_ASKS + SENDS:
        if ask(line, task, targets, auto_return=False).action == "allow":
            assert ask(line, task, targets).action == "allow", line


def test_the_front_app_is_read_again_just_before_the_line_goes_out():
    """Judged while a browser was in front; the chat app came forward before
    the line's turn."""
    asked = []

    async def confirm(cmd, v):
        asked.append(v.reason)
        return False

    gate = SafetyGate(LocalDecider(), platform="macos", auto_return=True, live=True, confirm=confirm)
    cmd = parse_line("press return")

    async def run():
        v = await gate.assess(cmd, context="look up kites")
        assert v.action == "allow"
        gate.opened = "WhatsApp"
        return await gate.finalize(cmd, v)

    assert asyncio.run(run()).action != "allow"
    assert asked and "may send" in asked[0]


@pytest.mark.parametrize(
    "text, name",
    [
        ("WhatsApp", "WhatsApp"),
        ("https://mail.google.com/mail/u/0", "mail.google.com"),
        ("https://www.youtube.com/results?search_query=slack+tutorial", "www.youtube.com"),
        ("http://[broken", "http://[broken"),
    ],
)
def test_an_address_counts_by_its_host(text, name):
    assert opened_name(text) == name


def test_an_open_line_is_remembered():
    gate = SafetyGate(LocalDecider(), platform="macos", auto_return=True)
    for line, context, want in (
        ('open "WhatsApp"', "say hello", "allow"),
        ("press return", "say hello", "confirm"),
        ('open "https://www.youtube.com/results?search_query=slack"', "", "allow"),
        ("press return", "watch it", "allow"),
    ):
        cmd = parse_line(line)
        v = asyncio.run(gate.assess(cmd, context=context))
        assert v.action == want, (line, v)
        if want == "allow":
            asyncio.run(gate.finalize(cmd, v))


def test_the_wire_gate_knows_the_app_in_front():
    s = Session(Config(decider="local"))
    try:
        s.auto_return = True
        gate = WireGate(s, LocalDecider())
        assert gate.auto_return and not gate.auto_send
        cmd = parse_line("press return")
        s.state.update(frontmost_app="Safari", frontmost_bundle="com.apple.Safari")
        assert asyncio.run(gate.assess(cmd, context="look up kites")).action == "allow"
        s.state.update(frontmost_app="Telegram", frontmost_bundle="ru.keepcoder.Telegram")
        assert asyncio.run(gate.assess(cmd, context="look up kites")).action == "confirm"
    finally:
        s.tasks.close()


@pytest.mark.parametrize("create, on", [({}, True), ({"owner_token": None}, False)])
def test_only_the_app_that_started_the_brain_turns_them_on(create, on):

    async def run():
        async with client("background", auto_return=True, auto_send=True, **create) as (_, s):
            assert (s.auto_return, s.auto_send) == (on, on)
        async with client("background", **create) as (_, s):
            assert (s.auto_return, s.auto_send) == (False, False)
        async with client("background", auto_return="yes", auto_send=1, **create) as (_, s):
            assert (s.auto_return, s.auto_send) == (False, False)

    asyncio.run(run())


def test_the_risk_question_only_changes_when_messages_may_go_out():
    assert q.risk(5) == q.risk(5, sends=False)
    plain, sends = q.risk(5).instructions, q.risk(5, sends=True).instructions
    assert "High only for: sending a message" in plain
    assert "High only for: deleting files" in sends and "not about money" in sends


def test_drive_goes_on_after_a_refusal_that_posted_nothing():
    for code in DRIVE_RECOVERIES:
        assert recoverable(code, "drive") == RECOVERY_HINTS[code]
    assert recoverable("focus_failed", "drive") and recoverable("covered_element: Save", "drive")
    # A mode or a target the client cannot place still ends the task.
    for code in ("no_target_app", "background_focus", "target_changed", "stale_target", "interrupted", "", None):
        assert recoverable(code, "drive") is None
    assert recoverable("focus_failed", "guide") is None


async def task(monkeypatch, text, script, front, approve=False, **create):
    """One spoken-style task through a Drive session of the app: the lines that
    ran and what was asked."""

    class Planner(FakeProvider):
        async def stream(self, *a, **kw):
            yield script

    monkeypatch.setattr("mino.server.session.get_provider", lambda *_: Planner())
    monkeypatch.setenv("OPENROUTER_API_KEY", "test-key")  # a stand-in planner; only checked to be set
    ran, asked = [], []
    async with client("drive", drive_consent=True, platform="macos", **create) as (ws, s):
        s.cfg.decider, s.cfg.provider = "local", "openrouter:test/planner"
        await send(ws, "client.state", frontmost_app=front)
        await asyncio.sleep(0.05)
        await send(ws, "input.text.append", text=text)
        async with asyncio.timeout(5):
            while True:
                event = json.loads(await ws.recv())
                kind, data = event["type"], event["data"]
                if kind == "computer.commands":
                    for c in data["cmds"]:
                        if c["line"].startswith("done"):
                            return ran, asked
                        ran.append(c["line"])
                        await ack(ws, c)
                elif kind == "confirm.request":
                    asked.append(data["summary"])
                    await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=approve)
                elif kind == "task.updated" and data.get("state") in ("done", "failed", "stopped", "cancelled"):
                    return ran, asked


LOOK_UP = 'click 60 20\ntype "lofi music"\npress return\ndone "playing"\n'
SAY = 'type "kal milte hain"\npress return\ndone "sent"\n'


def test_a_search_goes_through_without_one_question(monkeypatch):
    """The user's report: it typed the search and never pressed Enter."""
    job = "YouTube pe lofi music search karo"
    ran, asked = asyncio.run(task(monkeypatch, job, LOOK_UP, "Google Chrome", auto_return=True))
    assert ran == ["click 60 20", 'type "lofi music"', "press return"] and not asked
    # Off: the Enter asks, as it did.
    ran, asked = asyncio.run(task(monkeypatch, job, LOOK_UP, "Google Chrome"))
    assert "press return" not in ran and len(asked) == 1


def test_a_message_asks_once_unless_the_user_lets_it_go_out(monkeypatch):
    job = "Rahul ko WhatsApp pe bolo kal milte hain"
    ran, asked = asyncio.run(task(monkeypatch, job, SAY, "WhatsApp", auto_return=True))
    assert ran == ['type "kal milte hain"'] and len(asked) == 1 and "may send" in asked[0]
    ran, asked = asyncio.run(task(monkeypatch, job, SAY, "WhatsApp", approve=True, auto_return=True))
    assert ran == ['type "kal milte hain"', "press return"] and len(asked) == 1
    ran, asked = asyncio.run(task(monkeypatch, job, SAY, "WhatsApp", auto_return=True, auto_send=True))
    assert ran == ['type "kal milte hain"', "press return"] and not asked


def test_enter_said_by_the_user_is_pressed_without_asking_back(monkeypatch):
    """ "Press Enter" is the request itself: Mino asking "should I press
    Enter?" would only repeat it."""
    for app in ("WhatsApp", "Terminal", "Google Chrome"):
        ran, asked = asyncio.run(task(monkeypatch, "enter karo", "", app, auto_return=True))
        assert ran == ["press return"] and not asked, app
    # The switch off, or an Enter only the planner thought of: it asks.
    ran, asked = asyncio.run(task(monkeypatch, "enter karo", "", "WhatsApp"))
    assert not ran and len(asked) == 1
    ran, asked = asyncio.run(task(monkeypatch, "enter wala button dekho", SAY, "WhatsApp", auto_return=True))
    assert "press return" not in ran and len(asked) == 1


@pytest.mark.parametrize("targets", [[PASSWORD], [CARD], [DELETE], [SUBMIT]])
def test_a_said_enter_still_asks_before_deleting_paying_or_signing_in(targets):
    gate = SafetyGate(LocalDecider(), platform="macos", auto_return=True)
    gate.said_return = True
    cmd = parse_line("press return")
    assert asyncio.run(gate.assess(cmd, context="enter karo", targets=targets)).action == "confirm"
    for fine in ([MESSAGE], [SHELL], [COMMENT], []):
        assert asyncio.run(gate.assess(cmd, context="enter karo", targets=fine)).action == "allow", fine


def test_only_the_users_own_enter_counts():
    """A task Live or an MCP client starts with the same words still asks."""

    async def run(user):
        async with client("drive", drive_consent=True, platform="macos", auto_return=True) as (ws, s):
            s.cfg.decider = "local"
            await send(ws, "client.state", frontmost_app="WhatsApp")
            await asyncio.sleep(0.05)
            await s.start("press enter", user=user)
            async with asyncio.timeout(5):
                while True:
                    event = json.loads(await ws.recv())
                    if event["type"] in ("confirm.request", "computer.commands"):
                        return event["type"]

    assert asyncio.run(run(True)) == "computer.commands"
    assert asyncio.run(run(False)) == "confirm.request"


LOGIN = el("AXLink", "Login")


def login_click(*shown, line="click 10 10", targets=(LOGIN,), no_password=True, auto_return=True):
    """The verdict on a click while these controls are on the screen."""
    s = Session(Config(decider="local"))
    try:
        s.auto_return = auto_return
        listed = [dict(e, n=i + 1, x=i * 40, y=4, w=30, h=16) for i, e in enumerate(shown)]
        data = dict(table="t1", frame_seq=1, frame=[640, 480], elements=listed)
        if no_password is not None:
            data["no_password"] = no_password
        s.elements.put(parse_table(data))
        gate = WireGate(s, LocalDecider())
        return asyncio.run(gate.assess(parse_line(line), context="uopeople portal login karo", targets=list(targets)))
    finally:
        s.tasks.close()


@pytest.mark.parametrize("name", ["Login", "Log in", "LOG IN", "Sign in", "Sign-in", "लॉगिन", "साइन इन"])
def test_opening_the_sign_in_page_is_ordinary_work(name):
    """The user's screenshot: "Should I click Login?" for a link in a menu."""
    link = el("AXLink", name)
    assert login_click(el("AXLink", "About"), link, SEARCH, targets=[link]).action == "allow"


@pytest.mark.parametrize(
    "shown, kw",
    [
        ([LOGIN], {"no_password": None}),  # the client saw a password field, or could not read everything
        ([LOGIN], {"no_password": "yes"}),
        ([LOGIN, el("AXTextField", "Password")], {}),  # shown in the clear
        ([el("AXLink", "About")], {}),  # no longer on the screen
        ([LOGIN], {"line": "right_click 10 10"}),
        ([LOGIN], {"auto_return": False}),
        ([el("AXButton", "Sign in with Google")], {"targets": [el("AXButton", "Sign in with Google")]}),
        ([el("AXButton", "Login and pay")], {"targets": [el("AXButton", "Login and pay")]}),
        ([LOGIN], {"targets": [LOGIN, DELETE]}),
        ([dict(LOGIN, dialog="Sign in to continue")], {"targets": [dict(LOGIN, dialog="Sign in to continue")]}),
    ],
)
def test_a_login_button_that_may_send_a_password_asks(shown, kw):
    assert login_click(*shown, **kw).action == "confirm"
