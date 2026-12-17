import Foundation

/// Every Rex block's program statuses, combined into one LED status:
/// blocked > error > done > working > idle.
public final class StatusBoard {
    /// Rex keeps done/error until the program clears them, which can be hours.
    static let maxAge: [String: TimeInterval] = ["done": 600, "error": 1800]
    static let priority: [Status] = [.blocked, .error, .done, .working]

    private let onlyApp: String?
    private var records: [String: [String: StatusRecord]] = [:]  // block -> id -> record

    public init(onlyApp: String?) { self.onlyApp = onlyApp }

    private static func live(_ r: StatusRecord?) -> Bool {
        guard let state = r?.state else { return false }
        return state != "clear"
    }

    public func setBlock(_ block: String, _ recs: [StatusRecord]) {
        var byId: [String: StatusRecord] = [:]
        for r in recs where Self.live(r) { byId[r.id] = r }
        records[block] = byId.isEmpty ? nil : byId
    }

    public func update(block: String, id: String, record: StatusRecord?) {
        if let record, Self.live(record) {
            records[block, default: [:]][id] = record
        } else {
            records[block]?[id] = nil
        }
    }

    /// nil or an empty list removes every record of the block.
    public func remove(block: String, ids: [String]?) {
        guard let ids, !ids.isEmpty else {
            records[block] = nil
            return
        }
        for id in ids { records[block]?[id] = nil }
    }

    public func prune(keeping live: Set<String>) {
        records = records.filter { live.contains($0.key) }
    }

    private func counts(_ r: StatusRecord, now: Date) -> Bool {
        guard let state = r.state, state != "clear" else { return false }
        if let onlyApp, r.app != onlyApp { return false }
        guard let ttl = Self.maxAge[state], let updated = r.updatedAt else { return true }
        return now.timeIntervalSince(updated) <= ttl
    }

    public func overall(now: Date) -> Status {
        let present = Set(records.values.flatMap(\.values).filter { counts($0, now: now) }.compactMap(\.state))
        return Self.priority.first { present.contains($0.rawValue) } ?? .idle
    }
}
