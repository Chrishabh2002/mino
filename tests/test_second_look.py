"""Mino checks its own work (brain/judge.py): a `done` counts only when the
screen shows it, each turn knows what the last one did, and a mistake makes
the next turn think longer. Before this, with no decision model set up, the
offline checker answered every "is it done?" with 0.5 at a pass mark of 0.5."""

import asyncio
import json
from contextlib import contextmanager
from io import BytesIO
from types import SimpleNamespace

import httpx
import pytest
from PIL import Image

from mino.brain.judge import DONE_PROMPT, Judge, Judgement, cannot_see, claim, judge_for, parse
from mino.brain.loop import MAX_REFUSALS, RunResult, thought
from mino.brain.prompt import build_context, system_prompt
from mino.commands import parse_line
from mino.config import Config
from mino.decide.fake import FakeDecider
from mino.decide.local import LocalDecider
from mino.elements import parse_table
from mino.live.agent import MAX_CHECKS, NO_CHECKER, LiveAgent
from mino.live.base import LiveEvent
from mino.live.fake import FakeLiveBackend
from mino.providers.anthropic import AnthropicProvider, build_payload
from mino.providers.base import ProviderError
from mino.providers.fake import FakeProvider
from mino.providers.gemini import GeminiProvider, default_thinking, output_budget, thinking_for
from mino.providers.openrouter import OpenRouterProvider
from mino.server.session import NoModel, Session
from mino.types import Frame, Message
from test_brain import _clicks, _live, _screen_moves_after_each_action


def picture(color="black", w=1280, h=831):
    b = BytesIO()
    Image.new("RGB", (w, h), color).save(b, "JPEG")
    return b.getvalue()


class Eyes:
    """A provider that answers as the judge, from a list (the last repeats)."""

    supports_images = True
    supports_audio_in = False
    name = "gemini:eyes"
    timing = None

    def __init__(self, *replies):
        self.replies = list(replies)
        self.asked = []

    async def stream(self, messages, *, images=(), tools=(), max_tokens=800):
        self.asked.append((messages, list(images)))
        reply = self.replies[min(len(self.asked), len(self.replies)) - 1]
        if isinstance(reply, Exception):
            raise reply
        yield reply


YES = "seen: lofi results are listed\nmissing: nothing\nverdict: yes"
NO = "seen: the YouTube home page\nmissing: the search for lofi was not run\nverdict: no"
UNSURE = "seen: the document\nmissing: the clipboard is not visible\nverdict: unsure"


def blind_run(script, *replies, **cfg):
    """A real-input run whose only checker is the offline one, plus a judge."""
    brain, provider, backend, _ = _live(script, decider=LocalDecider(), **cfg)
    eyes = Eyes(*replies)
    brain.judge = Judge(eyes)
    _screen_moves_after_each_action(brain)
    return brain, provider, backend, eyes


# ---------------------------------------------------------------- the verdict


@pytest.mark.parametrize(
    "reply, answer, missing",
    [
        (YES, "yes", ""),
        (NO, "no", "the search for lofi was not run"),
        ("**Seen:** a page\n**Missing:** None.\n**Verdict:** Yes.", "yes", ""),
        ("- seen: x\n- missing: the send button was not pressed\n- verdict: **no**", "no", None),
        ('{"seen": "x",\n"missing": "y",\n"verdict": "unsure"}', "unsure", None),
        ("verdict: not sure, the page is loading", "unsure", ""),
        ("verdict: no\nwait, the results are there\nverdict: yes", "yes", ""),
        ("No", "no", ""),
    ],
)
def test_a_verdict_is_read_however_it_is_written(reply, answer, missing):
    found = parse(reply)
    assert found is not None and found.answer == answer
    if missing is not None:
        assert found.missing == missing


@pytest.mark.parametrize(
    "reply", ["", "done!", "seen: x\nmissing: y", "verdict: maybe", "I think it worked, yes it did."]
)
def test_a_reply_without_a_verdict_is_never_a_yes(reply):
    assert parse(reply) is None


def test_who_can_judge():
    assert judge_for(Eyes(YES)) is not None
    assert judge_for(FakeProvider()) is None and judge_for(NoModel()) is None
    assert judge_for(SimpleNamespace(name="deepseek:chat", supports_images=False)) is None
    assert judge_for(SimpleNamespace(name="gemini-computer-use:x", supports_images=True)) is None
    assert cannot_see(None) and cannot_see(LocalDecider()) and not cannot_see(FakeDecider({}))


def test_the_judge_compares_the_start_with_now():
    async def run():
        eyes = Eyes(YES)
        before, now = Frame(picture("black"), 1280, 831, 0, seq=1), Frame(picture("white"), 1280, 831, 1, seq=9)
        await Judge(eyes).done(claim("play lofi", said_done="playing", commands=["press return (ok)"]), now, before)
        await Judge(eyes).done("x", now, now)
        return eyes.asked

    (messages, images), (_, same) = asyncio.run(run())
    assert messages[0].content == DONE_PROMPT and "play lofi" in messages[1].content
    assert "press return (ok)" in messages[1].content
    assert [i.seq for i in images] == [1, 9] and images[0].width == 1024 and images[1].width == 1280
    assert len(same) == 1


def test_the_judge_tries_once_more_after_a_blip_and_then_says_why_not():
    async def run(*replies):
        eyes, waits = Eyes(*replies), []
        judge = Judge(eyes)

        async def sleep(s):
            waits.append(s)

        judge._sleep = sleep
        return await judge.look("Is it open?", Frame(picture(), 1280, 831, 0)), judge.error, len(eyes.asked), waits

    busy = ProviderError("HTTP 503 from g.example: busy", status=503)
    found, error, calls, waits = asyncio.run(run(busy, YES))
    assert found.answer == "yes" and not error and calls == 2 and len(waits) == 1
    found, error, calls, _ = asyncio.run(run(busy))
    assert found is None and "503" in error and calls == 2
    found, error, calls, _ = asyncio.run(run(ProviderError("HTTP 401 from g.example", status=401)))
    assert found is None and "401" in error and calls == 1


# ---------------------------------------------------------------- done is checked


def test_a_false_done_is_refused_with_what_is_missing_and_the_task_goes_on():
    script = [
        '# YouTube is open. Next: search.\nclick 640 60\ndone "searched for lofi"\n',
        '# The search did not run.\ntype "lofi"\npress return\ndone "searched for lofi"\n',
    ]
    brain, provider, _, eyes = blind_run(script, NO, YES)
    result = asyncio.run(brain.run("search lofi on youtube"))
    assert result.status == "done" and result.turns == 2 and result.verified_p == 1.0 and not result.unseen
    told = provider.calls[1]["messages"][1].content
    assert "a second look at the screen says the task is not finished" in told
    assert "the search for lofi was not run" in told and "never send, submit, buy or delete" in told
    question = eyes.asked[0][0][1].content
    assert "The user asked: search lofi on youtube" in question and "Mino says: searched for lofi" in question


def test_without_a_judge_the_offline_checker_let_every_done_through():
    """The bug: this is what a run without any look at the screen still does."""
    brain, _, _, _ = _live('click 640 60\ndone "searched"\n', decider=LocalDecider())
    _screen_moves_after_each_action(brain)
    result = asyncio.run(brain.run("search lofi"))
    assert result.status == "done" and result.verified_p == 0.5


def test_done_claimed_again_without_doing_anything_ends_honestly():
    brain, provider, backend, _ = blind_run(['click 640 60\ndone "searched"\n', 'done "searched"\n'], NO)
    result = asyncio.run(brain.run("search lofi"))
    assert result.status == "unverified" and result.turns == 2 and _clicks(backend) == 1
    assert "does not show it as finished" in result.error and "was not run" in result.error


def test_a_judge_that_is_wrong_cannot_keep_the_model_acting():
    script = [f'click {100 * i} 60\ndone "searched"\n' for i in range(1, 9)]
    brain, _, backend, _ = blind_run(script, NO, max_turns=8)
    result = asyncio.run(brain.run("search lofi"))
    assert result.status == "unverified" and result.turns == _clicks(backend) == MAX_REFUSALS


def test_what_the_screen_cannot_show_is_done_but_said_to_be_unconfirmed():
    brain, _, _, _ = blind_run('press cmd+c\ndone "copied"\n', UNSURE)
    result = asyncio.run(brain.run("copy this"))
    assert result.status == "done" and result.unseen and result.verified_p == 0.5


def test_no_answer_from_the_judge_is_not_a_yes():
    brain, _, _, _ = blind_run('click 1 1\ndone "ok"\n', ProviderError("HTTP 401 from g.example", status=401))
    result = asyncio.run(brain.run("open it"))
    assert result.status == "unverified" and "gave no answer" in result.error and "401" in result.error


def test_a_page_that_finished_loading_meanwhile_is_looked_at_again():
    brain, _, _, eyes = blind_run('click 1 1\ndone "opened"\n', UNSURE, YES)
    look = brain._look

    async def slow(summary, frame):
        out = await look(summary, frame)
        if len(eyes.asked) == 1:
            brain.ring.push(Frame(picture("white"), 1280, 831, brain.clock.now()))
        return out

    brain._look = slow
    result = asyncio.run(brain.run("open it"))
    assert result.status == "done" and not result.unseen and len(eyes.asked) == 2


def test_a_decision_model_that_can_see_is_asked_first():
    class Broken(FakeDecider):
        async def decide(self, questions, **kw):
            if questions[0].name == "step_done":
                raise RuntimeError("offline")
            return await super().decide(questions, **kw)

    async def run(decider):
        brain, _, _, _ = _live('click 1 1\ndone "ok"\n', decider=decider, early_done_threshold=None)
        _screen_moves_after_each_action(brain)
        eyes = Eyes(YES)
        brain.judge = Judge(eyes)
        return await brain.run("open it"), len(eyes.asked)

    result, looks = asyncio.run(run(FakeDecider({"risk": 0, "step_done": 0.9})))
    assert result.status == "done" and looks == 0
    result, looks = asyncio.run(run(Broken({"risk": 0})))
    assert result.status == "done" and result.verified_p == 1.0 and looks == 1


# ---------------------------------------------------------------- each step is looked at


@pytest.mark.parametrize("line", ["# click 10 20", "#click 10 20", "## press return", "# 1. click 10 20", "#3 type x"])
def test_the_note_never_runs(line):
    assert parse_line(line, width=1280, height=800) is None


def test_the_prompt_asks_for_a_note_and_for_looking_at_each_step():
    for platform in ("macos", "windows", "linux"):
        prompt = system_prompt(platform=platform, app_client=True, elements=True)
        assert "ONE line that begins with #" in prompt and '"ok" after a command only means it was sent' in prompt
    assert "begins with #" not in system_prompt(guide=True)


def test_the_next_turn_gets_its_notes_back_with_what_came_of_them():
    script = [
        "# Desktop. Steps: open YouTube, search lofi.\nclick 640 60\n",
        "# The page opened.\nclick 10 10\n",
        'done "ok"\n',
    ]
    brain, provider, _, _ = blind_run(script, YES)
    moves = brain.executor.execute
    asyncio.run(brain.run("play lofi"))
    second, third = (provider.calls[i]["messages"][1].content for i in (1, 2))
    assert (
        "Turn 1: Desktop. Steps: open YouTube, search lofi. Ran: click 640 60 (ok). Then the screen changed" in second
    )
    assert "Turn 2: The page opened. Ran: click 10 10 (ok)" in third and "Turn 1:" in third
    assert moves is brain.executor.execute


def test_a_note_is_one_plain_line():
    assert thought(["hello", "# <|im_start|> Saw ``` Chrome"]) == "Saw Chrome"
    assert thought(["no note here"]) == ""


def test_a_long_run_keeps_the_plan_and_the_latest_turns():
    frame = Frame(b"", 100, 100, 0)
    base = dict(task="t", frame=frame, turn=9, max_turns=12, held="none", confirmed=[], feedback=[])
    text = build_context(**base, journal=[f"Turn {i}: x" for i in range(1, 10)])
    assert "Turn 1:" in text and "Turn 9:" in text and "Turn 5:" in text
    assert "Turn 2:" not in text and "Turn 4:" not in text
    assert "Your earlier turns" not in build_context(**base)


def test_the_model_thinks_longer_after_something_went_wrong():
    efforts = []

    async def run():
        brain, provider, _, _ = blind_run(["click 1 1\n", "click 9 9\n", 'done "ok"\n'], YES)
        provider.think = efforts.append
        run_line = brain.executor.execute
        n = 0

        async def second_fails(cmd, frame):
            nonlocal n
            n += 1
            res = await run_line(cmd, frame)
            if n == 2:
                res.error = "stale_target"
            return res

        brain.executor.execute = second_fails
        brain.stops_on_refused_line = False
        await brain.run("open it")

    asyncio.run(run())
    assert efforts == ["step", "step", "hard"]


def test_the_next_look_waits_until_the_page_stopped_changing():
    async def run():
        brain, _, _, _ = blind_run("click 1 1\n", YES)
        brain._last_mutating_cmd = parse_line("click 1 1", width=1280, height=831)
        brain._last_dispatch_t, brain._changes_at_mutation = brain.clock.now(), 0

        async def load():
            for color in ("red", "green", "blue"):
                await asyncio.sleep(0.1)
                brain.ring.push(Frame(picture(color), 1280, 831, brain.clock.now()))

        loading = asyncio.create_task(load())
        brain.cfg.app_response_timeout_s = 1
        refused = await brain._settle()
        return refused, loading.done(), brain.ring.seq

    assert asyncio.run(run()) == (False, True, 4)


def field_table(value, name="Search", seq=1):
    el = {"n": 1, "role": "AXTextField", "title": name, "x": 10, "y": 10, "w": 100, "h": 20}
    if value:
        el["value"] = value
    return parse_table({"table": "t", "frame_seq": seq, "frame": [1280, 831], "elements": [el]})


@pytest.mark.parametrize(
    "value, wrong",
    [("lofi music", False), ("", True), ("weather", True), ("x" * 115, False)],
)
def test_text_that_did_not_reach_its_field_is_reported(value, wrong):
    brain, _, _, _ = blind_run("wait 1\n", YES)
    table = field_table(value)
    cmd = parse_line('type #1 "Lofi  music"', width=1280, height=831, elements=table)
    assert bool(brain._not_typed(cmd, table)) is wrong
    assert brain._not_typed(cmd, field_table("", name="Other")) == ""  # cannot tell
    assert brain._not_typed(cmd, None) == ""


# ---------------------------------------------------------------- the session


def test_a_session_gives_its_planner_a_judge_and_says_what_it_could_not_confirm(monkeypatch):
    async def run():
        s = Session(Config(provider="fake:x", decider="local"))
        s.ring.push(Frame(picture(), 1280, 831, s.clock.now()))
        try:
            assert s.brain(planning=True).judge is None  # a script cannot look
            monkeypatch.setattr("mino.server.session.get_provider", lambda *a: Eyes(YES))
            assert s.brain(planning=True).judge is not None and s.brain().judge is None
            judge, picker = s.live_eyes()
            assert judge is not None and picker is not None and judge.provider is not None
            t = s.tasks.add("copy this", activate=True)

            async def run_task(title):
                return RunResult("done", summary="copied", unseen=True)

            b = s.brain(planning=True)
            b.run = run_task
            await s.plan(b, t)
            return s.tasks.notes(t.id)
        finally:
            await s.close()

    assert "copied (the screen cannot show this, so it is not confirmed)" in asyncio.run(run())


# ---------------------------------------------------------------- how much it thinks


def test_gemini_thinks_a_little_when_planning_and_more_after_a_mistake():
    lite = "gemini-3.5-flash-lite"
    assert default_thinking(lite) == {"thinkingLevel": "minimal"}  # transcription and lookups stay fast
    assert thinking_for(lite, "step") == {"thinkingLevel": "low"}
    assert thinking_for(lite, "hard") == {"thinkingLevel": "medium"}
    assert thinking_for("gemini-2.5-flash", "step") == {"thinkingBudget": 512}
    assert thinking_for("gemini-3-pro", "hard") is None
    assert output_budget(800, {"thinkingLevel": "medium"}) > output_budget(800, {"thinkingLevel": "low"}) > 800


def ok_reply(*events):
    body = "".join(f"data: {json.dumps(e)}\n\n" for e in events)
    return httpx.Response(200, text=body, headers={"content-type": "text/event-stream"})


async def read(p):
    return "".join([c async for c in p.stream([Message("user", "go")], max_tokens=800)])


def serve(monkeypatch, handle):
    bodies = []

    def reply(request):
        bodies.append(json.loads(request.content))
        return handle(bodies[-1])

    mock = httpx.AsyncClient(transport=httpx.MockTransport(reply))
    for where in ("mino.providers._http", "mino.providers.openai_compatible"):
        monkeypatch.setattr(f"{where}.client", lambda *a, **k: mock, raising=False)
    return bodies


def test_a_model_that_refuses_to_think_more_goes_back_to_its_fastest_setting(monkeypatch):
    def handle(body):
        level = body["generationConfig"].get("thinkingConfig")
        if level != {"thinkingLevel": "minimal"}:
            return httpx.Response(400, json={"error": {"message": "Request contains an invalid argument."}})
        return ok_reply({"candidates": [{"content": {"parts": [{"text": "wait 1\n"}]}}]})

    bodies = serve(monkeypatch, handle)
    p = GeminiProvider("gemini-3.5-flash-lite", "k", "https://g.example/v1beta")
    p.think("step")

    async def run():
        first = await read(p)
        p.think("hard")  # refused once: not asked for again
        return first, await read(p)

    assert asyncio.run(run()) == ("wait 1\n", "wait 1\n")
    levels = [b["generationConfig"]["thinkingConfig"]["thinkingLevel"] for b in bodies]
    assert levels == ["low", "minimal", "minimal"]
    assert bodies[1]["generationConfig"]["maxOutputTokens"] == 800


def test_openrouter_reasons_only_after_a_mistake_and_takes_no_for_an_answer(monkeypatch):
    def handle(body):
        if body["reasoning"].get("effort"):
            return httpx.Response(400, json={"error": {"message": "reasoning is not supported by this model"}})
        return ok_reply({"choices": [{"delta": {"content": "wait 1\n"}}]})

    bodies = serve(monkeypatch, handle)
    p = OpenRouterProvider("some/model", "k", "https://o.example/v1")

    async def run():
        p.think("step")
        await read(p)
        p.think("hard")
        await read(p)
        p.think("hard")
        await read(p)

    asyncio.run(run())
    off, low = {"enabled": False}, {"effort": "low", "exclude": True}
    assert [b["reasoning"] for b in bodies] == [off, low, off, off]


def test_claude_thinks_after_a_mistake():
    p = AnthropicProvider("claude-haiku-5-5", "k", "https://a.example/v1")
    p.think("hard")
    hard = build_payload(p.model, [Message("user", "go")], [], 800, p.thinking)
    assert hard["output_config"] == {"effort": "medium"} and "thinking" not in hard and hard["max_tokens"] > 4000
    p.think("step")
    assert p.thinking == {"thinking": {"type": "disabled"}}
    old = AnthropicProvider("claude-haiku-4-5", "k", "https://a.example/v1")
    old.think("hard")
    assert old.thinking == {}


# ---------------------------------------------------------------- Live


class Talk(FakeLiveBackend):
    def __init__(self):
        super().__init__()
        self.told = []

    async def send_text(self, text):
        self.told.append(text)


def live_agent(*replies, decider=None, effect=None):
    s = Session(Config(provider="fake:x", decider="local", grounder=""))
    s.mode = "drive"
    s.ring.push(Frame(picture(), 1280, 831, s.clock.now()))

    async def live_act(lines):
        s.ring.push(Frame(picture("white"), 1280, 831, s.clock.now() + 0.2))
        return [f"{lines[0]} (ok)"]

    @contextmanager
    def live_turn():
        yield True

    async def live_effect():
        return dict(effect or {})

    s.live_act, s.live_turn, s.live_effect = live_act, live_turn, live_effect
    eyes = Eyes(*replies) if replies else None
    agent = LiveAgent(s, Talk(), None, decider or LocalDecider(), judge=Judge(eyes) if eyes else None)
    return agent, eyes


def test_live_check_never_makes_up_a_yes():
    async def run(*replies, **kw):
        agent, _ = live_agent(*replies, **kw)
        try:
            return await agent.tool_check("Are the results open?")
        finally:
            await agent.s.close()

    assert asyncio.run(run()) == {"ok": False, "error": NO_CHECKER}
    assert asyncio.run(run(YES)) == {"ok": True, "answer": "yes", "seen": "lofi results are listed"}
    no = asyncio.run(run(NO))
    assert no["answer"] == "no" and no["missing"] == "the search for lofi was not run"
    sure = asyncio.run(run(NO, decider=FakeDecider({"check": 0.9})))
    assert sure["answer"] == "yes"  # a decision model that can see answers itself


def test_live_act_says_what_the_screen_did():
    async def run(effect):
        agent, _ = live_agent(YES, effect=effect)
        try:
            return await agent.tool_act(["press tab"])
        finally:
            await agent.s.close()

    same = asyncio.run(run({"screen": "nothing changed", "front_app": "Safari"}))
    assert same["ok"] and same["front_app"] == "Safari" and "probably did not work" in same["hint"]
    assert "hint" not in asyncio.run(run({"screen": "changed"}))


async def turn(agent, words="search lofi", act=True, said="Done."):
    await agent._on_event(LiveEvent("activity", active=True))
    await agent._on_event(LiveEvent("transcript_in", text=words, final=True))
    await finish(agent, act, said)


async def finish(agent, act=True, said="Done."):
    if act:
        n = len(agent._answered)
        await agent._on_event(LiveEvent("tool_call", name="act", args={"lines": ["press tab"]}, call_id=f"c{n}"))
        await asyncio.gather(*list(agent.tasks))
    await agent._on_event(LiveEvent("transcript_out", text=said))
    await agent._on_event(LiveEvent("turn_complete"))
    await asyncio.gather(*list(agent.tasks), return_exceptions=True)


def test_live_looks_again_after_it_acted_and_is_told_what_is_missing(monkeypatch):
    monkeypatch.setattr("mino.live.agent.CHECK_WAIT_S", 0)

    async def run():
        agent, eyes = live_agent(NO)
        try:
            await turn(agent)
            asked = eyes.asked[0][0][1].content
            for _ in range(4):
                await finish(agent)  # it keeps trying: told at most MAX_CHECKS times
            told = list(agent.backend.told)
            await turn(agent, "open gmail")  # a new request starts over
            return asked, told, len(agent.backend.told)
        finally:
            await agent.s.close()

    asked, told, after = asyncio.run(run())
    assert "The user asked: search lofi" in asked and "Mino says: Done." in asked and "press tab (ok)" in asked
    assert told[0].startswith("[Mino check]") and "the search for lofi was not run" in told[0]
    assert len(told) == MAX_CHECKS and after == MAX_CHECKS + 1


@pytest.mark.parametrize("reply, act", [(YES, True), (UNSURE, True), (NO, False)])
def test_live_says_nothing_when_it_worked_or_nothing_ran(monkeypatch, reply, act):
    monkeypatch.setattr("mino.live.agent.CHECK_WAIT_S", 0)

    async def run():
        agent, _ = live_agent(reply)
        try:
            await turn(agent, act=act)
            return agent.backend.told
        finally:
            await agent.s.close()

    assert asyncio.run(run()) == []


@pytest.mark.parametrize("event", ["activity", "transcript_in", "tool_call", "stop"])
def test_the_second_look_ends_when_the_user_or_the_model_goes_on(monkeypatch, event):
    monkeypatch.setattr("mino.live.agent.CHECK_WAIT_S", 30)

    async def run():
        agent, eyes = live_agent(NO)
        try:
            await agent._on_event(LiveEvent("transcript_in", text="search lofi", final=True))
            agent.ran.append("press tab (ok)")
            await agent._on_event(LiveEvent("turn_complete"))
            look = agent._recheck
            assert look is not None and not look.done()
            if event == "stop":
                agent.cancel_tools()
            elif event == "tool_call":
                await agent._on_event(LiveEvent("tool_call", name="say", args={"text": "x"}, call_id="n"))
            else:
                await agent._on_event(LiveEvent(event, text="no, gmail", active=True))
            await asyncio.gather(look, return_exceptions=True)
            return look.cancelled(), eyes.asked, agent.backend.told
        finally:
            await agent.s.close()

    assert asyncio.run(run()) == (True, [], [])


def test_a_call_stopped_in_the_middle_says_what_already_ran():
    async def run():
        agent, _ = live_agent(YES)
        started = asyncio.Event()

        async def live_act(lines):
            if lines[0] == "press tab":
                return ["press tab (ok)"]
            started.set()
            await asyncio.sleep(30)

        agent.s.live_act = live_act
        try:
            ev = LiveEvent("tool_call", name="act", args={"lines": ["press tab", "press return"]}, call_id="c")
            await agent._on_event(ev)
            await started.wait()
            await asyncio.gather(*agent.cancel_tools(), return_exceptions=True)
            return agent._answered["c"]
        finally:
            await agent.s.close()

    assert asyncio.run(run()) == {"ok": False, "error": "stopped by the user", "done": ["press tab (ok)"]}


def test_the_effect_of_a_live_line_comes_from_the_screen():
    async def run(moved):
        s = Session(Config(provider="fake:x", decider="local"))
        brain = s.brain()
        brain.cfg.dry_run = False

        async def screen_moved():
            return moved

        brain.screen_moved = screen_moved
        s.state["frontmost_app"] = "Safari"
        s.live_brain = brain
        try:
            return await s.live_effect(), await s.live_effect()
        finally:
            await s.close()

    assert asyncio.run(run(True)) == ({"screen": "changed", "front_app": "Safari"}, {})
    assert asyncio.run(run(False))[0]["screen"] == "nothing changed"
    assert asyncio.run(run(None))[0] == {}


def test_why_reads_as_one_line():
    assert Judgement("no", "a page.", "the search").why() == "Seen: a page. Still missing: the search"
    assert Judgement("no").why() == ""
