"""A task that ends early says why, in the task's notes and in brain.log.

Real runs on a Mac stopped with "command failed or denied", or with nothing at
all, and nobody could tell a hand on the mouse from a click that failed. The
reason names what happened, never what the user typed or which key it was.

No TCP, model or OS input: real WebSocket frames against a fake planner.
"""

import asyncio

import pytest

from mino.brain.prompt import ELEMENT_PROMPT
from mino.commands import Command
from mino.server.dispatch import DRIVE_RECOVERIES, RECOVERY_HINTS, recoverable, refusal
from mino.server.session import stop_reason
from mino.clock import ActionTiming
from brain_host import as_brain_host
from test_background_recovery import planner, refuse
from test_focus import drive
from test_server import client, send, until


@pytest.mark.parametrize(
    ("nack", "why"),
    [
        ({"scope": "user-input", "cause": "pointer"}, "you moved the mouse"),
        ({"scope": "user-input", "cause": "click"}, "you clicked"),
        ({"scope": "user-input", "cause": "scroll"}, "you scrolled"),
        ({"scope": "user-input", "cause": "key"}, "you pressed a key"),
        ({"scope": "user-input"}, "you used the mouse or keyboard"),  # an older app does not say
        ({"scope": "user-input", "cause": ["key"]}, "you used the mouse or keyboard"),
        ({"scope": "user-input", "cause": "typed hunter2"}, "you used the mouse or keyboard"),  # never echoed
        ({"scope": "escape", "cause": "key"}, "you pressed Esc or Stop"),
        ({"scope": "permission"}, "a macOS permission was turned off"),
    ],
)
def test_what_the_user_did_is_said_in_plain_words(nack, why):
    assert stop_reason(nack) == why


def test_a_hand_on_the_mouse_is_the_stopped_tasks_reason(capsys):
    async def run():
        async with client() as (ws, s):
            await send(ws, "input.text.append", text="test")
            await until(ws, "computer.commands")
            await send(ws, "computer.input.nack", scope="user-input", cmd_ids=[], cause="pointer")
            ended = await until(ws, "task.updated", state="stopped")
            assert "stopped: you moved the mouse" in ended["notes"]

    asyncio.run(run())
    assert "stopped: you moved the mouse" in capsys.readouterr().err


def test_the_line_that_ended_the_task_is_named_in_the_log(monkeypatch, capsys):
    as_brain_host(monkeypatch, "macos")
    planner(monkeypatch, [["click 10 10"]], [])

    async def run():
        async with client("background", platform="macos") as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            await send(ws, "input.text.append", text="open the first row")
            await refuse(ws, (await until(ws, "computer.commands"))["cmds"][0], "replacement_unverified")
            await until(ws, "task.updated", state="stopped")

    asyncio.run(run())
    assert "click did not run: replacement_unverified" in capsys.readouterr().err


@pytest.mark.parametrize(
    ("cmd", "extra", "said"),
    [
        (
            Command("el_press", {"el": 4}, "press #4"),
            {"error": "no acknowledgement"},
            "press did not run: no acknowledgement",
        ),
        (
            Command("el_type", {"el": 4, "text": "hunter2"}, 'type #4 "hunter2"'),
            {"error": "x" * 400},
            "typing did not run: " + "x" * 180,
        ),
        (
            Command("click", {"x": 1, "y": 1}, "click 1 1"),
            {"denied_why": "risk 1.00 (not confirmed)"},
            "click did not run: risk 1.00 (not confirmed)",
        ),
        (Command("click", {"x": 1, "y": 1}, "click 1 1"), {}, "click did not run: not allowed"),
    ],
)
def test_the_reason_is_the_verb_and_what_went_wrong(cmd, extra, said):
    timing = ActionTiming(turn=1, index=0, command=cmd.raw)
    timing.extra.update(extra)
    assert refusal(cmd, timing) == said


def test_drive_looks_again_after_what_posted_nothing():
    for error in ("open_failed", "open_timeout", "no element table", "covered_element: by a window"):
        assert recoverable(error, "drive") == RECOVERY_HINTS[error.split(":")[0]]
    # Whether it ran is not known, or the user said no: the task ends.
    for error in ("no acknowledgement", "denied: risk 1.00", "interrupted", "target_changed: x"):
        assert recoverable(error, "drive") is None
    assert DRIVE_RECOVERIES <= set(RECOVERY_HINTS)


def test_a_refused_line_is_not_blamed_on_the_user(monkeypatch):
    """Every line the app refused told the model "The user interrupted", so
    it looked around again, or thought that someone had closed the window."""
    as_brain_host(monkeypatch, "macos")
    seen = []
    planner(monkeypatch, [["press cmd+l"], ['open "Safari"']], seen)

    async def run():
        async with client("background", platform="macos") as (ws, s):
            s.cfg.provider = "openrouter:test/planner"
            await send(ws, "input.text.append", text="open Safari and search for kites")
            await refuse(ws, (await until(ws, "computer.commands"))["cmds"][0], "no_target_app")
            await until(ws, "computer.commands")

    asyncio.run(run())
    assert "press cmd+l did not run (no_target_app)" in seen[1][1]
    assert "user interrupted" not in seen[1][1]


def test_a_real_takeover_is_told_once():
    brain, provider = drive(["click 90 170\n", "click 90 170\n", 'done "ok"\n'], {"checked": True})
    prompts = []
    real = provider.stream

    async def stream(messages, **kw):
        prompts.append(messages[-1].content)
        if len(prompts) == 1:
            brain.interrupt("user moved the mouse")
        async for text in real(messages, **kw):
            yield text

    provider.stream = stream
    asyncio.run(brain.run("tick row 1"))
    told = ["The user interrupted" in p for p in prompts]
    assert told[:2] == [False, True] and not any(told[2:])


def test_the_log_says_where_a_turns_time_went():
    brain, provider = drive(['click 90 170\ndone "opened"\n', 'done "opened"\n'], {"checked": True})
    steps = []
    brain.on_step = steps.append
    real = provider.stream

    async def stream(messages, **kw):
        async for text in real(messages, **kw):
            yield text
        t = provider.timing
        t.input_tokens, t.thought_tokens, t.output_tokens = 4753, 12, 40

    provider.stream = stream
    asyncio.run(brain.run("tick row 1"))
    line = next(s for s in steps if "planned in" in s)
    assert line.startswith("turn 1: planned in 0.0 s (ready after ") and "answer began 0.0 s" in line
    assert "KB" in line and line.endswith("tokens 4753 in, 12 thinking, 40 out)")


def test_a_pressed_button_is_not_pressed_again_with_return():
    assert "Never write press return after it for the same button or link" in ELEMENT_PROMPT
