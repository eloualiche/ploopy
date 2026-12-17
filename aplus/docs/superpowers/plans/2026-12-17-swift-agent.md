# Swift ploopy-agent Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Mac helper (`host/ploopy-agent` in C plus `host/rex_leds.py` run through uv) with one signed Swift binary. The binary should keep its macOS posting permission across rebuilds.

**Architecture:** A SwiftPM package in `aplus/agent/` has two targets.
- `PloopyCore` is pure logic with no OS calls and is unit-tested: report parsing, the scroll engine, Rex status merging, line splitting and config.
- `ploopy-agent` holds the macOS glue: IOHIDManager, CGEvent, the desktop switch and the `rex` subprocesses.

All runtime state is confined to one serial DispatchQueue, `agent`. Glue classes are `final class … : @unchecked Sendable` and touch their state only on that queue. The scroll timer runs only while scrolling. The binary is signed with a stable code-signing identity, so its designated requirement (DR) names the certificate, not a cdhash, which should let the permission survive rebuilds. Task 7 verifies this under launchd.

**Tech Stack:** Swift 6.4 (Xcode), macOS 27, SwiftPM, Swift Testing, IOKit HID, CoreGraphics, AppKit (wake notification only). No third-party dependencies.

**Spec:** There is no separate spec document. The behaviour to keep is the current helper, `aplus/host/ploopy_agent.c` plus `aplus/host/rex_leds.py`, with the changes listed under "Decisions". A Codex review of an earlier draft (2026-12-17) is folded in.

## Decisions

- **Local Rex server only.** Remote-host polling (off by default since 2026-12-17) is not ported. Every `rex` call passes `--autostart=false`: the agent never starts a Rex server itself.
- **`run` takes no child command.** The C child-runner (`run CMD…`, stdout protocol) is retired along with the Python helper. `run` with extra arguments exits 64 with usage.
- **Tunables live in `~/.config/ploopy/ploopy.json`**, seeded by `install.sh` from `aplus/agent/ploopy.json` (`{}`). They are read at startup, every key is optional, and invalid values are replaced by the default with a log line. To tune: edit the file and run `launchctl kickstart -k`.
- **Dock-swipe fallback** is ported through `dlsym`. The raw-offset `poke_hid_event` fallback is dropped. ISSCli stays the primary path.
- **Permission is rechecked every 10 s for the whole run.** When it changes, the agent logs the change and resends status with the new smooth flag. On SIGTERM/SIGINT it sends `smooth = 0` before exiting, so the firmware goes back to wheel notches at once instead of after its 90 s timeout (`keymap.c` `smooth_scroll_active`).
- **Repo vs install:** `install.sh` builds and signs `aplus/agent/bin/ploopy-agent` (gitignored) and installs it atomically to `~/.local/libexec/ploopy-agent`, outside Dropbox, because Dropbox can make files online-only. Until Task 7, the running C/Python helper stays in `~/.config/ploopy/aplus/host/`.
- **No personal data in the repo.** The signing identity comes from `$PLOOPY_SIGN_IDENTITY`. If that is unset, `install.sh` takes the first `Apple Development` identity and records its SHA-1 in `~/.config/ploopy/sign-identity`; later runs reuse that file. The launchd plist is rendered from `aplus/agent/launchd.plist.in` by replacing `@HOME@`, including in `PATH`. Generated plists, logs and signing output never go in git.
- **Identifiers:** the code-signing identifier and the launchd label are both `io.github.eloualiche.ploopy-agent`, matching the public repo's namespace.

## Global Constraints

- No firmware change. The HID protocol stays byte-for-byte the same:
  - In: `'P' 0x02 dir`, `'P' 0x03 v h`, `'P' 0x04 y x`, `'P' 0x05 fwd double ms_lo ms_hi`. The int16 values are little-endian and signed.
  - Out: 32 bytes, `'P' 0x01 status smooth` followed by 28 zeros, sent as report ID 0. Python's leading `0x00` is hidapi framing and is not part of the report.
- Device match: VID `0x5043`, PID `0x81DB`, usage page `0xFF60`, usage `0x61`.
- Default tunables equal the current Python values (Task 2).
- Status codes: idle 0, working 1, done 2, blocked 3, error 4. Priority: blocked > error > done > working > idle. Expiry: done 600 s, error 1800 s, blocked never.
- Heartbeat: status is resent at least every 30 s, and the overall status is recomputed every 5 s so done/error expire without any new event.
- Rex timing as in Python: poll every 3 s, resync every 30 s, retry after 10 s, offline after 3 failures in a row, then retry every 30 s.
- Log format: `HH:mm:ss message` on stderr, written to `~/Library/Logs/ploopy-rex-leds.log`.
- The running helper's launchd label is written `<label>` in this plan (it is `com.…ploopy-rex-leds` in `~/Library/LaunchAgents`).
- Never touch `com.apple.symbolichotkeys` and never send keyboard shortcuts.
- The repo already exists (`ploopy/`, on GitHub). Stage only the files each task names. Never `git add -A`.

## Review Focus

1. **A+ replugged or Mac sleep/wake:** the agent reconnects and resends status within 1 s, with no restart. This relies on IOHIDManager callbacks, a resend on `NSWorkspace.didWakeNotification`, and the heartbeat recovering from failed sends. (Task 5, manual check.)
2. **Agent restarted or killed repeatedly:** no `rex events` processes are left over, because children stay in the agent's process group and launchd kills the group. (Task 6, manual check.)
3. **Permission missing or revoked:** the smooth flag goes to 0 within 10 s, so the firmware sends wheel notches and no posting is attempted. (Task 5, manual check.)
4. **Malformed or out-of-range `ploopy.json`:** the agent logs and uses defaults, with no crash loop. (Task 2, unit tests.)
5. **Event-stream output split mid-line, or several lines in one read:** every complete line is parsed exactly once. (Task 3, unit test.)

---

### Task 1: Package scaffold and HID report codec

**Files:**
- Create: `aplus/agent/Package.swift`
- Create: `aplus/agent/Sources/PloopyCore/Reports.swift`
- Create: `aplus/agent/Sources/ploopy-agent/main.swift` (stub: prints usage to stderr and exits 64)
- Create: `aplus/agent/Tests/PloopyCoreTests/ReportsTests.swift`

**Interfaces:**
- Produces:
  - `public enum Status: String, CaseIterable, Sendable { case idle, working, done, blocked, error; public var code: UInt8 }`
  - `public enum Report: Equatable, Sendable { case space(right: Bool); case wheel(v: Int16, h: Int16); case ball(y: Int16, x: Int16); case clickTiming(forward: Bool, double: Bool, ms: UInt16) }`
  - `public func parseReport(_ bytes: [UInt8]) -> Report?`
  - `public func statusReport(_ status: Status, smooth: Bool) -> [UInt8]`, which returns exactly 32 bytes

- [ ] **Step 1: Write `Package.swift`, the stub `main.swift`, and an empty `Reports.swift`.** Use `// swift-tools-version: 6.0` and `platforms: [.macOS(.v15)]`. Targets: library `PloopyCore`; executable `ploopy-agent`, which depends on `PloopyCore`; test target `PloopyCoreTests`.
- [ ] **Step 2: Write the failing tests** in `ReportsTests.swift` (Swift Testing):
  - `parseBall`: `parseReport([0x50,0x04,0xFB,0xFF,0x03,0x00]) == .ball(y: -5, x: 3)`
  - `parseWheel`: `parseReport([0x50,0x03,0x10,0x00,0xF0,0xFF]) == .wheel(v: 16, h: -16)`
  - `parseSpace`: `[0x50,0x02,0x01]` gives `.space(right: true)`, and `[0x50,0x02,0x00]` gives `.space(right: false)`
  - `parseClickTiming`: `[0x50,0x05,1,1,0x2C,0x01] == .clickTiming(forward: true, double: true, ms: 300)`
  - `parseFull32ByteReport`: a 32-byte buffer with ball bytes and zero padding parses the same as the short one
  - `rejectsJunk`: these all give `nil`: `[]`, `[0x51,0x04,0,0,0,0]`, `[0x50,0x04,0,0]` and `[0x50,0x09,0,0,0,0]`
  - `statusBytes`: `statusReport(.blocked, smooth: true) == [0x50,0x01,3,1] + Array(repeating: 0, count: 28)`
- [ ] **Step 3: Run `cd aplus/agent && swift test`.** Expected: FAIL (`parseReport` is undefined).
- [ ] **Step 4: Implement `Reports.swift`.**
- [ ] **Step 5: Run `swift test`.** Expected: all pass, and `swift build` succeeds.
- [ ] **Step 6: Commit** with `git add aplus/agent/Package.swift aplus/agent/Sources aplus/agent/Tests` and `git commit -m "feat(agent): Swift package and HID report codec"`.

### Task 2: Scroll engine and config

**Files:**
- Create: `aplus/agent/Sources/PloopyCore/Config.swift`
- Create: `aplus/agent/Sources/PloopyCore/ScrollEngine.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/ConfigTests.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/ScrollEngineTests.swift`
- Create: `aplus/agent/ploopy.json` (contents: `{}`)

**Interfaces:**
- Produces:
  - `public struct ScrollConfig: Codable, Equatable, Sendable` with `public init()`. Fields and defaults:
    - `pxPerUnit = 0.08`
    - `gainMax = 3.5`, `speedLow = 2.5`, `speedHigh = 15.0`
    - `releaseS = 0.05`
    - `momentum = true`, `momentumShare = 0.4`, `momentumMinSpeed = 6.0`, `momentumDecay = 0.92`
    - `signY = 1.0`, `signX = 1.0`
    - `ballPxPerCount = 0.15`, `ballGainMax = 6.0`, `ballSpeedLow = 0.6`, `ballSpeedHigh = 6.0`, `ballSpeedSmoothing = 0.35`
    - `ballMomentum = false`
  - `public struct AgentConfig: Codable, Equatable, Sendable { public var scroll: ScrollConfig; public var onlyApp: String? }`, with `public init()`. Every key is optional when decoding.
  - `public static func AgentConfig.load(from url: URL, log: (String) -> Void) -> AgentConfig`:
    - Missing file: defaults, no log.
    - Malformed JSON: defaults, and logs `config: <error>, using defaults`.
    - Out-of-range values: each is replaced by its default, and logs `config: <key>=<value> out of range, using <default>`.
    - Valid ranges: `momentumDecay` in [0, 1); `momentumShare`, `ballSpeedSmoothing` and `releaseS` in (0, 1]; `speedLow < speedHigh`; `ballSpeedLow < ballSpeedHigh`; gains ≥ 1; `px…` > 0; signs ±1; `momentumMinSpeed` ≥ 0.5.
  - `public struct ScrollEvent: Equatable, Sendable { public var dy, dx: Double; public var phase: Int64; public var momentum: Int64 }`. Phase: 0 none, 1 began, 2 changed, 4 ended. Momentum: 0 none, 1 begin, 2 continue, 3 end. `dy` and `dx` are rounded to 2 decimals, as Python's `%.2f` did.
  - `public final class ScrollEngine`:
    - `public init(_ c: ScrollConfig)`
    - `public func feedWheel(v: Int16, h: Int16, at t: TimeInterval)`
    - `public func feedBall(y: Int16, x: Int16, at t: TimeInterval)`
    - `public func step(at t: TimeInterval) -> [ScrollEvent]`, called once per 8 ms frame
    - `public var isIdle: Bool { get }`
    - `public static func gain(_ speed: Double, low: Double, high: Double, top: Double) -> Double`

The engine ports `Scroller` from `rex_leds.py` exactly: same states (idle, scrolling, momentum), same smoothing and release rule, plus per-source momentum (`ballMomentum` for the ball, `momentum` for the wheels). Time is passed in; nothing reads the clock.

- [ ] **Step 1: Write the failing `ConfigTests`.** `log` is a closure that appends to an array.
  - `defaultsWhenMissing`: a missing file gives `AgentConfig()`, with `scroll.ballMomentum == false` and `scroll.momentumDecay == 0.92`, and no log line
  - `partialOverride`: `{"scroll":{"ballGainMax":4}}` gives `ballGainMax == 4` and `ballPxPerCount == 0.15`
  - `malformedFallsBack` (Review Focus 4): `{"scroll":` gives `AgentConfig()` and one log line containing `using defaults`
  - `outOfRangeFallsBack` (Review Focus 4): `{"scroll":{"momentumDecay":1.5,"speedLow":20}}` gives `momentumDecay == 0.92` and `speedLow == 2.5`, with two log lines containing `out of range`
- [ ] **Step 2: Write the failing `ScrollEngineTests`.** Use `ScrollConfig()`, step every 0.008 s, and compare with `abs(a - b) < 0.005`. The expected values were recomputed by running Python's `Scroller` with an injected clock.
  - `gainCurve`: `gain(2.5, low:2.5, high:15, top:3.5) == 1`, `gain(15, …) == 3.5` and `gain(8.75, …) == 2.25`
  - `wheelBeganThenChanged`: `feedWheel(v:100,h:0,at:1.0)`, then `step(at:1.008) == [(-8,0,1,0)]`. Then `feedWheel(v:100,h:0,at:1.008)` and `step(at:1.016)` gives `[(-25.92,0,2,0)]`.
  - `wheelReleaseGlides`: `feedWheel(v:1000,h:0,at:1.0)`, then `step(at:1.008) == [(-280,0,1,0)]`. Steps with no input return `[]` until `t = 1.056`, which returns `[(0,0,4,0), (-56,0,0,1)]`. The next step returns `[(-51.52,0,0,2)]`. Continues follow until the step at `t ≈ 1.512` returns `[(0,0,0,3)]`, and then `isIdle`.
  - `ballStopsDead`: `feedBall(y:400,x:0)` followed by a step, five times, 8 ms apart. Each step returns dy −360. After that, the only event is `(0,0,4,0)`, and then `isIdle`.
  - `ballMomentumOptIn`: same, with `ballMomentum = true`. After the release, the next event is `(-139.5,0,0,1)`.
  - `ballPauseResetsSpeed`: a fast ball, then 100 ms later `feedBall(y:4,…)` gives dy −0.6
  - `inputDuringMomentumEndsItFirst`: start the `wheelReleaseGlides` glide, then `feedWheel(v:100,…)` during it. The next `step` returns exactly `[(0,0,0,3), (dy,0,1,0)]`, in that order.
  - `slowWheelNoGlide`: `feedWheel(v:10,…)` gives dy −0.8, and the release gives only `(0,0,4,0)`
- [ ] **Step 3: Run `swift test`.** Expected: FAIL (types undefined).
- [ ] **Step 4: Implement `Config.swift` and `ScrollEngine.swift`.**
- [ ] **Step 5: Run `swift test`.** Expected: all pass.
- [ ] **Step 6: Commit** with `git add aplus/agent/Sources/PloopyCore aplus/agent/Tests aplus/agent/ploopy.json` and `git commit -m "feat(agent): scroll engine and JSON config"`.

### Task 3: Rex status board, JSON parsing and line splitting

**Files:**
- Create: `aplus/agent/Sources/PloopyCore/StatusBoard.swift`
- Create: `aplus/agent/Sources/PloopyCore/RexJSON.swift`
- Create: `aplus/agent/Sources/PloopyCore/LineSplitter.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/StatusBoardTests.swift`
- Create: `aplus/agent/Tests/PloopyCoreTests/RexJSONTests.swift`

**Interfaces:**
- Produces:
  - `public struct StatusRecord: Decodable, Equatable, Sendable`, with fields `id: String` (default `""`), `state: String?`, `app: String?` and `updatedAt: Date?`. `updatedAt` is decoded from `updated_at`, as ISO-8601 with or without fractional seconds. Anything unparseable becomes `nil`, which never expires.
  - `public enum RexEvent: Equatable, Sendable { case statusChanged(block: String, id: String, record: StatusRecord?); case statusRemoved(block: String, ids: [String]?) }`
  - `public func parseEventLine(_ line: String) -> RexEvent?`. It reads `.payload.event` where `type == "block_event"`. `name` is `program_status_changed` (inner `{id, record}`) or `program_status_removed` (inner `{ids}`).
  - `public func parseSessions(_ data: Data) -> [String]?`, from `rex ls --json`, as `.sessions[].session_id`. Returns `nil` if the JSON is unparseable.
  - `public func parseProgramStatus(_ data: Data) -> [StatusRecord]`, the `.records` of `rex block call … program_status`
  - `public struct LineSplitter { public init(); public mutating func feed(_ chunk: Data) -> [String] }`. It returns only complete lines and keeps any partial tail for the next call.
  - `public final class StatusBoard`:
    - `public init(onlyApp: String?)`
    - `setBlock(_ block: String, _ records: [StatusRecord])`
    - `update(block: String, id: String, record: StatusRecord?)`
    - `remove(block: String, ids: [String]?)`: `nil` or an empty list removes every record of the block, as Python's `record_ids or list(recs)` did
    - `prune(keeping live: Set<String>)`
    - `overall(now: Date) -> Status`

- [ ] **Step 1: Write the failing tests:**
  - `priority`: working, done and blocked records give `.blocked`. Removing blocked gives `.done`.
  - `doneExpires`: `now − 601 s` gives `.idle`, and `now − 599 s` gives `.done`
  - `errorExpires`: 1801 s gives `.idle`. `blockedNeverExpires`: 1 day gives `.blocked`.
  - `clearRemoves`: `update(…, record: state "clear")` drops the record
  - `emptyIdsRemovesAll`: `remove(block:"b", ids: [])` empties block `b`
  - `onlyAppFilter`: with `onlyApp: "ledtest"`, a blocked record with app `"zsh"` gives `.idle`
  - `pruneDropsDeadBlocks`: after `prune(keeping: ["b1"])`, the records of `b2` are gone
  - `timestampsWithAndWithoutFraction`: `"2026-12-17T08:00:00.123Z"` and `"2026-12-17T08:00:00Z"` both decode to non-nil dates
  - `parseChanged`: the line `{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_changed","payload":{"id":"r1","record":{"id":"r1","state":"working","app":"claude","updated_at":"2026-12-17T08:00:00.123Z"}}}}}}` gives `.statusChanged(block:"b1", id:"r1", record: <state "working">)`
  - `parseRemovedAll`: a `program_status_removed` line without `ids` gives `.statusRemoved(block:"b1", ids:nil)`
  - `parseIgnoresOther`: a non-block event and garbage text both give `nil`
  - `splitterHandlesChunks` (Review Focus 5): feeding `"a\nb"` returns `["a"]`, then feeding `"c\nd\ne\n"` returns `["bc","d","e"]`
- [ ] **Step 2: Run `swift test`.** Expected: FAIL.
- [ ] **Step 3: Implement the three files.**
- [ ] **Step 4: Run `swift test`.** Expected: all pass.
- [ ] **Step 5: Commit** with `git add aplus/agent/Sources/PloopyCore aplus/agent/Tests` and `git commit -m "feat(agent): Rex status board, JSON parsing, line splitter"`.

### Task 4: Native posting, desktop switch, `check`/`left`/`right` commands and `install.sh`

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/Log.swift`
- Create: `aplus/agent/Sources/ploopy-agent/EventPoster.swift`
- Create: `aplus/agent/Sources/ploopy-agent/SpaceSwitcher.swift`
- Create: `aplus/agent/Sources/ploopy-agent/Spawn.swift`
- Create: `aplus/agent/install.sh` (mode 755)
- Modify: `aplus/agent/Sources/ploopy-agent/main.swift`

**Interfaces:**
- Consumes: `ScrollEvent` (Task 2)
- Produces:
  - `func log(_ s: String)`, which writes `HH:mm:ss s` to stderr
  - `enum EventPoster`:
    - `static func canPost() -> Bool` (calls `CGPreflightPostEventAccess`)
    - `static func requestAccess()` (calls `AXIsProcessTrustedWithOptions` with the prompt option, then `CGRequestPostEventAccess`)
    - `static func post(_ e: ScrollEvent)`
  - `enum SpaceSwitcher`:
    - `static func go(right: Bool, on queue: DispatchQueue)`
    - `static func activeSpace() -> UInt64`
    - `static func swipe(right: Bool, on queue: DispatchQueue, done: @escaping @Sendable () -> Void)`
  - `struct Spawned { let pid: pid_t; let stdout: FileHandle? }` and `func spawn(_ path: String, _ args: [String], captureStdout: Bool) throws -> Spawned`. It uses `posix_spawn` without `POSIX_SPAWN_SETPGROUP`, so children stay in the agent's process group (Foundation `Process` puts them in a new one, which launchd would not clean up). stdin is `/dev/null`, stderr is `/dev/null` and stdout is a pipe when captured.
  - `func reap(_ pid: pid_t) -> Int32?`, a non-blocking `waitpid(WNOHANG)`

How each piece works:
- **`post`:** the same calls as `post_scroll` in `ploopy_agent.c`. `CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)`, then the same field setters in the same order (`IsContinuous = 1`, `PointDeltaAxis1/2` and `FixedPtDeltaAxis1/2` through the double setter, `ScrollPhase`, `MomentumPhase`), posted to `.cgSessionEventTap`. Clamp dy and dx to ±10000 before converting.
- **`go`:** if `/Applications/InstantSpaceSwitcher.app/Contents/MacOS/ISSCli` is executable and `spawn` succeeds, it reaps the child later (from the agent's 1 s housekeeping timer) and returns. Otherwise it calls `swipe`.
- **`swipe`:** a port of `switch_space`. Six events: began at progress 0; four changed at progress ±0.25, ±0.5, ±0.75 and ±1.0; ended at ±1.0 with velocity ±25 (`d × 100`). They are 8 ms apart, scheduled with `queue.asyncAfter`, so the queue is never blocked. Each event is a `CGEvent` of type 30 carrying the IOHIDEvent. The constants are those in `ploopy_agent.c` lines 46–62.
- **Private symbols:** resolved with `dlopen` and `dlsym`, searching CoreGraphics first and then SkyLight, exactly like `sym()` in C:
  - `IOHIDEventCreate: @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> OpaquePointer?` (the caller releases the result)
  - `IOHIDEventSetIntegerValue: (OpaquePointer, UInt32, CFIndex) -> Void`
  - `IOHIDEventSetFloatValue: (OpaquePointer, UInt32, Double) -> Void`
  - `IOHIDEventAppendEvent: (OpaquePointer, OpaquePointer, UInt32) -> Void`
  - setter: `SLEventSetIOHIDEvent`, else `CGEventSetIOHIDEvent`: `(CGEvent, OpaquePointer) -> Void` (it retains)
  - `CGSMainConnectionID: () -> Int32` and `CGSGetActiveSpace: (Int32) -> UInt64`

  IOKit symbols come from `/System/Library/Frameworks/IOKit.framework/IOKit`. Release every created IOHIDEvent with `Unmanaged.fromOpaque(ptr).release()` after posting. If any symbol is missing, log `dock swipe unavailable` and call `done` immediately.
- **`check`:** prints `post-event access: yes|no` and `active space: N`.
- **`left`/`right`:** record the active space, call `swipe`, wait 900 ms, and print `space A -> B`.

`install.sh` does the following:
1. Uses `$PLOOPY_SIGN_IDENTITY`, else the SHA-1 in `~/.config/ploopy/sign-identity`. Failing both, it takes the first `Apple Development` identity from `security find-identity -v -p codesigning` and writes its SHA-1 to that file.
2. `swift build -c release`, then copies the result to `bin/ploopy-agent`.
3. `codesign --force --sign "$ID" --identifier io.github.eloualiche.ploopy-agent bin/ploopy-agent`
4. Runs `codesign -d -r- bin/ploopy-agent`. If `~/.local/libexec/ploopy-agent` exists, it checks the new binary against the installed binary's DR with `codesign -v -R "<that DR>" bin/ploopy-agent` and aborts if it doesn't match.
5. `mkdir -p ~/.local/libexec ~/.config/ploopy`. Copies the binary to `~/.local/libexec/.ploopy-agent.new`, verifies it with `codesign -v`, then `mv` over `~/.local/libexec/ploopy-agent`. A rename, never an overwrite in place: overwriting a running signed binary in place gets it killed. Seeds `~/.config/ploopy/ploopy.json` if it is missing.
6. With `--launchd`: renders `launchd.plist.in` to `~/Library/LaunchAgents/io.github.eloualiche.ploopy-agent.plist`, runs `plutil -lint` on it, then `launchctl bootout` (ignoring errors) and `launchctl bootstrap gui/$(id -u)` on it.

- [ ] **Step 1: Implement the files.** `main.swift` dispatches `check`, `left`, `right` and `run` (the `run` stub stays until Task 5).
- [ ] **Step 2: Run `./install.sh`.** Expected: the printed DR contains `identifier "io.github.eloualiche.ploopy-agent"` and `certificate leaf`, and no `cdhash`. Running it a second time passes the `-R` check.
- [ ] **Step 3: Run `bin/ploopy-agent check`.** Expected: `active space: <nonzero>`. The access line reflects the terminal's permission, because the terminal is the responsible process.
- [ ] **Step 4: Run `bin/ploopy-agent right`, then `bin/ploopy-agent left`.** Expected: the desktop moves and comes back, printing `space A -> B` with A ≠ B. If the terminal can't post, `A -> A` is acceptable here, and Task 7 re-runs the check under launchd.
- [ ] **Step 5: Commit** with `git add aplus/agent/Sources/ploopy-agent aplus/agent/install.sh` and `git commit -m "feat(agent): native posting, desktop switch, installer"`.

### Task 5: HID link, scroll loop and `run`

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/HIDLink.swift`
- Create: `aplus/agent/Sources/ploopy-agent/Agent.swift`
- Modify: `aplus/agent/Sources/ploopy-agent/main.swift`

**Interfaces:**
- Consumes: `parseReport` and `statusReport` (Task 1); `ScrollEngine` and `AgentConfig.load` (Task 2); `EventPoster`, `SpaceSwitcher`, `reap` and `log` (Task 4)
- Produces:
  - `final class HIDLink: @unchecked Sendable`:
    - `init(queue: DispatchQueue, onConnect: @escaping () -> Void, onReport: @escaping ([UInt8]) -> Void)`
    - `func start()`
    - `func send(_ bytes: [UInt8]) -> Bool`
    - `var connected: Bool { get }`
  - `final class Agent: @unchecked Sendable`:
    - `init(config: AgentConfig)`
    - `func start() -> Never` (sets everything up, then `dispatchMain()`)
    - `func setStatus(_ s: Status)` (used in Task 6)

**`HIDLink`:**
- Creates an `IOHIDManager` with a matching dictionary for VID, PID, `PrimaryUsagePage` and `PrimaryUsage` from Global Constraints.
- Before activating, it registers on the manager: the device-matching callback, the removal callback, and `IOHIDManagerRegisterInputReportCallback` with a 32-byte buffer that the link owns.
- Then it calls `IOHIDManagerSetDispatchQueue(queue)`, `IOHIDManagerOpen(manager, kIOHIDOptionsTypeNone)` (logging a non-success result), and `IOHIDManagerActivate`.
- The callback context is `Unmanaged.passUnretained(self)`. The link lives for the whole process.
- On matching it keeps the device (only one is expected), logs `A+ connected` and calls `onConnect`. On removal it logs `A+ lost`.
- `send` calls `IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, ptr, 32)` and returns false on failure, logging only the first failure in a row.

**`Agent`:**
- **Config:** loads `~/.config/ploopy/ploopy.json`. `PLOOPY_LEDS_ONLY_APP` from the environment overrides `onlyApp`.
- **Reports:**
  - `.space` calls `SpaceSwitcher.go`.
  - `.wheel` and `.ball` are fed to the engine only while `smooth` (the last smooth flag sent) is true, and they start the frame timer if it is stopped.
  - `.clickTiming` logs `Back|Forward clicked again after N ms -> single|double`.
- **Frame timer:** a `DispatchSourceTimer` with an 8 ms interval and 1 ms leeway. Each tick posts every `engine.step(at: now)` event and cancels the timer once `engine.isIdle`.
- **Status sends:**
  - `statusReport(status, smooth: canPost)` goes out on connect, on any change of status or smooth, every 30 s, and on `NSWorkspace.shared.notificationCenter`'s `didWakeNotification`.
  - A failed send is retried on the next 1 s housekeeping tick.
- **Housekeeping, every 1 s:** reap finished ISSCli children; every 10th tick, recheck `canPost` and log `post-event access granted|revoked` when it changes.
- **Permission at startup:** if `canPost` is false, the agent calls `requestAccess()` once and logs the same line as the C version.
- **Signals:** a `DispatchSource` for SIGTERM and SIGINT (with the default handlers ignored) sends `statusReport(current, smooth: false)` and then exits 0. Task 6 adds stopping the children.
- **Arguments:** `run` with any extra argument prints usage and exits 64.

- [ ] **Step 1: Implement `HIDLink.swift` and `Agent.swift`, and wire up `run`.**
- [ ] **Step 2: Run `./install.sh`, then `launchctl bootout gui/$(id -u)/<label>`, then `~/.local/libexec/ploopy-agent run` in a terminal.** Expected log: `A+ connected`, and the status is sent. Scrolling works only if the terminal app has the posting permission; otherwise the smooth flag is 0 and the wheels send notches, which is correct (Review Focus 3).
- [ ] **Step 3: Manual check.** Expected:
  - The wheel scrolls smoothly and glides after a fast spin.
  - The ball (hold Top Right Right) stops when the ball stops.
  - The desktop buttons switch instantly through ISSCli.
  - Ctrl+C makes the wheels go back to notches at once.
  - If the terminal can't post, this check moves to Task 7 Step 2.
- [ ] **Step 4: Replug and wake (Review Focus 1).** Unplug for 3 s and plug back in: expect `A+ lost`, then `A+ connected`, with the LED colour back within 1 s. Then sleep the Mac for 10 s and wake it: the LED colour is back within 1 s.
- [ ] **Step 5: Idle cost.** After 1 minute of not touching the A+, `ps -o %cpu,rss -p <pid>` shows about 0.0% CPU and under 15 MB RSS.
- [ ] **Step 6: Restore the old helper** with `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<label>.plist`, then commit: `git add aplus/agent/Sources/ploopy-agent` and `git commit -m "feat(agent): HID link, scroll loop, run mode"`.

### Task 6: Rex monitor driving the LEDs

**Files:**
- Create: `aplus/agent/Sources/ploopy-agent/RexMonitor.swift`
- Modify: `aplus/agent/Sources/ploopy-agent/Agent.swift` (start the monitor, recompute `board.overall` every 5 s and after each event, and stop the children on SIGTERM)
- Modify: `aplus/host/led_test.sh`

**Interfaces:**
- Consumes: `StatusBoard`, `parseEventLine`, `parseSessions`, `parseProgramStatus` and `LineSplitter` (Task 3); `spawn` and `reap` (Task 4); `Agent.setStatus` (Task 5)
- Produces: `final class RexMonitor: @unchecked Sendable`, with `init(queue: DispatchQueue, board: StatusBoard, onChange: @escaping () -> Void)`, `func start()` and `func stopAll()`

This ports `Host.run`, `Host.follow` and `Host.resync` for the local server:
- **Finding `rex`:** `PATH` first, then `~/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex`.
- **Arguments:** every call is `rex --autostart=false …`.
- **One-shot calls:** `ls --json`, `block ls …` and `block call …` run through `spawn` with stdout captured, on a background queue, with a 30 s timeout. On timeout the child gets SIGKILL and is reaped. The result is applied on `agent`.
- **Polling, every 3 s:** `rex --autostart=false ls --json`. For each new session id:
  - start `rex --autostart=false events -s <id> --json` with `spawn`;
  - give its stdout `readabilityHandler` a `LineSplitter`, and hand each line to `agent`;
  - seed the session's blocks with `-s <id> block ls -q --short=false`, then `-s <b> block call -b <b> program_status` for each block.
- **Ending streams:** a stream ends at EOF or when its session is missing from `ls`. On EOF, reap the child and forget the session. When the session vanished, SIGTERM the child.
- **Resync, every 30 s:** `block ls -A -q --short=false`, `prune`, then re-read each block. A failed read leaves the block as it was. (Python cleared it; with resync every 30 s, keeping it is safer.)
- **Failures:** Python's timing. After a failed poll, retry in 10 s. After 3 in a row, log `local: offline (<err>)` and clear the board, then retry every 30 s. The first success logs `local: online, N sessions`.
- **`stopAll()`:** SIGTERM to every stream child, then reap.

- [ ] **Step 1: Implement and wire up.**
- [ ] **Step 2: Point `led_test.sh` at the new binary.** Replace its `uv run -q --script "$HERE/rex_leds.py"` command with `"$HOME/.local/libexec/ploopy-agent" run`, keeping `PLOOPY_LEDS_ONLY_APP=ledtest`, the background `&`, `helper_pid` and the cleanup trap. Drop `PLOOPY_LEDS_LOCAL_ONLY` (local is the only mode). After the `kill`, add `wait "$helper_pid"` so the helper is gone before launchd's job is restored.
- [ ] **Step 3: Run `./install.sh`, then `LEDTEST_LOG=/private/tmp/ledtest.log aplus/host/led_test.sh`.** Expected: the LEDs step through blue, dark blue, amber, red, green and blue on the script's schedule, and the log shows a `status:` line for each step.
- [ ] **Step 4: Offline (Review Focus 2).** Run `REX_SERVER=unix:///private/tmp/no-rex.sock ~/.local/libexec/ploopy-agent run`. Expected: `local: offline` after about 20 s, the LEDs idle, and `pgrep -f "rex --autostart=false events"` empty. Stop it with Ctrl+C.
- [ ] **Step 5: Restart hygiene (Review Focus 2).** Run the agent under launchd from a temporary plist (render it with `install.sh --launchd`), then run `launchctl kickstart -k` 5 times, 3 s apart. Expected: `pgrep -f "rex --autostart=false events" | wc -l` equals the number of Rex sessions. Then restore the old helper: `launchctl bootout` the new label, remove its plist, and `launchctl bootstrap` `<label>`.
- [ ] **Step 6: Commit** with `git add aplus/agent/Sources/ploopy-agent aplus/host/led_test.sh` and `git commit -m "feat(agent): Rex status monitor drives LEDs"`.

### Task 7: Cutover, permission grant and retiring the old helper

**Files:**
- Create: `aplus/agent/launchd.plist.in`. `ProgramArguments` is `[@HOME@/.local/libexec/ploopy-agent, run]`; `PATH` is `@HOME@/.local/bin:/opt/homebrew/bin:/usr/bin:/bin`; plus `KeepAlive`, `RunAtLoad`, `ProcessType Background`, `ThrottleInterval 10`, `WorkingDirectory @HOME@/.config/ploopy`, and log paths `@HOME@/Library/Logs/ploopy-rex-leds.log`.
- Create: `aplus/agent/README.md`, covering build and install, every `ploopy.json` key with its default and range, permission notes and rollback.
- Modify: `README.md` (root), so the A+ section describes the Swift agent.
- Delete: `aplus/host/ploopy_agent.c` and `aplus/host/rex_leds.py` (git history keeps them).

- [ ] **Step 1: Cut over.** Back up the old plist to `~/.config/ploopy/launchd-old.plist`, then `launchctl bootout gui/$(id -u)/<label>`, then `./install.sh --launchd`. Leave the old plist file in `~/Library/LaunchAgents` until Step 3 passes. Expected log: the permission request line.
- [ ] **Step 2: The user grants permission** to `~/.local/libexec/ploopy-agent` in System Settings > Privacy & Security, in the pane where the old `ploopy-agent` is listed (on this Mac it was named "Device Control and Data Access"; Apple has renamed these panes before, so look by entry). Keep the old entry for now. Expected within 10 s: `post-event access granted`. If it doesn't appear, run `launchctl kickstart -k` once. Then repeat Task 5 Step 3.
- [ ] **Step 3: Check that the permission survives a rebuild.** Change a log string, run `./install.sh`, then `launchctl kickstart -k gui/$(id -u)/io.github.eloualiche.ploopy-agent`. Expected: no prompt, `post-event access` stays granted, and ball scrolling works (that is real posting). Revert the log string.
- [ ] **Step 4: Retire the old helper.** Remove `~/Library/LaunchAgents/<label>.plist`, move `~/.config/ploopy/aplus/` to `~/.config/ploopy/retired-2026-12-17/`, and remove the old permission entry. Delete the two files from the repo, write both READMEs, and commit: `git add -u aplus/host README.md` and `git add aplus/agent/launchd.plist.in aplus/agent/README.md`, then `git commit -m "chore: switch to Swift agent, retire C/Python helper"`.

**Rollback:** `launchctl bootout gui/$(id -u)/io.github.eloualiche.ploopy-agent` and remove its plist. Move `~/.config/ploopy/retired-2026-12-17/` back to `~/.config/ploopy/aplus/`, copy `~/.config/ploopy/launchd-old.plist` back to `~/Library/LaunchAgents/<label>.plist`, and run `launchctl bootstrap`. Re-add the old binary's permission entry if it was removed.
