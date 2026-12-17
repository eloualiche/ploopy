import Foundation

/// Splits a byte stream into lines. Pipe reads can end mid-line or carry
/// several lines; only complete lines come out, the tail waits for more.
public struct LineSplitter {
    private var buffer = Data()

    public init() {}

    public mutating func feed(_ chunk: Data) -> [String] {
        buffer.append(chunk)
        var lines: [String] = []
        while let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...nl)
        }
        return lines
    }
}
