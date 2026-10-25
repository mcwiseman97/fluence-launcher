"""Helpers for writing the curated Web Reference entries."""

def E(id, title, kind, tags, summary, wf=(), mdn=None, ex=(), note=None):
    """A reference entry. kind: html | css | js. ex: [(title, lang, code), ...]."""
    return {
        "id": id, "type": "entry", "title": title, "kind": kind, "tags": tags.split(), "summary": summary.strip(),
        "wf": list(wf), "mdn": mdn, "examples": [{"title": t, "lang": l, "code": c.strip("\n")} for (t, l, c) in ex], "note": note,
    }


def P(id, title, kind, tags, outdated, modern, why, wf=(), mdn=None, lang=None):
    """An outdated pattern and what to write instead."""
    lang = lang or {"html": "html", "css": "css", "js": "js"}[kind]
    return {
        "id": id, "type": "outdated", "title": title, "kind": kind, "tags": tags.split(), "summary": why.strip(),
        "wf": list(wf), "mdn": mdn, "outdated": outdated.strip("\n"), "modern": modern.strip("\n"), "lang": lang,
    }
