#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["hidapi"]
# ///
"""Show Rex program status on the Ploopy A+ LEDs.

Rex reports a status for programs in each terminal (OSC 7501): idle, working,
done, blocked, error. This follows every session on this Mac's Rex server (remote
hosts only with PLOOPY_LEDS_REMOTE=1, see LOCAL_ONLY), combines all statuses into one
(blocked > error > done > working > idle) and sends it to the A+ over raw HID.
The firmware picks the colours (see keymap.c, LEDs section).

Each host gets its own worker thread, so a slow (SSH) or offline host never
holds up the others. Live changes come straight from each session's event
stream; a periodic full re-read catches anything missed (closed tabs etc.).

SSH hosts ride the Rex app's own tunnel (see app_tunnels): no SSH connection of
our own. Before 2026-12-16 every call was a fresh `rex -S HOST`, ~700 SSH
connections an hour to a cluster host, each running its job scheduler queries.

It also relays "switch desktop" requests from the A+ to its parent,
ploopy-agent (native, holds the Accessibility permission), via stdout.

Run by launchd: ploopy-agent run uv run --script rex_leds.py
                (a LaunchAgent plist in ~/Library/LaunchAgents)
Logs:           ~/Library/Logs/ploopy-rex-leds.log
Test:           ./led_test.sh
"""

import json
import math
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse
from datetime import datetime, timezone

import hid

REX = shutil.which("rex") or (
    os.path.expanduser("~/Library/Application Support/com.superlogical.rex/RexServer/"
                       "Versions/Current/Rex Server.app/Contents/MacOS/rex")
)
VID, PID = 0x5043, 0x81DB
RAW_USAGE_PAGE, RAW_USAGE = 0xFF60, 0x61

STATUS_CODES = {"idle": 0, "working": 1, "done": 2, "blocked": 3, "error": 4}
PRIORITY = ["blocked", "error", "done", "working"]  # first match wins

ONLY_APP = os.environ.get("PLOOPY_LEDS_ONLY_APP")  # led_test.sh: ignore real tabs
# Local server only (2026-12-17). Remote hosts were polled through the Rex app's
# SSH tunnel sockets; when a tunnel dropped, `rex -S unix://<tunnel>.sock` autostarted
# an empty local server on that path and the app attached to it instead of the remote host.
# Opt back in with PLOOPY_LEDS_REMOTE=1 (remote calls now pass --autostart=false).
LOCAL_ONLY = not os.environ.get("PLOOPY_LEDS_REMOTE")
MAX_AGE_S = {"done": 10 * 60, "error": 30 * 60}  # blocked never expires
HEARTBEAT_S = 30  # firmware falls back to idle after 90 s of silence

LOCAL = ""  # host label for this Mac's server
# Remote: event streams carry live changes; polling only finds new sessions and
# repairs missed events, so it can be slow.
SESSION_POLL_S = {True: 3, False: 60}  # local / remote: look for new sessions
RESYNC_S = {True: 30, False: 600}  # local / remote: full re-read of all blocks
OFFLINE_AFTER = 3  # consecutive failures before a host counts as offline
RETRY_S = 10  # after a failure, while still counted online
OFFLINE_RETRY_S = 30
HOSTS_REFRESH_S = 600

TUNNEL_RE = re.compile(r"rex __internal ssh-tunnel (\S+)")
FORWARD_RE = re.compile(r" -L (/.+?\.sock):\S")


def log(*args):
    print(time.strftime("%H:%M:%S"), *args, file=sys.stderr, flush=True)


def command(line):
    """Ask ploopy-agent (our parent process) to do something native."""
    print(line, flush=True)


def counts(record):
    """Whether a status record should affect the LEDs."""
    state = record.get("state")
    if not state or state == "clear":
        return False
    if ONLY_APP and record.get("app") != ONLY_APP:
        return False
    ttl = MAX_AGE_S.get(state)
    if ttl is None:
        return True
    # Rex keeps done/error until the program clears them, which can be hours.
    try:
        updated = datetime.fromisoformat(record["updated_at"])
    except (KeyError, ValueError):
        return True
    return (datetime.now(timezone.utc) - updated).total_seconds() <= ttl


class State:
    def __init__(self):
        self.lock = threading.Lock()
        self.records = {}  # (host, block_id) -> {record_id: record}
        self.changed = threading.Event()

    def set_block(self, key, records):
        with self.lock:
            recs = {r.get("id", ""): r for r in records if r.get("state")}
            if recs:
                self.records[key] = recs
            else:
                self.records.pop(key, None)
        self.changed.set()

    def update_record(self, key, record_id, record):
        with self.lock:
            if not record or record.get("state") in (None, "clear"):
                self.records.get(key, {}).pop(record_id, None)
            else:
                self.records.setdefault(key, {})[record_id] = record
        self.changed.set()

    def remove_records(self, key, record_ids):
        with self.lock:
            recs = self.records.get(key, {})
            for rid in record_ids or list(recs):
                recs.pop(rid, None)
        self.changed.set()

    def prune_host(self, host, live_block_ids):
        with self.lock:
            for key in [k for k in self.records if k[0] == host and k[1] not in live_block_ids]:
                del self.records[key]
        self.changed.set()

    def drop_host(self, host):
        self.prune_host(host, set())

    def overall(self):
        with self.lock:
            present = {r["state"] for recs in self.records.values() for r in recs.values() if counts(r)}
        for state in PRIORITY:
            if state in present:
                return state
        return "idle"


class Host(threading.Thread):
    """Follows one Rex server: its sessions' event streams plus periodic re-reads."""

    def __init__(self, label, state, endpoints=()):
        super().__init__(daemon=True, name=f"host:{label or 'local'}")
        self.label = label
        self.local = label == LOCAL
        self.endpoints = tuple(endpoints)
        self.state = state
        self.sessions = set()
        self.sessions_lock = threading.Lock()
        self.server = label  # what `rex -S` talks to; see target()

    def target(self):
        """Where to reach this host now: (server for `rex -S`, how), or None.

        Non-SSH hosts (e.g. https) are reached directly. An SSH host goes
        through the Rex app's tunnel socket. If the app's tunnel has no socket
        (it bridges over stdio, as some do), we go direct. If the app is
        not connected to the host at all, we stay offline instead of opening
        SSH connections of our own: they would fail the same way and pile up.
        """
        ssh = [e for e in self.endpoints if e.startswith("ssh://")]
        if not ssh:
            return self.label, "direct"
        tunnels = app_tunnels()
        for e in ssh:
            if tunnels.get(e):
                return "unix://" + urllib.parse.quote(tunnels[e]), "app tunnel"
        if any(e in tunnels for e in ssh):
            return self.label, "direct ssh (app tunnel has no socket)"
        return None

    def cmd(self, *args):
        base = [REX] if self.local else [REX, "--autostart=false", "-S", self.server, "--timeout", "10s"]
        return base + list(args)

    def rex_json(self, *args, timeout=30):
        out = subprocess.run(self.cmd(*args), capture_output=True, text=True, timeout=timeout)
        if out.returncode != 0:
            raise RuntimeError((out.stderr.strip().splitlines() or ["failed"])[-1])
        return json.loads(out.stdout)

    def resync(self):
        ids = subprocess.run(
            self.cmd("block", "ls", "-A", "-q", "--short=false"),
            capture_output=True, text=True, timeout=30, check=True,
        ).stdout.split()
        self.state.prune_host(self.label, set(ids))
        for block_id in ids:
            try:
                # -s <block>: look in the block's own session.
                recs = self.rex_json("-s", block_id, "block", "call", "-b", block_id, "program_status")
                self.state.set_block((self.label, block_id), recs.get("records", []))
            except Exception:
                self.state.set_block((self.label, block_id), [])

    def follow(self, session_id):
        proc = subprocess.Popen(
            self.cmd("events", "-s", session_id, "--json"),
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
        )
        try:
            # Catch statuses reported before we started listening.
            try:
                ids = subprocess.run(
                    self.cmd("-s", session_id, "block", "ls", "-q", "--short=false"),
                    capture_output=True, text=True, timeout=30,
                ).stdout.split()
                for block_id in ids:
                    recs = self.rex_json("-s", block_id, "block", "call", "-b", block_id, "program_status")
                    self.state.set_block((self.label, block_id), recs.get("records", []))
            except Exception:
                pass
            for line in proc.stdout:
                try:
                    ev = json.loads(line)["payload"]["event"]
                except (ValueError, KeyError, TypeError):
                    continue
                if ev.get("type") != "block_event":
                    continue
                p = ev.get("payload", {})
                key = (self.label, p.get("block_id"))
                inner = p.get("payload", {})
                if p.get("name") == "program_status_changed":
                    self.state.update_record(key, inner.get("id", ""), inner.get("record"))
                elif p.get("name") == "program_status_removed":
                    self.state.remove_records(key, inner.get("ids"))
        finally:
            proc.kill()
            with self.sessions_lock:
                self.sessions.discard(session_id)

    def run(self):
        online, failures, last_resync, how = None, 0, 0.0, None
        name = self.label or "local"
        while True:
            try:
                if not self.local:
                    found = self.target()
                    if found is None:
                        raise RuntimeError("the Rex app is not connected to this host")
                    self.server, now_how = found
                    if online is True and now_how != how:
                        log(f"{name}: now via {now_how}")
                    how = now_how
                current = {s["session_id"] for s in self.rex_json("ls", "--json").get("sessions", [])}
                with self.sessions_lock:
                    new = current - self.sessions
                    self.sessions |= new
                for sid in new:
                    threading.Thread(target=self.follow, args=(sid,), daemon=True).start()
                if time.monotonic() - last_resync > RESYNC_S[self.local]:
                    self.resync()
                    last_resync = time.monotonic()
                if online is not True:
                    via = f", via {how}" if how else ""
                    log(f"{name}: online, {len(current)} sessions{via}")
                online, failures = True, 0
                time.sleep(SESSION_POLL_S[self.local])
            except Exception as e:
                # One timeout on a lossy link is not "offline": keep the host's
                # statuses until OFFLINE_AFTER failures in a row.
                failures += 1
                if failures >= OFFLINE_AFTER and online is not False:
                    log(f"{name}: offline ({str(e)[:80]})")
                    self.state.drop_host(self.label)
                    online, last_resync = False, 0.0
                time.sleep(RETRY_S if failures < OFFLINE_AFTER else OFFLINE_RETRY_S)


def app_tunnels():
    """The Rex app's SSH tunnels: {ssh:// endpoint: local socket path or None}.

    The app keeps one `rex __internal ssh-tunnel ENDPOINT` process per connected
    SSH host. Usually its ssh child forwards the remote server's socket to a
    local one (`-L LOCAL.sock:REMOTE`); calls through it open no new SSH
    connection (one cluster host: 0.65 s a call against 2.65 s for `rex -S HOST`). A tunnel
    that bridges over stdio instead has no socket: None.
    """
    try:
        out = subprocess.run(
            ["ps", "-axww", "-o", "pid=,ppid=,command="],
            capture_output=True, text=True, timeout=5,
        ).stdout
    except Exception:
        return {}
    procs = [p for p in (line.split(None, 2) for line in out.splitlines()) if len(p) == 3]
    tunnels = {}  # tunnel pid -> endpoint
    for pid, _, command_line in procs:
        m = TUNNEL_RE.search(command_line)
        if m:
            tunnels[pid] = m.group(1)
    found = {endpoint: None for endpoint in tunnels.values()}
    for _, ppid, command_line in procs:
        if ppid in tunnels:
            m = FORWARD_RE.search(command_line)
            if m and os.path.exists(m.group(1)):
                found[tunnels[ppid]] = m.group(1)
    return found


def remote_hosts():
    """Remote hosts from `rex hosts` as (label, endpoints), one per endpoint set."""
    try:
        out = subprocess.run([REX, "hosts", "--json"], capture_output=True, text=True, timeout=15)
        hosts = json.loads(out.stdout).get("hosts", [])
    except Exception as e:
        log("rex hosts failed:", e)
        return []
    found, seen = [], set()
    for entry in hosts:
        h = entry.get("host", {})
        endpoints = tuple(sorted(h.get("endpoints", [])))
        if h.get("label") and endpoints not in seen:
            seen.add(endpoints)
            found.append((h["label"], endpoints))
    return found


def manage_hosts(state):
    started = {}
    while True:
        hosts = [(LOCAL, ())] + ([] if LOCAL_ONLY else remote_hosts())
        for label, endpoints in hosts:
            if label not in started:
                started[label] = Host(label, state, endpoints)
                started[label].start()
        time.sleep(HOSTS_REFRESH_S)


def open_device():
    for d in hid.enumerate(VID, PID):
        if d.get("usage_page") == RAW_USAGE_PAGE and d.get("usage") == RAW_USAGE:
            dev = hid.device()
            dev.open_path(d["path"])
            return dev
    return None


# ---------------------------------------------------------------- scrolling
# The A+ streams raw wheel motion (sensor units, 5760 = one turn) while we ask
# for it; this turns it into trackpad-style pixel scrolling (began/changed/
# ended phases, so apps rubber-band at edges) plus light momentum, posted by
# ploopy-agent. Tune freely here: no agent rebuild needed.
SMOOTH_SCROLL = os.environ.get("PLOOPY_AGENT") == "1"  # needs the native agent
PX_PER_UNIT = 0.08          # slow rolling: one turn ~ 460 px
SCROLL_GAIN_MAX = 3.5       # fast spins scroll up to 3.5x further per turn
SCROLL_SPEED_LOW = 2.5      # units/ms (~0.4 turn/s): below this, gain 1
SCROLL_SPEED_HIGH = 15.0    # units/ms (~2.6 turns/s): at/above this, full gain
RELEASE_S = 0.05            # no wheel motion this long = fingers off
MOMENTUM = True             # light glide after a fast roll; False = none
MOMENTUM_SHARE = 0.4        # fraction of the release speed that glides on
MOMENTUM_MIN_SPEED = 6.0    # px per frame: only fast rolls glide
MOMENTUM_DECAY = 0.92       # per 8 ms frame (~0.3 s glide)
SIGN_Y, SIGN_X = 1, 1       # flip to -1 if a direction feels backwards
# Ball scrolling (hold Top Right Right): raw ball counts, 1200 per inch at 1200 DPI.
# Acceleration: gain eases (smoothstep) from 1 at SPEED_LOW to GAIN_MAX at
# SPEED_HIGH, on a smoothed speed so the boost doesn't flicker.
# History: 0.25 px, 1-3x between 1.5 and 8 counts/ms (felt linear).
BALL_PX_PER_COUNT = 0.15    # slow rolling: one inch of ball ~ 180 px (precise)
BALL_GAIN_MAX = 6.0         # fast flicks: up to 6x (one inch ~ 1080 px)
BALL_SPEED_LOW = 0.6        # counts/ms (~0.5 in/s): below this, gain 1
BALL_SPEED_HIGH = 6.0       # counts/ms (~5 in/s): at/above this, full gain
BALL_SPEED_SMOOTHING = 0.35 # share of each new speed sample (0..1)
BALL_MOMENTUM = False       # no glide after ball scrolling: ball stops = page stops
                            # (2026-12-17: the glide felt elastic, kept going after the ball stopped)


class Scroller(threading.Thread):
    FRAME_S = 0.008

    def __init__(self):
        super().__init__(daemon=True, name="scroller")
        self.lock = threading.Lock()
        self.pend_y = self.pend_x = 0.0
        self.last_in = self.last_feed = self.last_ball = 0.0
        self.ball_speed = 0.0
        self.state = "idle"
        self.vy = self.vx = 0.0  # recent px per frame
        self.my = self.mx = 0.0  # momentum px per frame
        self.from_ball = False   # last input came from the ball, not a wheel

    @staticmethod
    def gain(speed, low=SCROLL_SPEED_LOW, high=SCROLL_SPEED_HIGH, top=SCROLL_GAIN_MAX):
        t = (speed - low) / (high - low)
        t = min(max(t, 0.0), 1.0)
        return 1.0 + (top - 1.0) * t * t * (3 - 2 * t)

    def add(self, dy, dx, now, ball=False):
        with self.lock:
            self.from_ball = ball
            self.pend_y += dy * SIGN_Y
            self.pend_x += dx * SIGN_X
            self.last_in = now

    def feed(self, v_units, h_units):
        now = time.monotonic()
        dt_ms = min(max((now - self.last_feed) * 1000, 4.0), 60.0)
        self.last_feed = now
        g = self.gain(math.hypot(v_units, h_units) / dt_ms)
        # v > 0 = wheel down -> scroll down (negative); h > 0 = right.
        self.add(-v_units * PX_PER_UNIT * g, -h_units * PX_PER_UNIT * g, now)

    def feed_ball(self, y_counts, x_counts):
        now = time.monotonic()
        gap_ms = (now - self.last_ball) * 1000
        self.last_ball = now
        if gap_ms > 60:  # a pause: start from rest, not the last fast speed
            self.ball_speed, gap_ms = 0.0, 8.0
        speed = math.hypot(y_counts, x_counts) / max(gap_ms, 4.0)
        self.ball_speed += BALL_SPEED_SMOOTHING * (speed - self.ball_speed)
        g = self.gain(self.ball_speed, BALL_SPEED_LOW, BALL_SPEED_HIGH, BALL_GAIN_MAX)
        # Ball down -> scroll down, like the wheel.
        self.add(-y_counts * BALL_PX_PER_COUNT * g, -x_counts * BALL_PX_PER_COUNT * g, now, ball=True)

    @staticmethod
    def emit(dy, dx, phase, momentum):
        command(f"SCROLLEV {dy:.2f} {dx:.2f} {phase} {momentum}")

    def step(self):
        with self.lock:
            py, px, last_in, ball = self.pend_y, self.pend_x, self.last_in, self.from_ball
            self.pend_y = self.pend_x = 0.0
        now = time.monotonic()
        if py or px:
            if self.state == "momentum":
                self.emit(0, 0, 0, 3)
            self.emit(py, px, 2 if self.state == "scrolling" else 1, 0)
            self.state = "scrolling"
            self.vy, self.vx = 0.5 * self.vy + 0.5 * py, 0.5 * self.vx + 0.5 * px
        elif self.state == "scrolling":
            # Keep the last real rolling speed while waiting to call it a release.
            if now - last_in > RELEASE_S:
                self.emit(0, 0, 4, 0)
                glide = BALL_MOMENTUM if ball else MOMENTUM
                if glide and math.hypot(self.vy, self.vx) > MOMENTUM_MIN_SPEED:
                    self.my, self.mx = self.vy * MOMENTUM_SHARE, self.vx * MOMENTUM_SHARE
                    self.emit(self.my, self.mx, 0, 1)
                    self.state = "momentum"
                else:
                    self.state = "idle"
                self.vy = self.vx = 0.0
        elif self.state == "momentum":
            self.my *= MOMENTUM_DECAY
            self.mx *= MOMENTUM_DECAY
            if math.hypot(self.my, self.mx) < 0.5:
                self.emit(0, 0, 0, 3)
                self.state = "idle"
            else:
                self.emit(self.my, self.mx, 0, 2)

    def run(self):
        while True:
            time.sleep(self.FRAME_S)
            try:
                self.step()
            except Exception as e:
                log("scroll error:", e)


SCROLLER = Scroller()


def handle_report(data):
    """From the A+: 'P' 0x02 <0|1> = switch desktop left/right;
    'P' 0x03 v(int16) h(int16) = raw wheel motion for smooth scrolling;
    'P' 0x04 y(int16) x(int16) = raw ball motion while Top Right Right is held."""
    if len(data) < 3 or data[0] != ord("P"):
        return
    if data[1] == 0x02:
        command("SPACE right" if data[2] else "SPACE left")
    elif data[1] == 0x03 and len(data) >= 6 and SMOOTH_SCROLL:
        v = int.from_bytes(bytes(data[2:4]), "little", signed=True)
        h = int.from_bytes(bytes(data[4:6]), "little", signed=True)
        SCROLLER.feed(v, h)
    elif data[1] == 0x04 and len(data) >= 6 and SMOOTH_SCROLL:
        y = int.from_bytes(bytes(data[2:4]), "little", signed=True)
        x = int.from_bytes(bytes(data[4:6]), "little", signed=True)
        SCROLLER.feed_ball(y, x)
    elif data[1] == 0x05 and len(data) >= 6:
        ms = data[4] | data[5] << 8
        log(f"{'Forward' if data[2] else 'Back'} clicked again after {ms} ms ->",
            "double" if data[3] else "single")


def send(dev, status):
    report = bytes([0x00, ord("P"), 0x01, STATUS_CODES[status], 1 if SMOOTH_SCROLL else 0]) + bytes(28)
    if dev.write(report) < 0:
        raise OSError("write failed")


def main():
    state = State()
    threading.Thread(target=manage_hosts, args=(state,), daemon=True).start()
    if SMOOTH_SCROLL:
        SCROLLER.start()

    dev, sent, last_send = None, None, 0.0
    while True:
        # One handle does both directions (hidapi opens devices exclusively on
        # macOS). Reading doubles as the loop's pacing: 50 ms keeps desktop
        # switches snappy; status changes are picked up on the next pass.
        if dev is not None:
            try:
                data = dev.read(64, 50)
                if data:
                    handle_report(data)
            except Exception as e:
                log("A+ lost:", e)
                try:
                    dev.close()
                except Exception:
                    pass
                dev = None
        else:
            state.changed.wait(timeout=1.0)
        state.changed.clear()
        now = time.monotonic()
        status = state.overall()

        if dev is None:
            try:
                dev = open_device()
                if dev:
                    log("A+ connected")
                    sent = None
            except Exception as e:
                log("open failed:", e)
        if dev is None:
            time.sleep(4)  # trackball unplugged or old firmware
            continue
        if status != sent or now - last_send > HEARTBEAT_S:
            try:
                send(dev, status)
                if status != sent:
                    log("status:", status)
                sent, last_send = status, now
            except Exception as e:
                log("A+ lost:", e)
                try:
                    dev.close()
                except Exception:
                    pass
                dev = None


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
