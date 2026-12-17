# Swift ploopy-agent Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Mac helper (`host/ploopy-agent` in C plus `host/rex_leds.py` run through uv) with one signed Swift binary. The binary keeps its macOS posting permission across rebuilds.

**Architecture:** A SwiftPM package in `aplus/agent/` has two targets.
- `PloopyCore` is pure logic with no OS calls and is unit-tested: report parsing, the scroll engine, Rex status merging and config.
- `ploopy-agent` holds the macOS glue: IOHIDManager, CGEvent, the desktop switch and the `rex` subprocesses.

All runtime work runs on one serial DispatchQueue (`agent`), so there are no locks. The scroll timer runs only while scrolling. The binary is signed with the Apple Development certificate, so the macOS permission follows the certificate, not the binary's hash.

**Tech Stack:** Swift 6.4 (Xcode, macOS 27), SwiftPM, Swift Testing, IOKit HID, CoreGraphics. No third-party dependencies.

**Spec:** There is no separate spec document. The behaviour to keep is the current helper, `host/ploopy_agent.c` plus `host/rex_leds.py` (version of 2026-12-17 with `BALL_MOMENTUM = False`). Design decisions are under "Decisions" below.

## Decisions

- **Local Rex server only.** Remote-host polling is already off by default (`LOCAL_ONLY`, 2026-12-17) and is not ported. `PLOOPY_LEDS_REMOTE` is dropped.
- **Tunables live in a JSON file**: `~/.config/ploopy/ploopy.json`, seeded from the repo's `aplus/agent/ploopy.json`. They are read at startup, keys are optional, and missing keys use the defaults. Tuning means editing the file and running `launchctl kickstart -k`, with no rebuild.
- **Dock-swipe fallback:** it is ported through `dlsym` (`SLEventSetIOHIDEvent`, `IOHIDEvent*`). The raw-offset `poke_hid_event` fallback is dropped. If the symbol is missing, the agent logs it and skips the swipe. ISSCli remains the primary path.
- **Permission:** the agent checks `CGPreflightPostEventAccess` every 10 s until it is granted. When it is granted, it turns smooth scrolling on and resends status, with no restart.
- **Repo vs install:** the source lives in the public repo (`~/Dropbox/projects_AI/ploopy`). `install.sh` builds and signs `agent/bin/ploopy-agent` (gitignored), then copies it to `~/.local/libexec/ploopy-agent`, which is outside Dropbox: Dropbox can make a file online-only, and launchd would then fail to start it. Until Task 7, the running C/Python helper stays in `~/.config/ploopy/aplus/host/`.
- **No personal data in the repo:** the signing identity comes from `$PLOOPY_SIGN_IDENTITY`; when that is unset, `install.sh` uses the first `Apple Development` identity from `security find-identity -v -p codesigning`. The launchd plist is written by `install.sh` from `agent/launchd.plist.in` (the `@HOME@` placeholder is filled in) and is never committed.
- **Signing:** `codesign --force --sign "$PLOOPY_SIGN_IDENTITY" --identifier io.github.eloualiche.ploopy-agent`. The current certificate expires on 2027-10-18. Renewing it means one more permission grant.

## Global Constraints

- No firmware change. The HID protocol stays byte-for-byte the same:
  - In: `'P' 0x02 dir`, `'P' 0x03 v h`, `'P' 0x04 y x`, `'P' 0x05 fwd double ms_lo ms_hi`. The int16 values are little-endian and signed.
  - Out: 32 bytes `'P' 0x01 status smooth` followed by 28 zeros, report ID 0.
- Device match: VID `0x5043`, PID `0x81DB`, usage page `0xFF60`, usage `0x61`.
- Default tunables equal the current Python values (see Task 2).
- Status codes: idle 0, working 1, done 2, blocked 3, error 4. Priority: blocked > error > done > working > idle. Expiry: done 600 s, error 1800 s, blocked never.
- Heartbeat: status is resent at least every 30 s. Without it, the firmware drops to idle after 90 s.
- Log format: `HH:mm:ss message` on stderr, written to `~/Library/Logs/ploopy-rex-leds.log`.
- launchd label: the helper running now uses the user's existing label, written `<label>` in this plan. From Task 7 on, the label is `io.github.eloualiche.ploopy-agent`.
- Never touch `com.apple.symbolichotkeys` and never send keyboard shortcuts.

## Review Focus

1. **A+ unplugged or replugged, or Mac sleep/wake:** the agent reconnects through IOHIDManager callbacks and resends status within 1 s. It does not crash or need a restart. (Task 5, manual step.)
2. **Rex server not running, or `rex` missing:** the LEDs fall back to idle. No crash, and `rex events` processes don't pile up (each exits with its session, and the agent kills them on exit). (Task 6, manual step.)
3. **Permission not yet granted:** no events are posted and the smooth flag is sent as 0, so the firmware uses wheel notches. Granting turns smooth scrolling on within 10 s. (Task 5, manual step.)
4. **Malformed `ploopy.json`:** the agent logs one line and uses the defaults. It must not crash-loop under launchd. (Task 2, unit test.)
5. **New input during a momentum glide:** the momentum-end event is posted before the new `began`, so apps don't stack two scroll gestures. (Task 2, unit test.)

---

### Task 1: Package scaffold and HID report codec

**Files:**
- Create: `aplus/agent/Package.swift`
- Create: `aplus/agent/Sources/PloopyCore/Reports.swift`
- Create: `aplus/agent/Sources/ploopy-agent/main.swift` (stub: prints usage, exits 64)
- Create: `aplus/agent/Tests/PloopyCoreTests/ReportsTests.swift`
- Create: `aplus/.gitignore` (`agent/.build/`, `agent/bin/`, `*.uf2`)

**Interfaces:**
- Produces:
  - `public enum Status: String, CaseIterable { case idle, working, done, blocked, error; public var code: UInt8 }`
  - `public enum Report: Equatable { case space(right: Bool); case wheel(v: Int16, h: Int16); case ball(y: Int16, x: Int16); case clickTiming(forward: Bool, double: Bool, ms: UInt16) }`
  - `public func parseReport(_ bytes: [UInt8]) -> Report?`
  - `public func statusReport(_ status: Status, smooth: Bool) -> [UInt8]`, which returns exactly 32 bytes

- [ ] **Step 1: Ask the user before running `git init` in `aplus/`** (there is no repo yet). Then commit the existing tree as a baseline: `git add -A && git commit -m "chore: baseline before Swift agent"`.
- [ ] **Step 2: Write `Package.swift`.** Use `// swift-tools-version: 6.0` and `platforms: [.macOS(.v15)]`. Define a library target `PloopyCore`, an executable target `ploopy-agent` that depends on it, and a test target `PloopyCoreTests`.
- [ ] **Step 3: Write the failing tests** in `ReportsTests.swift` (Swift Testing, `import Testing`):
  - `parseBall`: `parseReport([0x50,0x04,0xFB,0xFF,0x03,0x00]) == .ball(y: -5, x: 3)`
  - `parseWheel`: `parseReport([0x50,0x03,0x10,0x00,0xF0,0xFF]) == .wheel(v: 16, h: -16)`
  - `parseSpace`: `[0x50,0x02,0x01]` gives `.space(right: true)`, and `[0x50,0x02,0x00]` gives `.space(right: false)`
  - `parseClickTiming`: `[0x50,0x05,1,1,0x2C,0x01] == .clickTiming(forward: true, double: true, ms: 300)`
  - `rejectsJunk`: these all give `nil`: `[]`, `[0x51,0x04,0,0,0,0]`, `[0x50,0x04,0,0]` (too short for its type) and `[0x50,0x09,0,0,0,0]`
  - `statusBytes`: `statusReport(.blocked, smooth: true) == [0x50,0x01,3,1] + Array(repeating: 0, count: 28)`
- [ ] **Step 4: Run** `cd aplus/agent && swift test`. Expected: compile failure (`parseReport` is undefined).
- [ ] **Step 5: Implement `Reports.swift`.**
- [ ] **Step 6: Run `swift test`.** Expected: all `ReportsTests` pass.
- [ ] **Step 7: Commit** with `git commit -m "feat(agent): Swift package and HID report codec"`.

### Task 2: Scroll engine and config

**Files:**
- Create: `aplus/agent/Sources/PloopyCore/Config.swift`
- Create: `aplus/agent/Sources/PloopyCore/ScrollEngine.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/ConfigTests.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/ScrollEngineTests.swift`
- Create: `aplus/agent/ploopy.json` (contains `{}`; JSON has no comments, so the keys are documented in the README in Task 7)

**Interfaces:**
- Produces:
  - `public struct ScrollConfig: Codable, Equatable`. Fields and defaults:
    - `pxPerUnit = 0.08`
    - `gainMax = 3.5`, `speedLow = 2.5`, `speedHigh = 15.0`
    - `releaseS = 0.05`
    - `momentum = true`, `momentumShare = 0.4`, `momentumMinSpeed = 6.0`, `momentumDecay = 0.92`
    - `signY = 1.0`, `signX = 1.0`
    - `ballPxPerCount = 0.15`, `ballGainMax = 6.0`, `ballSpeedLow = 0.6`, `ballSpeedHigh = 6.0`, `ballSpeedSmoothing = 0.35`
    - `ballMomentum = false`
  - `public struct AgentConfig: Codable, Equatable { public var scroll: ScrollConfig; public var onlyApp: String? }`. Every key is optional when decoding, using `decodeIfPresent ?? default`.
  - `public static func AgentConfig.load(from url: URL, log: (String) -> Void) -> AgentConfig`. A missing file returns the defaults silently. A malformed file logs `config: <error>, using defaults` and returns the defaults.
  - `public struct ScrollEvent: Equatable { public var dy, dx: Double; public var phase: Int64; public var momentum: Int64 }`. Phase values: 0 none, 1 began, 2 changed, 4 ended. Momentum values: 0 none, 1 begin, 2 continue, 3 end.
  - `public final class ScrollEngine`:
    - `init(_ c: ScrollConfig)`
    - `func feedWheel(v: Int16, h: Int16, at t: TimeInterval)`
    - `func feedBall(y: Int16, x: Int16, at t: TimeInterval)`
    - `func step(at t: TimeInterval) -> [ScrollEvent]`, called once per 8 ms frame
    - `var isIdle: Bool { get }`
    - `static func gain(_ speed: Double, low: Double, high: Double, top: Double) -> Double`

The engine ports `Scroller` from `rex_leds.py` lines 380–466 exactly: same states (idle, scrolling, momentum), same smoothing, same release rule. The time is injected (`at:`) and nothing reads the clock.

- [ ] **Step 1: Write the failing `ConfigTests`:**
  - `defaultsMatchPython`: `AgentConfig.load(from: missingURL)` gives `scroll.ballMomentum == false`, `scroll.pxPerUnit == 0.08` and `scroll.momentumDecay == 0.92`
  - `partialOverride`: file `{"scroll":{"ballGainMax":4}}` gives `ballGainMax == 4` and `ballPxPerCount == 0.15`
  - `malformedFallsBack`: file `{"scroll":` gives the defaults, and the `log` closure was called once with a line containing `"using defaults"`
- [ ] **Step 2: Write the failing `ScrollEngineTests`.** Use `ScrollConfig()` and drive `t` by hand in steps of 0.008:
  - `gainCurve`: `gain(2.5,…2.5,15,3.5) == 1`, `gain(15,…) == 3.5` and `gain(8.75,…) == 2.25` (the smoothstep midpoint)
  - `wheelBeganThenChanged`: `feedWheel(v:100,h:0,at:1.0)`, then `step(at:1.008)` gives `[ScrollEvent(dy:-8,dx:0,phase:1,momentum:0)]`. Another feed and step gives phase 2.
  - `wheelReleaseGlides`: `feedWheel(v:1000,h:0,at:1.0)`. The first feed has dt clamped to 60 ms, so speed is 16.7, gain is 3.5 and dy is −280. `step(at:1.008)` gives `(-280,0,1,0)` and smoothed vy = −140. Then step every 8 ms with no input. The first step after `t > 1.05` gives `[(0,0,4,0), (-56,0,0,1)]`. Next comes `(-51.52,0,0,2)`, and each continue is 0.92× the last until |dy| < 0.5, which gives `(0,0,0,3)`. Then `isIdle == true`.
  - `ballStopsDead`: feed a fast ball (`y:400`) for 5 frames, then stop. After release the only event is `(0,0,4,0)`, with no momentum events, and `isIdle == true`.
  - `ballMomentumOptIn`: same as `ballStopsDead` but with `ballMomentum = true`, and momentum events do appear
  - `ballPauseResetsSpeed`: a fast ball, then a feed 100 ms later of `y:4` gives gain 1, so dy = −4 × 0.15 = −0.6
  - `inputDuringMomentumEndsItFirst` (Review Focus 5): start a wheel glide, then `feedWheel` again mid-glide. The next `step` returns exactly `[(0,0,0,3), (dy,…,1,0)]` in that order.
  - `slowWheelNoGlide`: feed `v:10` (dy −0.8), then release gives only `(0,0,4,0)`
- [ ] **Step 3: Run `swift test`.** Expected: compile failure.
- [ ] **Step 4: Implement `Config.swift` and `ScrollEngine.swift`.**
- [ ] **Step 5: Run `swift test`.** Expected: everything passes.
- [ ] **Step 6: Commit** with `git commit -m "feat(agent): scroll engine and JSON config"`.

### Task 3: Rex status board and event parsing

**Files:**
- Create: `aplus/agent/Sources/PloopyCore/StatusBoard.swift`
- Create: `aplus/agent/Sources/PloopyCore/RexJSON.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/StatusBoardTests.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/RexJSONTests.swift`

**Interfaces:**
- Produces:
  - `public struct StatusRecord: Decodable, Equatable`, with fields `id: String` (default `""`), `state: String?`, `app: String?` and `updatedAt: Date?`. `updatedAt` is decoded from `updated_at` as ISO-8601 with fractional seconds; if it can't be parsed it is `nil`, which counts as never expiring.
  - `public enum RexEvent: Equatable { case statusChanged(block: String, id: String, record: StatusRecord?); case statusRemoved(block: String, ids: [String]?) }`
  - `public func parseEventLine(_ line: String) -> RexEvent?`. It reads `.payload.event` where `type == "block_event"`. `name` is either `program_status_changed` (inner `{id, record}`) or `program_status_removed` (inner `{ids}`).
  - `public func parseSessions(_ data: Data) -> [String]`, from `rex ls --json`, as `.sessions[].session_id`
  - `public func parseProgramStatus(_ data: Data) -> [StatusRecord]`, from `rex block call … program_status`, as `.records`
  - `public final class StatusBoard`:
    - `init(onlyApp: String?)`
    - `func setBlock(_ block: String, _ records: [StatusRecord])`
    - `func update(block: String, id: String, record: StatusRecord?)`
    - `func remove(block: String, ids: [String]?)`
    - `func prune(keeping live: Set<String>)`
    - `func overall(now: Date) -> Status`

Behaviour is ported from `State`, `counts` and the parsing in `Host.follow`, `rex_leds.py` lines 86–148 and 214–235.

- [ ] **Step 1: Write the failing tests:**
  - `priority`: records in states working, done and blocked give `.blocked`. Removing the blocked one gives `.done`.
  - `doneExpires`: done with `updatedAt = now − 601 s` gives `.idle`, and `now − 599 s` gives `.done`
  - `errorExpires`: 1801 s old gives `.idle`
  - `blockedNeverExpires`: blocked from 1 day ago gives `.blocked`
  - `clearRemoves`: `update(block:"b",id:"r",record: state "clear")` drops the record
  - `onlyAppFilter`: with `onlyApp: "ledtest"`, a blocked record with app `"zsh"` gives `.idle`
  - `pruneDropsDeadBlocks`: after `prune(keeping: ["b1"])`, records of `b2` are gone
  - `parseChanged`: the line `{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_changed","payload":{"id":"r1","record":{"id":"r1","state":"working","app":"claude","updated_at":"2026-12-17T08:00:00.123Z"}}}}}}` gives `.statusChanged(block:"b1", id:"r1", record: …state "working")`
  - `parseRemovedAll`: `program_status_removed` without `ids` gives `.statusRemoved(block:"b1", ids:nil)`
  - `parseIgnoresOther`: a non-block event and garbage text both give `nil`
- [ ] **Step 2: Run `swift test`.** Expected: compile failure.
- [ ] **Step 3: Implement both files.**
- [ ] **Step 4: Run `swift test`.** Expected: everything passes.
- [ ] **Step 5: Commit** with `git commit -m "feat(agent): Rex status board and JSON parsing"`.

### Task 4: Native posting, desktop switch and the `check`/`left`/`right` commands

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/EventPoster.swift`
- Create: `aplus/agent/Sources/ploopy-agent/SpaceSwitcher.swift`
- Create: `aplus/agent/Sources/ploopy-agent/Log.swift`
- Create: `aplus/agent/install.sh`
- Modify: `aplus/agent/Sources/ploopy-agent/main.swift`

**Interfaces:**
- Consumes: `ScrollEvent` (Task 2)
- Produces:
  - `func log(_ s: String)`, which writes `HH:mm:ss s` to stderr
  - `enum EventPoster`:
    - `static func canPost() -> Bool` (calls `CGPreflightPostEventAccess`)
    - `static func requestAccess()` (calls `AXIsProcessTrustedWithOptions` with prompt, then `CGRequestPostEventAccess`)
    - `static func post(_ e: ScrollEvent)`
  - `enum SpaceSwitcher`:
    - `static func go(right: Bool)`
    - `static func activeSpace() -> UInt64`
    - `static func swipe(right: Bool)`

How each piece works:
- `post`: a port of `post_scroll`. It uses `CGEvent(scrollWheelEvent2Source:nil, units:.pixel, wheelCount:2, …)`, sets the continuous, point-delta, fixed-point-delta, scroll-phase and momentum-phase fields, and posts to `.cgSessionEventTap`.
- `go`: if `/Applications/InstantSpaceSwitcher.app/Contents/MacOS/ISSCli` is executable, it runs `Process` with `left` or `right` and doesn't wait. Otherwise it calls `swipe`.
- `swipe`: a port of `switch_space` and `post_dock_swipe`. It calls the private functions through `dlsym`: `IOHIDEventCreate`, `IOHIDEventSetIntegerValue`, `IOHIDEventSetFloatValue` and `IOHIDEventAppendEvent` from IOKit, plus `SLEventSetIOHIDEvent` (falling back to `CGEventSetIOHIDEvent`), `CGSMainConnectionID` and `CGSGetActiveSpace` from SkyLight. Each is cast with `unsafeBitCast` to a `@convention(c)` type. It uses the same constants as `ploopy_agent.c` lines 46–62 and 5 frames 8 ms apart. If `SLEventSetIOHIDEvent` is missing, it logs `dock swipe unavailable` and returns.

`install.sh` does the following:
1. `swift build -c release`
2. Copies the result to `bin/ploopy-agent`
3. Runs `codesign --force --sign "$PLOOPY_SIGN_IDENTITY" --identifier io.github.eloualiche.ploopy-agent bin/ploopy-agent`
4. Prints `codesign -d -r- bin/ploopy-agent`
5. Copies the binary to `~/.local/libexec/ploopy-agent`, and `ploopy.json` to `~/.config/ploopy/ploopy.json` if that file doesn't exist yet. At runtime, `Agent` reads `~/.config/ploopy/ploopy.json`.

- [ ] **Step 1: Implement the four files.** `main.swift` dispatches `check`, `left`, `right` and `run` (`run` is a stub until Task 5). The output of `check` and `left`/`right` matches the C version.
- [ ] **Step 2: Run `./install.sh`.** Expected: the designated requirement printed contains `identifier "io.github.eloualiche.ploopy-agent"` and `certificate leaf[subject.CN] = "Apple Development: …"`, not a `cdhash`.
- [ ] **Step 3: Run `bin/ploopy-agent check`.** Expected: `active space: <nonzero>`. Post access is reported for the terminal, which is the responsible process, so `yes` or `no` doesn't matter yet.
- [ ] **Step 4: Run `bin/ploopy-agent right` and then `bin/ploopy-agent left`.** These use the swipe path. Expected: the desktop moves and comes back, and it prints `space A -> B` with A ≠ B.
- [ ] **Step 5: Commit** with `git commit -m "feat(agent): native scroll posting and desktop switch"`.

### Task 5: HID link, scroll loop and the `run` mode

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/HIDLink.swift`
- Create: `aplus/agent/Sources/ploopy-agent/Agent.swift`
- Modify: `aplus/agent/Sources/ploopy-agent/main.swift`

**Interfaces:**
- Consumes: `parseReport` and `statusReport` (Task 1); `ScrollEngine` and `AgentConfig.load` (Task 2); `EventPoster` and `SpaceSwitcher` (Task 4)
- Produces:
  - `final class HIDLink`:
    - `init(queue: DispatchQueue, onConnect: @escaping () -> Void, onReport: @escaping ([UInt8]) -> Void)`
    - `func send(_ bytes: [UInt8]) -> Bool`
    - `var connected: Bool`
  - `final class Agent`:
    - `init(config: AgentConfig)`
    - `func start()`, which never returns and calls `dispatchMain()`
    - `func setStatus(_ s: Status)`, for Task 6

How the pieces work:
- `HIDLink` uses `IOHIDManager` matched on the VID, PID, usage page and usage from Global Constraints, with `IOHIDManagerSetDispatchQueue(queue)` and `IOHIDManagerActivate`. Matching and removal callbacks track the device. `IOHIDDeviceRegisterInputReportCallback` uses a 32-byte buffer. `send` calls `IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, bytes, 32)`.
- `Agent` loads `~/.config/ploopy/ploopy.json`, plus `PLOOPY_LEDS_ONLY_APP` from the environment into `onlyApp`. It does the following on one serial queue `agent`:
  - Handles reports: `.space` calls `SpaceSwitcher.go`; `.wheel` and `.ball` feed the engine and start the frame timer if it is stopped; `.clickTiming` logs the same line as Python.
  - Runs a frame timer (`DispatchSourceTimer`, interval 8 ms, leeway 1 ms). On each tick it posts every `step` event and cancels itself when `engine.isIdle`, so there are no wakeups while idle.
  - Sends `statusReport(status, smooth: canPost)` on connect, on every status change and every 30 s.
  - Checks permission every 10 s while `canPost == false`. When it flips to true, it logs `post-event access granted` and resends status. At startup, if it can't post, it calls `requestAccess()` once and logs the same line as the C version.
  - `run` mode takes no child command. The trailing arguments are ignored for compatibility with the old plist.

- [ ] **Step 1: Implement `HIDLink.swift` and `Agent.swift`, and connect `run`.**
- [ ] **Step 2: Run `./install.sh`, stop the old agent with `launchctl bootout gui/$(id -u)/<label>`, and run `bin/ploopy-agent run` in a terminal.** Expected log: `A+ connected`, then `status: idle`.
- [ ] **Step 3: Manual check of wheel, ball and desktop switching.** Expected:
  - The wheel scrolls smoothly and glides after a fast spin.
  - Ball scroll (hold Top Right Right) stops when the ball stops.
  - The desktop-switch buttons switch desktops instantly through ISSCli.

  Scrolling posts only if the terminal app has the permission; if it doesn't, run this step after Task 7's launchd install instead.
- [ ] **Step 4: Replug test (Review Focus 1).** Unplug the A+, wait 3 s and plug it back in. Expected: `A+ lost`, then `A+ connected` and the LED colour restored within 1 s. Then put the Mac to sleep for 10 s and wake it: the same result.
- [ ] **Step 5: Idle cost.** Run `ps -o %cpu,rss -p <pid>` after 1 minute without touching the A+. Expected: about 0.0% CPU and under 15 MB RSS.
- [ ] **Step 6: Restore the old agent** with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<label>.plist`, then commit with `git commit -m "feat(agent): HID link, scroll loop, run mode"`.

### Task 6: Rex monitor driving the LEDs

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/RexMonitor.swift`
- Modify: `aplus/agent/Sources/ploopy-agent/Agent.swift` (start the monitor and route `board.overall` to `setStatus`)

**Interfaces:**
- Consumes: `StatusBoard`, `parseEventLine`, `parseSessions` and `parseProgramStatus` (Task 3); `Agent.setStatus` (Task 5)
- Produces: `final class RexMonitor`, with `init(queue: DispatchQueue, board: StatusBoard, onChange: @escaping () -> Void)` and `func start()`

This ports `Host.run`, `Host.follow` and `Host.resync` for the local server only:
- **Finding `rex`:** first `PATH`, then the Rex Server.app fallback path from `rex_leds.py` line 44.
- **Polling:** every 3 s it runs `rex ls --json`. For each new session id it starts `rex events -s <id> --json` as a `Process`, reading lines with `FileHandle.readabilityHandler` and handing them to the queue. It also seeds that session's blocks with `rex -s <id> block ls -q --short=false`, then runs `rex -s <b> block call -b <b> program_status` for each block.
- **Resync:** every 30 s it runs `rex block ls -A -q --short=false`, calls `prune`, and re-reads each block.
- **Stream exit:** when a stream process exits, the session is forgotten, so the next poll restarts it if the session still exists.
- **Failures:** 3 failed polls in a row log `local: offline (<err>)` and clear the board. The next success logs `local: online, N sessions`.
- **Shutdown:** on SIGTERM, every child `rex events` process is terminated before the agent exits.

The one-shot `rex` calls run on a background queue with a 30 s timeout. Their results are applied on the `agent` queue.

- [ ] **Step 1: Implement `RexMonitor.swift` and connect it.**
- [ ] **Step 2: Run `./install.sh`, stop the old agent and run `PLOOPY_LEDS_ONLY_APP=ledtest bin/ploopy-agent run`.**
- [ ] **Step 3: Point `host/led_test.sh` at the new binary.** Replace its `uv run … rex_leds.py` line with `PLOOPY_LEDS_ONLY_APP=ledtest "$HERE/../agent/bin/ploopy-agent" run`. Then run it. Expected: the LEDs step through blue, dark blue, amber, red and the done colour on the script's schedule, and the log shows each `status:` line.
- [ ] **Step 4: Rex down (Review Focus 2).** While the agent runs, check `pgrep -f "rex events" | wc -l` and confirm it equals the session count. Then quit the Rex server. Expected: `local: offline` within about 10 s, LEDs idle, and no leftover `rex events` processes. When Rex restarts, the agent logs `local: online` again.
- [ ] **Step 5: Restore the old agent and commit** with `git commit -m "feat(agent): Rex status monitor drives LEDs"`.

### Task 7: Cutover, permission grant and retiring the old helper

**Files:**
- Create: `aplus/agent/launchd.plist.in` (template, using `@HOME@`)
- Replace: `~/Library/LaunchAgents/<label>.plist` with `~/Library/LaunchAgents/io.github.eloualiche.ploopy-agent.plist`. First back up the old one to `~/.config/ploopy/launchd-old.plist`, outside the repo.
- Create: `aplus/agent/README.md`, covering build and install, tunables (every `ploopy.json` key with its default) and rollback
- Delete from the repo: `aplus/host/ploopy_agent.c` and `aplus/host/rex_leds.py`. Git history keeps them.
- Move: the old runtime `~/.config/ploopy/aplus/host/` to `~/.config/ploopy/retired-2026-12-17/`
- Modify: memory file `ploopy-aplus-setup.md` (new layout; rebuilds keep the permission)

The plist that `install.sh` writes from `launchd.plist.in` sets `ProgramArguments` to `[@HOME@/.local/libexec/ploopy-agent, run]`. It keeps the old `PATH`, `KeepAlive`, `ThrottleInterval` 10 and the log paths, and sets `WorkingDirectory` to `@HOME@/.config/ploopy`.

- [ ] **Step 1: Write the plist, then run `launchctl bootout` and `bootstrap`.** Expected log: the permission prompt line, then `A+ connected`.
- [ ] **Step 2: The user grants permission.** In System Settings > Privacy & Security > Device Control and Data Access, they add `~/.local/libexec/ploopy-agent`; the old entry can be removed. Expected log within 10 s: `post-event access granted` (Review Focus 3). Then confirm that wheel, ball and desktop switching work as in Task 5 Step 3.
- [ ] **Step 3: Check that the permission survives a rebuild.** Make a trivial change (bump a log string), run `./install.sh` and `launchctl kickstart -k gui/$(id -u)/<label>`. Expected: no permission prompt and scrolling still works. This proves the permission follows the certificate.
- [ ] **Step 4: Retire the old files and write the README and memory updates.** Commit with `git commit -m "chore: switch launchd to Swift agent, retire C/Python helper"`.

**Rollback:** run `launchctl bootout` on the new label, move `~/.config/ploopy/retired-2026-12-17/` back to `~/.config/ploopy/aplus/host/`, copy `~/.config/ploopy/launchd-old.plist` back to `~/Library/LaunchAgents/<label>.plist`, and run `launchctl bootstrap`. The old binary's permission entry is needed again, so re-add it if it was removed.
