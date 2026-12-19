"""Open the connections a spoken request needs while the user is still speaking.

The first call to a service after a quiet minute pays for DNS, TCP and TLS
before the model sees anything. Push to talk knows a request is coming from its
first bit of audio, so the planner's, the speech-to-text's and the safety
checker's connections are opened then, next to each other. `_http.warm` sends
no key and nothing about the user, and only services this brain is set up to
use are touched: one without its key, or one that runs on this computer, is
left alone.
"""

from __future__ import annotations

import asyncio

from .config import Config
from .providers import _http

# How adapters name the address when the config has none (Jev's checker).
_FALLBACK = {"typesafe": "https://api.typesafe.ai/v1"}


def addresses(cfg: Config) -> list[str]:
    """Base URLs of the hosted services the next spoken request will call,
    spelled as their adapters spell them, so the pooled client is shared."""
    from .cli import _key_vendor

    out: list[str] = []
    for spec in (cfg.stt, cfg.provider, cfg.decider):
        vendor = _key_vendor(spec)
        if vendor is None or cfg.api_key(vendor) is None:
            continue
        try:
            url = cfg.base_url(vendor) or _FALLBACK.get(vendor, "")
        except ValueError:
            continue  # a refused address: the real call says why
        if url and url not in out:
            out.append(url)
    return out


async def connections(cfg: Config) -> None:
    await asyncio.gather(*(_http.warm(url) for url in addresses(cfg)))
