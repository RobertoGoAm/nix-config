"""Probe the second-hand platforms for the gear worth being told about.

Emits one JSON document on stdout; the renderer turns it into a menu section.
Run through `cached` in status.30s.sh at a long TTL -- a dozen searches every
thirty seconds would be both pointless and rude.

Each product in the searches file runs on each of its platforms, and on
Wallapop once per country. The searches go out side by side: the menu waits
for this probe, and one after another they would take most of a minute. A
platform module that sets INTERVAL searches no more often than that, and the
runs in between show its last answer, kept in secondhand-recent.json.

    probe.py            search, print the JSON
    probe.py hide ID    remember a listing the menu's "Hide this listing" was
                        clicked on
"""

import json
import os
import sys
import time
from concurrent.futures import ThreadPoolExecutor

# Siblings are imported by name. Python puts the script's directory on the
# path itself, except under -I; this keeps the probe working either way.
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))

import common  # noqa: E402
import milanuncios  # noqa: E402
import vinted  # noqa: E402
import wallapop  # noqa: E402

PLATFORMS = {
    "wallapop": wallapop,
    "milanuncios": milanuncios,
    "vinted": vinted,
}


def setting(product, config, key, default):
    """A product's own value for key, else the searches file's, else default."""
    return product.get(key, config.get(key, default))


def jobs(config):
    """(product, platform, country) for every search to run.

    country only means something on Wallapop, which has one site per country;
    the others run once.
    """
    for product in config.get("products", []):
        for platform in setting(product, config, "platforms", ["wallapop"]):
            if platform == "wallapop":
                for country in setting(product, config, "countries", ["ES"]):
                    yield product, platform, country
            else:
                yield product, platform, None


def hide(item_id):
    hidden = common.load(common.HIDDEN_FILE)
    hidden[item_id] = time.time()
    common.save(common.HIDDEN_FILE, hidden)


def main():
    if sys.argv[1:2] == ["hide"] and len(sys.argv) == 3:
        hide(sys.argv[2])
        return
    with open(common.CONFIG, encoding="utf-8") as fh:
        config = json.load(fh)
    hours = config.get("max_age_hours", 24)
    hidden = common.load(common.HIDDEN_FILE)
    seen = common.load(common.SEEN_FILE)
    now = time.time()

    todo, notes = [], []
    for product, platform, country in jobs(config):
        if platform in PLATFORMS:
            todo.append((product, platform, country))
        elif "Unknown platform: %s" % platform not in notes:
            notes.append("Unknown platform: %s" % platform)

    # A platform with an INTERVAL searches at most that often; until then its
    # searches answer with what they answered last time.
    recent = common.load(common.RECENT_FILE)
    kept = {}
    urls = [PLATFORMS[platform].web_url(product, country)
            for product, platform, country in todo]
    reused = {}
    for url, (product, platform, country) in zip(urls, todo):
        interval = getattr(PLATFORMS[platform], "INTERVAL", None)
        entry = recent.get(url)
        if interval and isinstance(entry, dict) and 0 <= now - entry.get("at", 0) < interval:
            reused[url] = entry

    def run(job):
        product, platform, country = job
        return PLATFORMS[platform].search(product, config, country)

    with ThreadPoolExecutor(max_workers=6) as pool:
        futures = {url: pool.submit(run, job)
                   for url, job in zip(urls, todo) if url not in reused}

    # Results are taken in the order the searches are listed, not the order
    # they finished, so when two searches share a listing -- an Italian
    # Wallapop search also returns Spanish sellers -- the same one keeps it.
    searches, items, failures, shown, current = [], [], 0, set(), set()
    for url, (product, platform, country) in zip(urls, todo):
        keyword = product["keywords"]
        searches.append({"keyword": keyword, "platform": platform, "country": country,
                         "url": url})
        entry = reused.get(url)
        if entry is None:
            try:
                entry = {"at": now, "found": futures[url].result()}
            except common.Blocked as reason:
                entry = {"at": now, "blocked": str(reason)}
            except Exception:
                # Anything at all: these are other people's sites, read as
                # they happen to be today, and one that changed must not
                # blank the rest. The count in the menu says how many went
                # missing.
                entry = {"at": now, "failed": True}
        if getattr(PLATFORMS[platform], "INTERVAL", None):
            kept[url] = entry
        if entry.get("blocked"):
            if entry["blocked"] not in notes:
                notes.append(entry["blocked"])
            continue
        if entry.get("failed") or not isinstance(entry.get("found"), list):
            failures += 1
            continue
        found = [dict(listing) for listing in entry["found"]]
        exclude = config.get("exclude", []) + product.get("exclude", [])
        for listing in found:
            listing_id = listing["id"]
            if listing_id in hidden or listing_id in shown:
                continue
            if not common.matches(listing["title"], keyword, exclude):
                continue
            created = listing.get("created")
            if created is None:
                created = seen.setdefault(listing_id, now)
                current.add(listing_id)
            if hours is not None and now - created > hours * 3600:
                continue
            shown.add(listing_id)
            listing.update(keyword=keyword, platform=platform)
            items.append(listing)

    if current:
        common.save(common.SEEN_FILE, seen, keep=current)
    # Only the searches still in the file: one that was edited or removed
    # leaves nothing behind.
    if kept != recent:
        common.write(common.RECENT_FILE, kept)
    items.sort(key=lambda i: i["price"])
    json.dump({"searches": searches, "items": items, "failures": failures, "notes": notes},
              sys.stdout)


if __name__ == "__main__":
    main()
