#!/usr/bin/env python3
"""What's new for one version, from whatsnew.json — used by release.sh.

  whatsnew.py check <v>        fails unless <v> has an entry with items (in both languages)
  whatsnew.py markdown <v>     the GitHub release notes (English, then Hebrew)
  whatsnew.py html <v> <he|en> the notes for Sparkle's update window (an appcast <description>)
"""
import html, json, os, sys

def entry(v):
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "whatsnew.json"), encoding="utf-8") as f:
        for e in json.load(f)["versions"]:
            if e["version"] == v:
                return e
    return None

def main():
    cmd, v = sys.argv[1], sys.argv[2]
    e = entry(v)
    if cmd == "check":
        if not e or not e.get("items"):
            sys.exit(f"whatsnew.json has no entry for {v}: add what's new for people who update (Hebrew and English)")
        for i in e["items"]:
            if not (i.get("he", "").strip() and i.get("en", "").strip() and i.get("icon", "").strip()):
                sys.exit(f"whatsnew.json {v}: every item needs icon, he and en")
        return
    items = e["items"]
    if cmd == "markdown":
        print("## What's new\n")
        print("\n".join(f"- {i['en']}" for i in items))
        print('\n<div dir="rtl">\n\n## מה חדש\n')
        print("\n".join(f"- {i['he']}" for i in items))
        print("\n</div>")
    elif cmd == "html":
        lang = sys.argv[3]
        d = ' dir="rtl"' if lang == "he" else ""
        lis = "".join(f"<li>{html.escape(i[lang])}</li>" for i in items)
        print(f'<div{d} style="font-family:-apple-system;font-size:13px"><ul>{lis}</ul></div>')
    else:
        sys.exit(f"unknown command {cmd}")

main()
