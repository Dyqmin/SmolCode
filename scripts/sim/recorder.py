"""Records one real turn of a harness into a recording (ADR 0076). Harness-agnostic: the launch command, the
messages it sends, how it spots an approval or the end of a turn, and where the transcript lives all come
from the profile. Used by scripts/record-claude and scripts/check-claude-drift.

Runs in a scratch folder outside the repo, scrubs the scratch path, home folder and user name to
/Users/test/..., applies the profile's redactions, replaces real IDs with synthetic ones, and purges the
harness's data for that folder afterwards.
"""
import os
import queue
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from datetime import date

import simlib

FAKE_CWD = "/Users/test/sim"
FAKE_HOME = "/Users/test"


def child_env(profile):
    launch = profile["launch"]
    env = {k: v for k, v in os.environ.items()
           if k not in launch.get("env_strip_names", []) and not any(k.startswith(p) for p in launch.get("env_strip_prefixes", []))}
    env.update(launch.get("env_add", {}))
    return env


def cli_version(profile, exe):
    import re
    v = profile["version"]
    out = subprocess.run([exe] + v["args"], capture_output=True, text=True, env=child_env(profile), timeout=30).stdout
    m = re.search(v["pattern"], out.strip())
    return m.group(1) if m else out.strip()


class Watcher(threading.Thread):
    """Appends every complete line added to a file (polled every millisecond) to `sink` with its time."""

    def __init__(self, path, sink, t0):
        super().__init__(daemon=True)
        self.path, self.sink, self.t0 = path, sink, t0
        self.stop = threading.Event()
        self.offset, self.partial = 0, b""

    def poll(self):
        try:
            size = os.path.getsize(self.path)
        except OSError:
            return
        if size <= self.offset:
            return
        t = (time.monotonic() - self.t0) * 1000
        with open(self.path, "rb") as f:
            f.seek(self.offset)
            data = f.read()
        self.offset += len(data)
        data = self.partial + data
        *lines, self.partial = data.split(b"\n")
        for line in lines:
            if line.strip():
                self.sink.append({"t": t, "kind": "jsonl", "line": line.decode("utf-8", "replace")})

    def run(self):
        while not self.stop.is_set():
            self.poll()
            time.sleep(0.001)
        self.poll()


def scrub_text(s, scratch):
    import getpass
    import pwd
    user = getpass.getuser()
    home = os.path.expanduser("~")
    pairs = []
    for p in {scratch, os.path.realpath(scratch), scratch.replace("/private/var/", "/var/")}:
        pairs.append((p, FAKE_CWD))
    pairs.append((home, FAKE_HOME))
    pairs.sort(key=lambda p: -len(p[0]))
    for old, new in pairs:
        s = s.replace(old, new)
    full = (pwd.getpwnam(user).pw_gecos or "").split()
    for w in full:
        if len(w) >= 4:
            s = s.replace(w, "Test")
    import re
    s = re.sub(r"(?<![A-Za-z0-9])" + re.escape(user) + r"(?![A-Za-z0-9])", "test", s)
    return s


def _parent(obj, path):
    *head, last = path.split(".")
    parent = simlib.get(obj, ".".join(head))
    return (parent, last) if isinstance(parent, dict) and last in parent else (None, None)


def redact(profile, obj):
    """Profile redactions: keep (top-level keys), keep_in ({path: keys}), drop ([paths]), set ({path: value},
    only where the path exists). A redacted line gets "redacted": true."""
    for rule in profile.get("redact", []):
        if not simlib.match(obj, rule["where"]):
            continue
        if "keep" in rule:
            obj = {k: v for k, v in obj.items() if k in rule["keep"]}
        for path, keys in rule.get("keep_in", {}).items():
            sub = simlib.get(obj, path)
            if isinstance(sub, dict):
                for k in [k for k in sub if k not in keys]:
                    del sub[k]
        for path in rule.get("drop", []):
            parent, last = _parent(obj, path)
            if parent is not None:
                del parent[last]
        for path, value in rule.get("set", {}).items():
            parent, last = _parent(obj, path)
            if parent is not None:
                parent[last] = value
        obj["redacted"] = True
    return obj


def scrub_steps(profile, steps, scratch):
    import json
    enc_pairs = [(simlib.encode_cwd(profile, p), simlib.encode_cwd(profile, FAKE_CWD))
                 for p in {scratch, os.path.realpath(scratch)}]
    out = []
    for s in steps:
        s = dict(s)
        if "line" in s:
            line = s["line"]
            obj = simlib.parse(line)
            if obj is not None:
                line = json.dumps(redact(profile, obj), separators=(",", ":"), ensure_ascii=False)
            for old, new in enc_pairs:
                line = line.replace(old, new)
            s["line"] = scrub_text(line, scratch)
        out.append(s)
    # A path in a tool input streams in pieces; scrub each block's pieces joined.
    return simlib.restream(profile, out, "partial_json", lambda whole: scrub_text(whole, scratch))


def record_turn(profile, name, scenario, log=print, timeout=300):
    """Runs one turn of `scenario` (from the profile's "scenarios") and returns (header, steps)."""
    exe = shutil.which(profile["executable"]) or sys.exit(f"{profile['executable']} not found on PATH")
    version = cli_version(profile, exe)
    base = tempfile.mkdtemp(prefix="sim-rec-")
    scratch = os.path.realpath(os.path.join(base, "work"))
    os.makedirs(scratch)
    for rel, text in scenario.get("files", {}).items():
        with open(os.path.join(scratch, rel), "w") as f:
            f.write(text)
    session = str(uuid.uuid4())
    launch = profile["launch"]
    args = launch["args"] + simlib.fill(launch["new_session"], {"session": session}) + launch.get("record_args", []) \
        + scenario.get("args", [])
    transcript = simlib.transcript_path(profile, simlib.transcripts_root(profile), scratch, session)
    log(f"recording {name}: {profile['executable']} {' '.join(args)}  (cwd {scratch})")

    steps, inbox = [], queue.Queue()
    t0 = time.monotonic()
    proc = subprocess.Popen([exe] + args, cwd=scratch, env=child_env(profile), stdin=subprocess.PIPE,
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    ms = lambda: (time.monotonic() - t0) * 1000

    def reader(stream, kind):
        for raw in stream:
            line = raw.decode("utf-8", "replace").rstrip("\n")
            steps.append({"t": ms(), "kind": kind, "line": line})
            if kind == "stdout":
                inbox.put(line)
        if kind == "stdout":
            inbox.put(None)

    threading.Thread(target=reader, args=(proc.stdout, "stdout"), daemon=True).start()
    threading.Thread(target=reader, args=(proc.stderr, "stderr"), daemon=True).start()
    watcher = Watcher(transcript, steps, t0)
    watcher.start()

    def send(obj):
        line = simlib.dump(obj)
        steps.append({"t": ms(), "kind": "stdin", "line": line})
        proc.stdin.write((line + "\n").encode())
        proc.stdin.flush()

    msgs = profile["messages"]
    try:
        send(simlib.fill(msgs["user"], {"text": scenario["prompt"]}))
        deltas, interrupted, deadline = 0, False, time.monotonic() + timeout
        while True:
            try:
                line = inbox.get(timeout=max(0.1, deadline - time.monotonic()))
            except queue.Empty:
                raise SystemExit(f"{name}: no end of turn after {timeout} s")
            if line is None:
                raise SystemExit(f"{name}: the process ended before the turn did")
            obj = simlib.parse(line)
            if obj is None:
                continue
            kind = simlib.kind_of(profile["stdout_kinds"], obj)
            k = kind["kind"] if kind else None
            if k == "approval":
                rid, inp = simlib.get(obj, kind["id"]), simlib.get(obj, kind["input"])
                reply = scenario.get("approve", "allow")
                log(f"  approval {rid}: answering {reply}")
                send(simlib.fill(msgs["approval_" + reply], {"id": rid, "input": inp}))
            elif k == "control_request":
                send(simlib.fill(msgs["control_success"], {"id": simlib.get(obj, kind["id"])}))
            elif k == "text_delta":
                deltas += 1
                limit = scenario.get("interrupt_after_text_deltas")
                if limit and deltas >= limit and not interrupted:
                    interrupted = True
                    log(f"  interrupting after {deltas} text deltas")
                    send(simlib.fill(msgs["interrupt"], {"id": "req_" + uuid.uuid4().hex[:12]}))
            elif k == "turn_end":
                break
        time.sleep(1.5)  # lines the harness writes just after the turn
        steps.append({"t": ms(), "kind": "eof"})
        proc.stdin.close()
        try:
            code = proc.wait(timeout=20)
        except subprocess.TimeoutExpired:
            proc.kill()
            code = proc.wait()
        steps.append({"t": ms(), "kind": "exit", "code": code})
        time.sleep(0.5)
    finally:
        if proc.poll() is None:
            proc.kill()
        watcher.stop.set()
        watcher.join()
        purge(profile, exe, scratch, log)
        shutil.rmtree(base, ignore_errors=True)

    steps.sort(key=lambda s: s["t"])
    for s in steps:
        s["t"] = round(s["t"], 1)
    steps = scrub_steps(profile, steps, scratch)
    header = {"harness": profile["harness"], "cli_version": version, "date": date.today().isoformat(),
              "scenario": name, "description": scenario.get("description", ""), "cwd": FAKE_CWD, "session": session,
              "args": scrub_text(" ".join(args), scratch).split(" "), "prompt": scenario["prompt"]}
    return simlib.anonymize(profile, header, steps)


def purge(profile, exe, scratch, log):
    """The harness's own purge for the scratch folder: a dry run first (logged), then the real one."""
    p = profile.get("purge")
    if not p:
        return
    env = child_env(profile)
    dry = subprocess.run([exe] + simlib.fill(p["dry_run"], {"cwd": scratch}), capture_output=True, text=True, env=env)
    log("  purge (dry run): " + " | ".join(l for l in (dry.stdout + dry.stderr).splitlines() if l.strip()))
    run = subprocess.run([exe] + simlib.fill(p["run"], {"cwd": scratch}), capture_output=True, text=True, env=env)
    log("  purge: " + " | ".join(l for l in (run.stdout + run.stderr).splitlines() if l.strip())[:300])
    folder = os.path.dirname(simlib.transcript_path(profile, simlib.transcripts_root(profile), scratch, "x"))
    if os.path.exists(folder):
        log(f"  WARNING: {folder} still exists after the purge")
