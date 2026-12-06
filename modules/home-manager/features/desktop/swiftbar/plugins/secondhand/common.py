"""What every platform's listings go through before they reach the menu.

Each platform module returns listings that can already reach me with the
platform's buyer protection, in one shape:

    id           unique across platforms: Wallapop's bare, the others prefixed
    title        the seller's title
    price        a number, in currency
    currency     "EUR" nearly always
    city         where the seller is, or "" when the platform does not say
    country      ISO code, or "" when the platform does not say
    pickup       True when it can only be collected by hand
    created      epoch seconds, or None when the platform has no date
    description  one line, or ""
    url          the listing's page

What is left here is what applies to all of them: the title has to name what
was searched for, holds none of the excluded words, and was listed recently.
"""

import json
import os
import time
import unicodedata
from datetime import datetime

HOME = os.path.expanduser("~/.config/swiftbar")
CONFIG = os.path.join(HOME, "secondhand-searches.json")
HIDDEN_FILE = os.path.join(HOME, "secondhand-hidden.json")
# When each dateless listing was first seen, standing in for its date.
SEEN_FILE = os.path.join(HOME, "secondhand-seen.json")
# The last answer of each search on a platform that searches less often than
# the probe runs, keyed by the search's URL.
RECENT_FILE = os.path.join(HOME, "secondhand-recent.json")
# A hidden or seen listing is forgotten after this long: by then it has long
# dropped out of a newest-first search, and the files stay small.
KEEP_DAYS = 60

USER_AGENT = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/152.0.0.0 Safari/537.36"
)


class Blocked(Exception):
    """A site answered with its bot check instead of results.

    Told apart from a failure because there is nothing to fix: it passes on
    its own, and the menu says which site it is rather than only counting.
    """


def plain(text):
    """Lower case without accents, so "portatil" also catches "portátil"."""
    text = unicodedata.normalize("NFKD", (text or "").lower())
    return "".join(c for c in text if not unicodedata.combining(c))


def matches(title, keyword, exclude):
    """Whether a title is the thing searched for and not something excluded.

    Matching every word of the keyword against the title is the important
    one: a search for "sony a6400" returns batteries, cages and straps for it,
    and they are the overwhelming majority of the results. An excluded word or
    phrase anywhere in the title drops the listing: whole computers and laptops
    that come with the card, "busco" and "compro" posts from buyers.
    """
    title = plain(title)
    if not all(word in title for word in plain(keyword).split()):
        return False
    return not any(plain(word) in title for word in exclude)


def epoch(stamp):
    """An ISO 8601 timestamp as epoch seconds, or None.

    The system python3 SwiftBar runs is 3.9, whose fromisoformat refuses a
    trailing Z.
    """
    if not stamp:
        return None
    try:
        return datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return None


def load(path):
    """A file holding one JSON object, or {} when it is missing or unreadable."""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def save(path, data, keep=()):
    """Write a {id: epoch} file, dropping entries older than KEEP_DAYS.

    Ids in keep stay whatever their age: a dateless listing still up after
    two months would otherwise be forgotten and come back as new.
    """
    cutoff = time.time() - KEEP_DAYS * 86400
    write(path, {k: v for k, v in data.items() if v >= cutoff or k in keep})


def write(path, data):
    """Replace a JSON file whole, so a probe run beside another never reads
    half of one."""
    tmp = "%s.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as fh:
        json.dump(data, fh)
    os.replace(tmp, path)
