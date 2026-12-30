// Mouse acceleration for the time a game is open. Before, a small outside program whose source was lost did it.
// macOS keeps this setting for each mouse and forgets it when the mouse goes. Nothing here opens a mouse or hears it move.
import Foundation
import IOKit.hidsystem

/// Something that types or points, as macOS lists it. The checks make up their own.
struct InputDevice {
    let get: (String) -> Any?, set: (String, NSNumber) -> Bool
    /// Asked anew each time, so a mouse that was just plugged in is there. Nil when macOS does not answer.
    static func all() -> [InputDevice]? {
        // Not in Apple's headers: through the public one, IOHIDEventSystemClientCreateSimpleClient, macOS keeps this setting to itself.
        // Looked up here (-2: everywhere in this program), so Hotbar still opens should it ever be gone.
        typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<IOHIDEventSystemClient>?
        guard let create = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOHIDEventSystemClientCreate"), let client = unsafeBitCast(create, to: Create.self)(kCFAllocatorDefault)?.takeRetainedValue() else { return nil }
        // A device does not keep the client it came from, and without it any question about it ends the app. So each holds on to it.
        return (IOHIDEventSystemClientCopyServices(client) as? [IOHIDServiceClient])?.map { d in
            InputDevice(get: { key in withExtendedLifetime(client) { IOHIDServiceClientCopyProperty(d, key as CFString) } },
                        set: { key, to in withExtendedLifetime(client) { IOHIDServiceClientSetProperty(d, key as CFString, to) } })
        }
    }
}

enum GameMouse {
    /// 1: the pointer moves exactly as far as the mouse. 0: macOS makes quick movements longer.
    static let steady = kIOHIDUseLinearScalingMouseAccelerationKey
    /// Only what macOS speeds up as a mouse. A trackpad has a kind of its own.
    private static func mice(_ all: [InputDevice]) -> [InputDevice] { all.filter { $0.get(kIOHIDPointerAccelerationTypeKey) as? String == kIOHIDMouseAccelerationTypeKey } }

    /// "1", "0" or "absent", as the state file has it. With several mice the first one speaks for all.
    static func read(_ all: [InputDevice]?) -> String {
        guard let mouse = mice(all ?? []).first else { return "absent" }
        let value = mouse.get(steady) ?? (mouse.get("HIDEventServiceProperties") as? [String: Any])?[steady]
        switch (value as? NSNumber)?.int64Value { case 1: return "1"; case 0: return "0"; default: return "absent" }
    }

    /// Every mouse gets it, also when one before it refuses. True without a mouse, because then nothing is left to do.
    static func write(_ mode: String, _ all: [InputDevice]?) -> Bool {
        guard let all else { return false }
        return mice(all).map { $0.set(steady, NSNumber(value: Int32(mode == "1" ? 1 : 0))) }.allSatisfy { $0 }
    }
}
