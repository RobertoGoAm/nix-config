"""eBay, through its official Browse API.

The website refuses scripts outright, so this is the only way in, and it is
the steadiest of the four: a documented API rather than a page read for its
data. Every purchase paid through eBay is covered by its Money Back
Guarantee, and deliveryCountry:ES keeps to sellers, Spanish or elsewhere in
Europe, who ship here.

The API wants an application token, made from a developer keyset's client id
and secret by the client-credentials grant. The keyset is free from
developer.ebay.com; its two halves live in nix-secrets' secrets.yaml as
ebay_client_id and ebay_client_secret, decrypted here with sops the way
wifi-setup does. A token lasts two hours and only 1,000 can be made a day, so
it is kept in a file and sops only runs when it has expired. Without the keys
the menu says so instead of counting failed searches.
"""

import base64
import json
import os
import shutil
import subprocess
import threading
import time
import urllib.parse
import urllib.request

import common

SECRETS = os.path.expanduser("~/.config/nix-secrets/secrets.yaml")
AGE_KEY = os.path.expanduser("~/.config/sops/age/system_keys.txt")
TOKEN_FILE = os.path.join(common.HOME, "ebay-token.json")
TOKEN_URL = "https://api.ebay.com/identity/v1/oauth2/token"
SEARCH_URL = "https://api.ebay.com/buy/browse/v1/item_summary/search?"
SCOPE = "https://api.ebay.com/oauth/api_scope"
_token_lock = threading.Lock()


class MissingKey(Exception):
    """No keyset to make a token from: a note in the menu, not a failure."""


def credential(name):
    sops = shutil.which("sops")
    if not sops:
        raise MissingKey("eBay: sops is not on the PATH")
    run = subprocess.run(
        [sops, "-d", "--extract", '["%s"]' % name, SECRETS],
        capture_output=True, text=True, timeout=30,
        env=dict(os.environ, SOPS_AGE_KEY_FILE=AGE_KEY))
    value = run.stdout.strip()
    if run.returncode != 0 or not value:
        raise MissingKey("eBay: no %s in secrets.yaml" % name)
    return value


def token():
    """A current application token, from the file or freshly made.

    The lock is for the searches running side by side: without it each would
    find the token expired and make its own.
    """
    with _token_lock:
        try:
            with open(TOKEN_FILE, encoding="utf-8") as fh:
                kept = json.load(fh)
            if kept["expires_at"] > time.time() + 300:
                return kept["access_token"]
        except (OSError, ValueError, KeyError, TypeError):
            pass
        pair = "%s:%s" % (credential("ebay_client_id"), credential("ebay_client_secret"))
        request = urllib.request.Request(
            TOKEN_URL,
            data=urllib.parse.urlencode({"grant_type": "client_credentials", "scope": SCOPE}).encode(),
            headers={
                "content-type": "application/x-www-form-urlencoded",
                "authorization": "Basic " + base64.b64encode(pair.encode()).decode(),
            })
        with urllib.request.urlopen(request, timeout=20) as response:
            body = json.loads(response.read().decode("utf-8"))
        kept = {"access_token": body["access_token"],
                "expires_at": time.time() + int(body.get("expires_in", 7200))}
        tmp = "%s.%d" % (TOKEN_FILE, os.getpid())
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(kept, fh)
        os.replace(tmp, TOKEN_FILE)
        return kept["access_token"]


def web_url(product, country=None):
    # _sop=10 is "newly listed".
    params = {"_nkw": product["keywords"], "_sop": "10"}
    if product.get("min_sale_price") is not None:
        params["_udlo"] = str(product["min_sale_price"])
    if product.get("max_sale_price") is not None:
        params["_udhi"] = str(product["max_sale_price"])
    return "https://www.ebay.es/sch/i.html?" + urllib.parse.urlencode(params)


def search(product, config, country=None):
    filters = ["deliveryCountry:ES"]
    low, high = product.get("min_sale_price"), product.get("max_sale_price")
    if low is not None or high is not None:
        filters += ["price:[%s..%s]" % ("" if low is None else low, "" if high is None else high),
                    "priceCurrency:EUR"]
    params = {"q": product["keywords"], "sort": "newlyListed", "limit": "50",
              "filter": ",".join(filters)}
    request = urllib.request.Request(SEARCH_URL + urllib.parse.urlencode(params), headers={
        "authorization": "Bearer " + token(),
        "x-ebay-c-marketplace-id": "EBAY_ES",
        "accept-language": "es-ES",
        "accept": "application/json",
    })
    with urllib.request.urlopen(request, timeout=20) as response:
        body = json.loads(response.read().decode("utf-8"))

    found = []
    for item in body.get("itemSummaries", []):
        # An auction's price is the current bid, not what it will sell for.
        options = item.get("buyingOptions") or []
        if "FIXED_PRICE" not in options and "BEST_OFFER" not in options:
            continue
        price = item.get("price") or {}
        location = item.get("itemLocation") or {}
        found.append({
            "id": "ebay:%s" % item.get("itemId", ""),
            "title": item.get("title", ""),
            "price": float(price.get("value") or 0),
            "currency": price.get("currency", "EUR"),
            "city": location.get("city") or "",
            "country": location.get("country", ""),
            "pickup": False,
            "created": common.epoch(item.get("itemCreationDate")),
            "description": " ".join((item.get("shortDescription") or "").split()),
            "url": item.get("itemWebUrl", ""),
        })
    return found
