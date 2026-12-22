"""Asking out loud before a step that cannot be undone, and reading the answer.

The safety gate decides which lines ask (safety/gate.py). An app that can speak
and listen (capability `ask.question`) gets the question in plain words with the
confirmation, says it, and sends back what the user answered:

  question(cmd, verdict, lang)   "Should I close this tab?", or in Hindi as the
                                 pill shows it ("Kya main yeh tab band kar
                                 doon?") and as a Hindi voice reads it
  answer(text, verbs)            "yes", "no", "stop", or "" when it is neither
  language(text)                 "hi" for a request in Hindi or Hinglish, else "en"
  closes_asked(task)             how many tabs or windows the user's own words ask to close

Only a whole utterance that says nothing but yes is a yes ("haan", "yes, send
it", "band kar do"). One word of refusal anywhere makes it a no, and anything
else is neither: the question stays open and nothing runs.
"""

from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass

from .audio.utterance import clean_transcript, is_stop
from .commands import element_text
from .decide.local import SIGN_IN

LANGUAGES = ("auto", "en", "hi")
MAX_LABEL = 40  # characters of an on-screen name in a question
MAX_ANSWER_WORDS = 8


def _plain(text: str) -> str:
    """Lower case, no punctuation, no apostrophes, one spelling for the
    Devanagari marks recognizers vary (nukta, chandrabindu), long drawn
    letters cut to two ("haaaan"), single spaces."""
    s = unicodedata.normalize("NFD", (text or "").casefold().replace("’", "'").replace("'", ""))
    s = s.replace("\u093c", "").replace("\u0901", "\u0902")
    s = unicodedata.normalize("NFC", s)
    s = "".join(" " if unicodedata.category(ch)[0] in "PSC" else ch for ch in s)
    return " ".join(re.sub(r"(.)\1{2,}", r"\1\1", s).split())


def _words(text: str) -> frozenset[str]:
    return frozenset(_plain(text).split())


# ----------------------------------------------------------------- the question
@dataclass(frozen=True)
class Question:
    lang: str  # "en" or "hi"
    text: str  # what the pill shows
    say: str  # what is spoken: `text`, or the same in Devanagari for a Hindi voice
    verbs: frozenset[str] = frozenset()  # words of a yes that repeats the step ("close it")

    def wire(self) -> dict[str, str]:
        return {"lang": self.lang, "text": self.text, "say": self.say}


# kind: (English, Hindi in Latin letters, Hindi, words that repeat the step)
_QUESTIONS = {
    "close": (
        "Should I close this?",
        "Kya main ise band kar doon?",
        "क्या मैं इसे बंद कर दूँ?",
        "close shut band बंद",
    ),
    "close_tab": (
        "Should I close this tab?",
        "Kya main yeh tab band kar doon?",
        "क्या मैं यह टैब बंद कर दूँ?",
        "close shut band बंद",
    ),
    "quit": (
        "Should I quit this app?",
        "Kya main yeh app band kar doon?",
        "क्या मैं यह ऐप बंद कर दूँ?",
        "quit close exit band बंद",
    ),
    "delete": (
        "Should I delete this?",
        "Kya main ise delete kar doon?",
        "क्या मैं इसे डिलीट कर दूँ?",
        "delete remove erase hata hatao mita mitao डिलीट हटा हटाओ मिटा मिटाओ",
    ),
    "send": (
        "Should I send this?",
        "Kya main ise bhej doon?",
        "क्या मैं इसे भेज दूँ?",
        "send post bhej bhejo bhejdo submit press click enter maro dabao भेज भेजो सेंड सबमिट क्लिक मारो दबाओ",
    ),
    "run": (
        "Should I press Enter and run this command?",
        "Kya main Enter dabakar yeh command chala doon?",
        "क्या मैं एंटर दबाकर यह कमांड चला दूँ?",
        "run press enter chala chalao daba dabao dabado maro submit चला चलाओ दबा दबाओ मारो सबमिट एंटर",
    ),
    "secret": (
        "Should I press Enter? It may sign in or pay.",
        "Kya main Enter daba doon? Isse sign in ya payment ho sakta hai.",
        "क्या मैं एंटर दबा दूँ? इससे साइन इन या पेमेंट हो सकता है।",
        "press enter pay daba dabao dabado maro submit click दबा दबाओ मारो सबमिट क्लिक एंटर",
    ),
    "enter": (
        "Should I press Enter?",
        "Kya main Enter daba doon?",
        "क्या मैं एंटर दबा दूँ?",
        "press enter daba dabao dabado maro submit send bhej bhejo bhejdo click search "
        "दबा दबाओ मारो सबमिट सेंड भेज भेजो क्लिक सर्च एंटर",
    ),
    "press_named": (
        "Should I press “{label}”?",
        "Kya main “{label}” daba doon?",
        "क्या मैं “{label}” दबा दूँ?",
        "press click daba dabao dabado maro submit दबा दबाओ मारो सबमिट क्लिक",
    ),
    "click_named": (
        "Should I click “{label}”?",
        "Kya main “{label}” par click kar doon?",
        "क्या मैं “{label}” पर क्लिक कर दूँ?",
        "click press daba dabao dabado maro submit क्लिक दबा दबाओ मारो सबमिट",
    ),
    "sign_in": (
        "Should I click “{label}”?",
        "Kya main “{label}” par click kar doon?",
        "क्या मैं “{label}” पर क्लिक कर दूँ?",
        "click press daba dabao dabado maro submit login signin sign log in क्लिक दबा दबाओ लॉगिन लॉग साइन इन",
    ),
    "click": (
        "Should I click here?",
        "Kya main yahan click kar doon?",
        "क्या मैं यहाँ क्लिक कर दूँ?",
        "click press daba dabao dabado maro submit क्लिक दबा दबाओ मारो सबमिट",
    ),
    "password": (
        "Should I type in the password field?",
        "Kya main password wali jagah mein type kar doon?",
        "क्या मैं पासवर्ड वाली जगह में टाइप कर दूँ?",
        "type enter likh likho टाइप लिख लिखो",
    ),
    "type": (
        "Should I type this?",
        "Kya main yeh type kar doon?",
        "क्या मैं यह टाइप कर दूँ?",
        "type write likh likho टाइप लिख लिखो",
    ),
    "open": (
        "Should I open “{label}”?",
        "Kya main “{label}” khol doon?",
        "क्या मैं “{label}” खोल दूँ?",
        "open khol kholo खोल खोलो",
    ),
    "step": (
        "Should I do this step?",
        "Kya main yeh kar doon?",
        "क्या मैं यह कर दूँ?",
        "",
    ),
}

_NAMED = re.compile(r"\"([^\"]+)\"")


def _label(text: str) -> str:
    """The on-screen name in `button "Buy now"`, short and on one line. It is
    text from the screen: shown and read out, never matched against an answer."""
    m = _NAMED.search(text or "")
    name = " ".join("".join(ch for ch in m.group(1) if ch.isprintable() and ch not in "“”").split()) if m else ""
    return name if len(name) <= MAX_LABEL else name[: MAX_LABEL - 1].rstrip() + "…"


def _kind(cmd, reason: str, about: str, browser: bool) -> tuple[str, str]:
    """Which question, and the name it mentions."""
    low = reason.lower()
    if low.startswith("quits or closes"):
        if re.search(r"\b(?:q|f4)\b", low.partition(":")[2]):
            return "quit", ""
        return ("close_tab" if browser else "close"), ""
    if low.startswith("deletes"):
        return "delete", ""
    if "may sign in or pay" in low:
        return "secret", ""
    if "runs a command" in low or "may run a command" in low:
        return "run", ""
    if low.startswith("sends") or "may send" in low:
        return "send", ""
    label = _label(element_text(cmd) or about or reason)
    if cmd.verb in ("click", "double", "el_press"):
        if SIGN_IN.fullmatch(label):
            return "sign_in", label
        return ("click_named", label) if label else ("click", "")
    if cmd.verb in ("type", "el_type"):
        return ("password" if "password" in low else "type"), ""
    if cmd.verb == "open":
        label = _label(f'"{cmd.args.get("text") or ""}"')
        return ("open", label) if label else ("step", "")
    if cmd.verb in ("press", "hold") and label:
        return "press_named", label
    if cmd.verb in ("press", "hold") and "return" in str(cmd.args.get("keys") or cmd.args.get("key")):
        return "enter", ""
    return "step", ""


def question(cmd, reason: str, lang: str = "en", *, about: str = "", browser: bool = False) -> Question:
    """What to ask before `cmd` runs. `reason`: why the gate asks; `about`:
    the element the line lands on (`button "Buy now"`), when it is known."""
    kind, label = _kind(cmd, reason or "", about or "", browser)
    en, latin, hindi, verbs = _QUESTIONS[kind]
    if lang == "hi":
        return Question("hi", latin.format(label=label), hindi.format(label=label), _words(verbs))
    text = en.format(label=label)
    return Question("en", text, text, _words(verbs))


# ------------------------------------------------------------------- the answer
_NO = _words(
    "no nope nah naah not dont never nahi nahin nahee nai naa mat नहीं नही मत ना न "
    "cancel skip wait later leave reject deny chodo chhodo rehne baad ruk ruko rukko roko rok bas "
    "stop halt abort रुको रुक रोको रोक बस रद्द कैंसल रहने बाद छोड़ो"
)
_CANCEL = _words("cancel skip रद्द कैंसल annule annuler cancela abbrechen إلغاء الغاء 取消 отмена")  # only this step
# One of these says yes by itself.
_YES = _words(
    "yes yeah yep yup yess yah yas sure ok okay okey okie confirm confirmed approve approved proceed absolutely "
    "definitely correct continue chalo chalega haan haa han hann haanji hanji ji bilkul zaroor zarur jaroor jarur theek thik thikhai "
    "kardo kardijiye karo karlo चलो चलेगा कंटिन्यू हां हाँ हा हांजी जी बिल्कुल बिलकुल जरूर ठीक करो यस ओके "
    "enter एंटर"  # the key that says yes on the card
)
# These say yes together ("do it", "go ahead", "kar do"). Written as `_plain`
# leaves them (no nukta).
_YES_PHRASES = re.compile(
    r"(?:^|(?<=\s))(?:"
    + "|".join(
        (
            r"(?:just )?do (?:it|that)(?: end to end)?",
            "please do",
            "go ahead",
            "go for it",
            "(?:yes )?you can",
            r"kar (?:do|de|dijiye|dena|lo|le|lena|lijiye)",
            r"karne do",
            r"kar sakte (?:ho|hai|hain)",
            r"ho ja(?:ye|e|ne do|ane do)",
            r"a+ge ba(?:dh|d)(?:o|ho|hao| jao)",
            r"sahi (?:hai|he|h)",
            r"कर (?:दो|दे|दीजिए|देना|लो|ले|लेना|लीजिए)",
            r"करने दो",
            r"कर सकते (?:हो|हैं|है)",
            r"हो (?:जाए|जाने दो)",
            r"आगे (?:बढो|बढाओ|बढ जाओ)",
            r"सही है",
        )
    )
    + r")(?=\s|$)"
)
# Allowed next to a yes; they say nothing by themselves.
_FILLER = _words(
    "please plz pls mino it that this the a do go ahead for now right hai han yes sir bhai yaar ab abhi jaldi to toh "
    "kar karo de dena dijiye isko ise usko use yeh ye wo woh na tab window app message button key "
    "are arre arey sun suno accha acha main mai maine bol bola boli kaha keh raha rahi hoon hun hu i am said "
    "अरे सुन सुनो अच्छा मैं मै मैंने मैने बोल बोला बोली कहा कह रहा रही हूं हूँ हू "
    "है तो अब अभी कर करो दो दे देना दीजिए इसको इसे यह ये वो टैब भाई यार प्लीज"
)


def answer(text: str, verbs: frozenset[str] = frozenset()) -> str:
    """ "yes", "no", "stop" (a no that also ends the task) or "" for a spoken
    or typed answer. `verbs`: the question's own words, so "band kar do"
    (close it) is a yes to "band kar doon?" and not the stop word it is alone."""
    s = _plain(clean_transcript(text))
    words = s.split()
    if not words:
        return ""
    if is_stop(text) and not all(w in verbs or w in _FILLER for w in words):
        return "no" if _CANCEL & set(words) else "stop"
    # "kar do na", "haan na": the last na only softens a yes.
    heard = words[:-1] if len(words) > 1 and words[-1] in ("na", "ना", "न") and words[0] not in _NO else words
    if words[0] in ("na", "न", "ना") or any(w in _NO for w in heard):
        return "no"
    if len(heard) > MAX_ANSWER_WORDS or (len(heard) > 1 and set(heard) == {"ha"}):
        return ""  # too long to be an answer, or laughing
    said = _YES_PHRASES.sub("yes", " ".join(heard)).split()
    if not all(w in _YES or w in _FILLER or w in verbs or w == "ha" for w in said):
        return ""
    return "yes" if any(w in _YES or w in verbs or w == "ha" for w in said) else ""


# ----------------------------------------------------------------- the language
_HINDI_SURE = _words(
    "karo kro kardo karna kijiye kariye kholo kholdo khol bhejo bhej likho dikhao batao sunao chalao dabao daba "
    "mujhe mujhko nahi nahin kya kyun kaise kahan chahiye karke hatao banao dhoondo dekho neeche wapas"
)
_HINDI_MAYBE = _words(
    "hai hain ko ka ki se mein pe yeh ye woh wo isko usko mera meri mere apna aur phir fir jao jaa do kar par band "
    "ek ye naya nayi upar thoda bhai zara jara"
)


def language(text: str) -> str:
    """ "hi" when the request is in Hindi or Hinglish, else "en"."""
    if re.search(r"[\u0900-\u097f]", text or ""):
        return "hi"
    words = _words(text)
    return "hi" if words & _HINDI_SURE or len(words & _HINDI_MAYBE) >= 2 else "en"


# ------------------------------------------------------ a close the user asked for
_ONE = r"(?:tab|window)\b|टैब|विंडो"
_CLOSE_EN = re.compile(rf"\bclose\s+(?:(?!(?:and|then|open|aur)\b)\w+\s+){{0,4}}?(?:{_ONE})", re.I)
_CLOSE_HI = re.compile(
    rf"(?:\b{_ONE})\s*(?:(?:ko|ise|isko|abhi|jaldi|please|plz|को|इसे|अभी)\s+){{0,2}}(?:band|close|बंद|क्लोज)(?:\s|$)", re.I
)
# Anything here makes the request unclear about what to close: it asks.
_UNCLEAR = re.compile(
    r"\b(?:how|kaise|other|others|rest|except|but|baaki|baki|don'?t|do not|not|never|without|mat|nahi|nahin|if|agar|when|jab)\b"
    r"|बाकी|मत|नहीं|अगर",
    re.I,
)
_MANY = re.compile(r"\b(?:tabs|windows|all|every|everything|each|both|sab|saare|sare|sabhi)\b|सभी|सारे|सब", re.I)
# "do" (two) is also "give", "please" and the English verb, so it needs a word before it that settles it.
_NUMBERS = {
    2: r"2|two|both|dono|donon|donno|(?:(?<=^)|(?<=\bin )|(?<=\bye )|(?<=\byeh ))do|दोनों|दोनो",
    3: r"3|three|teen|teeno|teenon|tino|tinon|तीन|तीनों|तीनो",
    4: r"4|four|char|chaar|charo|charon|chaaro|chaaron|चार|चारों|चारो",
    5: r"5|five|paanch|panch|paancho|paanchon|panchon|पांच|पाँच|पांचों|पाँचों",
    6: r"6|six|chhe|cheh|छह|छः",
}
_ANY_NUMBER = "|".join(rf"(?P<n{n}>{words})" for n, words in _NUMBERS.items())
_SOME = r"(?:tabs?|windows?)\b|टैब्स|टैब|विंडो"
_CLOSE_N_EN = re.compile(
    rf"\bclose\s+(?:(?:the|all|these|those|my|last|first)\s+){{0,2}}(?:{_ANY_NUMBER})\s+(?:\w+\s+){{0,3}}?(?:{_SOME})",
    re.I,
)
_CLOSE_N_HI = re.compile(
    rf"(?<!\w)(?:{_ANY_NUMBER})\s+(?:\w+\s+){{0,4}}?(?:{_SOME})\s*(?:(?:ko|inko|unko|abhi|jaldi|please|plz|को|इनको|अभी)\s+){{0,2}}"
    r"(?:band|close|बंद|क्लोज)(?:\s|$)",
    re.I,
)


def closes_asked(task: str) -> int:
    """How many tabs or windows the user's request asks to close: 1 for
    "close the current tab" or "yeh tab band karo", 3 for "teeno tab band kar
    do". 0 when it names no number of several ("all tabs"), has a condition or
    any "not" in it: those ask."""
    text = " ".join((task or "").split())
    if _UNCLEAR.search(text):
        return 0
    counted = _CLOSE_N_EN.search(text) or _CLOSE_N_HI.search(text)
    if counted:
        return next(n for n in _NUMBERS if counted.group(f"n{n}"))
    return int(not _MANY.search(text) and bool(_CLOSE_EN.search(text) or _CLOSE_HI.search(text)))
