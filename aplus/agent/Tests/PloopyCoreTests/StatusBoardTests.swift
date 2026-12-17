import Foundation
import Testing
@testable import PloopyCore

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func rec(_ state: String, id: String = "r", app: String? = "claude", age: TimeInterval? = 0) -> StatusRecord {
    StatusRecord(id: id, state: state, app: app, updatedAt: age.map { now.addingTimeInterval(-$0) })
}

@Test func priority() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b1", [rec("working", id: "1")])
    b.setBlock("b2", [rec("done", id: "2")])
    b.setBlock("b3", [rec("blocked", id: "3")])
    #expect(b.overall(now: now) == .blocked)
    b.remove(block: "b3", ids: ["3"])
    #expect(b.overall(now: now) == .done)
}

@Test func doneExpires() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b", [rec("done", age: 601)])
    #expect(b.overall(now: now) == .idle)
    b.setBlock("b", [rec("done", age: 599)])
    #expect(b.overall(now: now) == .done)
}

@Test func errorExpires() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b", [rec("error", age: 1801)])
    #expect(b.overall(now: now) == .idle)
}

@Test func blockedNeverExpires() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b", [rec("blocked", age: 86_400)])
    #expect(b.overall(now: now) == .blocked)
}

@Test func unknownAgeNeverExpires() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b", [rec("done", age: nil)])
    #expect(b.overall(now: now) == .done)
}

@Test func clearRemoves() {
    let b = StatusBoard(onlyApp: nil)
    b.update(block: "b", id: "r", record: rec("working"))
    #expect(b.overall(now: now) == .working)
    b.update(block: "b", id: "r", record: rec("clear"))
    #expect(b.overall(now: now) == .idle)
}

@Test func nilRecordRemoves() {
    let b = StatusBoard(onlyApp: nil)
    b.update(block: "b", id: "r", record: rec("working"))
    b.update(block: "b", id: "r", record: nil)
    #expect(b.overall(now: now) == .idle)
}

@Test func emptyIdsRemovesAll() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b", [rec("working", id: "1"), rec("blocked", id: "2")])
    b.remove(block: "b", ids: [])
    #expect(b.overall(now: now) == .idle)
    b.setBlock("b", [rec("working", id: "1")])
    b.remove(block: "b", ids: nil)
    #expect(b.overall(now: now) == .idle)
}

@Test func onlyAppFilter() {
    let b = StatusBoard(onlyApp: "ledtest")
    b.setBlock("b", [rec("blocked", app: "zsh")])
    #expect(b.overall(now: now) == .idle)
    b.setBlock("c", [rec("working", app: "ledtest")])
    #expect(b.overall(now: now) == .working)
}

@Test func pruneDropsDeadBlocks() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b1", [rec("working")])
    b.setBlock("b2", [rec("blocked")])
    b.prune(keeping: ["b1"])
    #expect(b.overall(now: now) == .working)
}

@Test func clearAllEmptiesBoard() {
    let b = StatusBoard(onlyApp: nil)
    b.setBlock("b1", [rec("blocked")])
    b.prune(keeping: [])
    #expect(b.overall(now: now) == .idle)
}
