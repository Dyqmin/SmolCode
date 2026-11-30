"""Harness-agnostic pieces of the CLI simulator (ADR 0076): recordings, harness profiles, JSON paths, ID
rewriting, structure and ordering. Nothing here knows Claude's shapes; those live in profiles/<harness>.json.

Recording format (one file per turn, JSONL):
  line 1  {"kind": "header", "harness", "cli_version", "date", "scenario", "cwd", "session", ...}
  then    {"t": <ms since start>, "kind": "stdin" | "stdout" | "stderr" | "jsonl", "line": "<raw line>"}
          {"t": ..., "kind": "eof"}            the driver closed stdin
          {"t": ..., "kind": "exit", "code": N} the process ended
  A jsonl step may carry "file" (relative to the transcript's folder) when it isn't the main transcript.
Lines are stored raw; the format never interprets them.
"""
import json
import os
import random
import re
import string
import uuid
from collections import Counter
from datetime import datetime, timezone

SIM_DIR = os.path.dirname(os.path.abspath(__file__))
PROFILES = os.path.join(SIM_DIR, "profiles")
RECORDINGS = os.path.join(SIM_DIR, "recordings")      # real recordings: local only (gitignored)
SCHEMA = os.path.join(SIM_DIR, "schema")              # committed: <harness>/schema.json + content-free skeletons
MISSING = object()
TIE_MS = 3  # two sources (stdout reader, file watcher) are timed by different threads: closer than this is a tie


# ---------- profiles and JSON paths ----------

def load_profile(name="claude-code"):
    with open(os.path.join(PROFILES, name + ".json")) as f:
        return json.load(f)


def get(obj, path):
    """Value at a dotted path ("event.delta.type", "message.content.0.type"); MISSING if absent."""
    if path == "":
        return obj
    for part in path.split("."):
        if isinstance(obj, dict) and part in obj:
            obj = obj[part]
        elif isinstance(obj, list) and part.isdigit() and int(part) < len(obj):
            obj = obj[int(part)]
        else:
            return MISSING
    return obj


TYPES = {"string": str, "array": list, "object": dict, "number": (int, float)}


def match(obj, where):
    if not isinstance(obj, dict):
        return False
    for path, want in where.items():
        v = get(obj, path)
        if isinstance(want, dict) and "is" in want:
            if v is MISSING or not isinstance(v, TYPES[want["is"]]):
                return False
        elif isinstance(want, list):
            if v not in want:
                return False
        elif v != want:
            return False
    return True


def kind_of(kinds, obj):
    """The first profile kind ({"kind", "where", ...}) that matches obj, or None."""
    for k in kinds:
        if match(obj, k["where"]):
            return k
    return None


def fill(template, values):
    """Deep copy of a profile template with "{name}" placeholders filled. A string that is exactly one
    placeholder takes the value as is (any JSON); otherwise placeholders are replaced as text."""
    if isinstance(template, dict):
        return {k: fill(v, values) for k, v in template.items()}
    if isinstance(template, list):
        return [fill(v, values) for v in template]
    if isinstance(template, str):
        m = re.fullmatch(r"\{(\w+)\}", template)
        if m and m.group(1) in values:
            return values[m.group(1)]
        return re.sub(r"\{(\w+)\}", lambda m: str(values.get(m.group(1), m.group(0))), template)
    return template


def parse(line):
    try:
        obj = json.loads(line)
    except (ValueError, TypeError):
        return None
    return obj if isinstance(obj, dict) else None


def dump(obj):
    return json.dumps(obj, separators=(",", ":"), ensure_ascii=False)


def now_iso():
    t = datetime.now(timezone.utc)
    return t.strftime("%Y-%m-%dT%H:%M:%S.") + f"{t.microsecond // 1000:03d}Z"


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(b.get("text", "") for b in content if isinstance(b, dict))
    return ""


# ---------- transcripts ----------

def encode_cwd(profile, cwd):
    enc = profile["transcripts"]["cwd_encoding"]
    keep = re.compile(enc["keep"])
    return "".join(c if c.isascii() and keep.fullmatch(c) else enc["replace_with"] for c in cwd)


def transcripts_root(profile):
    t = profile["transcripts"]
    env = t.get("root_env")
    if env and os.environ.get(env["name"]):
        return os.path.join(os.environ[env["name"]], env.get("suffix", ""))
    return os.path.expanduser(t["root"])


def transcript_path(profile, root, cwd, session):
    rel = fill(profile["transcripts"]["path"], {"encoded_cwd": encode_cwd(profile, cwd), "session": session})
    return os.path.join(root, rel)


# ---------- recordings ----------

def read_recording(path):
    header, steps = None, []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            obj = json.loads(line)
            if obj.get("kind") == "header":
                header = obj
            else:
                steps.append(obj)
    if header is None:
        raise ValueError(f"{path}: no header line")
    return header, steps


def write_recording(path, header, steps):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(json.dumps({"kind": "header", **header}, ensure_ascii=False) + "\n")
        for s in steps:
            f.write(json.dumps(s, ensure_ascii=False) + "\n")


def _jsonl_files(folder):
    if not folder or not os.path.isdir(folder):
        return {}
    return {f[:-6]: os.path.join(folder, f) for f in sorted(os.listdir(folder)) if f.endswith(".jsonl")}


def skeleton_dir(harness="claude-code"):
    return os.path.join(SCHEMA, harness)


def list_recordings(folder=None, harness="claude-code"):
    """{scenario name: path}. With a folder, its .jsonl files (the file name is the scenario). Without one, the
    committed skeletons (scripts/sim/schema/<harness>), each replaced by a local real recording of the same
    name when there is one (scripts/sim/recordings, gitignored)."""
    if folder:
        return _jsonl_files(folder)
    return {**_jsonl_files(skeleton_dir(harness)), **_jsonl_files(RECORDINGS)}


# ---------- rewriting IDs, paths, timestamps ----------

def fresh_id(value):
    if re.fullmatch(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}", value):
        return str(uuid.uuid4())
    prefix, _, rest = value.partition("_")
    return prefix + "_" + "".join(random.choice(string.ascii_letters + string.digits) for _ in rest)


class Rewriter:
    """Rewrites a recording's volatile values for one replay: every ID found at a profile-listed key gets a
    fresh value (the same everywhere it appears), the recorded session and cwd become the live ones, and
    profile-listed timestamps become the time of writing. Anything else passes through unchanged."""

    def __init__(self, profile, header, steps, session, cwd):
        vol = profile["volatile"]
        self.id_keys = set(vol["ids"])
        self.pattern = re.compile(vol["id_pattern"])
        self.ts_keys = set(vol["timestamps"])
        self.map = {}
        if header.get("session"):
            self.map[header["session"]] = session
        for s in steps:
            obj = parse(s.get("line"))
            if obj is not None:
                self._collect(obj)
        self.subs = []
        if header.get("cwd"):
            self.subs.append((header["cwd"], cwd))
            self.subs.append((encode_cwd(profile, header["cwd"]), encode_cwd(profile, cwd)))
        if header.get("session"):
            self.subs.append((header["session"], session))

    def _collect(self, obj):
        if isinstance(obj, dict):
            for k, v in obj.items():
                if k in self.id_keys and isinstance(v, str) and self.pattern.fullmatch(v) and v not in self.map:
                    self.map[v] = fresh_id(v)
                else:
                    self._collect(v)
        elif isinstance(obj, list):
            for v in obj:
                self._collect(v)

    def add(self, old, new):
        self.map[old] = new

    def value(self, s):
        if s in self.map:
            return self.map[s]
        for old, new in self.subs:
            if old and old in s:
                s = s.replace(old, new)
        return s

    def walk(self, obj):
        if isinstance(obj, dict):
            return {k: (now_iso() if k in self.ts_keys and isinstance(v, str) else self.walk(v)) for k, v in obj.items()}
        if isinstance(obj, list):
            return [self.walk(v) for v in obj]
        if isinstance(obj, str):
            return self.value(obj)
        return obj

    def obj(self, raw):
        o = parse(raw)
        return None if o is None else self.walk(o)

    def line(self, raw):
        o = parse(raw)
        return self.value(raw) if o is None else dump(self.walk(o))


# ---------- structure (drift) ----------

def signature(profile, src, obj):
    parts = [src]
    for p in profile["signature"].get(src, []):
        v = get(obj, p)
        if v is not MISSING and isinstance(v, (str, int, bool)) and v is not None:
            parts.append(f"{p}={v}")
    return " ".join(parts)


def _norm(path):
    return re.sub(r"\.\d+(?=\.|$)", ".[]", path)


def fields(obj, profile, prefix=""):
    """Dotted field paths in obj (array elements merged as "[]"), skipping volatile fields and not descending
    into open maps (objects whose keys are data, like tool inputs or per-model usage)."""
    ignore = set(profile["volatile"]["drift_ignore"])
    opens = set(profile.get("open_maps", []))
    out = set()

    def walk(o, pre):
        if isinstance(o, dict):
            for k, v in o.items():
                if k in ignore:
                    continue
                path = pre + k
                out.add(path)
                if k in opens or path in opens:
                    continue
                walk(v, path + ".")
        elif isinstance(o, list):
            for v in o:
                walk(v, pre + "[].")

    walk(obj, prefix)
    return {_norm(p) for p in out}


def field_types(obj, profile):
    """{dotted path: JSON type} like fields(), for the schema."""
    ignore = set(profile["volatile"]["drift_ignore"])
    opens = set(profile.get("open_maps", []))
    out = {}

    def name(v):
        return ("null" if v is None else "bool" if isinstance(v, bool) else "number" if isinstance(v, (int, float))
                else "string" if isinstance(v, str) else "array" if isinstance(v, list) else "object")

    def walk(o, pre):
        if isinstance(o, dict):
            for k, v in o.items():
                if k in ignore:
                    continue
                path = _norm(pre + k)
                out.setdefault(path, set()).add(name(v))
                if k in opens or path in opens:
                    continue
                walk(v, path + ".")
        elif isinstance(o, list):
            for v in o:
                walk(v, pre + "[].")

    walk(obj, "")
    return out


def parsed_events(steps):
    """(t, src, obj) for every JSON step line, in order."""
    out = []
    for s in steps:
        if s.get("kind") in ("stdin", "stdout", "jsonl"):
            o = parse(s.get("line"))
            if o is not None:
                out.append((s["t"], s["kind"], o))
    return out


def _collect(events, side):
    picked, seen = {}, Counter()
    for t, src, o in events:
        if src != side["src"] or not match(o, side["where"]):
            continue
        key = []
        for p in side["key"]:
            if p == "$nth":
                key.append(json.dumps(seen[tuple(key)]))
                seen[tuple(key[:-1])] += 1
            else:
                v = get(o, p)
                key.append(None if v is MISSING else json.dumps(v))
        key = tuple(key)
        if side.get("pick") == "last" or key not in picked:
            picked[key] = t
    return picked


def ordering(profile, steps):
    """[{name, outcomes: Counter, gaps: [ms]}] for each profile ordering rule. Outcomes: "before" (a came
    first), "after", "tie" (closer than TIE_MS), "a only", "b only". Gaps are t(b) - t(a)."""
    events = parsed_events(steps)
    result = []
    for rule in profile.get("ordering", []):
        a, b = _collect(events, rule["a"]), _collect(events, rule["b"])
        outcomes, gaps = Counter(), []
        for k in list(a) + [k for k in b if k not in a]:
            if k in a and k in b:
                gap = b[k] - a[k]
                gaps.append(gap)
                outcomes["before" if gap > TIE_MS else "after" if gap < -TIE_MS else "tie"] += 1
            else:
                outcomes["a only" if k in a else "b only"] += 1
        result.append({"name": rule["name"], "outcomes": outcomes, "gaps": gaps})
    return result


# ---------- privacy ----------

def private_markers():
    """Strings that must never appear in a committed recording: this machine's home, user name and the words
    of the full name (from the account, so nothing personal is written in the repo)."""
    import getpass
    import pwd
    home = os.path.expanduser("~")
    user = getpass.getuser()
    full = pwd.getpwnam(user).pw_gecos or ""
    marks = {home, "/Users/" + user, user}
    marks |= {w for w in re.split(r"[\s,]+", full) if len(w) >= 4}
    return sorted(m for m in marks if m and m != "test")


def anonymize(profile, header, steps):
    """Replaces real IDs with synthetic ones (profile "anonymize"): each token matching a pattern gets the next
    synthetic value, the same everywhere in the recording; values at opaque keys become the placeholder."""
    rules = profile.get("anonymize")
    if not rules:
        return header, steps
    pats = [(re.compile(p["regex"]), p["synthetic"], re.compile(p["keep"])) for p in rules["patterns"]]
    opaque, placeholder = set(rules.get("opaque_keys", [])), rules.get("opaque_value", "")
    seen, counter = {}, [rules.get("start", 1)]

    def sub_text(text):
        for rx, synthetic, keep in pats:
            def repl(m):
                tok = m.group(0)
                if keep.match(tok):
                    return tok
                if tok not in seen:
                    seen[tok] = synthetic.format(n=counter[0], prefix=tok.partition("_")[0])
                    counter[0] += 1
                return seen[tok]
            text = rx.sub(repl, text)
        return text

    def blank(o):
        if isinstance(o, dict):
            return {k: (placeholder if k in opaque and isinstance(v, str) and v else blank(v)) for k, v in o.items()}
        if isinstance(o, list):
            return [blank(v) for v in o]
        return o

    header = json.loads(sub_text(json.dumps(header, ensure_ascii=False)))
    out = []
    for s in steps:
        s = dict(s)
        if "line" in s:
            obj = parse(s["line"])
            s["line"] = sub_text(s["line"] if obj is None else dump(blank(obj)))
        out.append(s)
    return header, out


def restream(profile, steps, key, fn):
    """Applies fn to each streamed block's joined `key` strings (e.g. a tool input's partial JSON, which splits
    a path across deltas so no single fragment matches) and splits the result back into as many fragments,
    at the same proportional cuts. Uses the profile's skeleton.stream (message start and delta)."""
    stream = profile["skeleton"]["stream"]
    start, delta = stream["start"], stream["delta"]
    groups, current, parsed = {}, None, {}
    for i, s in enumerate(steps):
        if s.get("kind") != "stdout":
            continue
        obj = parse(s.get("line"))
        if obj is None:
            continue
        if match(obj, start["where"]):
            current = get(obj, start["id"])
        if match(obj, delta["where"]):
            d = get(obj, "event.delta")
            if isinstance(d, dict) and isinstance(d.get(key), str):
                groups.setdefault((current, json.dumps(get(obj, delta["index"]))), []).append(i)
                parsed[i] = obj
    steps = [dict(s) for s in steps]
    for idxs in groups.values():
        parts = [parsed[i]["event"]["delta"][key] for i in idxs]
        whole = "".join(parts)
        new = fn(whole)
        if new == whole:
            continue
        cuts, acc = [], 0
        for p in parts[:-1]:
            acc += len(p)
            cuts.append(round(acc * len(new) / max(len(whole), 1)))
        bounds = [0] + cuts + [len(new)]
        for n, i in enumerate(idxs):
            parsed[i]["event"]["delta"][key] = new[bounds[n]:bounds[n + 1]]
            steps[i]["line"] = dump(parsed[i])
    return steps


def id_problems(text, profile, name=""):
    """Tokens that look like real IDs (not in the profile's synthetic form) and opaque values not blanked."""
    rules = profile.get("anonymize") or {}
    problems = []
    for p in rules.get("patterns", []):
        keep = re.compile(p["keep"])
        bad = sorted({t for t in re.findall(p["regex"], text) if not keep.match(t)})
        if bad:
            problems.append(f"{name}: {len(bad)} real-looking ID(s), e.g. {bad[0][:12]}…")
    for k in rules.get("opaque_keys", []):
        vals = set(re.findall(r'\\?"' + re.escape(k) + r'\\?":\\?"([^"\\]+)', text))
        vals.discard(rules.get("opaque_value", ""))
        if vals:
            problems.append(f"{name}: {len(vals)} {k} value(s) not replaced")
    for rx in rules.get("forbidden", []):
        m = re.search(rx, text)
        if m:
            problems.append(f"{name}: matches forbidden {rx!r}: {m.group(0)[:40]}")
    return problems


def joined_stream_text(text, profile):
    """Each streamed key's fragments (profile skeleton.stream.joined_keys) concatenated in file order: a path
    or name split across deltas shows up only here."""
    keys = profile.get("skeleton", {}).get("stream", {}).get("joined_keys", [])
    parts = {k: [] for k in keys}

    def walk(o):
        if isinstance(o, dict):
            for k, v in o.items():
                if k in parts and isinstance(v, str):
                    parts[k].append(v)
                else:
                    walk(v)
        elif isinstance(o, list):
            for v in o:
                walk(v)

    for line in text.splitlines():
        outer = parse(line)
        if isinstance(outer, dict) and isinstance(outer.get("line"), str):
            walk(parse(outer["line"]))
    return "\n".join("".join(v) for v in parts.values())


def privacy_problems(path, markers=None, profile=None):
    markers = markers or private_markers()
    profile = profile or load_profile()
    patterns = [(m, re.compile(r"(?<![A-Za-z0-9])" + re.escape(m) + r"(?![A-Za-z0-9])", re.I)) for m in markers]
    problems = []
    name = os.path.basename(path)
    with open(path, errors="replace") as f:
        text = f.read()
    joined = joined_stream_text(text, profile)
    for n, line in enumerate(text.splitlines() + [joined], 1):
        where = f"{name}:{n}" if n <= len(text.splitlines()) else f"{name} (streamed fragments joined)"
        for m, rx in patterns:
            if rx.search(line):
                problems.append(f"{where}: contains {m!r}")
    return problems + id_problems(text + "\n" + joined, profile, name)
