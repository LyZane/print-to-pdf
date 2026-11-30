#!/usr/bin/env python3
import argparse
import html
import json
import os
import re
import shutil
from datetime import date
from pathlib import Path
from urllib.parse import quote

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Website"
OUTPUT = SOURCE / "dist"
APP_STORE_URL = os.environ.get(
    "APP_STORE_URL",
    "macappstore://search.itunes.apple.com/WebObjects/MZSearch.woa/wa/search?term=Print%20To%20PDF",
)
DEFAULT_SITE_URL = "https://lyzane.github.io/print-to-pdf"
LOCALES = {
    "en": ("en", "en_US", "English"),
    "zh-Hans": ("zh-Hans", "zh_CN", "简体中文"),
    "zh-Hant": ("zh-Hant", "zh_TW", "繁體中文"),
    "ja": ("ja", "ja_JP", "日本語"),
    "ko": ("ko", "ko_KR", "한국어"),
    "fr": ("fr", "fr_FR", "Français"),
    "de": ("de", "de_DE", "Deutsch"),
    "es": ("es", "es_ES", "Español"),
    "pt-BR": ("pt-BR", "pt_BR", "Português (Brasil)"),
    "it": ("it", "it_IT", "Italiano"),
    "ru": ("ru", "ru_RU", "Русский"),
    "ar": ("ar", "ar_SA", "العربية"),
    "nl": ("nl", "nl_NL", "Nederlands"),
    "pl": ("pl", "pl_PL", "Polski"),
    "tr": ("tr", "tr_TR", "Türkçe"),
    "th": ("th", "th_TH", "ไทย"),
    "vi": ("vi", "vi_VN", "Tiếng Việt"),
    "id": ("id", "id_ID", "Bahasa Indonesia"),
    "hi": ("hi", "hi_IN", "हिन्दी"),
}
TOKEN = re.compile(r"\{\{([a-z][a-z0-9_.]+)\}\}")


def load_catalog() -> tuple[dict, dict]:
    translations = json.loads((SOURCE / "translations.json").read_text(encoding="utf-8"))
    app_catalog = json.loads((ROOT / "Resources" / "Localizations.json").read_text(encoding="utf-8"))
    expected_locales = set(LOCALES)
    if set(translations["locales"]) != expected_locales:
        raise ValueError("Website locale list does not match the 19 app languages")
    template = (SOURCE / "template.html").read_text(encoding="utf-8")
    required = {key for key in TOKEN.findall(template) if not key.startswith("app.")}
    special = {
        "html_lang", "direction", "canonical", "prefix", "hreflang", "og_locale", "site_url",
        "json_ld", "language_name", "language_links", "language_chips",
        "locale", "app_store_url",
    }
    required -= special
    for key, values in translations["strings"].items():
        if set(values) != expected_locales:
            raise ValueError(f"{key}: incomplete website translations")
        if any(not value.strip() for value in values.values()):
            raise ValueError(f"{key}: empty website translation")
    missing = required - set(translations["strings"])
    unused = set(translations["strings"]) - required
    if missing or unused:
        raise ValueError(f"Website catalog mismatch: missing={sorted(missing)}, unused={sorted(unused)}")
    for key in {key[4:] for key in TOKEN.findall(template) if key.startswith("app.")}:
        if key not in app_catalog["strings"]:
            raise ValueError(f"Missing app string: {key}")
    return translations["strings"], app_catalog["strings"]


def hreflang_links(site_url: str) -> str:
    lines = [f'  <link rel="alternate" hreflang="x-default" href="{site_url}/">']
    for locale, (html_lang, _, _) in LOCALES.items():
        lines.append(f'  <link rel="alternate" hreflang="{html_lang}" href="{site_url}/{quote(locale)}/">')
    return "\n".join(lines)


def render(site_url: str) -> None:
    strings, app_strings = load_catalog()
    template = (SOURCE / "template.html").read_text(encoding="utf-8")
    root_template = (SOURCE / "root.html").read_text(encoding="utf-8")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    assets = OUTPUT / "assets"
    assets.mkdir(exist_ok=True)
    for name in ("styles.css", "site.js", "social-card.png"):
        shutil.copy2(SOURCE / name, assets / name)
    shutil.copy2(ROOT / "Assets" / "icon.svg", assets / "icon.svg")
    shutil.copy2(ROOT / "Assets" / "icon-1024.png", assets / "icon-1024.png")

    for locale, (html_lang, og_locale, native_name) in LOCALES.items():
        canonical = f"{site_url}/{quote(locale)}/"
        direction = "rtl" if locale == "ar" else "ltr"
        language_links = "\n".join(
            f'            <a href="../{code}/" lang="{meta[0]}" hreflang="{meta[0]}"'
            + (' aria-current="page">' if code == locale else ">")
            + html.escape(meta[2]) + "</a>"
            for code, meta in LOCALES.items()
        )
        language_chips = "\n".join(
            f'        <a href="../{code}/" lang="{meta[0]}" hreflang="{meta[0]}"'
            + (' aria-current="page">' if code == locale else ">")
            + html.escape(meta[2]) + "</a>"
            for code, meta in LOCALES.items()
        )
        json_ld = json.dumps({
            "@context": "https://schema.org",
            "@type": "SoftwareApplication",
            "name": "Print To PDF",
            "operatingSystem": "macOS 13.0 or later",
            "applicationCategory": "UtilitiesApplication",
            "description": strings["meta.description"][locale],
            "downloadUrl": APP_STORE_URL,
            "url": canonical,
            "inLanguage": html_lang,
            "availableLanguage": [meta[0] for meta in LOCALES.values()],
        }, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
        values = {
            "html_lang": html_lang,
            "direction": direction,
            "canonical": canonical,
            "prefix": "../",
            "hreflang": hreflang_links(site_url),
            "og_locale": og_locale,
            "site_url": site_url,
            "json_ld": json_ld,
            "language_name": native_name,
            "language_links": language_links,
            "language_chips": language_chips,
            "locale": locale,
            "app_store_url": APP_STORE_URL,
        }

        def replace(match: re.Match) -> str:
            key = match.group(1)
            if key in values:
                return values[key]
            if key.startswith("app."):
                return html.escape(app_strings[key[4:]][locale])
            return html.escape(strings[key][locale])

        page = TOKEN.sub(replace, template)
        destination = OUTPUT / locale
        destination.mkdir(exist_ok=True)
        (destination / "index.html").write_text(page, encoding="utf-8")

    root_page = root_template.replace("{{hreflang}}", hreflang_links(site_url))
    (OUTPUT / "index.html").write_text(root_page, encoding="utf-8")
    today = date.today().isoformat()
    urls = [f"{site_url}/"] + [f"{site_url}/{quote(locale)}/" for locale in LOCALES]
    sitemap = ['<?xml version="1.0" encoding="UTF-8"?>', '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">']
    for url in urls:
        sitemap.extend([f"  <url><loc>{html.escape(url)}</loc><lastmod>{today}</lastmod></url>"])
    sitemap.append("</urlset>")
    (OUTPUT / "sitemap.xml").write_text("\n".join(sitemap) + "\n", encoding="utf-8")
    (OUTPUT / "robots.txt").write_text(f"User-agent: *\nAllow: /\n\nSitemap: {site_url}/sitemap.xml\n", encoding="utf-8")


def check() -> None:
    load_catalog()
    root_file = OUTPUT / "index.html"
    if not root_file.exists():
        raise ValueError("Website has not been built")
    for locale, (html_lang, _, _) in LOCALES.items():
        page = (OUTPUT / locale / "index.html").read_text(encoding="utf-8")
        if f'<html lang="{html_lang}"' not in page:
            raise ValueError(f"{locale}: incorrect HTML language")
        if page.count('rel="alternate" hreflang=') != 20:
            raise ValueError(f"{locale}: incomplete hreflang links")
        if page.count('class="language-menu"') != 1 or page.count('aria-current="page"') < 2:
            raise ValueError(f"{locale}: incomplete language navigation")
        if TOKEN.search(page):
            raise ValueError(f"{locale}: unresolved template token")
        if 'dir="rtl"' in page and locale != "ar":
            raise ValueError(f"{locale}: unexpected RTL direction")
    for asset in ("styles.css", "site.js", "icon.svg", "icon-1024.png", "social-card.png"):
        if not (OUTPUT / "assets" / asset).is_file():
            raise ValueError(f"Missing asset: {asset}")
    if not (OUTPUT / "sitemap.xml").is_file() or not (OUTPUT / "robots.txt").is_file():
        raise ValueError("Missing SEO files")
    print(f"PASS: {len(LOCALES)} localized pages, language navigation, metadata, assets, sitemap, and robots.txt")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--site-url", default=os.environ.get("SITE_URL", DEFAULT_SITE_URL))
    args = parser.parse_args()
    if args.check:
        check()
    else:
        render(args.site_url.rstrip("/"))
        check()
        print(f"Built website: {OUTPUT}")


if __name__ == "__main__":
    main()
