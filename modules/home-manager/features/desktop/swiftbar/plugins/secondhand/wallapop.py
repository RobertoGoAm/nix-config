"""Wallapop, in Spain and Italy.

The endpoint moved. Until some point in 2026 a single GET to
/api/v3/search?keywords=... returned the results; it now 400s for every shape
of request, which reads exactly like an API that started rejecting unsigned
clients. It did not. The search was split in two -- /api/v3/search/components
returns a search_id for the tracking pipeline, /api/v3/search/section returns
the items -- and only the first half kept the old path. Calling
/search/section directly works and does not need the search_id at all.

Two more things changed with it: X-AppVersion has to be current (85500 is
refused), and the items moved from data.section.payload.items up to
data.section.items.
"""

import json
import math
import os
import threading
import urllib.parse
import urllib.request
import uuid

import common

DEVICE_ID_FILE = os.path.join(common.HOME, "wallapop-device-id")
_device_lock = threading.Lock()

# Where each country's searches are centred: Valencia and Rome. Wallapop sorts
# by distance from here even when order_by says otherwise, and shipping-only
# results still come back for the whole country, so the point only has to be
# inside it. A "pickup" point in the searches file takes Spain's place, as that
# is where it is. Portugal needs no entry: a Spanish search already returns
# Portuguese sellers, while an Italian one has to be asked for.
CENTRES = {
    "ES": ("39.4676", "-0.3771"),
    "IT": ("41.9028", "12.4964"),
}


def device_id():
    """A stable random UUID for this install.

    Wallapop wants an X-DeviceID and does not care what it is, but it does
    notice a new one on every request. Generated once and kept out of the
    repository: the value from a browser session identifies a real account.
    The lock is for the first run, when the Spanish and Italian searches
    would otherwise each make one.
    """
    with _device_lock:
        try:
            with open(DEVICE_ID_FILE) as fh:
                value = fh.read().strip()
            if value:
                return value
        except OSError:
            pass
        value = str(uuid.uuid4())
        os.makedirs(os.path.dirname(DEVICE_ID_FILE), exist_ok=True)
        with open(DEVICE_ID_FILE, "w") as fh:
            fh.write(value)
        return value


HEADERS = {
    "accept": "application/json, text/plain, */*",
    "accept-language": "es,en;q=0.9",
    "deviceos": "0",
    "origin": "https://es.wallapop.com",
    "referer": "https://es.wallapop.com/",
    # Refused if stale. Bump it when searches start coming back empty for
    # everything at once -- that is what an expired client version looks like.
    "x-appversion": "826800",
    "x-deviceos": "0",
    "user-agent": common.USER_AGENT,
}


def km_between(lat1, lon1, lat2, lon2):
    """Great-circle distance, which is close enough to the road at a few km."""
    lat1, lon1, lat2, lon2 = map(math.radians, (lat1, lon1, lat2, lon2))
    a = (math.sin((lat2 - lat1) / 2) ** 2
         + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2)
    return 6371 * 2 * math.asin(math.sqrt(a))


def pickup_km(item, pickup):
    """How far a listing is from the pickup point, or None when unknown."""
    location = item.get("location") or {}
    if not pickup or location.get("latitude") is None or location.get("longitude") is None:
        return None
    return km_between(float(pickup["latitude"]), float(pickup["longitude"]),
                      float(location["latitude"]), float(location["longitude"]))


def deliverable(item, pickup):
    """Whether the listing can reach me: shipped, or near enough to collect.

    The item can be shippable while its seller has turned shipping off, and
    then it is pickup only. Pickup is fine within the pickup point's km and
    nowhere else.
    """
    shipping = item.get("shipping") or {}
    if shipping.get("item_is_shippable") and shipping.get("user_allows_shipping"):
        return True
    km = pickup_km(item, pickup)
    return km is not None and km <= float(pickup.get("km", 0))


def web_url(product, country="ES"):
    """The page a human would have searched, for the "Buscar" rows.

    Each country has its own site, and the search there is the one that shows
    its sellers. The listings themselves open on the Spanish site whatever
    country they are in, which keeps them on the Spanish account.
    """
    params = {"keywords": product["keywords"], "filters_source": "quick_filters",
              "order_by": product.get("order_by", "newest")}
    for key in ("min_sale_price", "max_sale_price"):
        if product.get(key) is not None:
            params[key] = str(product[key])
    return "https://%s.wallapop.com/app/search?%s" % (
        country.lower(), urllib.parse.urlencode(params))


def search(product, config, country="ES"):
    pickup = config.get("pickup")
    if country == "ES" and pickup:
        latitude, longitude = str(pickup["latitude"]), str(pickup["longitude"])
    else:
        latitude, longitude = CENTRES[country]
    params = {
        "keywords": product["keywords"],
        "source": "quick_filters",
        "order_by": product.get("order_by", "newest"),
        "latitude": latitude,
        "longitude": longitude,
        "search_country": country,
        "section_type": "organic_search_results",
    }
    for key in ("min_sale_price", "max_sale_price"):
        if product.get(key) is not None:
            params[key] = str(product[key])

    url = "https://api.wallapop.com/api/v3/search/section?" + urllib.parse.urlencode(params)
    headers = dict(HEADERS, **{"x-deviceid": device_id()})
    request = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(request, timeout=20) as response:
        body = json.loads(response.read().decode("utf-8"))

    found = []
    for item in body["data"]["section"]["items"]:
        if (item.get("reserved") or {}).get("flag") or not deliverable(item, pickup):
            continue
        location = item.get("location") or {}
        price = item.get("price") or {}
        # time_filter=today is still accepted, but it changes the ranking as
        # well as the cutoff and came back with *more* rows than the
        # unfiltered search. created_at, epoch milliseconds, needs no
        # interpretation, so the age filter is done on it instead.
        created = item.get("created_at")
        found.append({
            "id": str(item.get("id", "")),
            "title": item.get("title", ""),
            "price": price.get("amount", 0),
            "currency": price.get("currency", "EUR"),
            "city": location.get("city", ""),
            "country": location.get("country_code", ""),
            "pickup": not deliverable(item, None),
            "created": created / 1000.0 if created else None,
            "description": " ".join((item.get("description") or "").split()),
            "url": "https://es.wallapop.com/item/%s" % item.get("web_slug", ""),
        })
    return found
