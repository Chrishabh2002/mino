"""What was read on one page is still known on the next one.

Seen with Gemini Flash-Lite and three branch pages: it copied the first code
and made up the other two. It also pressed the first "Close" of four, which
closed the page it still needed.
"""

from mino.brain.pages import MAX_DOUBTS, PagesRead, page_name
from mino.brain.prompt import tabs_hint
from mino.commands import parse_line
from mino.elements import ElementTable


def el(role, name="", value="", x=0, y=100, w=100, h=20):
    return {"role": role, "label": name, "value": value, "x": x, "y": y, "w": w, "h": h}


def page(address, *texts, tabs=()):
    els = [
        el("AXTextField", "Address and search bar", address),
        el("AXLink", "Orders"),
        el("AXStaticText", value="Orders"),
    ]
    for i, name in enumerate(tabs):
        els.append(el("AXRadioButton", name, "0", x=240 * i, y=0, w=230))
        els.append(el("AXButton", "Close", x=240 * i + 200, y=5, w=16, h=16))
    els += [el("AXStaticText", value=t) for t in ("Mino Lab", *texts)]
    return ElementTable("e1", 1, 1920, 1080, dict(enumerate(els, 1)))


def typed(text):
    return parse_line(f'type "{text}"', width=1920, height=1080)


def test_a_page_left_behind_comes_back_without_its_header():
    pages = PagesRead("copy the codes")
    pune = pages.add(page("x.test/pune", "Pune branch", "KX-4417"))
    assert pages.lines(pune) == []
    kochi = pages.add(page("x.test/kochi", "Kochi branch", "BR-2093"))
    assert pages.lines(kochi) == ["x.test/pune: Pune branch | KX-4417"]
    codes = pages.add(page("x.test/codes", "Codes"))
    assert pages.lines(codes) == ["x.test/pune: Pune branch | KX-4417", "x.test/kochi: Kochi branch | BR-2093"]


def test_a_long_page_keeps_its_numbers():
    pages = PagesRead()
    pages.add(page("x.test/a", *[f"a line of plain words, {chr(97 + i)}" for i in range(20)], "Total 4512"))
    now = pages.add(page("x.test/b", "B"))
    assert pages.lines(now) == ["x.test/a: Total 4512"]


def test_the_open_tab_names_a_page_without_an_address():
    t = ElementTable("e1", 1, 100, 100, {1: el("AXRadioButton", "One", "0"), 2: el("AXRadioButton", "Two", "1")})
    assert page_name(t) == "Two"
    assert page_name(ElementTable("e1", 1, 100, 100, {1: el("AXButton", "OK")})) == ""
    assert page_name(ElementTable("e1", 1, 100, 100, {1: el("AXTextField", "Address", "14 MG Road")})) == ""


def test_a_code_nobody_showed_is_questioned_once():
    pages = PagesRead("fill the codes")
    pages.add(page("x.test/pune", "KX-4417"))
    assert pages.doubt(typed("KX-4417")) is None
    why = pages.doubt(typed("KC-8831"))
    assert why.startswith("KC-8831 stands neither in the task nor on any screen")
    assert pages.doubt(typed("KC-8831")) is None, "written again it is typed"


def test_what_the_user_said_and_ordinary_text_are_not_questioned():
    pages = PagesRead("order PO-7781, then pincode 411001")
    pages.add(None, ["the licence plate is MH 12 AB 1234"])
    for text in (
        "PO-7781",
        "MH12AB1234",
        "Lotus Traders",
        "asha@lotus.test",
        "170000",
        "=SUM(B2000:B4000)",
        "15/01/2027",
    ):
        assert pages.doubt(typed(text)) is None, text


def test_made_up_sample_data_is_not_held_up_for_long():
    pages = PagesRead("fill the sheet with sample products")
    assert sum(pages.doubt(typed(f"SKU-{1000 + i}")) is not None for i in range(9)) == MAX_DOUBTS


def test_a_close_button_says_which_tab_it_closes():
    t = page("x.test/codes", tabs=("Codes", "Pune branch"))
    closes = [line for line in t.lines() if 'button "Close"' in line]
    assert ['of tab "Codes"' in line for line in closes] == [True, False]
    assert 'of tab "Pune branch"' in closes[1]
    assert "rightmost first" in tabs_hint(t.elements.values())
    assert tabs_hint(page("x.test/codes", tabs=("Codes",)).elements.values()) == ""
