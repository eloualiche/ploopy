import Foundation
import Testing
@testable import PloopyCore

private func write(_ text: String) -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("ploopy-config-\(UUID().uuidString).json")
    try! text.write(to: url, atomically: true, encoding: .utf8)
    return url
}

@Test func defaultsWhenMissing() {
    var logged: [String] = []
    let url = URL(fileURLWithPath: "/nonexistent/ploopy.json")
    let c = AgentConfig.load(from: url) { logged.append($0) }
    #expect(c == AgentConfig())
    #expect(c.scroll.ballMomentum == false)
    #expect(c.scroll.momentumDecay == 0.92)
    #expect(logged.isEmpty)
}

@Test func partialOverride() {
    let c = AgentConfig.load(from: write(#"{"scroll":{"ballGainMax":4}}"#)) { _ in }
    #expect(c.scroll.ballGainMax == 4)
    #expect(c.scroll.ballPxPerCount == 0.15)
}

@Test func malformedFallsBack() {
    var logged: [String] = []
    let c = AgentConfig.load(from: write(#"{"scroll":"#)) { logged.append($0) }
    #expect(c == AgentConfig())
    #expect(logged.count == 1)
    #expect(logged.first?.contains("using defaults") == true)
}

@Test func outOfRangeFallsBack() {
    var logged: [String] = []
    let c = AgentConfig.load(from: write(#"{"scroll":{"momentumDecay":1.5,"speedLow":20}}"#)) { logged.append($0) }
    #expect(c.scroll.momentumDecay == 0.92)
    #expect(c.scroll.speedLow == 2.5)
    #expect(logged.count == 2)
    #expect(logged.allSatisfy { $0.contains("out of range") })
}

@Test func ballCurveDefaults() {
    let c = ScrollConfig()
    #expect(c.ballSpeedLow == 0.6)
    #expect(c.ballAccel == 0.5)
    #expect(c.ballAccelExponent == 1.5)
    #expect(c.ballGainMax == 15)
}

@Test func ballCurveOutOfRange() {
    var logged: [String] = []
    let c = AgentConfig.load(from: write(#"{"scroll":{"ballAccelExponent":5,"ballAccel":-1}}"#)) { logged.append($0) }
    #expect(c.scroll.ballAccelExponent == 1.5)
    #expect(c.scroll.ballAccel == 0.5)
    #expect(logged.count == 2)
}

@Test func wheelMomentumDefaults() {
    let c = ScrollConfig()
    #expect(c.leftWheelMomentum == false)
    #expect(c.rightWheelMomentum == true)
}

// Codex #14: upper bounds.
@Test func hugeValuesFallBack() {
    var logged: [String] = []
    let c = AgentConfig.load(from: write(#"{"scroll":{"pxPerUnit":1e308,"ballAccel":1e6,"gainMax":1e9,"ballGainMax":1e9}}"#)) { logged.append($0) }
    #expect(c.scroll == ScrollConfig())
    #expect(logged.count == 4)
}

@Test func wheelMomentumSwitchesDecode() {
    let c = AgentConfig.load(from: write(#"{"scroll":{"leftWheelMomentum":true,"rightWheelMomentum":false}}"#)) { _ in }
    #expect(c.scroll.leftWheelMomentum)
    #expect(!c.scroll.rightWheelMomentum)
}

// Review 2 #6: a decay this close to 1 glided for weeks.
@Test func decayNearOneFallsBack() {
    var logged: [String] = []
    let c = AgentConfig.load(from: write(#"{"scroll":{"momentumDecay":0.99999999}}"#)) { logged.append($0) }
    #expect(c.scroll.momentumDecay == 0.92)
    #expect(logged.count == 1)
    let ok = AgentConfig.load(from: write(#"{"scroll":{"momentumDecay":0.98}}"#)) { _ in }
    #expect(ok.scroll.momentumDecay == 0.98)
}

// Review 2 #12: the wheel speed thresholds are checked as a pair.
@Test func speedThresholdsResetTogether() {
    for json in [#"{"scroll":{"speedLow":20,"speedHigh":1001}}"#,
                 #"{"scroll":{"speedLow":15}}"#,
                 #"{"scroll":{"speedHigh":2}}"#] {
        var logged: [String] = []
        let c = AgentConfig.load(from: write(json)) { logged.append($0) }
        #expect(c.scroll.speedLow == 2.5, "\(json)")
        #expect(c.scroll.speedHigh == 15, "\(json)")
        #expect(!logged.isEmpty, "\(json)")
    }
}

@Test func onlyAppDecodes() {
    let c = AgentConfig.load(from: write(#"{"onlyApp":"ledtest"}"#)) { _ in }
    #expect(c.onlyApp == "ledtest")
    #expect(c.scroll == ScrollConfig())
}
