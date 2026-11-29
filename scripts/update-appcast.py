#!/usr/bin/env python3
"""Insert or replace a release item in appcast.xml (the Sparkle update feed).

Usage: update-appcast.py --version 0.2.0 --build 48 --length 12345678 \\
         --sig BASE64EDDSA --url https://github.com/.../Dhikr-0.2.0.zip

The feed lives at the repo root and is served to Sparkle clients via
raw.githubusercontent.com — items are newest-first. Re-running for the same
version replaces its item (idempotent retry after a failed release).
"""
import argparse, re, sys, xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

APPCAST = Path(__file__).resolve().parent.parent / "appcast.xml"

p = argparse.ArgumentParser()
p.add_argument("--version", required=True)
p.add_argument("--build", required=True)
p.add_argument("--length", required=True)
p.add_argument("--sig", required=True)
p.add_argument("--url", required=True)
args = p.parse_args()

pub_date = datetime.now(timezone.utc).strftime("%a, %d %b %Y %H:%M:%S +0000")

item = f"""    <item>
      <title>{args.version}</title>
      <pubDate>{pub_date}</pubDate>
      <sparkle:version>{args.build}</sparkle:version>
      <sparkle:shortVersionString>{args.version}</sparkle:shortVersionString>
      <enclosure url="{args.url}" sparkle:edSignature="{args.sig}" length="{args.length}" type="application/octet-stream"/>
    </item>
"""

xml = APPCAST.read_text()

# replace an existing item for this version (retry of a failed release)
pattern = re.compile(
    r"    <item>\s*\n      <title>" + re.escape(args.version) + r"</title>.*?\n    </item>\n",
    re.S,
)
if pattern.search(xml):
    xml = pattern.sub(item, xml)
    print(f"appcast: replaced existing item for {args.version}")
else:
    anchor = "    <language>en</language>\n"
    if anchor not in xml:
        sys.exit("appcast.xml malformed: no channel anchor found")
    xml = xml.replace(anchor, anchor + item, 1)
    print(f"appcast: inserted item for {args.version} (build {args.build})")

# never write back invalid XML — a broken feed silently kills update checks
ET.fromstring(xml)
APPCAST.write_text(xml)
print("appcast: XML validated")
