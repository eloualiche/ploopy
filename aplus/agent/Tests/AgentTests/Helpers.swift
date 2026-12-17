import Foundation

/// A mutable value shared with callbacks on other queues.
final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: T
    init(_ value: T) { _value = value }
    var value: T {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

/// A fresh path in the temporary directory (nothing created).
func tempPath(_ tag: String = "t") -> String {
    FileManager.default.temporaryDirectory.appendingPathComponent("ploopy-\(tag)-\(UUID().uuidString)").path
}

/// True once `path` exists, false after `seconds`.
func waitForFile(_ path: String, _ seconds: TimeInterval = 3) -> Bool {
    let deadline = Date() + seconds
    while Date() < deadline {
        if FileManager.default.fileExists(atPath: path) { return true }
        usleep(10_000)
    }
    return false
}

/// True once `condition` holds, false after `seconds`.
func eventually(_ seconds: TimeInterval = 3, _ condition: () -> Bool) -> Bool {
    let deadline = Date() + seconds
    while Date() < deadline {
        if condition() { return true }
        usleep(20_000)
    }
    return condition()
}

/// An executable shell script standing in for `rex`. Its "$2" is the
/// subcommand ("$1" is --autostart=false).
func fakeRex(_ body: String) throws -> String {
    let path = tempPath("rex")
    try ("#!/bin/sh\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}
