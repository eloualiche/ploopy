import Foundation

/// One Rex program-status record (`rex block call … program_status`).
public struct StatusRecord: Decodable, Equatable, Sendable {
    public var id: String
    public var state: String?
    public var app: String?
    /// nil when missing or unparseable; such records never expire.
    public var updatedAt: Date?

    public init(id: String = "", state: String?, app: String?, updatedAt: Date?) {
        self.id = id
        self.state = state
        self.app = app
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, state, app
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
        state = try? c.decodeIfPresent(String.self, forKey: .state)
        app = try? c.decodeIfPresent(String.self, forKey: .app)
        updatedAt = (try? c.decodeIfPresent(String.self, forKey: .updatedAt)).flatMap { parseISODate($0) }
    }
}

/// ISO-8601 with any number of fractional-second digits (Rex sends 6) and a
/// `Z` or `±hh:mm` offset.
func parseISODate(_ s: String) -> Date? {
    var text = s
    var fraction = 0.0
    if let t = s.firstIndex(of: "T"), let dot = s[t...].firstIndex(of: ".") {
        let digitsEnd = s[s.index(after: dot)...].firstIndex { !$0.isNumber } ?? s.endIndex
        fraction = Double("0" + s[dot..<digitsEnd]) ?? 0
        text = String(s[..<dot] + s[digitsEnd...])
    }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    return f.date(from: text).map { $0.addingTimeInterval(fraction) }
}

public enum RexEvent: Equatable, Sendable {
    case statusChanged(block: String, id: String, record: StatusRecord?)
    case statusRemoved(block: String, ids: [String]?)
}

/// A line of `rex events --json`; nil for anything but program-status events.
public func parseEventLine(_ line: String) -> RexEvent? {
    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
          let event = (obj["payload"] as? [String: Any])?["event"] as? [String: Any],
          event["type"] as? String == "block_event",
          let p = event["payload"] as? [String: Any],
          let block = p["block_id"] as? String
    else { return nil }
    let inner = p["payload"] as? [String: Any] ?? [:]
    switch p["name"] as? String {
    case "program_status_changed":
        var record: StatusRecord?
        switch inner["record"] {
        case nil, is NSNull:
            break
        case let r as [String: Any]:
            // Only an object may be re-serialized: anything else makes
            // JSONSerialization raise an Objective-C exception (a crash).
            if let data = try? JSONSerialization.data(withJSONObject: r) {
                record = try? JSONDecoder().decode(StatusRecord.self, from: data)
            }
        default:
            return nil  // malformed: ignore the line
        }
        return .statusChanged(block: block, id: inner["id"] as? String ?? "", record: record)
    case "program_status_removed":
        return .statusRemoved(block: block, ids: inner["ids"] as? [String])
    default:
        return nil
    }
}

/// Session ids from `rex ls --json`; nil if the output isn't that JSON.
public func parseSessions(_ data: Data) -> [String]? {
    struct Ls: Decodable {
        struct Session: Decodable { var session_id: String }
        var sessions: [Session]
    }
    return (try? JSONDecoder().decode(Ls.self, from: data))?.sessions.map(\.session_id)
}

/// Records from `rex block call -b B program_status`; empty if none or unparseable.
public func parseProgramStatus(_ data: Data) -> [StatusRecord] {
    struct Reply: Decodable { var records: [StatusRecord]? }
    return (try? JSONDecoder().decode(Reply.self, from: data))?.records ?? []
}
