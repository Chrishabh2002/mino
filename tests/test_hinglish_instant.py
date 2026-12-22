"""Hindi and Hinglish instant commands (mino/hinglish.py): the phrase runs like
its English twin, without a model; anything longer still goes to the model."""

import pytest

from mino.audio.utterance import is_stop
from mino.hinglish import to_english
from mino.instant import match

CHROME = "Google Chrome"


@pytest.mark.parametrize(
    "said, english",
    [
        ("neeche scroll karo", "scroll down"),
        ("scroll neeche karo", "scroll down"),
        ("scroll karo", "scroll down"),
        ("neeche jao", "scroll down"),
        ("bhai zara neeche scroll karo na", "scroll down"),
        ("thoda neeche", "scroll down a bit"),
        ("bahut upar scroll karo", "scroll up a lot"),
        ("नीचे स्क्रॉल करो", "scroll down"),
        ("थोड़ा ऊपर जाओ।", "scroll up a bit"),
        ("ek page neeche", "scroll down one page"),
        ("aadha page upar", "scroll up half a page"),
        ("agla tab", "next tab"),
        ("pichle tab par jao", "previous tab"),
        ("zoom karo", "zoom in"),
        ("ज़ूम आउट करो", "zoom out"),
        ("undo karo", "undo"),
        ("yahan click karo", "click"),
        ("यहाँ क्लिक करो", "click"),
        ("yahan double click karo", "double click"),
        ("right click karo", "right click"),
        ("enter dabao", "press enter"),
        ("एंटर दबाओ", "press enter"),
        ("enter karo", "press enter"),
        ("mino enter kar do", "press enter"),
        ("enter maro", "press enter"),
        ("एंटर करो", "press enter"),
        ("enter", "press enter"),
        ("hit enter", "press enter"),
        ("cmd s dabao", "press cmd s"),
        # Browser keys
        ("wapas jao", "go back"),
        ("वापस जाओ", "go back"),
        ("aage jao", "go forward"),
        ("page refresh karo", "reload"),
        ("पेज को रिफ्रेश करो", "reload"),
        ("naya tab kholo", "new tab"),
        ("नया टैब खोलो", "new tab"),
    ],
)
def test_it_is_the_same_command_as_in_english(said, english):
    got = match(said, platform="macos", app=CHROME)
    assert got is not None and got == match(english, platform="macos", app=CHROME)


@pytest.mark.parametrize("said", ["wapas jao", "page refresh karo", "naya tab kholo", "aage jao"])
def test_browser_keys_stay_in_browsers(said):
    """cmd+r is Run in Xcode: outside a browser the model decides, as in English."""
    assert match(said, platform="macos", app="Xcode") is None
    assert match(said, platform="macos", app=None) is None


def test_again_needs_a_scroll_just_before():
    assert match("phir se", platform="macos", now=100.0) is None
    again = match("ek baar aur", platform="macos", last_scroll=(95.0, 0, 360), now=100.0)
    assert (again.kind, again.dy, again.scale) == ("repeat", 360, 1.0)
    more = match("थोड़ा और", platform="macos", last_scroll=(95.0, 0, 360), now=100.0)
    assert (more.kind, more.scale) == ("repeat", 0.5)


@pytest.mark.parametrize(
    "said",
    [
        "neeche jo button hai use dabao",
        "login button dabao",
        "home dabao",  # may be a button on the screen
        "login par click karo",
        "volume up karo",
        "youtube ko band karo",
        "gaana chalao",
        "neeche",  # may answer a question
        "wapas",
        "forward karo",  # may mean an email
        "return karo",  # may mean a parcel
        "enter my name",
        "enter the city karo",
        "message neeche karo",
        '"neeche scroll karo"',
        "neeche scroll karo aur pehla video kholo",
    ],
)
def test_anything_else_goes_to_the_model(said):
    assert match(said, platform="macos", app=CHROME) is None


def test_english_is_left_alone():
    for phrase in ("scroll down", "scroll up", "page down", "go back", "undo", "type neeche jao", ""):
        assert to_english(phrase) is None


@pytest.mark.parametrize("said", ["ruko", "Ruko!", "ruk jao", "ruko ruko", "bas karo", "band karo", "बस", "mino ruko"])
def test_hinglish_stop_words_stop(said):
    assert is_stop(said)


def test_a_request_that_contains_a_stop_word_is_not_a_stop():
    for said in ("youtube band karo", "ruko mat", "bas ek email bhejo"):
        assert not is_stop(said)
