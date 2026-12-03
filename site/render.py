#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2026 Cruxbit Labs
"""Renders the landing page once per language (site/build.sh runs it).

    python3 site/render.py <out> <version>

site/index.html is the template; site/i18n/<code>.json holds each language's strings (en.json is the source, and
the fallback for a key a translation lacks); site/i18n/languages.json lists the languages and the folder each goes
in (English at the root). A translation whose HTML tags differ from the English ones for a key stops the build: a
dropped </a> or <code> would break the page. SITE_URL overrides the published address used in canonical and
hreflang links.
"""
import html
import json
import os
import re
import sys

here = os.path.dirname(os.path.abspath(__file__))
out, version = sys.argv[1], sys.argv[2]
site = os.environ.get("SITE_URL", "https://cruxbitlabs.github.io/agent-bridge/").rstrip("/") + "/"
TAG = re.compile(r"</?[a-zA-Z][^>]*>")


def load(name):
    with open(os.path.join(here, "i18n", name), encoding="utf-8") as f:
        return json.load(f)


template = open(os.path.join(here, "index.html"), encoding="utf-8").read()
languages = load("languages.json")
en = load("en.json")
strings, problems = {}, []
for lang in languages:
    code = lang["code"]
    path = os.path.join(here, "i18n", code + ".json")
    if not os.path.exists(path):
        print(f"render: no i18n/{code}.json yet, {lang['name']} left out", file=sys.stderr)
        continue
    s = load(code + ".json")
    for k, v in en.items():
        if k not in s:
            print(f"render: {code} lacks '{k}', English used", file=sys.stderr)
            s[k] = v
        elif TAG.findall(s[k]) != TAG.findall(v) or s[k].count("{{r}}") != v.count("{{r}}"):
            problems.append(f"{code}.{k}: its HTML tags or links differ from the English ones")
    for k in s.keys() - en.keys():
        print(f"render: {code} has '{k}', which en.json doesn't: ignored", file=sys.stderr)
    strings[code] = s
if problems:
    sys.exit("render: " + "\n  ".join(["fix these translations:"] + problems))
present = [l for l in languages if l["code"] in strings]


def page_url(lang):
    return site + (lang["dir"] + "/" if lang["dir"] else "")


def rel(lang):  # from a page to the site's root
    return "../" if lang["dir"] else ""


def home(lang):  # a language's page, from the root
    return (lang["dir"] + "/" if lang["dir"] else "") + "index.html"


alternates = "\n".join(
    [f'<link rel="alternate" hreflang="{l["code"]}" href="{page_url(l)}">' for l in present]
    + [f'<link rel="alternate" hreflang="x-default" href="{site}">'])

# for the English page: the strings of the bar that offers a visitor's own language (site.js shows it)
offer = {l["code"]: {"href": home(l), "text": strings[l["code"]]["suggest_text"], "go": strings[l["code"]]["suggest_go"],
                     "close": strings[l["code"]]["suggest_close"]} for l in present if l["dir"]}
offer_html = ('<div class="lang-offer" hidden></div>\n<script type="application/json" id="lang-offer">'
              + json.dumps(offer, ensure_ascii=False).replace("</", "<\\/") + "</script>")

GLOBE = ('<svg viewBox="0 0 16 16" width="16" height="16" aria-hidden="true"><path fill="currentColor" d="M8 0a8 8 0 1 1 0 '
         '16A8 8 0 0 1 8 0ZM5.78 8.75a9.64 9.64 0 0 0 1.363 4.177c.255.426.542.832.857 1.215.245-.296.551-.705.857-1.215A9.64 '
         '9.64 0 0 0 10.22 8.75Zm4.44-1.5a9.64 9.64 0 0 0-1.363-4.177c-.307-.51-.612-.919-.857-1.215a9.927 9.927 0 0 0-.857 '
         '1.215A9.64 9.64 0 0 0 5.78 7.25Zm-5.944 1.5H1.543a6.507 6.507 0 0 0 4.666 5.5c-.123-.181-.24-.365-.352-.552-.715-'
         '1.192-1.437-2.874-1.581-4.948Zm-2.733-1.5h2.733c.144-2.074.866-3.756 1.58-4.948.12-.197.237-.381.353-.552a6.507 '
         '6.507 0 0 0-4.666 5.5Zm10.181 1.5c-.144 2.074-.866 3.756-1.58 4.948-.12.197-.237.381-.353.552a6.507 6.507 0 0 0 '
         '4.666-5.5Zm2.733-1.5a6.507 6.507 0 0 0-4.666-5.5c.123.181.24.365.353.552.714 1.192 1.436 2.874 1.58 4.948Z"/></svg>')

count = 0
for lang in present:
    s, r = strings[lang["code"]], rel(lang)
    items = "".join(
        f'<li><a href="{r}{home(l)}" hreflang="{l["code"]}" lang="{l["code"]}"'
        + (' aria-current="true"' if l is lang else "") + f'>{l["name"]}</a></li>' for l in present)
    menu = (f'<details class="lang-menu"><summary aria-label="{html.escape(s["lang_label"])}: {lang["name"]}">{GLOBE}'
            f'<span>{lang["name"]}</span></summary><ul>{items}</ul></details>') if len(present) > 1 else ""
    page = template
    for k, v in s.items():
        # plain strings may land in attributes: escape them; strings with markup are only used as element content
        page = page.replace("{{" + k + "}}", v if "<" in v else html.escape(v, quote=True))
    jsonld = {"@context": "https://schema.org", "@type": "SoftwareApplication", "name": "agent-bridge",
              "applicationCategory": "DeveloperApplication", "keywords": s["meta_keywords"], "operatingSystem": "macOS, Windows, Linux",
              "softwareVersion": version, "description": s["meta_description"], "url": page_url(lang),
              "inLanguage": lang["code"], "license": "https://www.gnu.org/licenses/agpl-3.0.html",
              "offers": {"@type": "Offer", "price": "0", "priceCurrency": "USD"},
              "codeRepository": "https://github.com/cruxbitlabs/agent-bridge",
              "author": {"@type": "Organization", "name": "Cruxbit Labs"}, "image": site + "assets/og.png"}
    jsonld_html = ('<script type="application/ld+json">' + json.dumps(jsonld, ensure_ascii=False).replace("</", "<\\/")
                   + "</script>")
    fill = {"jsonld": jsonld_html, "r": r, "lang": lang["code"], "version": version, "url": page_url(lang), "site": site,
            "home": home(lang), "alternates": alternates, "langmenu": menu, "og_locale": lang["og"],
            "suggest": offer_html if not lang["dir"] and offer else ""}
    for k, v in fill.items():
        page = page.replace("{{" + k + "}}", v)
    left = sorted(set(re.findall(r"\{\{[a-z_0-9]+\}\}", page)))
    if left:
        sys.exit(f"render: {lang['code']}: nothing fills {', '.join(left)}")
    folder = os.path.join(out, lang["dir"]) if lang["dir"] else out
    os.makedirs(folder, exist_ok=True)
    with open(os.path.join(folder, "index.html"), "w", encoding="utf-8", newline="\n") as f:
        f.write(page)
    count += 1
# robots.txt and a sitemap: every language's landing page (with its alternates) and every docs page
docs = sorted(f[:-3] for f in os.listdir(os.path.join(here, "..", "docs")) if f.endswith(".md"))
alts = "".join(f'<xhtml:link rel="alternate" hreflang="{l["code"]}" href="{page_url(l)}"/>' for l in present)
urls = [f"<url><loc>{page_url(l)}</loc>{alts}<changefreq>weekly</changefreq><priority>1.0</priority></url>" for l in present]
urls += [f"<url><loc>{site}docs/{'index' if d == 'README' else d}.html</loc><changefreq>weekly</changefreq><priority>0.7</priority></url>"
         for d in docs]
NL = "\n"
with open(os.path.join(out, "sitemap.xml"), "w", encoding="utf-8", newline=NL) as f:
    f.write('<?xml version="1.0" encoding="UTF-8"?>' + NL
            + '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">' + NL
            + NL.join(urls) + NL + "</urlset>" + NL)
with open(os.path.join(out, "robots.txt"), "w", encoding="utf-8", newline=NL) as f:
    f.write("User-agent: *" + NL + "Allow: /" + NL + NL + f"Sitemap: {site}sitemap.xml" + NL)
print(f"render: the landing page in {count} language(s): {', '.join(l['code'] for l in present)}")
