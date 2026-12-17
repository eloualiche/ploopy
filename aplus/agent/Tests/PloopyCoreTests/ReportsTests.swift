import Testing
@testable import PloopyCore

@Test func parseBall() {
    #expect(parseReport([0x50, 0x04, 0xFB, 0xFF, 0x03, 0x00]) == .ball(y: -5, x: 3))
}

@Test func parseWheel() {
    #expect(parseReport([0x50, 0x03, 0x10, 0x00, 0xF0, 0xFF]) == .wheel(v: 16, h: -16))
}

@Test func parseSpace() {
    #expect(parseReport([0x50, 0x02, 0x01]) == .space(right: true))
    #expect(parseReport([0x50, 0x02, 0x00]) == .space(right: false))
}

@Test func parseClickTiming() {
    #expect(parseReport([0x50, 0x05, 1, 1, 0x2C, 0x01]) == .clickTiming(forward: true, double: true, ms: 300))
}

@Test func parseFull32ByteReport() {
    let full: [UInt8] = [0x50, 0x04, 0xFB, 0xFF, 0x03, 0x00] + Array(repeating: 0, count: 26)
    #expect(full.count == 32)
    #expect(parseReport(full) == .ball(y: -5, x: 3))
}

@Test func rejectsJunk() {
    #expect(parseReport([]) == nil)
    #expect(parseReport([0x51, 0x04, 0, 0, 0, 0]) == nil)
    #expect(parseReport([0x50, 0x04, 0, 0]) == nil)
    #expect(parseReport([0x50, 0x09, 0, 0, 0, 0]) == nil)
}

@Test func statusBytes() {
    #expect(statusReport(.blocked, smooth: true) == [0x50, 0x01, 3, 1] + Array(repeating: 0, count: 28))
    #expect(statusReport(.idle, smooth: false).count == 32)
}
