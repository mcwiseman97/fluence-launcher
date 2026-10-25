#!/usr/bin/env python3
"""Builds App/Resources/WebRef/{curated,features}.json.

    python3 build.py [path/to/web-features/data.json]

The features file is a compact copy of the web-features dataset (https://github.com/web-platform-dx/web-features),
which is where MDN gets its Baseline badges. The app can re-download and rebuild it itself (Web Reference > Update);
this script just produces the copy that ships inside the app.
"""
import json, os, re, sys
from curated_html import HTML
from curated_css import CSS
from curated_js import JS
from curated_outdated import OUTDATED

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
OUT = os.path.join(ROOT, "App", "Resources", "WebRef")
import tempfile, urllib.request
if len(sys.argv) > 1:
    src = sys.argv[1]
else:
    src = os.path.join(tempfile.gettempdir(), "web-features-data.json")
    print("downloading web-features…")
    urllib.request.urlretrieve("https://cdn.jsdelivr.net/npm/web-features@latest/data.json", src)
    with urllib.request.urlopen("https://cdn.jsdelivr.net/npm/web-features@latest/package.json") as r:
        open(os.path.join(tempfile.gettempdir(), "web-features-version.txt"), "w").write(json.load(r)["version"])
data = json.load(open(src))
features = data["features"]

def kind(f):
    counts = {"html": 0, "css": 0, "js": 0, "api": 0}
    for key in f.get("compat_features", []):
        head = key.split(".")[0]
        if head == "html": counts["html"] += 1
        elif head == "css": counts["css"] += 1
        elif head == "javascript": counts["js"] += 1
        elif head in ("api", "svg", "webassembly"): counts["api"] += 1
    best = max(counts, key=counts.get)
    if counts[best] == 0:
        groups = f.get("group", [])
        if any(g.startswith("css") for g in groups): return "css"
        if any(g.startswith("html") for g in groups): return "html"
        return "other"
    return best

def mdn_path(f):
    keys = f.get("compat_features", [])
    one = [k for k in keys if k.count(".") == 2]
    cands = {}
    for k in one:
        parts = k.split(".")
        if parts[:2] == ["html", "elements"]: cands["html-element"] = "Web/HTML/Element/" + parts[2]
        elif parts[:2] == ["css", "properties"]: cands["css-prop"] = "Web/CSS/" + parts[2]
        elif parts[:2] == ["css", "at-rules"]: cands["css-at"] = "Web/CSS/@" + parts[2]
        elif parts[:2] == ["javascript", "builtins"]: cands["js-builtin"] = "Web/JavaScript/Reference/Global_Objects/" + parts[2]
        elif parts[:2] == ["javascript", "operators"]: cands["js-op"] = "Web/JavaScript/Reference/Operators/" + parts[2]
        elif parts[:2] == ["javascript", "statements"]: cands["js-stmt"] = "Web/JavaScript/Reference/Statements/" + parts[2]
        elif parts[0] == "api" and len(parts) == 3: pass
    # Only trust it when the feature has exactly one such candidate.
    if len(cands) == 1 and len([k for k in one if k.split(".")[1] in ("elements", "properties", "at-rules", "builtins", "operators", "statements")]) == 1:
        return next(iter(cands.values()))
    interfaces = [k for k in keys if k.startswith("api.") and k.count(".") == 1]
    if len(interfaces) == 1 and len([k for k in keys if k.startswith(("html.", "css.", "javascript."))]) == 0:
        return "Web/API/" + interfaces[0].split(".")[1]
    return None

out = []
for fid, f in sorted(features.items()):
    if f.get("kind") != "feature": continue
    st = f.get("status", {})
    b = st.get("baseline")
    item = {
        "id": fid, "name": f["name"], "d": f.get("description", ""),
        "k": kind(f), "b": b if b in ("high", "low") else "none",
        "s": {k: v for k, v in (st.get("support") or {}).items() if k in ("chrome", "edge", "firefox", "safari", "chrome_android", "safari_ios", "firefox_android")},
    }
    if st.get("baseline_low_date"): item["lo"] = st["baseline_low_date"].lstrip("≤")
    if st.get("baseline_high_date"): item["hi"] = st["baseline_high_date"].lstrip("≤")
    if f.get("spec"): item["sp"] = f["spec"][0]
    m = mdn_path(f)
    if m: item["m"] = m
    if f.get("group"): item["g"] = f["group"]
    if "discouraged" in f:
        dd = f["discouraged"]
        item["x"] = {"reason": dd.get("reason", ""), "alt": dd.get("alternatives", [])}
    out.append(item)

version = "unknown"
pkg = os.path.join(os.path.dirname(src), "web-features-version.txt")
if os.path.exists(pkg): version = open(pkg).read().strip()
os.makedirs(OUT, exist_ok=True)
import datetime
json.dump({"version": version, "generated": datetime.date.today().isoformat(), "features": out},
          open(os.path.join(OUT, "features.json"), "w"), separators=(",", ":"), ensure_ascii=False)

entries = HTML + CSS + JS + OUTDATED
ids = {e["id"] for e in entries}
assert len(ids) == len(entries), "duplicate curated ids"
have = {f["id"] for f in out}
missing = sorted({w for e in entries for w in e["wf"] if w not in have})
json.dump({"entries": entries}, open(os.path.join(OUT, "curated.json"), "w"), indent=1, ensure_ascii=False)
print(f"features: {len(out)}  curated: {len(entries)} ({len(HTML)} html, {len(CSS)} css, {len(JS)} js, {len(OUTDATED)} outdated)")
print("unknown web-features ids:", missing)
print("sizes:", os.path.getsize(os.path.join(OUT, 'features.json')), os.path.getsize(os.path.join(OUT, 'curated.json')))
