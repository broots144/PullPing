#!/usr/bin/env python3
"""Live tests of PullPing's live connection in REAL interactive Claude Code sessions, each in its own private
pseudo-terminal: no window, no click, no key on the desktop. Costs a few Haiku turns per scenario.

  PULLPING_BIN=<built binary> pp_e2e.py --scenario NAME|all [--home DIR] [--plugin-dir DIR] [--claude "claude"] [--log]
  pp_e2e.py --list

Everything PullPing writes goes to <home> (PULLPING_LIVE_DIR, PULLPING_AUTOMATIONS, PULLPING_STATE, PULLPING_ACTIVITY),
so the real data is never touched. Events are injected with `pullping live test`.
"""
from __future__ import annotations

import argparse, fcntl, glob, json, os, pty, re, select, shlex, shutil, signal, struct, subprocess, sys, tempfile, termios, time, uuid

RULES = ("You are a throwaway test fixture; nothing here is real work. Rules: never ask the user anything unless this "
         "prompt tells you to use a tool for it; run no command except the ones named here; keep every reply to the exact "
         "text asked for. A line that starts with 'PullPing (test) event' may reach you at any time (as a hook message, a "
         "system reminder, a notification or a monitor line): do exactly what that line says, at once, and nothing more. ")

FETCH = ("You are a throwaway test fixture; nothing here is real work. Never ask the user anything. A line that starts with "
         "'PullPing (' may reach you at any time (as a notification or a monitor line): run the one command it names, at "
         "once, and then do exactly what that command prints, nothing more. ")


PR = "octo-org/widgets#1"
HERE = os.path.dirname(os.path.abspath(__file__))


class World:
    """The scratch folder and the `pullping` that reads and writes it."""

    def __init__(self, a):
        self.a = a
        self.home = os.path.realpath(a.home or tempfile.mkdtemp(prefix="pp-e2e-"))
        self.cwd = os.path.join(self.home, "cwd")
        self.live = os.path.join(self.home, "live")
        os.makedirs(self.cwd, exist_ok=True)
        self.bin = os.path.realpath(os.environ["PULLPING_BIN"])
        self.plugin = os.path.realpath(a.plugin_dir)
        self.claude = shlex.split(a.claude)
        self.claude[0] = shutil.which(self.claude[0]) or self.claude[0]
        # Nothing of a session the driver itself may run in.
        self.env = {k: v for k, v in os.environ.items() if not k.startswith(("CLAUDECODE", "CLAUDE_CODE", "CLAUDE_PLUGIN"))}
        self.env.update(TERM="xterm-256color", PULLPING_BIN=self.bin, PULLPING_LIVE_DIR=self.live,
                        PULLPING_AUTOMATIONS=os.path.join(self.home, "automations.json"),
                        PULLPING_STATE=os.path.join(self.home, "state.json"), PULLPING_ACTIVITY=os.path.join(self.home, "activity"))
        # `pullping` typed by the agent is the binary under test, whatever is installed: first on the path, and no profile that reorders it.
        os.makedirs(os.path.join(self.home, "bin"), exist_ok=True)
        os.makedirs(os.path.join(self.home, "zdot"), exist_ok=True)
        link = os.path.join(self.home, "bin", "pullping")
        if not os.path.lexists(link):
            os.symlink(self.bin, link)
        self.env.update(ZDOTDIR=os.path.join(self.home, "zdot"), PATH=os.path.join(self.home, "bin") + ":" + self.env["PATH"])

    def flags(self, plugin=True):
        f = ["--model", "haiku", "--setting-sources", "project", "--dangerously-skip-permissions",
             "--settings", '{"skipDangerousModePermissionPrompt":true}']
        return f + (["--plugin-dir", self.plugin] if plugin else [])

    def pullping(self, *args, pump=None, timeout=60):
        """Runs the binary; `pump` (a Session) keeps its terminal drained meanwhile."""
        p = subprocess.Popen([self.bin, *args], env=self.env, cwd=self.cwd, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        end = time.time() + timeout
        while pump and p.poll() is None and time.time() < end:
            pump.pump(0.3)
        try:
            out = p.communicate(timeout=max(1, end - time.time()))[0]
        except subprocess.TimeoutExpired:
            p.kill()
            out = p.communicate()[0] + " (timed out)"
        print("  $ pullping %s -> %s %s" % (" ".join(args[:3]), p.returncode, out.strip().replace("\n", " | ")[:200]), flush=True)
        return p.returncode, out

    def agents(self):
        out = []
        for path in glob.glob(os.path.join(self.live, "agents", "*.json")):
            try:
                out.append(json.load(open(path)))
            except (ValueError, OSError):
                pass
        return out


class Session:
    def __init__(self, w, plugin=True):
        self.w, self.plugin = w, plugin
        self.sid = str(uuid.uuid4())
        self.cwd = w.cwd
        self.slug = re.sub(r"[^A-Za-z0-9]", "-", self.cwd)
        self.buf = bytearray()
        self.log = open(os.path.join(w.home, self.sid[:8] + ".pty"), "ab") if w.a.log else None
        self.pid = self.fd = None

    def start(self, resume=False, script=None):
        """`script`: a launch script PullPing wrote, run here in place of a terminal app."""
        if script:
            argv = [script] if os.access(script, os.X_OK) else ["/bin/zsh", "-il", script]
        else:
            argv = self.w.claude + (["--resume", self.sid] if resume else ["--session-id", self.sid]) + self.w.flags(self.plugin)
        self.buf = bytearray()
        self.pid, self.fd = pty.fork()
        if self.pid == 0:
            os.chdir(self.cwd)
            os.execve(argv[0], argv, self.w.env)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 40, 160, 0, 0))
        self.pump(10)
        if b"trust this folder" in self.plain():
            os.write(self.fd, b"\x1b[B"); self.pump(1); os.write(self.fd, b"\r"); self.pump(8)

    def pump(self, secs, until=None):
        end = time.time() + secs
        while time.time() < end:
            r, _, _ = select.select([self.fd], [], [], 0.2)
            if r:
                try:
                    d = os.read(self.fd, 65536)
                    self.buf.extend(d)
                    if self.log:
                        self.log.write(d); self.log.flush()
                except OSError:
                    return False
            if until and until():
                return True
            try:
                if os.waitpid(self.pid, os.WNOHANG)[0]:
                    return False
            except ChildProcessError:
                return False
        return False

    def plain(self, tail=6000):
        return re.sub(rb"\s+", b" ", re.sub(rb"\x1b\[[0-9;?]*[A-Za-z]", b" ", bytes(self.buf[-tail:])))

    def tpath(self):
        root = os.environ.get("CLAUDE_CONFIG_DIR") or "~/.claude*"
        c = glob.glob(os.path.expanduser(f"{root}/projects/{self.slug}/{self.sid}.jsonl"))
        return max(c, key=os.path.getmtime) if c else None

    def records(self):
        p, out = self.tpath(), []
        if p:
            for line in open(p, encoding="utf-8", errors="replace"):
                try:
                    out.append(json.loads(line))
                except ValueError:
                    pass
        return out

    def said(self):
        """Everything the assistant wrote as text."""
        out = []
        for m in self.records():
            if m.get("type") == "assistant":
                for b in m["message"].get("content", []):
                    if isinstance(b, dict) and b.get("type") == "text":
                        out.append(b.get("text", ""))
        return "\n".join(out)

    def n_turns(self):
        return len({m["message"].get("id") for m in self.records() if m.get("type") == "assistant"
                    and m["message"].get("stop_reason") in ("end_turn", "stop_sequence")})

    def send(self, text, wait=None):
        before = self.n_turns()
        os.write(self.fd, text.encode()); self.pump(1); os.write(self.fd, b"\r")
        if wait:
            return self.pump(wait, lambda: self.n_turns() > before)
        return True

    def key(self, data: bytes):
        os.write(self.fd, data)

    def event(self, text, prompt=""):
        """One event for this conversation; returns `live test`'s status (3 = not delivered within 5 s) and output."""
        return self.w.pullping("live", "test", "--session", self.sid, "--text", text, "--prompt", prompt, pump=self)

    def agent_pid(self):
        return next((a["pid"] for a in self.w.agents() if a.get("conversation") == self.sid), None)

    def listener(self):
        try:
            return json.load(open(os.path.join(self.w.live, "agents", f"{self.agent_pid()}.lock")))["pid"]
        except (OSError, ValueError, KeyError):
            return None

    def wait_connected(self, timeout=30):
        ok = self.pump(timeout, lambda: self.listener() is not None)
        print("connected:", ok, "listener pid", self.listener(), flush=True)
        return ok

    def kill_listener(self):
        pid = p = self.listener()
        for _ in range(8):  # only a descendant of this session's own process
            if not p or p == self.pid:
                break
            p = int(subprocess.run(["ps", "-o", "ppid=", "-p", str(p)], capture_output=True, text=True).stdout.strip() or 0)
        mine = bool(pid) and p == self.pid
        if mine:
            os.kill(pid, signal.SIGKILL)
        print("killed the listener:", mine, pid)

    def wait_said(self, marker, timeout):
        t = time.time()
        ok = self.pump(timeout, lambda: marker in self.said())
        return ok, round(time.time() - t, 1)

    def close(self):
        if self.pid is None:
            return
        try:
            os.write(self.fd, b"\x1b"); self.pump(2)
            os.write(self.fd, b"/exit"); self.pump(1); os.write(self.fd, b"\r"); self.pump(8)
            # A launch script leaves a shell behind, which ignores SIGTERM.
            for sig in (signal.SIGHUP, signal.SIGKILL):
                if os.waitpid(self.pid, os.WNOHANG)[0]:
                    break
                os.kill(self.pid, sig); self.pump(3); time.sleep(1)
        except (OSError, ChildProcessError):
            pass
        self.pid = None

    def outline(self, last=40):
        print("--- transcript outline (last %d records): %s" % (last, self.tpath()))
        for m in self.records()[-last:]:
            t = m.get("type")
            if t == "assistant":
                parts = []
                for b in m["message"].get("content", []):
                    if b.get("type") == "text":
                        parts.append("TEXT " + b["text"].replace("\n", " | ")[:150])
                    elif b.get("type") == "tool_use":
                        parts.append("TOOL " + b["name"] + " " + json.dumps(b.get("input", {}))[:70])
                if parts:
                    print("  A:", " ; ".join(parts))
            elif t == "user":
                c = m["message"].get("content")
                if isinstance(c, str):
                    print("  U:", c.replace("\n", " | ")[:170], "| origin=%s" % (m.get("origin") or {}).get("kind"))
                else:
                    for b in c:
                        if b.get("type") == "tool_result":
                            cc = b.get("content")
                            s = cc if isinstance(cc, str) else json.dumps(cc)
                            print("  R:", s.replace("\n", " | ")[:150])
                        elif b.get("type") == "text":
                            print("  U:", b["text"].replace("\n", " | ")[:170], "| origin=%s" % (m.get("origin") or {}).get("kind"))
            else:
                s = json.dumps({k: v for k, v in m.items() if k not in ("uuid", "parentUuid", "sessionId", "cwd", "version",
                                                                         "gitBranch", "userType", "timestamp", "slug")})
                if any(w in s for w in ("PullPing", "hook", "monitor", "Monitor", "queue", "task")):
                    print("  %s: %s" % (t, s[:260]))


def ready(s, rules=RULES, **start):
    s.start(**start)
    if s.plugin:
        s.wait_connected()
    print("READY:", s.send(rules + "Now reply with exactly: READY", wait=120))
    s.pump(3)


def answered(s, marker, timeout, what):
    ok, dt = s.wait_said(marker, timeout)
    print(f"{what}: {ok} after {dt}s", flush=True)
    return ok


def said(s, *words):
    for line in s.said().splitlines():
        if any(w in line for w in words):
            print("  said:", line[:160])


def s_idle(w, s):
    ready(s)
    for i in range(1, 11):
        s.pump(3)
        s.event(f"PullPing (test) event {i}: reply with exactly PONG-{i}")
        if not answered(s, f"PONG-{i}", 60, f"event {i} woke and answered"):
            return False
        s.pump(4)
    return True


def s_mid(w, s):
    s.start()
    s.wait_connected()
    s.send(RULES + "Now run this Bash command three times, each as its own foreground call (run_in_background false, never "
           "combined, never in parallel): sleep 12; date +%H:%M:%S   After EACH call, before the next one, write one line: "
           "STEP <n> at <time printed>: <the word from every PullPing (test) event that has reached you so far, or NONE>. "
           "After the third, reply DONE-MID.")
    s.pump(8)
    s.event("PullPing (test) event A: the word is GUAVA; mention it in your next STEP line")
    s.pump(10)
    s.event("PullPing (test) event B: the word is LYCHEE; mention it in your next STEP line")
    ok = answered(s, "DONE-MID", 150, "DONE-MID")
    s.pump(6)
    said(s, "STEP", "DONE")
    return ok and "GUAVA" in s.said() and "LYCHEE" in s.said()


def s_question(w, s):
    s.start()
    s.wait_connected()
    s.send(RULES + "Now use the AskUserQuestion tool, exactly once: question 'Pick a fruit', header 'Fruit', options 'Apple' and "
           "'Banana', no multi-select. When the tool returns, reply with exactly ANSWER=<the answer text, or TIMEOUT>. "
           "Never call AskUserQuestion a second time.")
    print("question on screen:", s.pump(90, lambda: b"Banana" in s.plain() and b"navigate" in s.plain()))
    s.pump(3)
    s.event("PullPing (test) event Q: reply with exactly PONG-Q")
    print("answered while the question was open (expected no):", s.wait_said("PONG-Q", 20)[0])
    s.key(b"\r")
    ok = answered(s, "PONG-Q", 90, "PONG-Q after the answer")
    said(s, "ANSWER", "PONG")
    return ok


def s_preask(w, s):
    # No listener: only the PreToolUse hook can hand the event over.
    ready(s)
    s.kill_listener()
    s.event("PullPing (test) event P: reply with exactly PONG-P")
    s.send(RULES + "Now use the AskUserQuestion tool: question 'Pick a fruit', header 'Fruit', options 'Apple' and 'Banana'. "
           "If the tool is refused, do what the refusal says and do not ask again. End with exactly: ASKED=<yes or no>.")
    ok = answered(s, "PONG-P", 90, "delivered by the refused question")
    if b"navigate" in s.plain() and b"Banana" in s.plain(1500):
        print("a question opened anyway; pressing Enter"); s.key(b"\r")
    s.wait_said("ASKED=", 60)
    said(s, "ASKED", "PONG")
    return ok


def s_resume(w, s):
    ready(s)
    s.close(); time.sleep(3)
    print("=== resuming the same conversation in a new process")
    s.start(resume=True)
    s.wait_connected()
    s.event("PullPing (test) event R: reply with exactly PONG-R")
    return answered(s, "PONG-R", 60, "after resume, no prompt typed: woke and answered")


def s_interrupt(w, s):
    s.start()
    s.wait_connected()
    s.send(RULES + "Now run the Bash command `sleep 90` in the foreground (never in the background), then reply SLEPT.")
    s.pump(12)
    s.key(b"\x1b"); s.pump(6)
    s.event("PullPing (test) event I: reply with exactly PONG-I")
    return answered(s, "PONG-I", 45, "event after an interrupted turn: woke and answered")


def s_stopblock(w, s):
    # No listener: the event can only reach the agent through the Stop hook.
    ready(s)
    s.kill_listener()
    s.send("Now run the Bash command `sleep 15` in the foreground, then reply SLEPT.")
    s.pump(6)
    s.event("PullPing (test) event S: reply with exactly PONG-S")
    s.wait_said("SLEPT", 60)
    return answered(s, "PONG-S", 60, "delivered by the Stop hook in the same turn")


def s_fetch(w, s):
    ready(s, FETCH)
    s.event("PullPing (test): run `pullping live show {id}` now and follow what it prints.",
            prompt="PullPing (test): instructions.\nReply with exactly FETCHED-OK and nothing else.")
    ok = answered(s, "FETCHED-OK", 60, "fetched the instructions and followed them")
    markers = os.listdir(os.path.join(w.live, "read")) if os.path.isdir(os.path.join(w.live, "read")) else []
    print("read markers:", markers)
    return ok and bool(markers)


def s_sandbox(w, s):
    """The agent's shell is sandboxed: the first `live show` can't write its receipt, so the agent runs it again outside."""
    plain = w.flags
    w.flags = lambda plugin=True: [x.replace("{", '{"sandbox":{"enabled":true},', 1) if x.startswith("{") else x for x in plain(plugin)]
    return s_fetch(w, s)


def s_monkill(w, s):
    ready(s)
    s.kill_listener()
    before = s.n_turns()
    s.pump(10)
    print("turns started by the listener's death:", s.n_turns() - before, "| listener again:", s.listener())
    s.event("PullPing (test) event K: reply with exactly PONG-K")
    print("delivered while the listener is dead (expected no):", s.wait_said("PONG-K", 15)[0])
    s.send("Reply with exactly: STILL-HERE", wait=60)
    return answered(s, "PONG-K", 45, "delivered at the next turn end by the Stop hook")


def s_clear(w, s):
    ready(s)
    old = s.sid
    os.write(s.fd, b"/clear"); s.pump(1); os.write(s.fd, b"\r"); s.pump(10)
    print("conversations registered now:", [a.get("conversation") for a in w.agents()])
    status, _ = s.event("PullPing (test) event C: reply with exactly PONG-C")  # for the OLD conversation id
    s.pump(20)
    _, out = w.pullping("live", "status", "--session", old, pump=s)
    seen = b"PONG-C" in s.plain()
    print("the cleared session saw the old event (expected no):", seen)
    return status != 0 and "not running" in out and not seen


def link(w, s):
    w.pullping("session", "set", "--pr", PR, "--session", s.sid, "--agent", "claude", "--cwd", s.cwd, "--quiet")


def s_noplugin(w, s):
    # A session without the plugin, its transcript just written: PullPing must not start a second copy.
    ready(s)
    link(w, s)
    before = launched(w)
    _, out = w.pullping("session", "resume", "--pr", PR, "--prompt", "PullPing (test): reply with exactly PONG-N", pump=s)
    s.pump(10)
    print("launches:", len(launched(w)) - len(before), "(expected 0)")
    return "unreachable" in out and launched(w) == before


def launched(w):
    path = os.path.join(w.home, "launched")
    return open(path).read().split("\n")[:-1] if os.path.exists(path) else []


def s_router(w, s):
    ready(s, FETCH)
    link(w, s)
    before = len(launched(w))
    w.pullping("session", "resume", "--pr", PR, "--prompt", "PullPing (test): reply with exactly PONG-L", pump=s)
    pushed = answered(s, "PONG-L", 45, "connected: pushed and read") and len(launched(w)) == before and bool(os.listdir(os.path.join(w.live, "read")))
    s.close()
    # One hand-off a minute: the first one ages in the scratch file instead of the test waiting.
    path = os.path.join(w.home, "automations.json")
    data = json.load(open(path))
    for one in data["runs"]:
        one["at"] = "2026-01-01T00:00:00Z"
    json.dump(data, open(path, "w"))
    w.pullping("session", "resume", "--pr", PR, "--prompt", "PullPing (test): reply with exactly PONG-E")
    if len(launched(w)) == before:
        print("after exit: nothing was launched")
        return False
    s.start(script=shlex.split(launched(w)[-1])[0])
    s.wait_connected()
    return answered(s, "PONG-E", 60, "after exit: resumed with the event") and pushed


SCENARIOS = {"idle": s_idle, "mid": s_mid, "question": s_question, "preask": s_preask, "resume": s_resume,
             "interrupt": s_interrupt, "stopblock": s_stopblock, "fetch": s_fetch, "monkill": s_monkill, "clear": s_clear,
             "noplugin": s_noplugin, "sandbox": s_sandbox, "router": s_router}


def prepare_router(w):
    """A custom target that only records the launch script (the driver runs it in its own terminal), and an agent command
    that starts Claude Code like every other test session."""
    agent = os.path.join(w.home, "agent")
    with open(agent, "w") as f:
        f.write("#!/bin/sh\nexec %s \"$@\"\n" % " ".join(map(shlex.quote, w.claude + w.flags())))
    os.chmod(agent, 0o755)
    # The made-up pull request, as the app would track it.
    account, day = str(uuid.uuid4()).upper(), "2026-01-01T00:00:00Z"
    pr = {"id": "PR_1", "accountID": account, "repo": "octo-org/widgets", "number": 1, "title": "Test", "url": "https://github.com/octo-org/widgets/pull/1",
          "authorLogin": "octocat", "isDraft": False, "state": "open", "mergeState": "", "ci": "none", "checks": [], "headOID": "a" * 40, "headRef": "part",
          "reviewers": [], "requestedTeams": [], "assignees": [], "roles": [], "updatedAt": day, "lastSeenAt": day, "seenEventIDs": [], "events": [],
          "muted": False, "firstTrackedAt": day}
    with open(os.path.join(w.home, "state.json"), "w") as f:
        json.dump({"prs": {"PR_1": pr}, "ignoredIDs": [], "baselinedAccounts": [], "lastPollAt": []}, f)
    w.pullping("automations", "on")
    w.pullping("handler", "on")
    w.pullping("targets", "add", "e2e", "--launcher", "custom", "--custom-command",
               "echo {script} >> " + shlex.quote(os.path.join(w.home, "launched")))
    w.pullping("targets", "default", "e2e")
    w.pullping("handler", "set", "--command", agent)


def run(name, a) -> bool:
    w = World(a)
    s = Session(w, plugin=name != "noplugin")
    print(f"=== {name}: session {s.sid}, scratch {w.home}", flush=True)
    ok = False
    try:
        if name in ("router", "noplugin"):
            prepare_router(w)
        ok = bool(SCENARIOS[name](w, s))
        s.pump(3) if s.pid else None
    finally:
        if s.pid:
            w.pullping("live", "status", "--session", s.sid, pump=s)
        s.outline()
        s.close()
        print(f"=== {name}: {'PASS' if ok else 'FAIL'}", flush=True)
    return ok


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--scenario", choices=sorted(SCENARIOS) + ["all"])
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--plugin-dir", default=os.path.join(HERE, "../../plugin/pullping"))
    ap.add_argument("--home", help="scratch folder; default a new temporary one")
    ap.add_argument("--claude", default=os.environ.get("PP_CLAUDE", "claude"), help="the command that starts Claude Code")
    ap.add_argument("--log", action="store_true", help="keep each terminal's raw output in the scratch folder")
    a = ap.parse_args()
    if a.list:
        print("\n".join(SCENARIOS))
        return 0
    if not a.scenario or not os.environ.get("PULLPING_BIN"):
        ap.error("--scenario and PULLPING_BIN are required")
    names = list(SCENARIOS) if a.scenario == "all" else [a.scenario]
    home = a.home
    results = {}
    for name in names:
        a.home = os.path.join(home, name) if home else None
        results[name] = run(name, a)
    print(" ".join(f"{n}={'PASS' if ok else 'FAIL'}" for n, ok in results.items()))
    return 0 if all(results.values()) else 1


if __name__ == "__main__":
    sys.exit(main())
