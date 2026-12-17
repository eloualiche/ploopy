import Foundation
import PloopyCore
import Testing
@testable import ploopy_agent

@Test func findRexSeesLateInstall() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rexfind-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let fallback = dir.appendingPathComponent("missing/rex").path
    #expect(RexMonitor.findRex(searchPath: dir.path, fallback: fallback) == nil)
    let rex = dir.appendingPathComponent("rex")
    try "#!/bin/sh\n".write(to: rex, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rex.path)
    #expect(RexMonitor.findRex(searchPath: dir.path, fallback: fallback) == rex.path)
}

@Test func findRexUsesFallback() throws {
    #expect(RexMonitor.findRex(searchPath: "/nonexistent", fallback: "/bin/sh") == "/bin/sh")
}

// Codex #11 / review 2 #15: a running monitor's poll picks up rex installed
// after it started.
@Test func pollFindsRexInstalledLater() throws {
    let rex = try fakeRex(#"case "$2" in ls) echo '{"sessions":[]}' ;; esac"#)
    let found = Box<String?>(nil)
    let q = DispatchQueue(label: "monitor")
    let m = RexMonitor(queue: q, board: StatusBoard(onlyApp: nil), onChange: {},
                       findRex: { found.value }, callTimeout: 2)
    q.sync { m.poll() }
    #expect(eventually(1) { q.sync { m.online == false || m.failures > 0 } })
    found.value = rex
    q.sync { m.poll() }
    #expect(eventually(3) { q.sync { m.online == true } })
}

// Review 2 #4: hung block reads must not hold up the session poll.
@Test func pollNotStarvedByHungReads() throws {
    let rex = try fakeRex(#"case "$2" in ls) echo '{"sessions":[]}' ;; *) exec sleep 30 ;; esac"#)
    let q = DispatchQueue(label: "monitor")
    let m = RexMonitor(queue: q, board: StatusBoard(onlyApp: nil), onChange: {},
                       findRex: { rex }, callTimeout: 2)
    for i in 0..<10 { m.call(["block", "call", "-b", "b\(i)"], .bulk) { _ in } }
    let got = Box<Data?>(nil)
    let start = Date()
    m.call(["ls", "--json"], .poll) { got.value = $0 }
    #expect(eventually(1.5) { got.value != nil })
    #expect(Date().timeIntervalSince(start) < 1.5)
}

// Review 2 #4: bulk work queued past its deadline is dropped, not run late.
@Test func staleBulkCallsAreDropped() throws {
    let ran = tempPath()
    let rex = try fakeRex("echo x >> \"\(ran)\"; exec sleep 30")
    let q = DispatchQueue(label: "monitor")
    let m = RexMonitor(queue: q, board: StatusBoard(onlyApp: nil), onChange: {},
                       findRex: { rex }, callTimeout: 1)
    let done = Box(0)
    for _ in 0..<12 { m.call(["block", "call"], .bulk) { _ in done.value += 1 } }
    #expect(eventually(6) { done.value == 12 })
    let runs = (try? String(contentsOfFile: ran, encoding: .utf8))?.split(separator: "\n").count ?? 0
    #expect(runs <= RexMonitor.bulkSlots * 2)
}
