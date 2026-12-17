import Foundation
import Testing
@testable import ploopy_agent

private let yes = Data("post-event access: yes\n".utf8)

// Review 2 #5: restart only for a clean probe that says yes, and only under launchd.
@Test func probeDecision() {
    #expect(!Agent.probeSaysGranted(nil))
    #expect(!Agent.probeSaysGranted((status: 1 << 8, data: yes)))
    #expect(!Agent.probeSaysGranted((status: 0, data: Data("post-event access: no\n".utf8))))
    #expect(Agent.probeSaysGranted((status: 0, data: yes)))
}

@Test func restartGuardCoolsDown() throws {
    let g = RestartGuard(path: tempPath("restart"), cooldown: 600)
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    #expect(g.allowed(now: t0))
    g.record(now: t0)
    #expect(!g.allowed(now: t0 + 60))
    #expect(!RestartGuard(path: g.path, cooldown: 600).allowed(now: t0 + 60))  // survives a new process
    #expect(g.allowed(now: t0 + 601))
    g.clear()
    #expect(g.allowed(now: t0 + 60))
}
