import Foundation
@preconcurrency import IOKit.hid

/// The A+'s raw HID interface (usage page 0xFF60), both directions, through
/// one IOHIDManager whose callbacks run on the agent queue. The manager
/// follows plug, unplug and re-enumeration by itself.
final class HIDLink: @unchecked Sendable {
    private let queue: DispatchQueue
    private let onConnect: () -> Void
    private let onReport: ([UInt8]) -> Void
    private let manager: IOHIDManager
    private var device: IOHIDDevice?
    private var waiting: IOHIDDevice?  // matched, but opening it failed: retrying
    /// Writes block until the report is out, so they run here, never on the
    /// agent queue (whose 8 ms scroll frames they could stall).
    private let writer = DispatchQueue(label: "hid-write")
    private var generation = 0          // bumped on connect/lose (agent queue)
    private var sendFailing = false     // writer queue only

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
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, result, _, dev in
            Unmanaged<HIDLink>.fromOpaque(ctx!).takeUnretainedValue().matched(dev, result)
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

    /// `result` is the manager's attempt to open the device. It fails while
    /// another process holds the interface exclusively; then keep retrying
    /// (1 s, doubling to 30 s) until it opens or the device goes away.
    private func matched(_ dev: IOHIDDevice, _ result: IOReturn) {
        guard result == kIOReturnSuccess else {
            log(String(format: "A+ found but not opened (0x%08x); retrying", result))
            waiting = dev
            retryOpen(dev, delay: 1)
            return
        }
        connect(dev)
    }

    private func connect(_ dev: IOHIDDevice) {
        waiting = nil
        device = dev
        generation += 1
        log("A+ connected")
        onConnect()
    }

    private func retryOpen(_ dev: IOHIDDevice, delay: Double) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in
            guard waiting == dev else { return }  // removed, or opened meanwhile
            if IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
                connect(dev)
            } else {
                retryOpen(dev, delay: min(delay * 2, 30))
            }
        }
    }

    private func removed(_ dev: IOHIDDevice) {
        if dev == waiting { waiting = nil }
        guard dev == device else { return }
        device = nil
        generation += 1
        log("A+ lost")
    }

    /// Sends one 32-byte output report (report ID 0) on the writer queue;
    /// `done` runs on the agent queue: false if not sent, or if the device was
    /// lost or replaced meanwhile.
    func send(_ bytes: [UInt8], done: @escaping @Sendable (Bool) -> Void) {
        guard let device else {
            done(false)
            return
        }
        let gen = generation
        writer.async { [self] in
            let ok = write(device, bytes)
            queue.async { [self] in done(ok && gen == generation) }
        }
    }

    /// Synchronous send, for shutdown only. Waits at most `timeout`, a write
    /// still in flight included: false if not sent, nil if the writer did not
    /// get to it in time (a stuck device).
    func sendNow(_ bytes: [UInt8], timeout: TimeInterval) -> Bool? {
        guard let device else { return false }
        return runBounded(on: writer, timeout: timeout) { [self] in write(device, bytes) }
    }

    /// The manager can report a device as matched even when opening it failed
    /// (another process held it exclusively): then sends fail, so a failed send
    /// tries to open the device again and resends once. The agent retries
    /// failed sends every second, so this recovers once the device is free.
    private func write(_ device: IOHIDDevice, _ bytes: [UInt8]) -> Bool {
        func setReport() -> IOReturn {
            bytes.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, $0.baseAddress!, $0.count)
            }
        }
        var rc = setReport()
        if rc != kIOReturnSuccess, IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
            rc = setReport()
            if rc == kIOReturnSuccess { log("A+ reopened") }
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
