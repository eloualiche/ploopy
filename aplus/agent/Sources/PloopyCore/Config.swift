import Foundation

/// Scroll tuning. Defaults are the values the Python helper used (2026-12-17).
/// Wheel speeds are sensor units per ms (5760 units = one turn); ball speeds
/// are counts per ms (1200 counts = one inch at 1200 DPI); px values are points.
public struct ScrollConfig: Codable, Equatable, Sendable {
    public var pxPerUnit = 0.08            // slow wheel: one turn ~ 460 px
    public var gainMax = 3.5               // fast spins scroll up to 3.5x further
    public var speedLow = 2.5              // below this, gain 1
    public var speedHigh = 15.0            // at/above this, full gain
    public var releaseS = 0.05             // no motion this long = fingers off
    public var leftWheelMomentum = false   // left wheel (vertical): stops dead
    public var rightWheelMomentum = true   // right wheel (horizontal): glides after a fast roll
    public var momentumShare = 0.4         // share of the release speed that glides
    public var momentumMinSpeed = 6.0      // px per frame: only fast rolls glide
    public var momentumDecay = 0.92        // per 8 ms frame (~0.3 s glide)
    public var signY = 1.0                 // -1 flips a direction
    public var signX = 1.0
    // Ball acceleration, a power curve on the smoothed ball speed s:
    //   gain = 1 + ballAccel * (s - ballSpeedLow) ^ ballAccelExponent, capped at ballGainMax
    // Below ballSpeedLow (~0.5 in/s) the ball is precise (gain 1); above it,
    // the boost keeps growing: ~2.9x at 3 counts/ms, ~7.3x at 6, 15x from ~10.
    public var ballPxPerCount = 0.15       // slow ball: one inch ~ 180 px
    public var ballSpeedLow = 0.6          // counts/ms where acceleration starts
    public var ballAccel = 0.5             // strength
    public var ballAccelExponent = 1.5     // steepness: 1 = linear, 2 = quadratic
    public var ballGainMax = 15.0          // cap: one inch ~ 2700 px
    public var ballSpeedSmoothing = 0.35   // share of each new speed sample
    public var ballMomentum = false        // ball stops = page stops

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ScrollConfig()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: k) ?? def
        }
        pxPerUnit = try v(.pxPerUnit, d.pxPerUnit)
        gainMax = try v(.gainMax, d.gainMax)
        speedLow = try v(.speedLow, d.speedLow)
        speedHigh = try v(.speedHigh, d.speedHigh)
        releaseS = try v(.releaseS, d.releaseS)
        leftWheelMomentum = try v(.leftWheelMomentum, d.leftWheelMomentum)
        rightWheelMomentum = try v(.rightWheelMomentum, d.rightWheelMomentum)
        momentumShare = try v(.momentumShare, d.momentumShare)
        momentumMinSpeed = try v(.momentumMinSpeed, d.momentumMinSpeed)
        momentumDecay = try v(.momentumDecay, d.momentumDecay)
        signY = try v(.signY, d.signY)
        signX = try v(.signX, d.signX)
        ballPxPerCount = try v(.ballPxPerCount, d.ballPxPerCount)
        ballSpeedLow = try v(.ballSpeedLow, d.ballSpeedLow)
        ballAccel = try v(.ballAccel, d.ballAccel)
        ballAccelExponent = try v(.ballAccelExponent, d.ballAccelExponent)
        ballGainMax = try v(.ballGainMax, d.ballGainMax)
        ballSpeedSmoothing = try v(.ballSpeedSmoothing, d.ballSpeedSmoothing)
        ballMomentum = try v(.ballMomentum, d.ballMomentum)
    }

    /// Replaces each out-of-range value with its default, logging one line per value.
    mutating func validate(log: (String) -> Void) {
        let d = ScrollConfig()
        func check(_ name: String, _ kp: WritableKeyPath<ScrollConfig, Double>, _ ok: (Double) -> Bool) {
            if !ok(self[keyPath: kp]) {
                log("config: \(name)=\(self[keyPath: kp]) out of range, using \(d[keyPath: kp])")
                self[keyPath: kp] = d[keyPath: kp]
            }
        }
        // Upper bounds keep a typo (1e308) from overflowing to an endless glide.
        check("pxPerUnit", \.pxPerUnit) { $0 > 0 && $0 <= 10 }
        check("gainMax", \.gainMax) { $0 >= 1 && $0 <= 50 }
        check("speedLow", \.speedLow) { $0 >= 0 && $0 < 1000 }
        check("speedHigh", \.speedHigh) { $0 > 0 && $0 <= 1000 }
        if speedLow >= speedHigh {
            log("config: speedLow=\(speedLow), speedHigh=\(speedHigh) out of range (speedLow must be below speedHigh), using \(d.speedLow) and \(d.speedHigh)")
            speedLow = d.speedLow
            speedHigh = d.speedHigh
        }
        check("releaseS", \.releaseS) { $0 > 0 && $0 <= 1 }
        check("momentumShare", \.momentumShare) { $0 > 0 && $0 <= 1 }
        check("momentumMinSpeed", \.momentumMinSpeed) { $0 >= 0.5 && $0 <= 1000 }
        check("momentumDecay", \.momentumDecay) { $0 >= 0 && $0 <= 0.98 }  // 0.98: a ~2 s glide
        check("signY", \.signY) { $0 == 1 || $0 == -1 }
        check("signX", \.signX) { $0 == 1 || $0 == -1 }
        check("ballPxPerCount", \.ballPxPerCount) { $0 > 0 && $0 <= 10 }
        check("ballSpeedLow", \.ballSpeedLow) { $0 >= 0 && $0 <= 100 }
        check("ballAccel", \.ballAccel) { $0 >= 0 && $0 <= 100 }
        check("ballAccelExponent", \.ballAccelExponent) { $0 >= 1 && $0 <= 3 }
        check("ballGainMax", \.ballGainMax) { $0 >= 1 && $0 <= 100 }
        check("ballSpeedSmoothing", \.ballSpeedSmoothing) { $0 > 0 && $0 <= 1 }
    }
}

public struct AgentConfig: Codable, Equatable, Sendable {
    public var scroll = ScrollConfig()
    /// Only count Rex statuses from this app (led_test.sh uses "ledtest").
    public var onlyApp: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scroll = try c.decodeIfPresent(ScrollConfig.self, forKey: .scroll) ?? ScrollConfig()
        onlyApp = try c.decodeIfPresent(String.self, forKey: .onlyApp)
    }

    /// Reads the JSON config. A missing file gives the defaults silently; a
    /// malformed one gives the defaults with one log line, never a crash.
    public static func load(from url: URL, log: (String) -> Void) -> AgentConfig {
        guard let data = try? Data(contentsOf: url) else { return AgentConfig() }
        do {
            var config = try JSONDecoder().decode(AgentConfig.self, from: data)
            config.scroll.validate(log: log)
            return config
        } catch {
            log("config: \(url.path): \(error), using defaults")
            return AgentConfig()
        }
    }
}
