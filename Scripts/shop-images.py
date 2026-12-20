#!/usr/bin/env python3
"""Sets each Stripe product's image to the one web/shop.html shows on its
Payment Link, so the checkout page shows the sticker the shop showed.

web/shop.html is the only mapping: an <a href="https://buy.stripe.com/...">
that holds an <img> ties that link's products to that image. The image URL
carries the file's SHA-256 as ?v=, so a changed sticker gets a new URL and
Stripe cannot keep a cached copy of the old one.

Run by .github/workflows/web.yml after the production deploy, with
STRIPE_SECRET_KEY: a restricted key that can read Payment Links and write
Products.
"""
import hashlib
import html.parser
import json
import os
import pathlib
import sys
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
PAGE = ROOT / "web" / "shop.html"
PAGE_URL = "https://typeme.it/shop"
BUY = "https://buy.stripe.com/"
STRIPE = "https://api.stripe.com/v1"
# Stripe's largest page size for list calls.
STRIPE_PAGE = 100
# typeme.it answers urllib's default user agent with a 403.
USER_AGENT = "typemeit-ci"


class BuyImages(html.parser.HTMLParser):
    """Collects the image src inside each buy.stripe.com link."""

    def __init__(self):
        super().__init__()
        self.open_link = None
        self.image_by_link = {}

    def handle_starttag(self, tag, attrs):
        attributes = dict(attrs)
        if tag == "a" and attributes.get("href", "").startswith(BUY):
            self.open_link = attributes["href"]
        elif tag == "img" and self.open_link:
            self.image_by_link[self.open_link] = attributes["src"]

    def handle_endtag(self, tag):
        if tag == "a":
            self.open_link = None


def stripe(path, form=None):
    request = urllib.request.Request(
        f"{STRIPE}/{path}",
        data=urllib.parse.urlencode(form).encode() if form else None,
        headers={"Authorization": f"Bearer {os.environ['STRIPE_SECRET_KEY']}"},
    )
    try:
        with urllib.request.urlopen(request) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        sys.exit(f"stripe {path}: {error.code} {error.read().decode()}")


def payment_link_ids():
    """Every active Payment Link's id, by its buy.stripe.com URL."""
    id_by_url = {}
    query = {"limit": STRIPE_PAGE, "active": "true"}
    while True:
        page = stripe("payment_links?" + urllib.parse.urlencode(query))
        for link in page["data"]:
            id_by_url[link["url"]] = link["id"]
        if not page["has_more"]:
            return id_by_url
        query["starting_after"] = page["data"][-1]["id"]


def live_image_url(src):
    """The deployed image's URL, once the site serves the committed file."""
    digest = hashlib.sha256((PAGE.parent / src).read_bytes()).hexdigest()
    image_url = f"{urllib.parse.urljoin(PAGE_URL, src)}?v={digest}"
    request = urllib.request.Request(image_url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(request) as response:
        if hashlib.sha256(response.read()).hexdigest() != digest:
            sys.exit(f"{image_url} does not serve the committed {src}")
    return image_url


def main():
    page = BuyImages()
    page.feed(PAGE.read_text())
    link_ids = payment_link_ids()
    for buy_url, src in page.image_by_link.items():
        if buy_url not in link_ids:
            sys.exit(f"{buy_url} is not an active Payment Link")
        image_url = live_image_url(src)
        for line_item in stripe(f"payment_links/{link_ids[buy_url]}/line_items")["data"]:
            product = stripe(f"products/{line_item['price']['product']}")
            if product["images"] == [image_url]:
                print(f"{product['name']}: already {src}")
                continue
            stripe(f"products/{product['id']}", {"images[0]": image_url})
            print(f"{product['name']}: set to {src}")


if __name__ == "__main__":
    main()
