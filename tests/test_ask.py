"""Asking out loud before a step that cannot be undone (ask.py).

The user's request: "ask me out loud before you press Enter on something
critical, and when I say yes press it yourself". The brain words the question
(`confirm.request.question`), reads the answer (`confirm.heard`) and never
turns an answer into a task. And the one tab the user's own words ask to close
closes without asking, since asking only repeated the request.

Offline: stand-in planner and speech to text, the local decider, no real app.
"""

import asyncio
import json
from contextlib import asynccontextmanager

import pytest

from mino import ask
from mino.commands import parse_line
from mino.decide.local import LocalDecider
from mino.providers.fake import FakeProvider
from mino.safety.gate import SafetyGate
from mino.server.dispatch import WireGate

from brain_host import as_brain_host
from test_early_stt import quiet, voiced
from test_server import HEADER, ack, client, send


@pytest.fixture(autouse=True)
def mac(monkeypatch):
    as_brain_host(monkeypatch, "macos")


def verbs(kind):
    return ask._words(ask._QUESTIONS[kind][3]) if kind else frozenset()


# ------------------------------------------------------------------- the answer
YES = [
    "Yes.", "yeah", "Okay. Okay.", "sure, go ahead", "go ahead", "please do", "ok do it", "yes please",
    "haan", "Han.", "ha", "haan haan", "Haan, kar do.", "kar do", "kar do na", "haanji", "theek hai", "haan bhai kar do",
    "enter", "Enter karo.", "haan enter kar do", "एंटर कर दो", "हां", "हाँ कर दो", "जी हाँ", "ठीक है", "कर दो",
    # What the user's log had as "neither yes nor no".
    "chalo", "chalega", "haan chalo", "kar sakte ho", "haan kar sakte ho", "aage badho", "continue", "kar lo",
    "haan kar lo", "karne do", "accha kar do", "sahi hai", "haan sahi hai", "just do it", "do it end to end", "yas",
    "sun haan kar do", "main bol raha hoon haan", "haan main bol raha hun kar do", "are haan", "arre haan kar do",
    "haan maine bola na", "maine bola kar do", "yes i confirm", "i said yes", "haan ho jaye", "yes you can",
    "चलो", "चलेगा", "आगे बढ़ो", "हाँ मैंने बोला ना", "हाँ सही है",
]  # fmt: skip
NO = [
    "no", "No, thanks.", "don't", "cancel", "wait", "yes, no, don't",
    "nahi chalega", "sahi nahi hai", "main bol raha hoon nahi", "maine haan nahi bola", "accha ruko", "kar mat do",
    "nahi", "na", "mat karo", "nahi mat karo", "haan nahi", "abhi nahi", "rehne do", "नहीं", "मत करो",
]  # fmt: skip
NEITHER = [
    "", "hmm", "the", "you", "Thank you.", "do", "right", "kya", "ha ha", "ha ha ha", "open youtube",
    "yes and then open youtube", "what is the weather", "okay so what are you doing",
    "accha", "suno", "sahi", "sahi karo", "sahi karo isko", "maine bola", "main bol raha hoon", "are you sure", "you",
    "haan kya bola", "kya enter karna hai", "mujhe karne do", "main kar lunga", "kaise chalega", "अच्छा", "सही करो",
    "end", "i am", "kar sakte ho kya", "send", "submit kar do", "bhej do",
]  # fmt: skip


@pytest.mark.parametrize(
    "text,want", [*((t, "yes") for t in YES), *((t, "no") for t in NO), *((t, "") for t in NEITHER)]
)
def test_only_a_plain_yes_is_a_yes(text, want):
    assert ask.answer(text) == want


@pytest.mark.parametrize(
    "text,kind,want",
    [
        # Repeating the step is a yes to that question only.
        ("band kar do", "close_tab", "yes"),
        ("बंद कर दो", "close_tab", "yes"),
        ("yes, close it", "close_tab", "yes"),
        ("bhej do", "send", "yes"),
        ("enter kar do", "enter", "yes"),
        ("daba do", "enter", "yes"),
        ("login karo", "sign_in", "yes"),
        ("log in", "sign_in", "yes"),
        ("लॉगिन कर दो", "sign_in", "yes"),
        ("click kar do", "sign_in", "yes"),
        ("login karo", "send", ""),
        ("login mat karo", "sign_in", "no"),
        ("enter mat karo", "enter", "no"),
        ("enter my password", "sign_in", ""),
        ("close it", "send", ""),
        ("band mat karo", "close_tab", "no"),
        ("send the second one to Rahul", "send", ""),
        # A stop word is a no that also ends the task, but "band karo" (stop)
        # is also how one says "close it".
        ("stop", "close_tab", "stop"),
        ("band karo", "send", "stop"),
        ("band karo", "close_tab", "yes"),
        ("cancel", "close_tab", "no"),
    ],
)
def test_the_step_in_the_users_own_words(text, kind, want):
    assert ask.answer(text, verbs(kind)) == want


# ----------------------------------------------------------------- the question
def asked(line, targets=(), task="", lang="en", browser=False, **kw):
    """The question for a line the gate asks about."""
    gate = SafetyGate(LocalDecider(), platform="macos", auto_return=True, **kw)
    cmd = parse_line(line)
    v = asyncio.run(gate.assess(cmd, context=task, targets=targets))
    assert v.action == "confirm", v
    return ask.question(cmd, v.reason, lang, about=v.about, browser=browser)


def test_the_question_names_the_step():
    shell = [dict(role="AXTextArea", title="shell")]
    buy = [dict(role="AXButton", title="Buy now")]
    message = [dict(role="AXTextArea", title="Message")]
    assert asked("press cmd+w", browser=True).text == "Should I close this tab?"
    assert asked("press cmd+w").text == "Should I close this?"
    assert asked("press cmd+q").text == "Should I quit this app?"
    assert asked("press return", shell).text == "Should I press Enter and run this command?"
    assert asked("press return", message).text == "Should I send this?"
    assert asked("click 10 20", buy).text == "Should I click “Buy now”?"
    login = asked("click 10 20", [dict(role="AXButton", title="Login")])
    assert login.text == "Should I click “Login”?" and ask.answer("login karo", login.verbs) == "yes"
    q = asked("press return", message, lang="hi")
    assert (q.lang, q.text, q.say) == ("hi", "Kya main ise bhej doon?", "क्या मैं इसे भेज दूँ?")


def test_every_question_reads_well_in_both_languages():
    for kind, (en, latin, hindi, _) in ask._QUESTIONS.items():
        assert en.startswith("Should I ") and "?" in en, kind
        assert latin.startswith("Kya main ") and "?" in latin and latin.isascii() or "“" in latin, kind
        assert hindi.startswith("क्या मैं "), kind
        assert en.count("{label}") == latin.count("{label}") == hindi.count("{label}"), kind


def test_a_name_from_the_screen_is_short_and_never_becomes_an_answer():
    long = [dict(role="AXButton", title="Delete " + "everything " * 20)]
    q = asked("click 10 20", long)
    assert len(q.text) < 80 and "\n" not in q.text
    # A button called "no" or "open youtube" adds no words to what counts as yes.
    assert ask.answer("open youtube", asked("click 1 2", [dict(role="AXButton", title="Pay open youtube")]).verbs) == ""


@pytest.mark.parametrize(
    "text,lang",
    [
        ("close the current tab", "en"),
        ("send hi to mom", "en"),
        ("type hello in the search bar", "en"),
        ("youtube kholo", "hi"),
        ("university of people search karo", "hi"),
        ("टैब बंद करो", "hi"),
    ],
)
def test_the_question_follows_the_language_of_the_request(text, lang):
    assert ask.language(text) == lang


# ------------------------------------------------------ a close the user asked for
JOB = "Okay. Okay, close the the current tab and open a new tab and type University of People."


CODES = (
    "Teeno branch pages naye tab me kholo, har ek ka code padho aur save karo. Fir teeno branch wale tab band kar do"
)


@pytest.mark.parametrize(
    "task,want",
    [
        (JOB, 1),
        ("yeh tab band karo", 1),
        ("current tab ko band kar do aur naya kholo", 1),
        ("यह टैब बंद करो", 1),
        ("close this window", 1),
        ("teeno alag alag tab me kholo, fir board wala tab band kar do", 1),
        ("form save kar do tab band karo", 1),
        (CODES, 3),
        ("dono tab band kar do", 2),
        ("in do tab ko band karo", 2),
        ("तीनों टैब बंद करो", 3),
        ("close both tabs", 2),
        ("close the last 3 tabs", 3),
        ("close all four report tabs", 4),
        ("open three tabs and close the tab", 0),
        ("open a new tab", 0),
        ("close all tabs", 0),
        ("saare tab band karo", 0),
        ("close the other tab", 0),
        ("close the other two tabs", 0),
        ("teeno tab band mat karna", 0),
        ("don't close the tab", 0),
        ("close the tab if it is YouTube", 0),
        ("search how to close a tab", 0),
        ("close this and open a tab", 0),
        ("close the app", 0),
        ("close three apps", 0),
    ],
)
def test_how_many_closes_a_request_asks_for(task, want):
    assert ask.closes_asked(task) == want


class CountingSTT:
    """Returns the next text for each recording."""

    name = "fake:answers"

    def __init__(self, *texts):
        self.texts, self.langs = list(texts), []

    def made(self, spec, cfg):
        self.langs.append(cfg.stt_language)
        return self

    async def transcribe(self, pcm, rate):
        return self.texts.pop(0)


@asynccontextmanager
async def drive(monkeypatch, script, front="Google Chrome", **create):
    class Planner(FakeProvider):
        async def stream(self, *a, **kw):
            yield script

    monkeypatch.setattr("mino.server.session.get_provider", lambda *_: Planner())
    monkeypatch.setenv("OPENROUTER_API_KEY", "test-key")  # a stand-in planner; only checked to be set
    create.setdefault("auto_return", True)
    async with client("drive", drive_consent=True, platform="macos", **create) as (ws, s):
        s.cfg.decider, s.cfg.provider = "local", "openrouter:test/planner"
        await send(ws, "client.state", frontmost_app=front)
        await asyncio.sleep(0.05)
        yield ws, s


async def record(ws, pcm, **end):
    """One recording, the way the app sends it: 20 ms pieces, then the end."""
    for n, i in enumerate(range(0, len(pcm), 960)):
        await ws.send(HEADER.pack(2, 0, n + 1) + pcm[i : i + 960])
    await send(ws, "input.audio.end", **end)


async def run(ws, on_ask, reply=True):
    """Follow a task to its end: the lines that ran, the questions, what was
    heard. `on_ask(data, n)` answers the n-th question; with `reply` a heard
    yes or no goes back as confirm.reply, as the app does."""
    ran, asks, heard = [], [], []
    async with asyncio.timeout(5):
        while True:
            event = json.loads(await ws.recv())
            kind, data = event["type"], event["data"]
            if kind == "computer.commands":
                for c in data["cmds"]:
                    if c["line"].startswith("done"):
                        return ran, asks, heard
                    ran.append(c["line"])
                    await ack(ws, c)
            elif kind == "confirm.request":
                asks.append(data)
                await on_ask(data, len(asks))
            elif kind == "confirm.heard":
                heard.append((data["text"], data["answer"]))
                if data["answer"] == "unclear":
                    await on_ask(asks[-1], len(asks) + len(heard))
                elif reply:
                    await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=data["answer"] == "yes")
            elif kind == "task.updated" and data.get("state") in ("done", "failed", "stopped", "cancelled"):
                return ran, asks, heard


ALOUD = dict(capabilities=["ask.question"])
SWITCH = 'press cmd+w\npress cmd+t\ntype "University of People"\npress return\ndone "searched"\n'
SAY = 'type "kal milte hain"\npress return\ndone "sent"\n'
MESSAGE = "Rahul ko WhatsApp pe bolo kal milte hain"


async def nobody(data, n):
    raise AssertionError(f"asked: {data}")


def test_the_users_own_request_runs_without_one_question(monkeypatch):
    """The report: Mino stopped at "press cmd+w" and waited for a button, for
    a tab the user had just asked it to close."""

    async def go():
        async with drive(monkeypatch, SWITCH, **ALOUD) as (ws, _):
            await send(ws, "input.text.append", text=JOB)
            return await run(ws, nobody)

    ran, asks, _ = asyncio.run(go())
    assert ran == ["press cmd+w", "press cmd+t", 'type "University of People"', "press return"] and not asks


def test_as_many_tabs_close_as_the_user_counted(monkeypatch):
    """The report: "teeno tab band kar do" closed one tab, then stopped to ask
    about the second."""

    async def go(times):
        async def no(data, n):
            await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=False)

        async with drive(monkeypatch, "press cmd+w\n" * times + 'done "ok"\n', **ALOUD) as (ws, _):
            await send(ws, "input.text.append", text=CODES)
            return await run(ws, no)

    ran, asks, _ = asyncio.run(go(3))
    assert ran == ["press cmd+w"] * 3 and not asks
    ran, asks, _ = asyncio.run(go(4))  # one more than they said
    assert ran == ["press cmd+w"] * 3 and len(asks) == 1


@pytest.mark.parametrize(
    "script,text,front,create",
    [
        ("press cmd+w\npress cmd+w\n", JOB, "Google Chrome", {}),  # only the first
        ("press cmd+q\n", JOB, "Google Chrome", {}),  # quitting is more than a tab
        ("press cmd+shift+w\n", JOB, "Google Chrome", {}),  # the whole window
        ("press cmd+w\n", JOB, "TextEdit", {}),  # nothing reopens a document
        ("press cmd+w\n", "find the University of People page", "Google Chrome", {}),
        ("press cmd+w\n", JOB, "Google Chrome", {"auto_return": False}),
    ],
)
def test_any_other_close_asks(monkeypatch, script, text, front, create):
    async def go():
        async def no(data, n):
            await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=False)

        async with drive(monkeypatch, script, front, **ALOUD, **create) as (ws, _):
            await send(ws, "input.text.append", text=text)
            return await run(ws, no)

    ran, asks, _ = asyncio.run(go())
    assert len(asks) == 1 and len(ran) == script.count("\n") - 1


def test_only_the_users_own_words_count(monkeypatch):
    """A task Live or an MCP client started carries someone else's words."""

    async def go(user):
        async with drive(monkeypatch, SWITCH, **ALOUD) as (_, s):
            task = s.tasks.add(JOB, activate=True)
            s.current = task.id
            if user:
                s.user_tasks.add(task.id)
            return WireGate(s, LocalDecider()).user_closes()

    assert asyncio.run(go(True)) and not asyncio.run(go(False))


def test_a_spoken_yes_presses_enter(monkeypatch):
    stt = CountingSTT("haan, bhej do")
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        async def say(data, n):
            await record(ws, voiced(300) + quiet(500), confirm_id=data["confirm_id"])

        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, s):
            s.cfg.stt_language = "en"
            await send(ws, "input.text.append", text=MESSAGE)
            result = await run(ws, say)
            return result, s.asking, len(s.user_tasks)

    (ran, asks, heard), asking, tasks = asyncio.run(go())
    assert ran == ['type "kal milte hain"', "press return"] and heard == [("haan, bhej do", "yes")]
    assert asks[0]["question"]["text"] == "Kya main ise bhej doon?" and "press return" in asks[0]["summary"]
    assert asking is None and tasks == 1  # the answer did not become a task
    assert stt.langs == ["hi"]  # asked in Hindi, so heard as Hindi


def test_no_and_an_unclear_answer_press_nothing(monkeypatch):
    stt = CountingSTT("kya bola", "nahi rehne do")
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        async def say(data, n):
            await record(ws, voiced(400), confirm_id=data["confirm_id"])

        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, _):
            await send(ws, "input.text.append", text=MESSAGE)
            return await run(ws, say)

    ran, asks, heard = asyncio.run(go())
    assert ran == ['type "kal milte hain"'] and len(asks) == 1
    assert [a for _, a in heard] == ["unclear", "no"]


def test_silence_is_never_an_answer_and_never_sent_to_speech(monkeypatch):
    stt = CountingSTT()  # would fail when asked for a text
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        async def say(data, n):
            if n == 1:
                await record(ws, quiet(600), confirm_id=data["confirm_id"])
            else:
                await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=False)

        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, _):
            await send(ws, "input.text.append", text=MESSAGE)
            return await run(ws, say)

    ran, _, heard = asyncio.run(go())
    assert heard == [("", "unclear")] and "press return" not in ran and not stt.langs


def test_a_late_answer_starts_nothing(monkeypatch):
    """The question was answered with the button while the recording was on its
    way: "open youtube" in it is not a new request."""
    stt = CountingSTT("open youtube")
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, s):
            await record(ws, voiced(400), confirm_id="gone")
            await asyncio.sleep(0.2)
            return len(s.user_tasks), stt.texts

    tasks, left = asyncio.run(go())
    assert tasks == 0 and left == []


def test_stop_said_to_a_question_stops_the_task(monkeypatch):
    stt = CountingSTT("stop")
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        async def say(data, n):
            await record(ws, voiced(400), confirm_id=data["confirm_id"])

        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, s):
            await send(ws, "input.text.append", text=MESSAGE)
            return (await run(ws, say, reply=False)), s.asking

    (ran, _, heard), asking = asyncio.run(go())
    assert heard == [("stop", "no")] and "press return" not in ran and asking is None


def test_the_apps_own_transcript_and_typed_text_answer_too(monkeypatch):
    async def go(text, **fields):
        async def say(data, n):
            if fields.get("spoken"):
                fields["confirm_id"] = data["confirm_id"]
            await send(ws, "input.text.append", text=text, **fields)

        async with drive(monkeypatch, SAY, "WhatsApp", **ALOUD) as (ws, s):
            await send(ws, "input.text.append", text=MESSAGE)
            return (await run(ws, say)), len(s.user_tasks)

    for text, fields in (("haan", {"spoken": True}), ("haan kar do", {})):
        (ran, _, heard), tasks = asyncio.run(go(text, **fields))
        assert "press return" in ran and heard == [(text, "yes")] and tasks == 1


def test_a_client_that_cannot_ask_gets_the_plain_confirmation(monkeypatch):
    async def go():
        async def no(data, n):
            await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=False)

        async with drive(monkeypatch, SAY, "WhatsApp") as (ws, _):
            await send(ws, "input.text.append", text=MESSAGE)
            return await run(ws, no)

    _, asks, _ = asyncio.run(go())
    assert len(asks) == 1 and "question" not in asks[0]


def test_the_language_can_be_fixed(monkeypatch):
    async def go(language, text):
        async def no(data, n):
            await send(ws, "confirm.reply", confirm_id=data["confirm_id"], approved=False)

        async with drive(monkeypatch, SAY, "WhatsApp", ask_language=language, **ALOUD) as (ws, _):
            await send(ws, "input.text.append", text=text)
            return (await run(ws, no))[1][0]["question"]["lang"]

    assert asyncio.run(go("hi", "tell Rahul on WhatsApp see you tomorrow")) == "hi"
    assert asyncio.run(go("en", MESSAGE)) == "en"
    assert asyncio.run(go("auto", "tell Rahul on WhatsApp see you tomorrow")) == "en"


@pytest.mark.parametrize("fields", [{"confirm_id": 4}, {"confirm_id": ""}, {"confirm_id": "x" * 200}])
def test_a_bad_confirm_id_is_refused(fields):
    from mino.server.session import Session

    with pytest.raises(ValueError):
        Session.answer_for(fields)
    assert Session.answer_for({}) is None


# ------------------------------------------------------------------------ Live
async def event(s, kind, **data):
    await s.receive(json.dumps(dict(type=kind, data=data)))


def test_an_answer_during_live_goes_to_the_question_and_not_to_the_live_model(monkeypatch):
    """The report: with Live on, Mino's card could only be clicked."""
    from test_live import local_session, tone

    stt = CountingSTT("enter karo")
    monkeypatch.setattr("mino.server.session.make_stt", stt.made)

    async def go():
        s, _ = local_session()
        s.local = False
        sent, live = [], []

        async def emit(kind, **data):
            sent.append((kind, data))

        s.emit = emit
        await s.live_start()
        s.live.feed_audio = live.append
        try:
            question = ask.question(parse_line("press return"), "the focused element is unknown", "hi")
            s.asking = ("k1", question)
            talk = HEADER.pack(2, 0, 1) + tone(0.4)
            s.media(talk)
            assert len(live) == 1 and not s.audio  # talk for Live, as always
            for bad in ({}, {"confirm_id": ""}, {"confirm_id": 4}):
                with pytest.raises(ValueError, match="confirm_id"):
                    await event(s, "input.audio.start", **bad)
            s.media(talk)
            assert len(live) == 2
            await event(s, "input.audio.start", confirm_id="k1")
            s.media(talk)
            assert len(live) == 2 and s.audio
            await event(s, "input.audio.end", confirm_id="k1")
            s.media(talk)
            assert len(live) == 3  # Live listens again at once
            await s.transcription
            return [d for k, d in sent if k == "confirm.heard"], len(s.user_tasks)
        finally:
            await s.close()

    heard, tasks = asyncio.run(go())
    assert [(h["confirm_id"], h["answer"]) for h in heard] == [("k1", "yes")] and tasks == 0
