import Foundation
import Testing
@testable import ploopy_agent

// Codex #11: rex installed after the agent started must still be found.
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
