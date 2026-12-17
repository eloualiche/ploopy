import AppKit
import Foundation
import PloopyCore

/// The agent: A+ reports in, scroll events and desktop switches out, Rex
/// status to the LEDs. Everything runs on `queue`.
final class Agent: @unchecked Sendable {
    static let heartbeatS = 30.0  // the firmware drops to idle after 90 s of silence

    let queue = DispatchQueue(label: "agent")
    private let config: AgentConfig
    private let engine: ScrollEngine
    private var hid: HIDLink!
    private var board: StatusBoard!
    private var rexMonitor: RexMonitor!
    private var frameTimer: DispatchSourceTimer?
    private var timers: [DispatchSourceProtocol] = []
    private var wakeObserver: NSObjectProtocol?
    private var tick = 0
    private var probing = false

    private var status = Status.idle
    private var canPost = false
    private var sentStatus: Status?
    private var sentSmooth: Bool?
    private var lastSend = 0.0
    private var sending = false  // one status write in flight at a time

    init(config: AgentConfig) {
        self.config = config
        engine = ScrollEngine(config.scroll)
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    func start() -> Never {
        queue.async { self.setUp() }
        CFRunLoopRun()  // main run loop: serves the wake notification
        exit(0)
    }

    private func setUp() {
        canPost = EventPoster.canPost()
        if !canPost {
            log("ploopy-agent: no permission to post events yet; asking (smooth scrolling and desktop switching off until granted)")
            EventPoster.requestAccess()
        }
        hid = HIDLink(queue: queue, onConnect: { [unowned self] in
            sentStatus = nil
            sentSmooth = nil
            sendStatus()
        }, onReport: { [unowned self] in handle($0) })
        hid.start()

        board = StatusBoard(onlyApp: config.onlyApp)
        rexMonitor = RexMonitor(queue: queue, board: board, onChange: { [unowned self] in recompute() })
        rexMonitor.start()

        let housekeeping = DispatchSource.makeTimerSource(queue: queue)
        housekeeping.schedule(deadline: .now() + 1, repeating: 1)
        housekeeping.setEventHandler { [unowned self] in housekeep() }
        housekeeping.resume()
        timers.append(housekeeping)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
        ) { [unowned self] _ in
            queue.async {
                log("woke up")
                self.sentStatus = nil
                self.sendStatus()
            }
        }

        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: queue)
            source.setEventHandler { [unowned self] in shutDown() }
            source.resume()
            timers.append(source)
        }
    }

    /// Overall Rex status -> LEDs. Also run every 5 s so done/error expire
    /// without any new event.
    private func recompute() {
        setStatus(board.overall(now: Date()))
    }

    func setStatus(_ s: Status) {
        status = s
        sendStatus()
    }

    /// Sends status when it changed, when the smooth flag changed, or as the
    /// heartbeat. A failed send is retried on the next housekeeping tick.
    private func sendStatus() {
        guard hid.connected, !sending else { return }
        let smooth = canPost
        let s = status
        let due = s != sentStatus || smooth != sentSmooth || Self.now() - lastSend > Self.heartbeatS
        guard due else { return }
        sending = true
        hid.send(statusReport(s, smooth: smooth)) { [unowned self] ok in
            sending = false
            guard ok else {
                sentStatus = nil  // retried on the next housekeeping tick
                return
            }
            if s != sentStatus { log("status: \(s.rawValue)") }
            sentStatus = s
            sentSmooth = smooth
            lastSend = Self.now()
            sendStatus()  // in case the status changed while this one was in flight
        }
    }

    private func housekeep() {
        tick += 1
        SpaceSwitcher.reapFinished()
        if tick % 5 == 0 { recompute() }
        if tick % 10 == 0 {
            let p = EventPoster.canPost()
            if p != canPost {
                canPost = p
                log("post-event access \(p ? "granted" : "revoked")")
            }
            if !canPost { probeFreshProcess() }
        }
        sendStatus()
    }

    private func handle(_ bytes: [UInt8]) {
        switch parseReport(bytes) {
        case .space(let right)?:
            SpaceSwitcher.go(right: right, on: queue)
        case .wheel(let v, let h)?:
            guard sentSmooth == true else { return }
            engine.feedWheel(v: v, h: h, at: Self.now())
            startFrames()
        case .ball(let y, let x)?:
            guard sentSmooth == true else { return }
            engine.feedBall(y: y, x: x, at: Self.now())
            startFrames()
        case .clickTiming(let forward, let double, let ms)?:
            log("\(forward ? "Forward" : "Back") clicked again after \(ms) ms -> \(double ? "double" : "single")")
        case nil:
            break
        }
    }

    /// 8 ms frames while scrolling; the timer stops itself when idle.
    private func startFrames() {
        guard frameTimer == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .milliseconds(8), repeating: .milliseconds(8), leeway: .milliseconds(1))
        t.setEventHandler { [unowned self] in
            for e in engine.step(at: Self.now()) { EventPoster.post(e) }
            if engine.isIdle {
                frameTimer?.cancel()
                frameTimer = nil
            }
        }
        frameTimer = t
        t.resume()
    }

    /// macOS caches the posting permission per process: a grant made while
    /// we run stays invisible to us. A fresh process of the same binary sees
    /// it; when one does, exit and let launchd (KeepAlive) start us again.
    private func probeFreshProcess() {
        guard !probing, let me = Bundle.main.executablePath else { return }
        probing = true
        DispatchQueue.global().async { [self] in
            let out = runCapturing(me, ["check"], timeout: 5)
            let granted = out.map { String(decoding: $0.data, as: UTF8.self).contains("post-event access: yes") } ?? false
            queue.async { [self] in
                probing = false
                if granted && !canPost {
                    log("post-event access granted (seen by a fresh process); restarting to use it")
                    shutDown()
                }
            }
        }
    }

    /// SIGTERM/SIGINT: first hand the wheels back to the firmware
    /// (smooth = 0) so they work at once instead of after its 90 s timeout;
    /// then stop the Rex children (bounded, about a second).
    private func shutDown() {
        if hid.connected {
            for _ in 0..<3 {
                if hid.sendNow(statusReport(status, smooth: false)) { break }
                usleep(50_000)
            }
        }
        rexMonitor.stopAll()
        log("stopping")
        exit(0)
    }
}
