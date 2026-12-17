import Foundation
import Testing
@testable import ploopy_agent

private struct NoFDList: Error {}

private func openFDCount() throws -> Int {
    try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
}

private func termSignal(_ status: Int32) -> Int32 { status & 0x7f }

@Test func runCapturingReturnsOutput() {
    let r = runCapturing("/bin/echo", ["hi"], timeout: 5)
    #expect(r?.status == 0)
    #expect(r.map { String(decoding: $0.data, as: UTF8.self) } == "hi\n")
}

// Codex #1: a child that closes stdout and then hangs used to block waitpid
// forever. The marker file proves the child really ran.
@Test func runCapturingTimesOutAfterStdoutClosed() {
    let started = tempPath()
    let start = Date()
    let r = runCapturing("/bin/sh", ["-c", "touch \"$0\"; exec 1>&-; exec sleep 30", started], timeout: 1)
    #expect(r == nil)
    #expect(FileManager.default.fileExists(atPath: started))
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func runCapturingTimesOutWhileWriting() {
    let started = tempPath()
    let start = Date()
    let r = runCapturing("/bin/sh", ["-c", "touch \"$0\"; echo partial; exec sleep 30", started], timeout: 1)
    #expect(r == nil)
    #expect(FileManager.default.fileExists(atPath: started))
    #expect(Date().timeIntervalSince(start) < 3)
}

// The child exits at once, but a grandchild keeps its stdout open: the read
// must still give up at the deadline.
@Test func runCapturingTimesOutWhenGrandchildHoldsStdout() throws {
    let pidFile = tempPath()
    let start = Date()
    let r = runCapturing("/bin/sh", ["-c", "sleep 30 & echo $! > \"$0\"; echo hi", pidFile], timeout: 1)
    let took = Date().timeIntervalSince(start)
    if let pid = Int32(try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)) {
        kill(pid, SIGKILL)
    }
    #expect(r == nil)
    #expect(took < 3)
}

// Codex #4: each call must release its pipe right away. Other tests run in
// parallel and open a few descriptors of their own; a leak of one per call
// would show as 200.
@Test func runCapturingDoesNotLeakDescriptors() throws {
    _ = runCapturing("/bin/echo", ["warm-up"], timeout: 5)
    let before = try openFDCount()
    var ok = 0
    for _ in 0..<200 where runCapturing("/bin/echo", ["x"], timeout: 5)?.data == Data("x\n".utf8) { ok += 1 }
    #expect(ok == 200)
    #expect(try openFDCount() - before < 20)
}

// Codex #2/#5: a child that ignores SIGTERM gets its grace period, then SIGKILL.
@Test func terminateEscalatesToKill() throws {
    let ready = tempPath()
    let child = try spawn("/bin/sh", ["-c", "trap '' TERM; touch \"$0\"; exec sleep 30", ready], captureStdout: false)
    #expect(waitForFile(ready))
    let start = Date()
    let status = terminate(child.pid, grace: 0.5)
    let took = Date().timeIntervalSince(start)
    #expect(termSignal(status) == SIGKILL)
    #expect(took >= 0.45)
    #expect(took < 2)
}

@Test func terminateIsQuickForPoliteChild() throws {
    let child = try spawn("/bin/sleep", ["30"], captureStdout: false)
    let start = Date()
    let status = terminate(child.pid, grace: 2)
    #expect(termSignal(status) == SIGTERM)
    #expect(Date().timeIntervalSince(start) < 1)
}

// Review 2 #3: waiting on a stuck queue gives up at the deadline.
@Test func runBoundedGivesUpOnStuckQueue() {
    let q = DispatchQueue(label: "stuck")
    q.async { sleep(3) }
    let start = Date()
    let r = runBounded(on: q, timeout: 0.3) { 42 }
    #expect(r == nil)
    #expect(Date().timeIntervalSince(start) < 1)
    #expect(runBounded(on: DispatchQueue(label: "free"), timeout: 1) { 42 } == 42)
}
