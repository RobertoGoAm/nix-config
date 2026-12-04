"""Vinted, read from its public search page.

Every Vinted purchase goes through its checkout and its buyer protection, 5%
plus 0.70 EUR, so every listing qualifies, and the Spanish catalogue also
shows sellers from other countries that ship here. Its JSON API wants a
session cookie; the search page does not, and draws each result as a card
whose label holds the title, brand, condition, price and the price with
protection:

    Nvidia RTX 3090 FE, marca: NVIDIA, estado: Muy bueno, 710.00 €, 746.20 €

The cards carry no date and no place, so the probe dates a listing by when it
first saw it. Vinted sits behind an anti-bot service; if that starts refusing
the page with a 403, the menu says so rather than going quiet.
"""

import html
import re
import urllib.error
import urllib.parse
import urllib.request

import common

SEARCH = "https://www.vinted.es/catalog?"
CARD = re.compile(
    r'<a href="/items/(\d+)-([^"?]*)[^"]*"[^>]*'
    r'data-testid="product-item-id-\1--overlay-link"[^>]*>(.*?)</a>', re.S)
LABEL = re.compile(r'title="([^"]*)"')
AMOUNT = re.compile(r"(\d[\d.,]*)\s*€")


def amount(text):
    """710.00, 1,200.00, 1.200,00 or 1.200 -- whichever the page used -- as a float.

    The last separator is the decimal one when one or two digits follow it;
    every other separator groups thousands.
    """
    cents = re.fullmatch(r"(.*?)[.,](\d{1,2})", text)
    if cents:
        return float(re.sub(r"[.,]", "", cents.group(1)) + "." + cents.group(2))
    return float(re.sub(r"[.,]", "", text))


def web_url(product, country=None):
    params = {"search_text": product["keywords"], "order": "newest_first"}
    if product.get("min_sale_price") is not None:
        params["price_from"] = str(product["min_sale_price"])
    if product.get("max_sale_price") is not None:
        params["price_to"] = str(product["max_sale_price"])
    return SEARCH + urllib.parse.urlencode(params)


def search(product, config, country=None):
    request = urllib.request.Request(web_url(product), headers={
        "user-agent": common.USER_AGENT,
        "accept": "text/html",
        "accept-language": "es-ES,es;q=0.9",
    })
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            page = response.read().decode("utf-8")
    except urllib.error.HTTPError as error:
        if error.code == 403:
            raise common.Blocked("Vinted: blocked by its bot check")
        raise

    found = []
    for item_id, slug, inner in CARD.findall(page):
        label = LABEL.search(inner)
        if not label:
            continue
        label = html.unescape(label.group(1))
        amounts = AMOUNT.findall(label)
        if not amounts:
            continue
        # The last two are the price and the price with protection; a card
        # without the second has the price last.
        price = amount(amounts[-2] if len(amounts) >= 2 else amounts[-1])
        title = re.split(r", (?:marca|estado|talla):", label)[0]
        title = re.sub(r"(,\s*\d[\d.,]*\s*€)+\s*$", "", title).strip()
        found.append({
            "id": "vinted:%s" % item_id,
            "title": title,
            "price": price,
            "currency": "EUR",
            "city": "",
            "country": "",
            "pickup": False,
            "created": None,
            "description": "",
            "url": "https://www.vinted.es/items/%s-%s" % (item_id, slug),
        })
    return found
