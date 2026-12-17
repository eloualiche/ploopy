import CoreGraphics
import Foundation

/// Switches desktops (Spaces) without any keyboard shortcut: through
/// InstantSpaceSwitcher's CLI when installed (instant), else by posting the
/// Dock swipe a trackpad sends (animated).
///
/// The swipe: macOS reads Dock swipes from an IOHIDEvent attached to the
/// CGEvent. Approach and field meanings from Mac Mouse Fix
/// (TouchSimulator.m); constants from Apple's IOHIDEventTypes.h.
enum SpaceSwitcher {
    static let issCli = "/Applications/InstantSpaceSwitcher.app/Contents/MacOS/ISSCli"

    /// ISSCli children not yet reaped. Touched only on the agent queue.
    nonisolated(unsafe) private static var pending: [pid_t] = []

    static func go(right: Bool, on queue: DispatchQueue) {
        if access(issCli, X_OK) == 0 {
            do {
                pending.append(try spawn(issCli, [right ? "right" : "left"], captureStdout: false).pid)
                return
            } catch {
                log("ISSCli: \(error); using the Dock swipe")
            }
        }
        swipe(right: right, on: queue) {}
    }

    /// Reaps finished ISSCli runs (called from the agent's housekeeping timer).
    static func reapFinished() {
        pending.removeAll { reap($0) != nil }
    }

    // MARK: private API, resolved at run time

    private typealias CreateFn = @convention(c) (CFAllocator?, UInt32, UInt64, UInt32) -> OpaquePointer?
    private typealias SetIntFn = @convention(c) (OpaquePointer, UInt32, CFIndex) -> Void
    private typealias SetFloatFn = @convention(c) (OpaquePointer, UInt32, Double) -> Void
    private typealias AppendFn = @convention(c) (OpaquePointer, OpaquePointer, UInt32) -> Void
    private typealias SetHIDFn = @convention(c) (CGEvent, OpaquePointer) -> Void
    private typealias ConnFn = @convention(c) () -> Int32
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64

    private static func sym<T>(_ name: String, _ libs: [String], as _: T.Type) -> T? {
        for lib in libs {
            if let h = dlopen(lib, RTLD_NOW), let p = dlsym(h, name) {
                return unsafeBitCast(p, to: T.self)
            }
        }
        return nil
    }

    private static let iokit = ["/System/Library/Frameworks/IOKit.framework/IOKit"]
    private static let cgThenSkyLight = [
        "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
    ]

    private struct API {
        let create: CreateFn
        let setInt: SetIntFn
        let setFloat: SetFloatFn
        let append: AppendFn
        let setHID: SetHIDFn
    }

    private static let api: API? = {
        guard let create = sym("IOHIDEventCreate", iokit, as: CreateFn.self),
              let setInt = sym("IOHIDEventSetIntegerValue", iokit, as: SetIntFn.self),
              let setFloat = sym("IOHIDEventSetFloatValue", iokit, as: SetFloatFn.self),
              let append = sym("IOHIDEventAppendEvent", iokit, as: AppendFn.self),
              let setHID = sym("SLEventSetIOHIDEvent", cgThenSkyLight, as: SetHIDFn.self)
                ?? sym("CGEventSetIOHIDEvent", cgThenSkyLight, as: SetHIDFn.self)
        else { return nil }
        return API(create: create, setInt: setInt, setFloat: setFloat, append: append, setHID: setHID)
    }()

    static func activeSpace() -> UInt64 {
        guard let conn = sym("CGSMainConnectionID", cgThenSkyLight, as: ConnFn.self),
              let active = sym("CGSGetActiveSpace", cgThenSkyLight, as: ActiveSpaceFn.self)
        else { return 0 }
        return active(conn())
    }

    // IOHIDEventTypes.h
    private static let typeDockSwipe: UInt32 = 23
    private static let typeVelocity: UInt32 = 9
    private static let fieldMotion: UInt32 = 23 << 16 | 1
    private static let fieldProgress: UInt32 = 23 << 16 | 2
    private static let fieldFlavor: UInt32 = 23 << 16 | 5
    private static let fieldVelocityX: UInt32 = 9 << 16 | 0
    private static let fieldVelocityY: UInt32 = 9 << 16 | 1
    private static let fieldVelocityZ: UInt32 = 9 << 16 | 2
    private static let flavorDockPrimary = 3
    private static let motionHorizontal = 1
    private static let phaseShift: UInt32 = 24
    private static let phaseBegan: UInt32 = 1, phaseChanged: UInt32 = 2, phaseEnded: UInt32 = 4

    private static func release(_ p: OpaquePointer) {
        Unmanaged<AnyObject>.fromOpaque(UnsafeRawPointer(p)).release()
    }

    private static func postDockSwipe(_ api: API, progress: Double, phase: UInt32, velocity: Double) {
        guard let ev = api.create(kCFAllocatorDefault, typeDockSwipe, 0, phase << phaseShift) else { return }
        defer { release(ev) }
        api.setInt(ev, fieldMotion, motionHorizontal)
        api.setInt(ev, fieldFlavor, flavorDockPrimary)
        api.setFloat(ev, fieldProgress, progress)
        if phase == phaseEnded, let vel = api.create(kCFAllocatorDefault, typeVelocity, 0, 0) {
            api.setFloat(vel, fieldVelocityX, velocity)
            api.setFloat(vel, fieldVelocityY, velocity)
            api.setFloat(vel, fieldVelocityZ, 0)
            api.append(ev, vel, 0)
            release(vel)
        }
        guard let e = CGEvent(source: nil), let type30 = CGEventType(rawValue: 30) else { return }
        e.type = type30
        api.setHID(e, ev)
        e.post(tap: .cgSessionEventTap)
    }

    /// One full swipe: began, four changes to ±1, ended with velocity ±25,
    /// 8 ms apart, scheduled on `queue` so it never blocks it.
    static func swipe(right: Bool, on queue: DispatchQueue, done: @escaping @Sendable () -> Void) {
        guard let api else {
            log("dock swipe unavailable")
            done()
            return
        }
        let d = (right ? 1.0 : -1.0) * 0.25
        postDockSwipe(api, progress: 0, phase: phaseBegan, velocity: 0)
        for i in 1...5 {
            queue.asyncAfter(deadline: .now() + .milliseconds(8 * i)) {
                if i < 5 {
                    postDockSwipe(api, progress: d * Double(i), phase: phaseChanged, velocity: 0)
                } else {
                    postDockSwipe(api, progress: d * 4, phase: phaseEnded, velocity: d * 100)
                    done()
                }
            }
        }
    }
}
