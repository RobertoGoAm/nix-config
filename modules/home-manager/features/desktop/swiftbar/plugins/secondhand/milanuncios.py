"""Milanuncios, with Milanuncios Express only.

There is no public API, but the search page carries its results as data:
window.__INITIAL_PROPS__ = JSON.parse("...") -- a JSON string holding JSON --
with the listings under adListPagination.adList.ads. One GET and two
json.loads read it. orden=date sorts newest first; desde and hasta are the
price range.

Express is what protects the buyer: the money is held until the item has
arrived and been checked, for 7% capped at 30 EUR. A listing offers it when it
is shippable with shippingType "maexpress", and its page then reads "Comprar:
con envío y pago seguros". No other shipping type turned up across several
searches; any that does is dropped. sellType "demand" is a wanted ad, and a
keyword search returns plenty of those too.
"""

import json
import re
import urllib.parse
import urllib.request

import common

SEARCH = "https://www.milanuncios.com/anuncios/?"
# Seconds between searches, longer than the probe's quarter hour: Milanuncios
# answers a run of searches with its bot check, and the probe shows the last
# answer in between.
INTERVAL = 3600
PROPS = re.compile(r'window\.__INITIAL_PROPS__\s*=\s*JSON\.parse\((".*?")\);?\s*</script>', re.S)


def web_url(product, country=None):
    params = {"s": product["keywords"], "orden": "date"}
    if product.get("min_sale_price") is not None:
        params["desde"] = str(product["min_sale_price"])
    if product.get("max_sale_price") is not None:
        params["hasta"] = str(product["max_sale_price"])
    return SEARCH + urllib.parse.urlencode(params)


def search(product, config, country=None):
    request = urllib.request.Request(web_url(product), headers={
        "user-agent": common.USER_AGENT,
        "accept": "text/html",
        "accept-language": "es-ES,es;q=0.9",
    })
    with urllib.request.urlopen(request, timeout=20) as response:
        html = response.read().decode("utf-8")
    match = PROPS.search(html)
    if not match:
        # A burst of searches -- a few in a minute or two -- gets a bot check
        # titled "Pardon Our Interruption" in place of the results.
        if "Pardon Our Interruption" in html:
            raise common.Blocked("Milanuncios: blocked by its bot check")
        raise ValueError("milanuncios: no __INITIAL_PROPS__ in the search page")
    props = json.loads(json.loads(match.group(1)))

    found = []
    for ad in props["adListPagination"]["adList"]["ads"]:
        if ad.get("sellType") != "supply":
            continue
        if not (ad.get("isShippable") and ad.get("shippingType") == "maexpress"):
            continue
        # "RELEASED" when it is not reserved.
        if "RESERV" in str(ad.get("isReserved", "")).upper():
            continue
        city = ((ad.get("location") or {}).get("city") or {}).get("name", "")
        found.append({
            "id": "milanuncios:%s" % ad.get("id", ""),
            "title": ad.get("title", ""),
            "price": ((ad.get("price") or {}).get("cashPrice") or {}).get("value", 0),
            "currency": "EUR",
            "city": city,
            "country": "ES",
            "pickup": False,
            # publishDate, not sortDate: renewing an old ad moves sortDate,
            # and a renewed ad is not a new one.
            "created": common.epoch(ad.get("publishDate")),
            "description": " ".join((ad.get("description") or "").split()),
            "url": "https://www.milanuncios.com" + ad.get("url", ""),
        })
    return found
