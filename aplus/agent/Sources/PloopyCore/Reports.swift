// Raw HID protocol between the A+ firmware (keymap.c) and this agent.
// Reports are 32 bytes, report ID 0, and start with 'P'.

/// Rex status shown on the A+ LEDs. The firmware picks the colours.
public enum Status: String, CaseIterable, Sendable {
    case idle, working, done, blocked, error

    public var code: UInt8 {
        switch self {
        case .idle: 0
        case .working: 1
        case .done: 2
        case .blocked: 3
        case .error: 4
        }
    }
}

/// A report from the A+.
public enum Report: Equatable, Sendable {
    /// 'P' 0x02 dir: switch desktop.
    case space(right: Bool)
    /// 'P' 0x03 v h: raw wheel motion (sensor units, 5760 per turn).
    case wheel(v: Int16, h: Int16)
    /// 'P' 0x04 y x: raw ball counts while Top Right Right is held.
    case ball(y: Int16, x: Int16)
    /// 'P' 0x05 fwd double ms: Back/Forward double-click timing (debug log).
    case clickTiming(forward: Bool, double: Bool, ms: UInt16)
}

private func int16(_ b: [UInt8], _ i: Int) -> Int16 {
    Int16(bitPattern: UInt16(b[i]) | UInt16(b[i + 1]) << 8)
}

public func parseReport(_ bytes: [UInt8]) -> Report? {
    guard bytes.count >= 3, bytes[0] == UInt8(ascii: "P") else { return nil }
    switch bytes[1] {
    case 0x02:
        return .space(right: bytes[2] != 0)
    case 0x03 where bytes.count >= 6:
        return .wheel(v: int16(bytes, 2), h: int16(bytes, 4))
    case 0x04 where bytes.count >= 6:
        return .ball(y: int16(bytes, 2), x: int16(bytes, 4))
    case 0x05 where bytes.count >= 6:
        return .clickTiming(forward: bytes[2] != 0, double: bytes[3] != 0,
                            ms: UInt16(bytes[4]) | UInt16(bytes[5]) << 8)
    default:
        return nil
    }
}

/// 'P' 0x01 status smooth, zero-padded to 32 bytes. smooth = 1 asks the
/// firmware to stream raw wheel/ball motion for smooth scrolling.
public func statusReport(_ status: Status, smooth: Bool) -> [UInt8] {
    var r = [UInt8](repeating: 0, count: 32)
    r[0] = UInt8(ascii: "P")
    r[1] = 0x01
    r[2] = status.code
    r[3] = smooth ? 1 : 0
    return r
}
