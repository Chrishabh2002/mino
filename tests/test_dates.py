"""A whole date typed into one part of a date field fills all its parts.

Seen with a browser form: the model wrote `type #42 "15/01/2027"` into the
year, and the field held 15 January 2027 only after three more turns.
"""

import datetime

import pytest

from mino.commands import Command, parse_line
from mino.dates import read_date, spread
from mino.elements import ElementTable

JAN_15 = datetime.date(2027, 1, 15)


@pytest.mark.parametrize(
    "text",
    ["2027-01-15", "15/01/2027", "15-1-2027", "15.01.2027", "01/15/2027", "15 January 2027", "15 Jan 2027"]
    + ["January 15, 2027", "Jan 15 2027", "15th January, 2027", "  15   january 2027 "],
)
def test_the_ways_people_write_a_date(text):
    assert read_date(text) == JAN_15


@pytest.mark.parametrize("text", ["15", "2027", "31/02/2027", "January 2027", "15/01", "15 Janus 2027", "12:30", ""])
def test_anything_else_is_no_date(text):
    assert read_date(text) is None


def test_the_order_of_the_field_settles_what_could_be_either():
    assert read_date("05/06/2027") == datetime.date(2027, 6, 5)
    assert read_date("05/06/2027", day_first=False) == datetime.date(2027, 5, 6)


def table(*rows):
    els = {n: {"role": role, "label": name, "x": x, "y": 10, "w": 20, "h": 20} for n, role, name, x in rows}
    return ElementTable("e1", 1, 1000, 500, els)


DAY_FIRST = [
    (3, "AXTextField", "City", 5),
    (4, "AXIncrementor", "Day First delivery date", 10),
    (5, "AXIncrementor", "Month First delivery date", 40),
    (6, "AXIncrementor", "Year First delivery date", 70),
    (7, "AXIncrementor", "Boxes per week", 100),
]


def lines(t, line):
    return [c.raw for c in spread(parse_line(line, width=1000, height=500, elements=t), t)]


def test_a_whole_date_goes_into_the_three_parts_wherever_it_was_typed():
    t = table(*DAY_FIRST)
    for n in (4, 5, 6):
        got = spread(parse_line(f'type #{n} "15/01/2027"', width=1000, height=500, elements=t), t)
        assert [c.raw for c in got] == ['type #4 "15"', 'type #5 "01"', 'type #6 "2027"']
        assert all(isinstance(c, Command) and c.args["element"] is t.elements[c.args["el"]] for c in got)
        assert all(c.args["table"] == "e1" and c.args["text"] in c.raw for c in got)


def test_a_month_first_field_is_filled_in_its_own_order():
    t = table(
        (1, "AXIncrementor", "Month Due", 10), (2, "AXIncrementor", "Day Due", 40), (3, "AXIncrementor", "Year Due", 70)
    )
    assert lines(t, 'type #1 "05/06/2027"') == ['type #1 "05"', 'type #2 "06"', 'type #3 "2027"']


def test_every_other_line_stays_as_it_is():
    t = table(*DAY_FIRST)
    for line in ('type #4 "15"', 'type #3 "15/01/2027"', 'type #7 "15/01/2027"', "press #4"):
        assert lines(t, line) == [line]
    parts = table(*DAY_FIRST[:3])  # no year to be seen
    assert lines(parts, 'type #4 "15/01/2027"') == ['type #4 "15/01/2027"']
    assert spread(parse_line("click 1 1", width=1000, height=500), None)[0].raw == "click 1 1"


def test_two_dates_of_one_name_do_not_mix():
    t = table(
        *[
            (n + k, "AXIncrementor", f"{p} Date", 10 * n + 30 * i)
            for n in (1, 10)
            for k, (i, p) in enumerate(enumerate(("Day", "Month", "Year")))
        ]
    )
    assert lines(t, 'type #11 "2027-01-15"') == ['type #10 "15"', 'type #11 "01"', 'type #12 "2027"']
