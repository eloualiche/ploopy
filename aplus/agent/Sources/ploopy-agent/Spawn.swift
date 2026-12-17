import Foundation

struct Spawned {
    let pid: pid_t
    let stdout: FileHandle?
}

struct SpawnError: Error, CustomStringConvertible {
    let description: String
}

/// Starts a child in the agent's own process group (Foundation's Process puts
/// children in a new group, which launchd does not clean up when it stops the
/// job). stdin and stderr are /dev/null; stdout is a pipe when captured.
/// Only these three fds are inherited, and SIGTERM/SIGINT/SIGPIPE are reset to
/// their defaults (the agent ignores SIGTERM/SIGINT to handle them itself).
func spawn(_ path: String, _ args: [String], captureStdout: Bool) throws -> Spawned {
    var fds: [Int32] = [-1, -1]
    if captureStdout, pipe(&fds) != 0 {
        throw SpawnError(description: "pipe: \(String(cString: strerror(errno)))")
    }
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    if captureStdout {
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
    } else {
        posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    }

    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for sig in [SIGTERM, SIGINT, SIGPIPE] { sigaddset(&defaults, sig) }
    posix_spawnattr_setsigdefault(&attr, &defaults)
    var noMask = sigset_t()
    sigemptyset(&noMask)
    posix_spawnattr_setsigmask(&attr, &noMask)

    let argv = ([path] + args).map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, path, &actions, &attr, argv, environ)
    if captureStdout { close(fds[1]) }
    guard rc == 0 else {
        if captureStdout { close(fds[0]) }
        throw SpawnError(description: "spawn \(path): \(String(cString: strerror(rc)))")
    }
    let out = captureStdout ? FileHandle(fileDescriptor: fds[0], closeOnDealloc: true) : nil
    return Spawned(pid: pid, stdout: out)
}

/// Non-blocking waitpid: the raw wait status once the child has exited, else nil.
func reap(_ pid: pid_t) -> Int32? {
    var status: Int32 = 0
    return waitpid(pid, &status, WNOHANG) == pid ? status : nil
}

@discardableResult
private func waitBlocking(_ pid: pid_t) -> Int32 {
    var status: Int32 = 0
    while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
    return status
}

/// Reaps `pid` if it exits before `deadline`: its wait status, or nil if it
/// is still running. A pid that is not (or no longer) our child counts as exited.
func waitExit(_ pid: pid_t, until deadline: Date) -> Int32? {
    var status: Int32 = 0
    while true {
        let r = waitpid(pid, &status, WNOHANG)
        if r == pid { return status }
        if r < 0 && errno != EINTR { return 0 }
        if Date() >= deadline { return nil }
        usleep(5_000)
    }
}

/// SIGTERM, up to `grace` seconds to exit, then SIGKILL. Always reaps;
/// returns the raw wait status.
@discardableResult
func terminate(_ pid: pid_t, grace: TimeInterval) -> Int32 {
    kill(pid, SIGTERM)
    if let status = waitExit(pid, until: Date() + grace) { return status }
    kill(pid, SIGKILL)
    return waitBlocking(pid)
}

/// A value behind a lock, for results handed between threads.
final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
    func update<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&_value) } }
}

/// Runs `work` on `queue` and waits at most `timeout` for it (work already
/// queued there counts against it): its result, or nil if it has not finished
/// by then. Unfinished work still runs later; its result is dropped.
func runBounded<T>(on queue: DispatchQueue, timeout: TimeInterval, _ work: @escaping @Sendable () -> T) -> T? {
    let result = Locked<T?>(nil)
    let done = DispatchSemaphore(value: 0)
    queue.async {
        result.value = work()
        done.signal()
    }
    return done.wait(timeout: .now() + timeout) == .success ? result.value : nil
}

/// Runs a child with stdout captured and blocks until it exits. One deadline
/// covers reading and exiting; past it the child is killed and the result is
/// nil (also nil if it cannot start). Reading polls against the deadline, so a
/// grandchild holding the pipe open cannot block it. The pipe is closed and
/// the child reaped before return; it is never signalled after being reaped.
func runCapturing(_ path: String, _ args: [String], timeout: TimeInterval) -> (status: Int32, data: Data)? {
    guard let child = try? spawn(path, args, captureStdout: true), let out = child.stdout else { return nil }
    defer { try? out.close() }
    let deadline = Date() + timeout
    let fd = out.fileDescriptor
    var data = Data()
    var buf = [UInt8](repeating: 0, count: 65_536)
    var timedOut = false
    reading: while true {
        let remaining = deadline.timeIntervalSinceNow
        if remaining <= 0 {
            timedOut = true
            break
        }
        var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let ready = poll(&p, 1, Int32(min(remaining * 1000, 1000).rounded(.up)))
        if ready < 0 && errno != EINTR { break }
        if ready <= 0 { continue }
        let n = read(fd, &buf, buf.count)
        switch n {
        case 0: break reading  // EOF
        case ..<0 where errno == EINTR || errno == EAGAIN: continue
        case ..<0: break reading
        default: data.append(buf, count: n)
        }
    }
    guard !timedOut, let status = waitExit(child.pid, until: deadline) else {
        kill(child.pid, SIGKILL)  // not reaped yet, so this pid is still ours
        waitBlocking(child.pid)
        return nil
    }
    return (status, data)
}
