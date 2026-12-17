import Foundation
import PloopyCore

/// Follows this Mac's Rex server: each session's event stream for live status
/// changes, plus periodic polls (new sessions) and resyncs (anything missed).
/// A port of rex_leds.py's Host, local server only. State lives on `queue`;
/// one-shot `rex` calls block on a separate queue.
///
/// Every call passes --autostart=false: the agent never starts a Rex server.
/// Children are spawned in the agent's process group, so launchd stops them
/// with the agent.
final class RexMonitor: @unchecked Sendable {
    static let pollS = 3.0
    static let resyncS = 30.0
    static let retryS = 10.0
    static let offlineRetryS = 30.0
    static let offlineAfter = 3
    static let callTimeoutS = 30.0
    static let bulkSlots = 3        // block reads and listings at a time
    static let maxQueuedBulk = 64   // beyond this, new reads are dropped (the next resync retries)

    enum CallKind { case poll, bulk }

    private let queue: DispatchQueue
    /// One-shot `rex` calls block a thread each. The session poll has its own
    /// lane, so hung block reads cannot delay it; bulk calls share three.
    private let pollCalls = RexMonitor.lane(1)
    private let bulkCalls = RexMonitor.lane(bulkSlots)
    private let bulkQueued = Locked(0)
    private let callTimeout: TimeInterval
    private let finder: @Sendable () -> String?
    private let board: StatusBoard
    private let onChange: () -> Void
    private var rex: String?  // looked up again while missing (Rex installed later)

    private static func lane(_ width: Int) -> OperationQueue {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = width
        return q
    }

    private var streams: [String: pid_t] = [:]  // session id -> `rex events` pid
    private var splitters: [String: LineSplitter] = [:]
    /// Kept alive while streaming: a FileHandle closes its fd when freed, and
    /// the readability handler does not retain it.
    private var pipes: [String: FileHandle] = [:]
    private var readsInFlight: Set<String> = []  // blocks being read now
    private(set) var failures = 0
    private(set) var online: Bool?
    private var lastResync = -Double.infinity

    init(queue: DispatchQueue, board: StatusBoard, onChange: @escaping () -> Void,
         findRex: @escaping @Sendable () -> String? = { RexMonitor.findRex() },
         callTimeout: TimeInterval = RexMonitor.callTimeoutS) {
        self.queue = queue
        self.board = board
        self.onChange = onChange
        finder = findRex
        self.callTimeout = callTimeout
        rex = findRex()
    }

    static let defaultFallback = FileManager.default.homeDirectoryForCurrentUser.path
        + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"

    /// The first executable `rex` on `searchPath`, else `fallback` (where the
    /// Rex app keeps it; launchd's PATH does not include it).
    static func findRex(searchPath: String = ProcessInfo.processInfo.environment["PATH"] ?? "",
                        fallback: String = defaultFallback) -> String? {
        (searchPath.split(separator: ":").map { "\($0)/rex" } + [fallback])
            .first { access($0, X_OK) == 0 }
    }

    func start() {
        if rex == nil { log("rex not found; LEDs stay idle until it is installed") }
        poll()
    }

    /// Before each poll: find rex if it was missing or has gone away.
    private func refreshRex() {
        if let rex, access(rex, X_OK) == 0 { return }
        let found = finder()
        if found != rex {
            log(found.map { "rex found at \($0)" } ?? "rex not found; LEDs stay idle until it is installed")
        }
        rex = found
    }

    /// Stops every event stream within 1.5 s in all: SIGTERM, one shared
    /// second to exit, then SIGKILL for the rest and half a second to reap
    /// them. Blocks the agent queue; for shutdown only.
    func stopAll() {
        let pids = Array(streams.values)
        for sid in Array(streams.keys) { detach(sid) }
        for pid in pids { kill(pid, SIGTERM) }
        let termDeadline = Date() + 1
        let stubborn = pids.filter { waitExit($0, until: termDeadline) == nil }
        for pid in stubborn { kill(pid, SIGKILL) }
        let killDeadline = Date() + 0.5
        for pid in stubborn { _ = waitExit(pid, until: killDeadline) }
    }

    /// Forgets a stream: no more reads, bookkeeping dropped. The pipe closes
    /// when its last reference goes; closing it here could race a read in
    /// progress, and FileHandle raises (uncatchably) on a closed descriptor.
    private func detach(_ sid: String) {
        pipes[sid]?.readabilityHandler = nil
        pipes[sid] = nil
        streams[sid] = nil
        splitters[sid] = nil
    }

    /// Detaches a stream and stops its process in the background (SIGTERM,
    /// SIGKILL after a second, always reaped). Used for EOF, a vanished
    /// session, and going offline.
    private func retire(_ sid: String) {
        guard let pid = streams[sid] else { return }
        detach(sid)
        DispatchQueue.global().async { terminate(pid, grace: 1) }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Runs `rex --autostart=false ARGS` and hands its stdout to `done` on the
    /// agent queue, or nil if it failed, exited non-zero, or timed out. A call
    /// still waiting for a slot after the timeout is dropped (nil) unrun, and
    /// bulk calls beyond maxQueuedBulk are dropped at once.
    func call(_ args: [String], _ kind: CallKind = .bulk, _ done: @escaping @Sendable (Data?) -> Void) {
        let queue = self.queue
        guard let rex else {
            queue.async { done(nil) }
            return
        }
        if kind == .bulk {
            let admitted = bulkQueued.update { n -> Bool in
                guard n < Self.maxQueuedBulk else { return false }
                n += 1
                return true
            }
            guard admitted else {
                queue.async { done(nil) }
                return
            }
        }
        let timeout = callTimeout
        let queued = Self.now()
        let counter = kind == .bulk ? bulkQueued : nil
        (kind == .poll ? pollCalls : bulkCalls).addOperation {
            defer { counter?.update { $0 -= 1 } }
            guard Self.now() - queued <= timeout else {
                queue.async { done(nil) }
                return
            }
            let result = runCapturing(rex, ["--autostart=false"] + args, timeout: timeout)
            let ok = result.map { $0.status & 0x7f == 0 && ($0.status >> 8) & 0xff == 0 } ?? false
            let data = ok ? result?.data : nil
            queue.async { done(data) }
        }
    }

    // MARK: polling

    func poll() {
        refreshRex()
        call(["ls", "--json"], .poll) { [self] data in
            guard let data, let sessions = parseSessions(data) else {
                failed("rex ls failed")
                return
            }
            if online != true { log("local: online, \(sessions.count) sessions") }
            online = true
            failures = 0
            let live = Set(sessions)
            for sid in live where streams[sid] == nil { follow(sid) }
            for sid in Array(streams.keys) where !live.contains(sid) { retire(sid) }
            if Self.now() - lastResync > Self.resyncS {
                lastResync = Self.now()
                resync()
            }
            after(Self.pollS) { self.poll() }
        }
    }

    /// One timeout on a slow moment is not "offline": keep the statuses until
    /// offlineAfter failures in a row.
    private func failed(_ why: String) {
        failures += 1
        if failures >= Self.offlineAfter && online != false {
            log("local: offline (\(why))")
            for sid in Array(streams.keys) { retire(sid) }
            board.prune(keeping: [])
            onChange()
            online = false
            lastResync = -Double.infinity
        }
        after(failures < Self.offlineAfter ? Self.retryS : Self.offlineRetryS) { self.poll() }
    }

    private func resync() {
        call(["block", "ls", "-A", "-q", "--short=false"]) { [self] data in
            guard let data else { return }
            let ids = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
            board.prune(keeping: Set(ids))
            onChange()
            ids.forEach(readBlock)
        }
    }

    /// A failed read leaves the block as it was; the next resync retries.
    /// A block already being read is not read twice (seeds and resyncs overlap).
    private func readBlock(_ block: String) {
        guard readsInFlight.insert(block).inserted else { return }
        call(["-s", block, "block", "call", "-b", block, "program_status"]) { [self] data in
            readsInFlight.remove(block)
            guard let data else { return }
            board.setBlock(block, parseProgramStatus(data))
            onChange()
        }
    }

    // MARK: event streams

    private func follow(_ sid: String) {
        guard let rex,
              let child = try? spawn(rex, ["--autostart=false", "events", "-s", sid, "--json"], captureStdout: true),
              let out = child.stdout
        else { return }
        let pid = child.pid
        streams[sid] = pid
        splitters[sid] = LineSplitter()
        pipes[sid] = out
        let queue = self.queue
        out.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            queue.async { self.streamData(sid, pid, chunk) }
        }
        // Catch statuses reported before we started listening.
        call(["-s", sid, "block", "ls", "-q", "--short=false"]) { [self] data in
            guard let data else { return }
            String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace)
                .map(String.init).forEach(readBlock)
        }
    }

    private func streamData(_ sid: String, _ pid: pid_t, _ chunk: Data) {
        guard !chunk.isEmpty else {
            // EOF: the stream (or its session) ended. Forget it so the next
            // poll restarts it if the session still exists.
            if streams[sid] == pid { retire(sid) }
            return
        }
        guard streams[sid] == pid else { return }
        for line in splitters[sid]?.feed(chunk) ?? [] {
            switch parseEventLine(line) {
            case .statusChanged(let block, let id, let record)?:
                board.update(block: block, id: id, record: record)
            case .statusRemoved(let block, let ids)?:
                board.remove(block: block, ids: ids)
            case nil:
                continue
            }
            onChange()
        }
    }
}
