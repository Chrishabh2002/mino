""" "Open YouTube" opens YouTube, and a click lands on what was named.

Reported: someone says "open YouTube", Mino hears it and knows what to do, then
clicks somewhere else. The Live matcher took "you" for the start of "youtube"
and pressed "For you"; `open "YouTube"` failed because YouTube is a website,
and the model then clicked around the screen; and what did open stayed behind
the window the next click went to.
"""

from __future__ import annotations

import asyncio
import json
from contextlib import asynccontextmanager

import pytest

from brain_host import as_brain_host
from mino import sites
from mino.brain.prompt import BACKGROUND_FRONT_HINT, BACKGROUND_HINT, system_prompt
from mino.config import Config
from mino.elements import ElementStore
from mino.instant import match, plan, spoken_open
from mino.live.resolve import match_ax
from mino.server import Hub
from mino.server.session import HEADER
from test_background_open_note import Planner, jpeg, send
from test_elements import SEARCH, SEND, H, W, payload, table
from ws_test_server import APP_OWNER_TOKEN, owner_fields, socket_dir, ws_connection


# ------------------------------------------------------------ the matcher
def el(title, y=0, role="AXButton", **kw):
    return dict(role=role, title=title, x=0, y=y, w=10, h=10, **kw)


FEED = [el("For you", 1), el("Thank you", 2), el("You have 3 new messages", 3, "AXLink"), el("Your account", 4)]


@pytest.mark.parametrize("said", ["YouTube", "you tube", "the YouTube button", "open youtube"])
def test_youtube_is_never_a_button_with_you_in_it(said):
    assert match_ax(said, FEED) is None
    found, _ = match_ax("YouTube", [*FEED, el("YouTube", 900)])
    assert found["title"] == "YouTube"


def test_the_closest_name_wins_and_text_in_a_field_is_not_its_name():
    found, _ = match_ax("YouTube", [el("YouTube Premium offer", 1), el("YouTube", 500)])
    assert found["title"] == "YouTube"
    draft = el("Message", role="AXTextArea", value="watch this on youtube")
    assert match_ax("YouTube", [draft]) is None


@pytest.mark.parametrize(
    "said, title", [("settings", "Setting"), ("doc", "Documents"), ("send", "Send"), ("sign in button", "Sign in")]
)
def test_the_same_word_with_another_ending_still_matches(said, title):
    assert match_ax(said, [*FEED, el(title, 50)])[0]["title"] == title


# ------------------------------------------------------- names and phrases
@pytest.mark.parametrize(
    "said, line",
    [
        ("open YouTube", 'open "YouTube"'),
        ("youtube kholo", 'open "youtube"'),
        ("youtube khol do", 'open "youtube"'),
        ("open karo youtube", 'open "youtube"'),
        ("go to youtube", 'open "youtube"'),
        ("यूट्यूब खोलो", 'open "https://www.youtube.com"'),
        ("chrome kholo", 'open "Google Chrome"'),
        ("downloads folder kholo", 'open "Downloads"'),
    ],
)
def test_asking_to_open_a_known_name_is_one_open_command(said, line):
    got = match(said, platform="macos")
    assert got is not None and [x.casefold() for x in plan(got, W, H)] == [line.casefold()]


@pytest.mark.parametrize(
    "said",
    [
        "gaana chalao",
        "naya tab kholo",
        "youtube ko band karo",
        "open youtube and search lofi",
        "open the second email",
        "open login button",
        "go to settings",
    ],
)
def test_anything_more_than_a_name_goes_to_the_model(said):
    assert spoken_open(said, "macos") is None


def test_alternatives_are_full_app_names_then_fixed_https_addresses():
    assert sites.alternatives("YouTube") == ["https://www.youtube.com"]
    assert sites.alternatives("chrome") == ["Google Chrome"]
    for name in ("Definitely Not A Site", "https://youtube.com", "~/youtube", "a" * 61, 'x"\ny'):
        assert sites.alternatives(name) == []
    assert all(a.startswith("https://") for a in sites.SITES.values())


# ------------------------------------------------------------ the session
@asynccontextmanager
async def client(monkeypatch, turns=(), capabilities=("ax.elements.screen", "open.front"), mode="background", **create):
    as_brain_host(monkeypatch, "macos")
    planner = Planner(list(turns))
    monkeypatch.setattr("mino.server.session.get_provider", lambda *a, **k: planner)
    monkeypatch.setenv("OPENAI_API_KEY", "test-key")  # never used: the stub plans
    cfg = Config(provider="openai:gpt-6-luna", decider="local", stt="fake:search", app_response_timeout_s=0.3)
    hub = Hub(cfg, owner_token=APP_OWNER_TOKEN)
    with socket_dir() as tmp:
        async with ws_connection(hub.websocket, tmp + "/ws") as ws:
            await send(
                ws,
                "session.create",
                mode=mode,
                modes=["dry-run", "background", "drive"],
                drive_consent=True,
                platform="macos",
                capabilities=list(capabilities),
                **{**owner_fields(), **create},
                displays=[dict(id=7, width_pt=64, height_pt=48, scale=2, origin=[0, 0])],
            )
            created = {}
            async with asyncio.timeout(5):
                while created.get("type") != "session.created":
                    created = json.loads(await ws.recv())
            await look(ws, 17)
            s = next(iter(hub.sessions))
            await s.ring.wait_first()
            yield ws, s, planner, created["data"]


async def look(ws, seq, color="white"):
    await ws.send(HEADER.pack(1, float(seq), seq) + jpeg(color))
    await send(ws, "media.frame.meta", seq=seq, display=7)


async def answer(ws, s, replies):
    """Runs the task to its end. `replies`: line -> the client's answer; any
    other line succeeds. Returns the lines the client was sent."""
    sent, seq = [], 17
    async with asyncio.timeout(15):
        while s.job is None:
            await asyncio.sleep(0.01)
        while not s.job.done():
            try:
                event = json.loads(await asyncio.wait_for(ws.recv(), 0.05))
            except TimeoutError:
                continue
            if event["type"] == "confirm.request":
                sent.append("CONFIRM " + event["data"]["summary"])
                await send(ws, "confirm.reply", confirm_id=event["data"]["confirm_id"], approved=False)
            if event["type"] != "computer.commands":
                continue
            for c in event["data"]["cmds"]:
                sent.append(c["line"])
                reply = replies.get(c["line"], {"ok": True, "observed": {}})
                seq += 1
                await send(ws, "computer.command.results", results=[dict(cmd_id=c["cmd_id"], at=float(seq), **reply)])
                await look(ws, seq, "navy" if reply["ok"] else "white")
        await s.job
    return sent


MISSING = {"ok": False, "error": "open_not_found: no app"}
FRONT = {"ok": True, "observed": {"via": "workspace", "open": "app", "front": "yes"}}
BEHIND = {"ok": True, "observed": {"via": "workspace", "open": "app"}}


def ask(monkeypatch, text, replies, turns=(), **kw):
    async def run():
        async with client(monkeypatch, turns, **kw) as (ws, s, planner, _):
            await send(ws, "input.text.append", text=text)
            return await answer(ws, s, replies), planner.told

    return asyncio.run(run())


def test_open_youtube_opens_the_website_and_clicks_nothing(monkeypatch):
    sent, told = ask(monkeypatch, "open YouTube", {'open "YouTube"': MISSING})
    assert sent == ['open "YouTube"', 'open "https://www.youtube.com"']
    assert told == []  # no model turn, so nothing to guess


def test_an_installed_app_wins_over_the_website(monkeypatch):
    sent, _ = ask(monkeypatch, "youtube kholo", {'open "youtube"': FRONT})
    assert [x.casefold() for x in sent] == ['open "youtube"']


def test_a_name_nobody_knows_is_reported_not_searched_for(monkeypatch):
    sent, _ = ask(monkeypatch, "open Zorblatt", {'open "Zorblatt"': MISSING})
    assert sent == ['open "Zorblatt"']


def test_the_models_open_falls_back_too_and_it_is_told(monkeypatch):
    sent, told = ask(
        monkeypatch,
        "play some lofi on youtube",
        {'open "YouTube"': MISSING},
        ['open "YouTube"\n', 'done "YouTube is open"\n'],
    )
    assert sent[:2] == ['open "YouTube"', 'open "https://www.youtube.com"']
    assert "https://www.youtube.com was opened instead. Do not open it again" in told[1]


def test_the_website_passes_the_gate_on_its_own(monkeypatch):
    """A name that is fine as an app is checked again as a link."""
    from mino.safety.gate import SafetyGate, Verdict

    real, seen = SafetyGate.assess, []

    async def assess(self, cmd, *a, **k):
        seen.append(cmd.raw)
        if "https://" in cmd.raw:
            return Verdict("deny", "links are off")
        return await real(self, cmd, *a, **k)

    monkeypatch.setattr(SafetyGate, "assess", assess)
    sent, _ = ask(monkeypatch, "open YouTube", {'open "YouTube"': MISSING})
    assert 'open "https://www.youtube.com"' in seen and sent == ['open "YouTube"']


# ------------------------------------------------ focus: front or behind
@pytest.mark.parametrize("reply, behind", [(FRONT, False), (BEHIND, True)])
def test_only_an_app_left_behind_is_called_behind(monkeypatch, reply, behind):
    turns = ['open "Safari"\n', 'done "Safari is open"\n']
    _, told = ask(monkeypatch, "switch over to safari please", {'open "Safari"': reply}, turns)
    assert ("stays behind the window in front" in told[1].replace(told[0], "")) is behind
    assert BACKGROUND_FRONT_HINT in told[0] and BACKGROUND_HINT not in told[0]


def test_one_shared_app_and_older_clients_keep_the_old_hint(monkeypatch):
    for kw in (dict(capabilities=()), dict(target_app="Safari")):
        turns = ['done "ok"\n']
        _, told = ask(monkeypatch, "tidy up this window please", {}, turns, **kw)
        assert BACKGROUND_FRONT_HINT not in told[0]


# ------------------------------------------------ tables for a whole screen
@pytest.mark.parametrize(
    "kw, taken",
    [
        ({}, True),
        (dict(capabilities=("open.front",)), False),  # a client that did not offer them
        (dict(target_app="Safari", capture_mode="app"), False),  # one app: the older rule covers it
    ],
)
def test_screen_tables_need_the_capability_and_the_whole_screen(monkeypatch, kw, taken):
    async def run():
        async with client(monkeypatch, **kw) as (ws, s, _, created):
            assert created.get("screen_elements", False) is taken
            assert s.screen_elements is taken and s.elements.fresh_only is taken
            await send(ws, "ax.elements", **payload(SEARCH, SEND))
            await asyncio.sleep(0.05)
            assert (s.elements.latest is not None) is (taken or bool(s.target_app))

    asyncio.run(run())


def test_the_model_presses_a_named_element_on_a_shared_screen(monkeypatch):
    async def run():
        async with client(monkeypatch) as (ws, s, _, _):
            await send(ws, "ax.elements", **payload(SEARCH, SEND))
            await asyncio.sleep(0.05)
            work = asyncio.create_task(s.call("act", lines=["press #2"]))
            async with asyncio.timeout(5):
                while (event := json.loads(await ws.recv()))["type"] != "computer.commands":
                    pass
            c = event["data"]["cmds"][0]
            assert c["line"] == "press #2" and c["element"] == dict(table="t1", n=2)
            await send(ws, "computer.command.results", results=[dict(cmd_id=c["cmd_id"], at=1, ok=True)])
            assert "ok" in (await work)[-1]

    asyncio.run(run())


def test_a_table_older_than_the_picture_is_not_used_on_a_shared_screen():
    """The app in front may have changed since: its names and places are wrong."""

    async def run():
        store = ElementStore()
        store.put(table(SEARCH, seq=1))
        assert await store.wait_for(2, W, H, timeout=0.01) is not None  # one shared app: still its own
        store.fresh_only = True
        assert await store.wait_for(2, W, H, timeout=0.01) is None
        assert await store.wait_for(1, W, H, timeout=0.01) is not None

    asyncio.run(run())


def test_scroll_does_not_wait_for_a_table(monkeypatch):
    async def run():
        async with client(monkeypatch) as (ws, s, _, _):
            waits = []
            real = s.elements.wait_for

            async def wait_for(*a, **k):
                waits.append(a)
                return await real(*a, **k)

            monkeypatch.setattr(s.elements, "wait_for", wait_for)
            for line, want in (("scroll 64 48 0 30", False), ("click 64 48", True)):
                work = asyncio.create_task(s.call("act", lines=[line]))
                async with asyncio.timeout(5):
                    while (event := json.loads(await ws.recv()))["type"] != "computer.commands":
                        assert event["type"] != "confirm.request", event
                done = dict(cmd_id=event["data"]["cmds"][0]["cmd_id"], at=1, ok=True)
                await send(ws, "computer.command.results", results=[done])
                await work
                assert bool(waits) is want, line

    asyncio.run(run())


# ------------------------------------------------------------- the prompt
def test_the_prompt_says_look_first_and_how_to_open_a_website():
    text = system_prompt(platform="macos", app_client=True)
    assert "Look before you act" in text and "Never click something else to see what happens" in text
    assert 'open "https://www.youtube.com"' in text and "are not apps" in text
    assert "cmd+space opens Spotlight" not in text
    # `open` is the Mac app's command: other clients are not told to use it.
    assert "are not apps" not in system_prompt(platform="windows", app_client=True)
