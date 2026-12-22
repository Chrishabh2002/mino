"""Hindi and Hinglish for the instant commands.

"neeche scroll karo" asks for exactly what "scroll down" does, but only the
English (and some Spanish) phrases ran without a model; the rest waited for a
whole model turn. `to_english` turns such a phrase into the English one, and
mino/instant.py then treats it like any other: the same browser-only rule, the
same 15 s window for "again", the same safety gate.

Only whole phrases count, in Latin or Devanagari letters as speech-to-text
writes them. Anything longer ("neeche jo button hai use dabao", press the
button below) returns None and goes to the model.

    neeche scroll karo | neeche jao | scroll karo      -> scroll down
    thoda neeche | bahut upar scroll karo              -> scroll down a bit | scroll up a lot
    ek page neeche | aadha page upar                   -> scroll down a page | scroll up half a page
    wapas jao | peeche jao | back karo                 -> go back
    aage jao                                           -> go forward
    refresh karo | page reload karo                    -> reload
    naya tab kholo | agla tab | pichla tab             -> new tab | next tab | previous tab
    undo karo | zoom in karo | zoom karo               -> undo | zoom in
    click karo | yahan double click karo               -> click | double click
    enter dabao, enter karo | cmd s dabao              -> press enter | press cmd s
    phir se | ek baar aur | thoda aur                  -> again | a little more
"""

from __future__ import annotations

import re
import unicodedata

MAX_CHARS = 60


def _plain(s: str) -> str:
    """Lower case, one space between words, and the Devanagari spellings that
    vary between recognizers (nukta, chandrabindu or anusvara) made one."""
    s = unicodedata.normalize("NFD", s.casefold()).replace("\u093c", "").replace("\u0901", "\u0902")
    return " ".join(unicodedata.normalize("NFC", s).split())


def _any(words: str) -> str:
    """Alternatives separated by "|"; a space in one stands for any gap."""
    parts = sorted((_plain(w) for w in words.split("|")), key=len, reverse=True)
    return "(?:" + "|".join(r"\s+".join(map(re.escape, p.split())) for p in parts) + ")"


_FILLER = _any("zara|jara|please|plz|pls|bhai|yaar|yar|na|ji|mino|accha|acha|ab|जरा|प्लीज|भाई|यार|जी|अब|अच्छा")
_DO = _any(
    "karo|kro|karna|kar do|kardo|kar de|karde|kar dena|kar dijiye|kijiye|kariye|kar|"
    "करो|करना|कर दो|कर दे|कर देना|कर दीजिए|कीजिए|करिए|कर"
)
_GO = _any("jao|jaao|ja|jaiye|jana|chalo|chale jao|chalo na|aa jao|जाओ|जा|जाइए|जाना|चलो|चले जाओ|आ जाओ")
_OPEN = _any(
    "kholo|khol do|kholdo|khol|kholna|khol dijiye|open karo|open kar do|banao|bana do|खोलो|खोल दो|खोलना|ओपन करो|ओपन कर दो|बनाओ|बना दो"
)
_PRESS = _any(
    "dabao|daba do|dabado|dabana|daba dijiye|press karo|press kar do|दबाओ|दबा दो|दबाना|दबाइए|प्रेस करो|प्रेस कर दो"
)
_SCROLL = _any("scroll|skrol|scrol|स्क्रॉल|स्क्रोल")
_DOWN = _any("neeche|niche|neche|nichey|neechay|down|नीचे|डाउन")
_UP = _any("upar|uppar|oopar|uper|upper|up|ऊपर|उपर|अप")
_LITTLE = _any("thoda|thoda sa|thora|thodi|thoda aur|thodi si|थोड़ा|थोड़ा सा|थोड़ा और")
_LOT = _any("bahut|bahut zyada|kaafi|kafi|zyada|jyada|बहुत|काफी|ज्यादा")
_MORE = _any("aur|और")
_PAGE = _any("page|पेज")
_TAB = _any("tab|टैब")
_HERE = _any("yahan|yahaan|yaha|idhar|ispe|is par|is pe|isko|ise|यहां|यहाँ|इधर|इस पर|इसपे|इसको|इसे")
_HALF = _any("aadha|adha|half|आधा")
_COUNT = {
    _plain(k): v
    for k, v in {
        "ek": "one",
        "एक": "one",
        "do": "two",
        "दो": "two",
        "teen": "three",
        "तीन": "three",
        "char": "four",
        "चार": "four",
        "paanch": "five",
        "panch": "five",
        "पांच": "five",
    }.items()
}
# A key people name on its own. Letters and words that also name a button on
# the screen ("home dabao", "ok dabao") are left to the model, which looks.
_KEYS = {
    _plain(k): v
    for k, v in {
        "enter": "enter",
        "return": "return",
        "एंटर": "enter",
        "इंटर": "enter",
        "escape": "escape",
        "esc": "escape",
        "एस्केप": "escape",
        "tab": "tab",
        "टैब": "tab",
        "space": "space",
        "spacebar": "space",
        "स्पेस": "space",
        "backspace": "backspace",
        "बैकस्पेस": "backspace",
    }.items()
}
_MODIFIER = re.compile(r"\b(?:cmd|command|ctrl|control|shift|alt|option)\b")

_D = rf"(?:(?P<down>{_DOWN})|(?P<up>{_UP}))"
_SCROLLS = [
    re.compile(p)
    for p in (
        # thoda neeche scroll karo, aur neeche jao, page neeche karo
        rf"^(?P<amount>(?P<little>{_LITTLE})|(?P<lot>{_LOT})|(?P<more>{_MORE}))?\s*(?:{_PAGE}\s+(?:ko\s+)?)?"
        rf"{_D}(?P<verb>\s+{_SCROLL}(?:\s+(?:{_DO}|{_GO}))?|\s+(?:{_DO}|{_GO}))?$",
        # scroll neeche karo, thoda scroll down karo, scroll karo neeche
        rf"^(?P<amount>(?P<little>{_LITTLE})|(?P<lot>{_LOT})|(?P<more>{_MORE}))?\s*(?:{_PAGE}\s+(?:ko\s+)?)?"
        rf"(?P<verb>{_SCROLL})\s+(?:{_DO}\s+)?{_D}(?:\s+(?:{_DO}|{_GO}))?$",
        # scroll karo, thoda scroll karo: down, as a reader means it
        rf"^(?P<amount>(?P<little>{_LITTLE})|(?P<lot>{_LOT})|(?P<more>{_MORE}))?\s*(?:{_PAGE}\s+(?:ko\s+)?)?"
        rf"(?P<verb>{_SCROLL}\s+{_DO})(?P<down>)(?P<up>(?!))?$",
    )
]
_PAGES = re.compile(
    rf"^(?:(?P<half>{_HALF})|(?P<count>{'|'.join(map(re.escape, _COUNT))}))\s+{_PAGE}\s+(?:{_SCROLL}\s+)?{_D}"
    rf"(?:\s+{_SCROLL})?(?:\s+(?:{_DO}|{_GO}))?$"
)
_PHRASES = [
    (re.compile(f"^{pattern}$"), english)
    for pattern, english in (
        (
            rf"(?:{_any('wapas|vapas|waapas|wapis|peeche|piche|pichhe|peechhe|back|वापस|पीछे|बैक')})\s+(?:{_GO}|{_DO})"
            rf"|{_any('pichle|pichla|pichhle|पिछले')}\s+{_PAGE}\s+(?:{_any('par|pe|पर|पे')}\s+)?{_GO}",
            "go back",
        ),
        (rf"{_any('aage|agey|आगे')}\s+{_GO}", "go forward"),
        (
            rf"(?:{_any('is|इस')}\s+)?(?:{_PAGE}\s+(?:{_any('ko|को')}\s+)?)?"
            rf"{_any('refresh|reload|rifresh|रिफ्रेश|रीफ्रेश|रीलोड|रिलोड')}\s+{_DO}(?:\s+{_PAGE})?",
            "reload",
        ),
        (rf"(?:{_any('ek|एक')}\s+)?{_any('naya|nayi|naye|new|नया|नई|न्यू')}\s+{_TAB}\s+{_OPEN}", "new tab"),
        (
            rf"{_any('agla|agle|agli|next|अगला|अगले|अगली|नेक्स्ट')}\s+{_TAB}(?:\s+{_any('par|pe|mein|me|पर|पे|में')})?"
            rf"(?:\s+(?:{_GO}|{_DO}|{_OPEN}))?",
            "next tab",
        ),
        (
            rf"{_any('pichla|pichle|pichli|pichhla|pichhle|previous|पिछला|पिछले|पिछली')}\s+{_TAB}"
            rf"(?:\s+{_any('par|pe|mein|me|पर|पे|में')})?(?:\s+(?:{_GO}|{_DO}|{_OPEN}))?",
            "previous tab",
        ),
        (rf"(?:{_any('isko|ise|इसको|इसे')}\s+)?{_any('undo|अनडू|अंडू')}\s+{_DO}", "undo"),
        (rf"{_any('zoom|ज़ूम|जूम')}(?:\s+{_any('in|इन')})?\s+{_DO}", "zoom in"),
        (rf"{_any('zoom|ज़ूम|जूम')}\s+{_any('out|आउट')}\s+{_DO}", "zoom out"),
        (
            rf"{_any('phir se|fir se|phirse|firse|ek baar aur|ek bar aur|dobara|dubara|फिर से|एक बार और|दोबारा|दुबारा')}"
            rf"(?:\s+{_DO})?|{_MORE}\s+{_DO}",
            "again",
        ),
        (rf"{_any('thoda aur|thora aur|thoda sa aur|थोड़ा और|थोड़ा सा और')}(?:\s+{_DO})?", "a little more"),
    )
]
_CLICK = re.compile(
    rf"^(?:{_HERE}\s+)?(?:(?P<double>{_any('double|dabal|डबल')})|(?P<right>{_any('right|राइट')}))?\s*"
    rf"{_any('click|klik|clik|क्लिक')}\s+{_DO}(?:\s+{_HERE})?$"
)
_KEY = re.compile(rf"^(?P<key>.+?)(?:\s+(?:{_any('key|की')}))?(?:\s+{_any('ko|को')})?\s+{_PRESS}$")
# "enter karo", "enter maro", or only "enter": Mino presses it. "return karo"
# may be about a parcel, so that one needs "dabao".
_ENTER = re.compile(
    rf"^{_any('enter|एंटर|इंटर')}(?:\s+{_any('key|की')})?(?:\s+{_any('ko|को')})?"
    rf"(?:\s+(?:{_DO}|{_any('maro|mar do|maar do|maaro|मारो|मार दो')}))?$"
)
# English already: the grammar in instant.py knows more of these ("scroll down 5").
_ENGLISH = re.compile(r"^(?:scroll|page)\s+(?:up|down)$")
_TRIM = re.compile(rf"^(?:{_FILLER}[\s,]+)+|(?:[\s,]+{_FILLER})+$")


def to_english(text: str) -> str | None:
    """The English instant phrase `text` says in Hindi or Hinglish, or None."""
    if not isinstance(text, str) or len(text) > MAX_CHARS:
        return None
    s = _plain(text).strip(" .!?।,")
    s = _TRIM.sub("", s).strip()
    if not s or _ENGLISH.match(s):
        return None
    if m := _PAGES.match(s):
        way = "down" if m["down"] is not None else "up"
        return f"scroll {way} " + ("half a page" if m["half"] else f"{_COUNT[m['count']]} pages")
    # "thoda aur" before the scrolls: it names no direction.
    for pattern, english in _PHRASES:
        if pattern.match(s):
            return english
    for pattern in _SCROLLS:
        m = pattern.match(s)
        if m is None or not (m["verb"] or m["amount"]):
            continue  # a bare "neeche" may answer a question
        way = "up" if m["up"] is not None else "down"
        return f"scroll {way}" + (" a bit" if m["little"] else " a lot" if m["lot"] else "")
    if m := _CLICK.match(s):
        return "double click" if m["double"] else "right click" if m["right"] else "click"
    if _ENTER.match(s):
        return "press enter"
    if m := _KEY.match(s):
        key = m["key"]
        if key in _KEYS:
            return f"press {_KEYS[key]}"
        if _MODIFIER.search(key) and len(key.replace("+", " ").split()) <= 4:
            return f"press {key}"
    return None
