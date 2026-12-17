import Foundation
import Testing
@testable import ploopy_agent

private func openFDCount() -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
}

private func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

@Test func runCapturingReturnsOutput() {
    let r = runCapturing("/bin/echo", ["hi"], timeout: 5)
    #expect(r?.status == 0)
    #expect(r.map { String(decoding: $0.data, as: UTF8.self) } == "hi\n")
}

// Codex #1: a child that closes stdout and then hangs used to block waitpid forever.
@Test func runCapturingTimesOutAfterStdoutClosed() {
    let start = Date()
    let r = runCapturing("/bin/sh", ["-c", "exec 1>&-; sleep 30"], timeout: 1)
    #expect(r == nil)
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func runCapturingTimesOutWhileWriting() {
    let start = Date()
    let r = runCapturing("/bin/sh", ["-c", "echo partial; sleep 30"], timeout: 1)
    #expect(r == nil)
    #expect(Date().timeIntervalSince(start) < 3)
}

// Codex #4: each call must release its pipe right away.
@Test func runCapturingDoesNotLeakDescriptors() {
    _ = runCapturing("/bin/echo", ["warm-up"], timeout: 5)
    let before = openFDCount()
    for _ in 0..<20 { _ = runCapturing("/bin/echo", ["x"], timeout: 5) }
    #expect(openFDCount() == before)
}

// Codex #2/#5: stopping a child that ignores SIGTERM must not hang.
@Test func terminateEscalatesToKill() throws {
    let child = try spawn("/bin/sh", ["-c", "trap '' TERM; sleep 30"], captureStdout: false)
    usleep(200_000)  // let the trap install
    let start = Date()
    terminate(child.pid, grace: 0.5)
    #expect(Date().timeIntervalSince(start) < 2)
    #expect(!alive(child.pid))
}

@Test func terminateIsQuickForPoliteChild() throws {
    let child = try spawn("/bin/sleep", ["30"], captureStdout: false)
    let start = Date()
    terminate(child.pid, grace: 2)
    #expect(Date().timeIntervalSince(start) < 1)
    #expect(!alive(child.pid))
}
