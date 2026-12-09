#!/usr/bin/env python3
"""Generate the Firefox enterprise policy (policies.json) for infijar.

Ported from Exegol's generate_policy.py (Wlayzz, Skilo, lap1nou) to pure
stdlib so the collection needs no pip packages: the addon GUIDs are scraped
from addons.mozilla.org at build time (GUIDs are the permanent ExtensionSettings
keys; the install URLs use the slugs and always fetch the latest xpi).

Usage:
  generate_firefox_policy.py --template policies.json.template \
      --output /usr/lib/firefox-esr/distribution/policies.json \
      [--addon foxyproxy-standard] ... [--pin foxyproxy-standard] ...
                              [--base-url https://addons.mozilla.org]
                              [--timeout 30] [--retries 5]
"""
import argparse
import json
import re
import sys
import time
import urllib.request

GUID_REGEX = re.compile(r'"guid":"([^"]+)"')


def fetch_addon_page(base_url: str, slug: str, timeout: int, retries: int) -> str:
    url = f"{base_url}/fr/firefox/addon/{slug}"
    last_error = None
    for _ in range(retries):
        try:
            with urllib.request.urlopen(url, timeout=timeout) as response:
                return response.read().decode("utf-8", errors="replace")
        except OSError as error:  # network blips: retry; give up after retries
            last_error = error
            time.sleep(10)
    raise SystemExit(
        f"could not fetch addon page for {slug} after {retries} attempts: {last_error}"
    )


def get_extension_id(base_url: str, slug: str, timeout: int, retries: int) -> str:
    page = fetch_addon_page(base_url, slug, timeout, retries)
    match = GUID_REGEX.search(page)
    if not match:
        raise SystemExit(f"could not find the extension guid for {slug}")
    return match.group(1)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--template", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--addon", action="append", default=[],
                        help="addon slug to install (repeatable)")
    parser.add_argument("--pin", action="append", default=[],
                        help="addon slug to pin to the navbar (repeatable)")
    parser.add_argument("--base-url", default="https://addons.mozilla.org")
    parser.add_argument("--timeout", type=int, default=30)
    parser.add_argument("--retries", type=int, default=5)
    args = parser.parse_args()

    if not args.addon:
        raise SystemExit("no addons requested; refusing to write an empty policy")

    with open(args.template, encoding="utf-8") as template_file:
        data = json.load(template_file)

    for slug in args.addon:
        guid = get_extension_id(args.base_url, slug, args.timeout, args.retries)
        settings = {
            "installation_mode": "normal_installed",
            "install_url": f"{args.base_url}/firefox/downloads/latest/{slug}/latest.xpi",
        }
        if slug in args.pin:
            # navbar = pinned in the toolbar; menupanel = the puzzle menu
            settings["default_area"] = "navbar"
        data["policies"]["ExtensionSettings"][guid] = settings

    with open(args.output, "w", encoding="utf-8") as output_file:
        json.dump(data, output_file, indent=2)
        output_file.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
