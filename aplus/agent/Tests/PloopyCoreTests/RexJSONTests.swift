import Foundation
import Testing
@testable import PloopyCore

private func record(_ json: String) throws -> StatusRecord {
    try JSONDecoder().decode(StatusRecord.self, from: Data(json.utf8))
}

@Test func timestampsWithAndWithoutFraction() throws {
    let a = try record(#"{"id":"r","state":"done","updated_at":"2026-12-17T08:00:00.123Z"}"#)
    let b = try record(#"{"id":"r","state":"done","updated_at":"2026-12-17T08:00:00Z"}"#)
    let c = try record(#"{"state":"done","updated_at":"2026-12-17T10:15:06.202616+01:00"}"#)
    #expect(a.updatedAt != nil)
    #expect(b.updatedAt != nil)
    #expect(abs(a.updatedAt!.timeIntervalSince(b.updatedAt!) - 0.123) < 0.001)
    #expect(c.updatedAt != nil)
    #expect(abs(c.updatedAt!.timeIntervalSince(b.updatedAt!) - (3600 + 15 * 60 + 6.202616)) < 0.001)
    #expect(c.id == "")
}

@Test func badTimestampIsNil() throws {
    #expect(try record(#"{"state":"done","updated_at":"yesterday"}"#).updatedAt == nil)
}

@Test func parseChanged() {
    let line = #"{"type":"session_event","payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_changed","payload":{"id":"r1","record":{"id":"r1","state":"working","app":"claude","updated_at":"2026-12-17T08:00:00.123Z"}}}}}}"#
    guard case let .statusChanged(block, id, rec)? = parseEventLine(line) else {
        Issue.record("not parsed"); return
    }
    #expect(block == "b1")
    #expect(id == "r1")
    #expect(rec?.state == "working")
    #expect(rec?.app == "claude")
}

@Test func parseChangedWithoutRecord() {
    let line = #"{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_changed","payload":{"id":"r1"}}}}}"#
    #expect(parseEventLine(line) == .statusChanged(block: "b1", id: "r1", record: nil))
}

@Test func parseRemovedAll() {
    let line = #"{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_removed","payload":{}}}}}"#
    #expect(parseEventLine(line) == .statusRemoved(block: "b1", ids: nil))
}

@Test func parseRemovedSome() {
    let line = #"{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_removed","payload":{"ids":["a","b"]}}}}}"#
    #expect(parseEventLine(line) == .statusRemoved(block: "b1", ids: ["a", "b"]))
}

@Test func parseIgnoresOther() {
    #expect(parseEventLine(#"{"type":"session_event","payload":{"event":{"type":"client_connected","payload":{}}}}"#) == nil)
    #expect(parseEventLine("garbage") == nil)
    #expect(parseEventLine("") == nil)
}

@Test func sessionsAndStatus() {
    #expect(parseSessions(Data(#"{"sessions":[{"session_id":"s1","label":"a"},{"session_id":"s2"}]}"#.utf8)) == ["s1", "s2"])
    #expect(parseSessions(Data("nope".utf8)) == nil)
    let recs = parseProgramStatus(Data(#"{"records":[{"state":"working","app":"claude-code","updated_at":"2026-12-17T10:15:06.202616+01:00"}]}"#.utf8))
    #expect(recs.count == 1)
    #expect(recs.first?.state == "working")
    #expect(parseProgramStatus(Data("{}".utf8)).isEmpty)
}

@Test func splitterHandlesChunks() {
    var s = LineSplitter()
    #expect(s.feed(Data("a\nb".utf8)) == ["a"])
    #expect(s.feed(Data("c\nd\ne\n".utf8)) == ["bc", "d", "e"])
    #expect(s.feed(Data()) == [])
}

// Codex review #10: a non-object record made JSONSerialization raise an
// Objective-C exception (uncatchable), crashing the agent.
@Test func parseIgnoresScalarRecord() {
    for record in [#""unexpected""#, "5", "true", "[1,2]"] {
        let line = #"{"payload":{"event":{"type":"block_event","payload":{"block_id":"b1","name":"program_status_changed","payload":{"id":"r1","record":"# + record + "}}}}}"
        #expect(parseEventLine(line) == nil)
    }
}
