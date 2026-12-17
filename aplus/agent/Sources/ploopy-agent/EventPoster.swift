import ApplicationServices
import CoreGraphics
import PloopyCore

/// Posts synthetic input. Needs the macOS permission to post events, held by
/// this binary (the process launchd starts), so a code-signed identity keeps it.
enum EventPoster {
    static func canPost() -> Bool { CGPreflightPostEventAccess() }

    /// Shows the standard "would like to control this computer" prompt, whose
    /// button opens the right Settings list with this binary pre-added.
    static func requestAccess() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        _ = CGRequestPostEventAccess()
    }

    /// One continuous (trackpad-style) pixel scroll event: the same calls as
    /// post_scroll in the old ploopy_agent.c.
    static func post(_ e: ScrollEvent) {
        let dy = min(max(e.dy, -10_000), 10_000)
        let dx = min(max(e.dx, -10_000), 10_000)
        guard let ev = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0)
        else { return }
        ev.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        ev.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: dy)
        ev.setDoubleValueField(.scrollWheelEventPointDeltaAxis2, value: dx)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: dy)
        ev.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: dx)
        ev.setIntegerValueField(.scrollWheelEventScrollPhase, value: e.phase)
        ev.setIntegerValueField(.scrollWheelEventMomentumPhase, value: e.momentum)
        ev.post(tap: .cgSessionEventTap)
    }
}
