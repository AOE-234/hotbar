// macOS takes the real brightness keys before any app can see them. While this is on, keyboards send F14-F18 instead,
// which the key listener picks up. Other key changes on a keyboard are kept.
import Foundation
import IOKit
import IOKit.hidsystem

final class KeyRelabel {
    // Brightness down is F14 and up is F15: macOS treats those as brightness too, so the keys still work if this app dies.
    static let brightness: [(UInt64, UInt64)] = [
        (0xC_0000_0070, 0x7_0000_0069), (0xC_0000_006F, 0x7_0000_006A), (0xFF01_0000_0021, 0x7_0000_0069), (0xFF01_0000_0020, 0x7_0000_006A)]
    static let volume: [(UInt64, UInt64)] = [
        (0xC_0000_00E2, 0x7_0000_006B), (0xC_0000_00EA, 0x7_0000_006C), (0xC_0000_00E9, 0x7_0000_006D),
        (0x7_0000_007F, 0x7_0000_006B), (0x7_0000_0081, 0x7_0000_006C), (0x7_0000_0080, 0x7_0000_006D)]
    private static let ours = Dictionary(uniqueKeysWithValues: brightness + volume)
    private static let from = "HIDKeyboardModifierMappingSrc", to = "HIDKeyboardModifierMappingDst"

    private var wanted: [(UInt64, UInt64)] = []
    private(set) var brightnessOn = false
    private(set) var volumeOn = false
    private var port: IONotificationPortRef?
    private var attached: io_iterator_t = 0

    func set(brightness b: Bool, volume v: Bool) {
        guard b != brightnessOn || v != volumeOn else { return }
        brightnessOn = b; volumeOn = v
        wanted = (b ? Self.brightness : []) + (v ? Self.volume : [])
        if b || v { watch() }
        apply()
        log("keys relabeled: brightness=\(b) volume=\(v)")
    }

    /// Existing entries first, then ours, with old copies of ours dropped.
    static func merged(_ existing: [[String: UInt64]], with wanted: [(UInt64, UInt64)]) -> [[String: UInt64]] {
        existing.filter { e in e[from].map { ours[$0] == nil || ours[$0] != e[to] } ?? true } + wanted.map { [from: $0.0, to: $0.1] }
    }

    func apply() {
        let client = IOHIDEventSystemClientCreateSimpleClient(kCFAllocatorDefault)
        guard let services = IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient] else { log("no keyboards could be read"); return }
        for s in services where IOHIDServiceClientConformsTo(s, 1, 6) != 0 {
            let old = (IOHIDServiceClientCopyProperty(s, "UserKeyMapping" as CFString) as? [[String: NSNumber]] ?? []).map { $0.mapValues(\.uint64Value) }
            let new = Self.merged(old, with: wanted)
            if new != old, !IOHIDServiceClientSetProperty(s, "UserKeyMapping" as CFString, new.map { $0.mapValues { NSNumber(value: $0) } } as CFArray) { log("a keyboard refused the key change") }
        }
    }

    /// A keyboard that is plugged in or reconnects starts without the change.
    private func watch() {
        guard port == nil, let p = IONotificationPortCreate(kIOMainPortDefault) else { return }
        port = p
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(p).takeUnretainedValue(), .commonModes)
        IOServiceAddMatchingNotification(p, kIOFirstMatchNotification, IOServiceMatching("IOHIDDevice"), { me, it in
            while case let o = IOIteratorNext(it), o != 0 { IOObjectRelease(o) }
            let this = Unmanaged<KeyRelabel>.fromOpaque(me!).takeUnretainedValue()
            for delay in [0.5, 2.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { if this.brightnessOn || this.volumeOn { this.apply() } } }
        }, Unmanaged.passUnretained(self).toOpaque(), &attached)
        while case let o = IOIteratorNext(attached), o != 0 { IOObjectRelease(o) }
    }
}
