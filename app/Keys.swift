// One listener for every key the app cares about. It runs on its own thread so a busy menu can never delay typing.
import AppKit
import os

struct KeyChoices {
    var media = false          // brightness and volume; off while BetterDisplay is open
    var brightnessRelabeled = false
    var volumeRelabeled = false
    var monitorPower = false   // Control-Option-Command-Down / Up
    var macScreen = false      // Control-Option-Command-M
    var fullScreen = false     // Fn-F
    var moveWindow = false     // Control-Option-Command-Left / Right
}

final class Keys {
    private let shared = OSAllocatedUnfairLock(initialState: KeyChoices())
    private let port = OSAllocatedUnfairLock<CFMachPort?>(uncheckedState: nil)
    private var tap: CFMachPort? {          // the key thread reads it too
        get { port.withLockUnchecked { $0 } }
        set { port.withLockUnchecked { $0 = newValue } }
    }
    private(set) var loop: CFRunLoop?       // the key thread's; set before start() returns
    private var misses = 0
    private var swallowed = Set<Int>()      // key thread only
    private var holdingF = false            // key thread only
    private var held = Set<Int64>()         // key thread only
    var onMacScreen: () -> Void = {}
    var onFullScreen: () -> Void = {}
    var onMove: (Direction) -> Void = { _ in }
    var choices: KeyChoices {
        get { shared.withLock { $0 } }
        set { shared.withLock { $0 = newValue } }
    }

    /// Needs the Accessibility permission. Once running it stays until the permission is taken away; `choices` decides what it acts on.
    func start() -> Bool {
        if tap != nil { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << 14) | CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let t = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, me in
            let keys = Unmanaged<Keys>.fromOpaque(me!).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let t = keys.tap { CGEvent.tapEnable(tap: t, enable: true) }
                log("key listener was paused by macOS (\(type.rawValue)); turned back on")
                return Unmanaged.passUnretained(event)
            }
            return keys.take(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else { return false }
        tap = t
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            self.loop = CFRunLoopGetCurrent()
            ready.signal()
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, t, 0), .commonModes)
            CGEvent.tapEnable(tap: t, enable: true)
            CFRunLoopRun()
        }
        thread.name = "keys"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        log("listening for keys")
        return true
    }

    /// Two misses in a row, so one false "no" cannot drop working keys.
    static func permission(allowed: Bool, misses: Int) -> (drop: Bool, misses: Int) {
        if allowed { return (false, 0) }
        return misses >= 1 ? (true, 0) : (false, 1)
    }

    /// Asked every few seconds on the main thread. True when the listener was just taken down.
    func lostPermission() -> Bool {
        guard let t = tap else { return false }
        let r = Keys.permission(allowed: AXIsProcessTrusted(), misses: misses)
        misses = r.misses
        guard r.drop else { return false }
        CGEvent.tapEnable(tap: t, enable: false)
        CFMachPortInvalidate(t)
        if let loop { CFRunLoopStop(loop) }     // or the old thread would stay for ever
        loop = nil; tap = nil
        log("the Accessibility permission is gone; key listener stopped")
        return true
    }

    /// True when the key was ours and nothing else should see it.
    private func take(_ type: CGEventType, _ event: CGEvent) -> Bool {
        type.rawValue == 14 ? media(event) : typed(type, event)
    }

    enum Shortcut: Equatable { case monitor(on: Bool), macScreen, move(Direction), fullScreen }
    static func shortcut(code: Int64, flags: CGEventFlags) -> Shortcut? {
        // Arrow keys also carry the fn flag, so compare only the four real modifiers.
        let mods = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        if code == kF { return mods.isEmpty && flags.contains(.maskSecondaryFn) ? .fullScreen : nil }
        guard mods == [.maskControl, .maskAlternate, .maskCommand] else { return nil }
        switch code {
        case 125: return .monitor(on: false)
        case 126: return .monitor(on: true)
        case 46: return .macScreen
        case 123: return .move(.previous)
        case 124: return .move(.next)
        default: return nil
        }
    }

    func typed(_ type: CGEventType, _ event: CGEvent) -> Bool {
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if let key = Keys.relabeled[code] {
            if type == .keyUp { return held.remove(code) != nil }
            let again = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            // A repeat goes where its press went. A new press counts by itself: the release of the last one may have been missed.
            if !again { held.remove(code) } else if !held.contains(code) { return false }
            let on = choices
            let ours = on.media && (key == 2 || key == 3 ? on.brightnessRelabeled : on.volumeRelabeled) && event.flags.intersection([.maskControl, .maskCommand]).isEmpty
            guard ours || again else { return false }
            // Always swallowed: on a screen we cannot adjust, macOS would change the Mac's screen instead.
            if ours { _ = press(key, again: again, flags: event.flags) }
            held.insert(code)
            return true
        }
        if type == .keyUp {
            guard code == kF, holdingF else { return false }
            holdingF = false
            return true
        }
        let again = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if code == kF && holdingF {
            if again { return true }
            holdingF = false        // a new press: the release of the last one was missed
        }
        guard let s = Keys.shortcut(code: code, flags: event.flags) else { return false }
        let on = choices
        switch s {
        case .monitor(let power):
            guard on.monitorPower else { return false }
            if !again { dc_monitor_power(power) }
            return true
        case .macScreen:
            guard on.macScreen else { return false }
            if !again { DispatchQueue.main.async { self.onMacScreen() } }
            return true
        case .fullScreen:
            guard on.fullScreen, !again else { return false }       // the press of this repeat was passed on
            holdingF = true
            DispatchQueue.main.async { self.onFullScreen() }
            return true
        case .move(let direction):
            // Passed along as well: Magnet uses the same keys for windows that are not full screen.
            if on.moveWindow && !again { DispatchQueue.main.async { self.onMove(direction) } }
            return false
        }
    }

    private func media(_ event: CGEvent) -> Bool {
        guard let e = NSEvent(cgEvent: event), let press = Keys.media(subtype: Int(e.subtype.rawValue), data: e.data1) else { return false }
        guard press.down else { return swallowed.remove(press.key) != nil }
        guard choices.media else { return false }
        let ours = self.press(press.key, again: press.again, flags: event.flags)
        if ours { swallowed.insert(press.key) }
        return ours
    }

    /// F14 to F18, as sent by KeyRelabel, to the numbers the media keys use.
    static let relabeled: [Int64: Int] = [107: 3, 113: 2, 106: 7, 64: 1, 79: 0]

    private func press(_ key: Int, again: Bool, flags: CGEventFlags) -> Bool {
        let fine = flags.contains(.maskShift) && flags.contains(.maskAlternate)
        let unit: Float = fine ? 1 / 64 : 1 / 16
        switch key {
        case 0: return dc_volume_key(unit)
        case 1: return dc_volume_key(-unit)
        case 7: return again || dc_volume_key(0)
        case 2, 3:
            var d: CGDirectDisplayID = 0, n: UInt32 = 0
            // These key events carry no pointer position of their own, so ask for it.
            CGGetDisplaysWithPoint(CGEvent(source: nil)?.location ?? .zero, 1, &d, &n)
            return n > 0 && dc_brightness_key(d, key == 2 ? unit : -unit)
        default: return false
        }
    }

    static func media(subtype: Int, data: Int) -> (key: Int, down: Bool, again: Bool)? {
        guard subtype == 8 else { return nil }
        let state = (data >> 8) & 0xFF
        guard state == 0x0A || state == 0x0B else { return nil }
        return ((data >> 16) & 0xFFFF, state == 0x0A, data & 1 == 1)
    }
}
