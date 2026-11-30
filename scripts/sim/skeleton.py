"""Content-free skeletons of recordings, and the schema summary (ADR 0077). Harness-agnostic: what is content,
how stream deltas are tracked and which values are neutralized come from the profile's "skeleton" section.

A skeleton is a recording (same format, replayable by scripts/fake-claude) with:
  - every string at a content key (reply text, thinking, prompts, tool results, attachments) replaced by
    filler of the same length and shape: letters become letters of a fixed lorem stream chosen by their
    position, everything else (spaces, newlines, digits, Markdown) stays, so layout and line breaks match.
    A stream delta's position is its offset in its block, so the deltas still add up to the final text;
  - IDs synthetic (profile "anonymize"), timestamps on a fixed base date, usage values neutralized;
  - the timing, order, event kinds and every field name exactly as recorded.
"""
import json
import statistics
from collections import Counter
from datetime import datetime, timedelta

import simlib

LOREM = ("loremipsumdolorsitametconsecteturadipiscingelitseddoeiusmodtemporincididuntutlaboreetdoloremagnaaliqua"
         "utenimadminimveniamquisnostrudexercitationullamcolaborisnisiutaliquipexeacommodoconsequat")


def filler(s, offset=0):
    out = []
    for k, ch in enumerate(s):
        if ch.isalpha():
            c = LOREM[(offset + k) % len(LOREM)]
            out.append(c.upper() if ch.isupper() else c)
        else:
            out.append(ch if ch.isascii() else "x")
    return "".join(out)


class Skeleton:
    def __init__(self, profile):
        rules = profile["skeleton"]
        self.content = set(rules["content_keys"])
        self.header_content = rules.get("header_content", [])
        self.stream = rules["stream"]
        self.neutral = rules.get("neutral", {})
        self.ts_keys = set(profile["volatile"]["timestamps"])
        self.base = datetime.fromisoformat(rules["time_base"].replace("Z", "+00:00"))
        self.profile = profile

    def _walk(self, o, key=None, offsets=None, t=0.0):
        """offsets: {content key: start offset} inside a stream delta (advanced as strings are filled)."""
        if isinstance(o, dict):
            out = {}
            for k, v in o.items():
                if k in self.neutral and v is not None and not isinstance(v, (dict, list)):
                    out[k] = self.neutral[k]
                elif k in self.ts_keys and isinstance(v, str):
                    out[k] = (self.base + timedelta(milliseconds=t)).isoformat(timespec="milliseconds").replace("+00:00", "Z")
                else:
                    out[k] = self._walk(v, k, offsets, t)
            return out
        if isinstance(o, list):
            return [self._walk(v, key, offsets, t) for v in o]
        if isinstance(o, str) and key in self.content:
            if offsets is None:
                return filler(o)
            start = offsets.get(key, 0)
            offsets[key] = start + len(o)
            return filler(o, start)
        return o

    def build(self, header, steps):
        header, steps = simlib.anonymize(self.profile, header, steps)
        header = dict(header)
        for k in self.header_content:
            if isinstance(header.get(k), str):
                header[k] = filler(header[k])
        header["skeleton"] = True
        header["date"] = self.base.date().isoformat()
        start, delta = self.stream["start"], self.stream["delta"]
        current, offsets, out = None, {}, []
        for s in steps:
            s = dict(s)
            line = s.get("line")
            if line is not None:
                obj = simlib.parse(line)
                if obj is None:
                    s["line"] = filler(line)
                else:
                    if s["kind"] == "stdout" and simlib.match(obj, start["where"]):
                        current = simlib.get(obj, start["id"])
                    if s["kind"] == "stdout" and simlib.match(obj, delta["where"]):
                        pos = offsets.setdefault((current, json.dumps(simlib.get(obj, delta["index"]))), {})
                        obj = self._walk(obj, offsets=pos, t=s["t"])
                    else:
                        obj = self._walk(obj, t=s["t"])
                    s["line"] = simlib.dump(obj)
            out.append(s)
        return header, out


def collapse(sigs):
    """Run-length: ["a", "a", "b"] -> ["a ×2", "b"]."""
    out = []
    for sig in sigs:
        if out and out[-1][0] == sig:
            out[-1][1] += 1
        else:
            out.append([sig, 1])
    return [s if n == 1 else f"{s} ×{n}" for s, n in out]


def schema(profile, recordings):
    """The readable summary: event kinds with their field types, and per scenario the event sequence, the
    ordering outcomes and their gaps. Nothing but names, types, counts and times."""
    kinds, scenarios = {}, {}
    for name, (header, steps) in sorted(recordings.items()):
        seq = []
        for t, src, obj in simlib.parsed_events(steps):
            sig = simlib.signature(profile, src, obj)
            seq.append(sig)
            k = kinds.setdefault(sig, {"count": 0, "scenarios": set(), "fields": {}})
            k["count"] += 1
            k["scenarios"].add(name)
            for path, types in simlib.field_types(obj, profile).items():
                k["fields"].setdefault(path, set()).update(types)
        order = {}
        for r in simlib.ordering(profile, steps):
            if r["outcomes"]:
                order[r["name"]] = {"outcomes": dict(sorted(r["outcomes"].items())),
                                    **({"gap_ms_median": round(statistics.median(r["gaps"]), 1),
                                        "gap_ms_range": [round(min(r["gaps"]), 1), round(max(r["gaps"]), 1)]} if r["gaps"] else {})}
        end = [s["t"] for s in steps if s["kind"] in ("eof", "exit")]
        scenarios[name] = {"cli_version": header.get("cli_version"), "description": header.get("description", ""),
                           "duration_ms": round(max(s["t"] for s in steps)) if steps else 0,
                           "steps": dict(Counter(s["kind"] for s in steps)),
                           "sequence": collapse(seq), "ordering": order}
    return {
        "harness": profile["harness"],
        "cli_versions": sorted({s["cli_version"] for s in scenarios.values() if s["cli_version"]}),
        "about": "Derived by scripts/sim/derive-schema from local recordings (ADR 0077). Event kinds are the "
                 "profile's signature fields; field paths merge array elements as []; volatile fields are left out.",
        "kinds": {sig: {"count": k["count"], "scenarios": sorted(k["scenarios"]),
                        "fields": {p: sorted(t) if len(t) > 1 else next(iter(t)) for p, t in sorted(k["fields"].items())}}
                  for sig, k in sorted(kinds.items())},
        "scenarios": scenarios,
    }
