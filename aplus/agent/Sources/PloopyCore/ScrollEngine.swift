import Foundation

/// One continuous (trackpad-style) pixel scroll event to post.
/// phase: 0 none, 1 began, 2 changed, 4 ended.
/// momentum: 0 none, 1 begin, 2 continue, 3 end. dy > 0 scrolls up.
public struct ScrollEvent: Equatable, Sendable {
    public var dy: Double
    public var dx: Double
    public var phase: Int64
    public var momentum: Int64

    public init(dy: Double, dx: Double, phase: Int64, momentum: Int64) {
        // Two decimals, as the Python helper sent them ("%.2f").
        self.dy = (dy * 100).rounded() / 100
        self.dx = (dx * 100).rounded() / 100
        self.phase = phase
        self.momentum = momentum
    }
}

/// Turns raw wheel and ball motion into scroll events: began/changed/ended
/// phases (so apps rubber-band at edges) plus optional momentum.
/// A port of rex_leds.py's Scroller. Time is passed in; nothing reads the clock.
public final class ScrollEngine {
    private enum State { case idle, scrolling, momentum }

    private let c: ScrollConfig
    private var pendY = 0.0, pendX = 0.0
    private var lastIn = 0.0, lastFeed = 0.0, lastBall = 0.0
    private var ballSpeed = 0.0
    private var fromBall = false
    private var state = State.idle
    private var vy = 0.0, vx = 0.0  // recent px per frame
    private var my = 0.0, mx = 0.0  // momentum px per frame

    public init(_ c: ScrollConfig) { self.c = c }

    public var isIdle: Bool { state == .idle && pendY == 0 && pendX == 0 }

    /// Smoothstep from 1 at `low` to `top` at `high`.
    public static func gain(_ speed: Double, low: Double, high: Double, top: Double) -> Double {
        let t = min(max((speed - low) / (high - low), 0), 1)
        return 1 + (top - 1) * t * t * (3 - 2 * t)
    }

    /// 1 up to `low`, then 1 + strength * (speed - low)^exponent, capped at `top`.
    public static func powerGain(_ speed: Double, low: Double, strength: Double,
                                 exponent: Double, top: Double) -> Double {
        min(top, 1 + strength * pow(max(speed - low, 0), exponent))
    }

    /// Most pixels one report may add: keeps every value finite whatever the config.
    static let maxPx = 100_000.0
    /// Longest glide, whatever momentumDecay says.
    public static let maxGlideS = 3.0
    private var glideStart = 0.0

    private static func bounded(_ v: Double) -> Double {
        v.isFinite ? min(max(v, -maxPx), maxPx) : 0
    }

    private func add(_ dy: Double, _ dx: Double, at t: TimeInterval, ball: Bool) {
        pendY = Self.bounded(pendY + Self.bounded(dy) * c.signY)
        pendX = Self.bounded(pendX + Self.bounded(dx) * c.signX)
        lastIn = t
        fromBall = ball
    }

    public func feedWheel(v: Int16, h: Int16, at t: TimeInterval) {
        let dtMs = min(max((t - lastFeed) * 1000, 4), 60)
        lastFeed = t
        let g = Self.gain(hypot(Double(v), Double(h)) / dtMs,
                          low: c.speedLow, high: c.speedHigh, top: c.gainMax)
        // v > 0 = wheel down -> scroll down (negative); h > 0 = right.
        add(-Double(v) * c.pxPerUnit * g, -Double(h) * c.pxPerUnit * g, at: t, ball: false)
    }

    public func feedBall(y: Int16, x: Int16, at t: TimeInterval) {
        var gapMs = (t - lastBall) * 1000
        lastBall = t
        if gapMs > 60 {  // a pause: start from rest, not the last fast speed
            ballSpeed = 0
            gapMs = 8
        }
        let speed = hypot(Double(y), Double(x)) / max(gapMs, 4)
        ballSpeed += c.ballSpeedSmoothing * (speed - ballSpeed)
        let g = Self.powerGain(ballSpeed, low: c.ballSpeedLow, strength: c.ballAccel,
                               exponent: c.ballAccelExponent, top: c.ballGainMax)
        // Ball down -> scroll down, like the wheel.
        add(-Double(y) * c.ballPxPerCount * g, -Double(x) * c.ballPxPerCount * g, at: t, ball: true)
    }

    /// One 8 ms frame: the events to post now.
    public func step(at t: TimeInterval) -> [ScrollEvent] {
        let py = pendY, px = pendX
        pendY = 0
        pendX = 0
        var out: [ScrollEvent] = []
        if py != 0 || px != 0 {
            if state == .momentum {
                out.append(ScrollEvent(dy: 0, dx: 0, phase: 0, momentum: 3))
            }
            out.append(ScrollEvent(dy: py, dx: px, phase: state == .scrolling ? 2 : 1, momentum: 0))
            state = .scrolling
            vy = 0.5 * vy + 0.5 * py
            vx = 0.5 * vx + 0.5 * px
        } else if state == .scrolling {
            // Keep the last real rolling speed while waiting to call it a release.
            if t - lastIn > c.releaseS {
                out.append(ScrollEvent(dy: 0, dx: 0, phase: 4, momentum: 0))
                // Which axes glide: the ball's both or neither; the left wheel
                // drives vertical (v) and the right wheel horizontal (h).
                let gy = (fromBall ? c.ballMomentum : c.leftWheelMomentum) ? vy : 0
                let gx = (fromBall ? c.ballMomentum : c.rightWheelMomentum) ? vx : 0
                if hypot(gy, gx) > c.momentumMinSpeed {
                    my = gy * c.momentumShare
                    mx = gx * c.momentumShare
                    out.append(ScrollEvent(dy: my, dx: mx, phase: 0, momentum: 1))
                    state = .momentum
                    glideStart = t
                } else {
                    state = .idle
                }
                vy = 0
                vx = 0
            }
        } else if state == .momentum {
            my *= c.momentumDecay
            mx *= c.momentumDecay
            if hypot(my, mx) < 0.5 || t - glideStart >= Self.maxGlideS {
                out.append(ScrollEvent(dy: 0, dx: 0, phase: 0, momentum: 3))
                state = .idle
            } else {
                out.append(ScrollEvent(dy: my, dx: mx, phase: 0, momentum: 2))
            }
        }
        return out
    }
}
