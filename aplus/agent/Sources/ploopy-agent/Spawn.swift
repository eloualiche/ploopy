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
