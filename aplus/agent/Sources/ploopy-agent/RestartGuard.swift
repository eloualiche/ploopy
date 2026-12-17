import Foundation

/// Remembers the last permission restart in a file, so it holds across
/// launches: a restart that does not pick up the permission cannot repeat
/// every few seconds. The per-user temporary directory clears on reboot.
struct RestartGuard: Sendable {
    let path: String
    let cooldown: TimeInterval

    static let shared = RestartGuard(
        path: FileManager.default.temporaryDirectory.appendingPathComponent("ploopy-agent-permission-restart").path,
        cooldown: 600)

    /// No restart recorded, or the last one is at least `cooldown` old (or in
    /// the future: the clock went back).
    func allowed(now: Date) -> Bool {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let last = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return true }
        let age = now.timeIntervalSince1970 - last
        return age >= cooldown || age < 0
    }

    func record(now: Date) {
        try? String(now.timeIntervalSince1970).write(toFile: path, atomically: true, encoding: .utf8)
    }

    func clear() {
        try? FileManager.default.removeItem(atPath: path)
    }
}
