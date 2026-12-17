import Foundation
import IOKit.hid

/// The A+'s raw HID interface (usage page 0xFF60), both directions, through
/// one IOHIDManager whose callbacks run on the agent queue. The manager
/// follows plug, unplug and re-enumeration by itself.
final class HIDLink: @unchecked Sendable {
    private let queue: DispatchQueue
    private let onConnect: () -> Void
    private let onReport: ([UInt8]) -> Void
    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private var sendFailing = false

    var connected: Bool { device != nil }

    init(queue: DispatchQueue, onConnect: @escaping () -> Void, onReport: @escaping ([UInt8]) -> Void) {
        self.queue = queue
        self.onConnect = onConnect
        self.onReport = onReport
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Call once, on the agent queue. The link lives for the whole process,
    /// so callbacks get it unretained.
    func start() {
        let match: [String: Int] = [
            kIOHIDVendorIDKey: 0x5043,
            kIOHIDProductIDKey: 0x81DB,
            kIOHIDPrimaryUsagePageKey: 0xFF60,
            kIOHIDPrimaryUsageKey: 0x61,
        ]
        IOHIDManagerSetDeviceMatching(manager, match as CFDictionary)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
            Unmanaged<HIDLink>.fromOpaque(ctx!).takeUnretainedValue().matched(dev)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, dev in
            Unmanaged<HIDLink>.fromOpaque(ctx!).takeUnretainedValue().removed(dev)
        }, ctx)
        IOHIDManagerRegisterInputReportCallback(manager, { ctx, result, _, _, _, report, length in
            guard result == kIOReturnSuccess, length > 0 else { return }
            let bytes = Array(UnsafeBufferPointer(start: report, count: length))
            Unmanaged<HIDLink>.fromOpaque(ctx!).takeUnretainedValue().onReport(bytes)
        }, ctx)
        IOHIDManagerSetDispatchQueue(manager, queue)
        let rc = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if rc != kIOReturnSuccess {
            log(String(format: "HID manager open: 0x%08x", rc))
        }
        IOHIDManagerActivate(manager)
    }

    private func matched(_ dev: IOHIDDevice) {
        device = dev
        sendFailing = false
        log("A+ connected")
        onConnect()
    }

    private func removed(_ dev: IOHIDDevice) {
        guard dev == device else { return }
        device = nil
        log("A+ lost")
    }

    /// Sends one 32-byte output report (report ID 0). False if not sent.
    func send(_ bytes: [UInt8]) -> Bool {
        guard let device else { return false }
        let rc = bytes.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, $0.count)
        }
        if rc != kIOReturnSuccess {
            if !sendFailing { log(String(format: "A+ send failed: 0x%08x", rc)) }
            sendFailing = true
            return false
        }
        sendFailing = false
        return true
    }
}
