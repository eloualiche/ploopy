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

    private let queue: DispatchQueue
    private let calls = DispatchQueue(label: "rex-calls", attributes: .concurrent)
    private let board: StatusBoard
    private let onChange: () -> Void
    private let rex: String?

    private var streams: [String: pid_t] = [:]  // session id -> `rex events` pid
    private var splitters: [String: LineSplitter] = [:]
    /// Kept alive while streaming: a FileHandle closes its fd when freed, and
    /// the readability handler does not retain it.
    private var pipes: [String: FileHandle] = [:]
    private var failures = 0
    private var online: Bool?
    private var lastResync = -Double.infinity

    init(queue: DispatchQueue, board: StatusBoard, onChange: @escaping () -> Void) {
        self.queue = queue
        self.board = board
        self.onChange = onChange
        rex = Self.findRex()
    }

    static func findRex() -> String? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let fallback = FileManager.default.homeDirectoryForCurrentUser.path
            + "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
        return (path.split(separator: ":").map { "\($0)/rex" } + [fallback])
            .first { access($0, X_OK) == 0 }
    }

    func start() {
        if rex == nil { log("rex not found; LEDs stay idle") }
        poll()
    }

    /// SIGTERM to every event stream, then reap them.
    func stopAll() {
        for pid in streams.values { kill(pid, SIGTERM) }
        for pid in streams.values {
            var status: Int32 = 0
            waitpid(pid, &status, 0)
        }
        streams.removeAll()
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func after(_ seconds: Double, _ work: @escaping @Sendable () -> Void) {
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Runs `rex --autostart=false ARGS` and hands its stdout to `done` on the
    /// agent queue, or nil if it failed, exited non-zero, or timed out.
    private func call(_ args: [String], _ done: @escaping @Sendable (Data?) -> Void) {
        guard let rex else {
            queue.async { done(nil) }
            return
        }
        let queue = self.queue
        calls.async {
            guard let child = try? spawn(rex, ["--autostart=false"] + args, captureStdout: true),
                  let out = child.stdout
            else {
                queue.async { done(nil) }
                return
            }
            let killer = DispatchWorkItem { kill(child.pid, SIGKILL) }
            DispatchQueue.global().asyncAfter(deadline: .now() + Self.callTimeoutS, execute: killer)
            let data = out.readDataToEndOfFile()
            killer.cancel()
            var status: Int32 = 0
            waitpid(child.pid, &status, 0)
            let exitedCleanly = status & 0x7f == 0 && (status >> 8) & 0xff == 0
            queue.async { done(exitedCleanly ? data : nil) }
        }
    }

    // MARK: polling

    private func poll() {
        call(["ls", "--json"]) { [self] data in
            guard let data, let sessions = parseSessions(data) else {
                failed("rex ls failed")
                return
            }
            if online != true { log("local: online, \(sessions.count) sessions") }
            online = true
            failures = 0
            let live = Set(sessions)
            for sid in live where streams[sid] == nil { follow(sid) }
            for (sid, pid) in streams where !live.contains(sid) { kill(pid, SIGTERM) }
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
    private func readBlock(_ block: String) {
        call(["-s", block, "block", "call", "-b", block, "program_status"]) { [self] data in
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
            if streams[sid] == pid {
                streams[sid] = nil
                splitters[sid] = nil
                pipes[sid] = nil
            }
            calls.async {
                var status: Int32 = 0
                waitpid(pid, &status, 0)
            }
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
