import Foundation
import Testing
@testable import PloopyCore

// Expected values come from running rex_leds.py's Scroller with an injected clock.

private func ev(_ dy: Double, _ dx: Double, _ phase: Int64, _ momentum: Int64) -> ScrollEvent {
    ScrollEvent(dy: dy, dx: dx, phase: phase, momentum: momentum)
}

private func same(_ a: [ScrollEvent], _ b: [ScrollEvent]) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy {
        abs($0.dy - $1.dy) < 0.005 && abs($0.dx - $1.dx) < 0.005
            && $0.phase == $1.phase && $0.momentum == $1.momentum
    }
}

/// Steps every 8 ms from `from` while t < `to`; returns (t, events) for non-empty frames.
private func run(_ e: ScrollEngine, from: Double, to: Double) -> [(Double, [ScrollEvent])] {
    var out: [(Double, [ScrollEvent])] = []
    var t = from
    while t < to {
        let evs = e.step(at: t)
        if !evs.isEmpty { out.append((t, evs)) }
        t += 0.008
    }
    return out
}

@Test func gainCurve() {
    #expect(ScrollEngine.gain(2.5, low: 2.5, high: 15, top: 3.5) == 1)
    #expect(ScrollEngine.gain(15, low: 2.5, high: 15, top: 3.5) == 3.5)
    #expect(abs(ScrollEngine.gain(8.75, low: 2.5, high: 15, top: 3.5) - 2.25) < 1e-9)
}

// Ball: power curve, 1 + ballAccel * (speed - ballSpeedLow)^ballAccelExponent, capped.
@Test func ballPowerCurve() {
    let c = ScrollConfig()
    func g(_ s: Double) -> Double {
        ScrollEngine.powerGain(s, low: c.ballSpeedLow, strength: c.ballAccel,
                               exponent: c.ballAccelExponent, top: c.ballGainMax)
    }
    #expect(g(0.3) == 1)
    #expect(g(0.6) == 1)
    #expect(abs(g(3.0) - (1 + 0.5 * pow(2.4, 1.5))) < 1e-9)  // ~2.86x
    #expect(g(6.0) > g(3.0))
    #expect(g(10.0) > g(6.0))                               // no plateau before the cap
    #expect(g(100) == 15)
}

@Test func wheelBeganThenChanged() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 100, h: 0, at: 1.0)
    #expect(same(e.step(at: 1.008), [ev(-8, 0, 1, 0)]))
    e.feedWheel(v: 100, h: 0, at: 1.008)
    #expect(same(e.step(at: 1.016), [ev(-25.92, 0, 2, 0)]))
}

@Test func rightWheelReleaseGlides() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 0, h: 1000, at: 1.0)
    #expect(same(e.step(at: 1.008), [ev(0, -280, 1, 0)]))
    let frames = run(e, from: 1.016, to: 2.0)
    #expect(abs(frames[0].0 - 1.056) < 1e-6)
    #expect(same(frames[0].1, [ev(0, 0, 4, 0), ev(0, -56, 0, 1)]))
    #expect(same(frames[1].1, [ev(0, -51.52, 0, 2)]))
    let last = frames.last!
    #expect(abs(last.0 - 1.512) < 1e-6)
    #expect(same(last.1, [ev(0, 0, 0, 3)]))
    #expect(frames.dropFirst().dropLast().allSatisfy { $0.1.count == 1 && $0.1[0].momentum == 2 })
    #expect(e.isIdle)
}

private func fastBall(_ e: ScrollEngine) -> [[ScrollEvent]] {
    (0..<5).map { k in
        let t = 1.0 + 0.008 * Double(k)
        e.feedBall(y: 400, x: 0, at: t)
        return e.step(at: t + 0.004)
    }
}

@Test func ballStopsDead() {
    let e = ScrollEngine(ScrollConfig())
    let first = fastBall(e)
    // 400 counts in 8 ms is far past the cap: 400 * 0.15 * 15.
    #expect(first.allSatisfy { $0.count == 1 && abs($0[0].dy + 900) < 0.005 })
    let after = run(e, from: 1.044, to: 2.0)
    #expect(after.count == 1)
    #expect(same(after[0].1, [ev(0, 0, 4, 0)]))
    #expect(e.isIdle)
}

@Test func ballMomentumOptIn() {
    var c = ScrollConfig()
    c.ballMomentum = true
    let e = ScrollEngine(c)
    _ = fastBall(e)
    let after = run(e, from: 1.044, to: 3.0)
    #expect(same(after[0].1, [ev(0, 0, 4, 0), ev(-348.75, 0, 0, 1)]))
}

@Test func ballPauseResetsSpeed() {
    let e = ScrollEngine(ScrollConfig())
    _ = fastBall(e)
    _ = run(e, from: 1.044, to: 1.1)
    e.feedBall(y: 4, x: 0, at: 1.132)
    #expect(same(e.step(at: 1.136), [ev(-0.6, 0, 1, 0)]))
}

@Test func inputDuringMomentumEndsItFirst() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 0, h: 1000, at: 1.0)
    _ = run(e, from: 1.008, to: 1.1)  // gliding by now
    #expect(!e.isIdle)
    e.feedWheel(v: 0, h: 100, at: 1.1)
    #expect(same(e.step(at: 1.104), [ev(0, 0, 0, 3), ev(0, -8, 1, 0)]))
}

// The left (vertical) wheel stops dead by default.
@Test func leftWheelStopsDead() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 1000, h: 0, at: 1.0)
    #expect(same(e.step(at: 1.008), [ev(-280, 0, 1, 0)]))
    let after = run(e, from: 1.016, to: 2.0)
    #expect(after.count == 1)
    #expect(same(after[0].1, [ev(0, 0, 4, 0)]))
    #expect(e.isIdle)
}

@Test func leftWheelMomentumOptIn() {
    var c = ScrollConfig()
    c.leftWheelMomentum = true
    let e = ScrollEngine(c)
    e.feedWheel(v: 1000, h: 0, at: 1.0)
    _ = e.step(at: 1.008)
    let frames = run(e, from: 1.016, to: 2.0)
    #expect(same(frames[0].1, [ev(0, 0, 4, 0), ev(-56, 0, 0, 1)]))
}

// Both wheels at once: only the right wheel's axis glides.
@Test func onlyRightWheelAxisGlides() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 1000, h: 1000, at: 1.0)
    _ = e.step(at: 1.008)
    let frames = run(e, from: 1.016, to: 2.0)
    #expect(same(frames[0].1, [ev(0, 0, 4, 0), ev(0, -56, 0, 1)]))
}

// Codex #14 / review 2 #15: a huge but finite gain scrolls far, yet every
// value stays finite and within the per-report cap, and the glide ends.
@Test func hugeGainStaysBounded() {
    var c = ScrollConfig()
    c.pxPerUnit = 1e10
    let e = ScrollEngine(c)
    e.feedWheel(v: 0, h: 30000, at: 1.0)
    var events: [ScrollEvent] = []
    var t = 1.008
    for _ in 0..<1000 { events += e.step(at: t); t += 0.008 }
    #expect(e.isIdle)
    #expect(events.contains { abs($0.dx) > 1000 })
    #expect(events.allSatisfy { $0.dy.isFinite && $0.dx.isFinite && abs($0.dx) <= ScrollEngine.maxPx })
}

// Review 2 #6: even a decay of 0.99999999 (not validated here) stops gliding.
@Test func momentumHasMaxDuration() {
    var c = ScrollConfig()
    c.momentumDecay = 0.99999999
    let e = ScrollEngine(c)
    e.feedWheel(v: 0, h: 1000, at: 1.0)
    _ = e.step(at: 1.008)
    let frames = run(e, from: 1.016, to: 1.06 + ScrollEngine.maxGlideS + 0.1)
    #expect(e.isIdle)
    #expect(frames.last?.1.last?.momentum == 3)
}

@Test func rightWheelMomentumOptOut() {
    var c = ScrollConfig()
    c.rightWheelMomentum = false
    let e = ScrollEngine(c)
    e.feedWheel(v: 0, h: 1000, at: 1.0)
    _ = e.step(at: 1.008)
    let after = run(e, from: 1.016, to: 2.0)
    #expect(after.count == 1)
    #expect(same(after[0].1, [ev(0, 0, 4, 0)]))
}

// The right wheel can glide; a slow roll stays under momentumMinSpeed.
@Test func slowWheelNoGlide() {
    let e = ScrollEngine(ScrollConfig())
    e.feedWheel(v: 0, h: 10, at: 1.0)
    #expect(same(e.step(at: 1.008), [ev(0, -0.8, 1, 0)]))
    let after = run(e, from: 1.016, to: 2.0)
    #expect(after.count == 1)
    #expect(same(after[0].1, [ev(0, 0, 4, 0)]))
    #expect(e.isIdle)
}
