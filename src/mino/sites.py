"""What people call websites and apps when they ask to open one.

"Open YouTube" names a website, but `open "YouTube"` looks for an app. Without
this table the app answered "no app by that name" and the model went on to
click around the screen looking for YouTube. A name that no installed app or
folder has is tried here: first as another name for an app ("chrome" is Google
Chrome), then as a website with a fixed https address.

An installed app always wins: the client is asked for the name as said first,
and `alternatives` is used only after it answered `open_not_found`. Addresses
are home pages written here, never built from what the user or a page said.
"""

from __future__ import annotations

import re
import unicodedata

# Spoken name (spaces, case and punctuation are ignored) -> https address.
_SITES = {
    "youtube|you tube|u tube|yutube|youtub|yt|यूट्यूब|यू ट्यूब": "https://www.youtube.com",
    "youtube music|yt music": "https://music.youtube.com",
    "youtube studio|yt studio": "https://studio.youtube.com",
    "google|google search|गूगल": "https://www.google.com",
    "gmail|g mail|google mail|जीमेल": "https://mail.google.com",
    "google maps|गूगल मैप्स": "https://www.google.com/maps",
    "google drive|g drive|गूगल ड्राइव": "https://drive.google.com",
    "google docs": "https://docs.google.com/document/",
    "google sheets": "https://docs.google.com/spreadsheets/",
    "google slides": "https://docs.google.com/presentation/",
    "google calendar": "https://calendar.google.com",
    "google photos": "https://photos.google.com",
    "google translate": "https://translate.google.com",
    "google meet|g meet": "https://meet.google.com",
    "google news": "https://news.google.com",
    "gemini|google gemini": "https://gemini.google.com",
    "whatsapp|whats app|whatsapp web|व्हाट्सएप|व्हाट्सऐप|वॉट्सऐप": "https://web.whatsapp.com",
    "telegram|telegram web|टेलीग्राम": "https://web.telegram.org",
    "facebook|face book|fb|फेसबुक": "https://www.facebook.com",
    "messenger|facebook messenger": "https://www.messenger.com",
    "instagram|insta|insta gram|इंस्टाग्राम": "https://www.instagram.com",
    "threads": "https://www.threads.com",
    "twitter|x|x twitter|ट्विटर": "https://x.com",
    "linkedin|linked in|लिंक्डइन": "https://www.linkedin.com",
    "reddit": "https://www.reddit.com",
    "pinterest": "https://www.pinterest.com",
    "quora": "https://www.quora.com",
    "wikipedia|विकिपीडिया": "https://www.wikipedia.org",
    "medium": "https://medium.com",
    "github|git hub|गिटहब": "https://github.com",
    "gitlab|git lab": "https://gitlab.com",
    "stack overflow": "https://stackoverflow.com",
    "chatgpt|chat gpt|चैटजीपीटी": "https://chatgpt.com",
    "claude|claude ai": "https://claude.ai",
    "perplexity": "https://www.perplexity.ai",
    "netflix|net flix|नेटफ्लिक्स": "https://www.netflix.com",
    "prime video|amazon prime|amazon prime video": "https://www.primevideo.com",
    "hotstar|jio hotstar|disney hotstar|हॉटस्टार": "https://www.hotstar.com",
    "twitch": "https://www.twitch.tv",
    "spotify|स्पॉटिफाई": "https://open.spotify.com",
    "jio saavn|saavn": "https://www.jiosaavn.com",
    "gaana": "https://gaana.com",
    "sound cloud": "https://soundcloud.com",
    "amazon|अमेज़न|अमेजन": "https://www.amazon.com",
    "flipkart|flip kart|फ्लिपकार्ट": "https://www.flipkart.com",
    "myntra": "https://www.myntra.com",
    "ebay": "https://www.ebay.com",
    "zomato": "https://www.zomato.com",
    "swiggy": "https://www.swiggy.com",
    "irctc": "https://www.irctc.co.in",
    "canva": "https://www.canva.com",
    "figma": "https://www.figma.com",
    "notion": "https://www.notion.so",
    "slack": "https://app.slack.com",
    "discord": "https://discord.com/app",
    "trello": "https://trello.com",
    "zoom": "https://app.zoom.us",
    "outlook web|hotmail": "https://outlook.live.com",
    "yahoo": "https://www.yahoo.com",
    "bing": "https://www.bing.com",
    "duck duck go": "https://duckduckgo.com",
    "browser|web browser|internet": "https://www.google.com",
}

# Spoken name -> the names the app has on disk, tried in this order.
_APPS = {
    "chrome|crome|google crome|क्रोम|गूगल क्रोम": ("Google Chrome",),
    "edge|ms edge": ("Microsoft Edge",),
    "brave": ("Brave Browser",),
    "firefox|fire fox": ("Firefox",),
    "settings|setting|system preferences|system setting|mac settings|सेटिंग्स|सेटिंग": ("System Settings",),
    "vs code|vscode|vs codes|visual studio|code": ("Visual Studio Code",),
    "word|ms word": ("Microsoft Word",),
    "excel|ms excel": ("Microsoft Excel",),
    "powerpoint|power point|ms powerpoint": ("Microsoft PowerPoint",),
    "outlook|ms outlook": ("Microsoft Outlook",),
    "teams|ms teams": ("Microsoft Teams",),
    "zoom|zoom meeting": ("zoom.us",),
    "files|file manager|file explorer|explorer": ("Finder",),
    "app store|appstore": ("App Store",),
    "face time": ("FaceTime",),
    "text edit|notepad": ("TextEdit",),
    "calc|calculater": ("Calculator",),
    "iterm|i term": ("iTerm",),
    "task manager": ("Activity Monitor",),
}

# Apps and folders whose own name is what people say. Used only to recognise
# a request ("calculator kholo"); the client finds them by name.
_SAME_NAME = (
    "Safari|Finder|Notes|Mail|Messages|Calendar|Calculator|Terminal|Photos|Music|Maps|Reminders|Preview|TextEdit|"
    "System Settings|App Store|FaceTime|Google Chrome|Firefox|Microsoft Edge|Brave Browser|Arc|Opera|"
    "Visual Studio Code|Cursor|Xcode|iTerm|Microsoft Word|Microsoft Excel|Microsoft PowerPoint|Microsoft Outlook|"
    "Microsoft Teams|Activity Monitor|Keynote|Pages|Numbers|"
    "Downloads|Desktop|Documents|Pictures|Movies|Applications"
)

_SUFFIX = re.compile(r"\s+(?:web\s*site|web\s*page|site|app|application|folder|dot\s+com|वेबसाइट|ऐप|एप)$", re.I)


def key(name: str) -> str:
    """The name as compared: letters and digits only, so "You Tube",
    "YouTube" and "you-tube" are one name."""
    s = unicodedata.normalize("NFC", name).casefold()
    return "".join(c for c in s if c.isalnum())


def _index(table: dict) -> dict:
    return {key(n): v for names, v in table.items() for n in names.split("|")}


SITES: dict[str, str] = _index(_SITES)
APPS: dict[str, tuple[str, ...]] = _index(_APPS)
SAME_NAME: dict[str, str] = {key(n): n for n in _SAME_NAME.split("|")}


def _keys(name: str) -> list[str]:
    """The name, and the name without a trailing "app", "website" or "dot com"."""
    short = _SUFFIX.sub("", name.strip())
    return list(dict.fromkeys(k for k in (key(name), key(short)) if k))


def site(name: str) -> str | None:
    """The https address of a website people call `name`, or None."""
    return next((SITES[k] for k in _keys(name) if k in SITES), None)


def known(name: str) -> bool:
    """`name` is a website, app or folder in these tables."""
    return any(k in SITES or k in APPS or k in SAME_NAME for k in _keys(name))


def plain_name(name: str) -> str:
    """How to write a known name in `open "..."`: the app's own name when the
    table has it ("क्रोम" is Google Chrome), else the name as said."""
    for k in _keys(name):
        if k in APPS:
            return APPS[k][0]
        if k in SAME_NAME:
            return SAME_NAME[k]
    return name if name.isascii() else site(name) or name


def alternatives(name: str) -> list[str]:
    """What else `open "name"` may mean once the client has no app or folder
    of that name: the app's full name, then the website. [] when unknown, and
    for links, paths and anything that is not a plain name."""
    if not isinstance(name, str) or len(name) > 60 or re.search(r"[:/\\\n]", name):
        return []
    out: list[str] = []
    for k in _keys(name):
        out += APPS.get(k, ())
    if address := site(name):
        out.append(address)
    return [o for o in dict.fromkeys(out) if o.casefold() != name.strip().casefold()]
