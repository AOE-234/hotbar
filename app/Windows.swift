// Full-screen toggling and moving a full-screen window to the next screen.
import AppKit
import ApplicationServices
import os

let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Hotbar.log")
let logQueue = DispatchQueue(label: "log")
let logClock: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return f
}()

/// These two end the app when the disk is full, and Swift cannot catch that. build.zsh stops at any use of them.
extension FileHandle {
    @available(*, deprecated, message: "ends the app when the disk is full; use write(contentsOf:)")
    func write(_ data: Data) { try? write(contentsOf: data) }
    @available(*, deprecated, message: "can end the app; use seekToEnd()")
    func seekToEndOfFile() -> UInt64 { (try? seekToEnd()) ?? 0 }
}

func log(_ message: String) {
    let line = "\(logClock.string(from: Date())) [\(getpid())] \(message)\n"
    logQueue.async {
        if let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
            try? handle.close()
        } else {
            try? line.data(using: .utf8)!.write(to: logURL)
        }
    }
}

// MARK: - Accessibility helpers

let kFullScreen = "AXFullScreen" as CFString
let kFullScreenButton = "AXFullScreenButton" as CFString

func axCopy(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, attribute, &value) == .success ? value : nil
}

func axBool(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
    guard let value = axCopy(element, attribute), CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
    return CFBooleanGetValue((value as! CFBoolean))
}

func axFrame(_ window: AXUIElement) -> CGRect? {
    guard let p = axCopy(window, kAXPositionAttribute as CFString), let s = axCopy(window, kAXSizeAttribute as CFString),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return believable(CGRect(origin: point, size: size))
}
/// Another app chose these numbers. An endless or missing one would end this app when it is written out.
func believable(_ r: CGRect) -> CGRect? {
    [r.origin.x, r.origin.y, r.size.width, r.size.height].allSatisfy { abs($0) < 1_000_000 } ? r : nil
}

@discardableResult
func axSetFrame(_ window: AXUIElement, _ frame: CGRect) -> Bool {
    var origin = frame.origin, size = frame.size
    let p = AXValueCreate(.cgPoint, &origin)!, s = AXValueCreate(.cgSize, &size)!
    // Position, size, position again: a window that first grows past the old display edge gets clamped otherwise.
    let a = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    let b = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, s)
    let c = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, p)
    return a == .success && b == .success && c == .success
}

/// How a window's full screen is changed: true = the AXFullScreen attribute, false = the green button (a toggle),
/// nil = the window did not answer. Decided once per move, while the window is idle, so a query that times out
/// mid-transition can never turn an attribute move into a button press.
func axFullScreenViaAttribute(_ window: AXUIElement) -> Bool? {
    var settable: DarwinBoolean = false
    guard AXUIElementIsAttributeSettable(window, kFullScreen, &settable) == .success else { return nil }
    return settable.boolValue
}

/// Asks the window to enter or leave full screen. The attribute path only ever sets AXFullScreen (setting it is never
/// a toggle); the button path presses the green button.
func axSetFullScreen(_ window: AXUIElement, _ on: Bool, viaAttribute: Bool) -> Bool {
    if viaAttribute {
        return AXUIElementSetAttributeValue(window, kFullScreen, on ? kCFBooleanTrue : kCFBooleanFalse) == .success
    }
    if let button = axCopy(window, kFullScreenButton), CFGetTypeID(button) == AXUIElementGetTypeID() {
        return AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString) == .success
    }
    return false
}

/// Polls every 50 ms until `done` holds for `stableReads` reads in a row, or the timeout passes.
func waitUntil(timeout: TimeInterval, stableReads: Int = 1, _ done: () -> Bool) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var streak = 0
    while Date() < deadline {
        if done() {
            streak += 1
            if streak >= stableReads { return true }
        } else {
            streak = 0
        }
        usleep(50_000)
    }
    return false
}

// MARK: - Displays (AX coordinates: origin at the top-left of the primary display, y grows downward)

struct Display {
    let id: UInt32
    let name: String
    let frame: CGRect
    let visible: CGRect    // AX coordinates, without menu bar and Dock
}

func currentDisplays() -> [Display] {
    let screens = NSScreen.screens
    guard let primary = screens.first else { return [] }
    let height = primary.frame.maxY
    func toAX(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height) }
    // Left to right, then top to bottom: "next" walks across the desk.
    return screens.map { Display(id: $0.id, name: $0.localizedName, frame: toAX($0.frame), visible: toAX($0.visibleFrame)) }
        .sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
}

/// Where the target of a move is in a new list of screens. Nil when it is gone.
func stillThere(_ target: Display, in now: [Display]) -> Int? { now.firstIndex { $0.id == target.id } }

func displayIndex(containing rect: CGRect, in displays: [Display]) -> Int? {
    let center = CGPoint(x: rect.midX, y: rect.midY)
    if let i = displays.firstIndex(where: { $0.frame.contains(center) }) { return i }
    let areas = displays.map { $0.frame.intersection(rect) }.map { $0.isNull ? 0 : $0.width * $0.height }
    guard let best = areas.indices.max(by: { areas[$0] < areas[$1] }), areas[best] > 0 else { return nil }
    return best
}

/// The windowed frame on the target display with the same position and size relative to the visible area.
func mapped(_ frame: CGRect, from source: Display, to target: Display) -> CGRect {
    let s = source.visible, t = target.visible
    var width = frame.width / s.width * t.width, height = frame.height / s.height * t.height
    width = min(max(width, 200), t.width)
    height = min(max(height, 150), t.height)
    var x = t.minX + (frame.minX - s.minX) / s.width * t.width
    var y = t.minY + (frame.minY - s.minY) / s.height * t.height
    x = min(max(x, t.minX), t.maxX - width)
    y = min(max(y, t.minY), t.maxY - height)
    return CGRect(x: x, y: y, width: width, height: height)
}

// MARK: - Moving a full-screen window

enum Direction: String { case next, previous }

let kF: Int64 = 3                       // kVK_ANSI_F

/// Windows to try, best first: the focused window, then the main window.
func candidateWindows(_ app: AXUIElement) -> [AXUIElement] {
    var found: [AXUIElement] = []
    for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
        guard let value = axCopy(app, name as CFString), CFGetTypeID(value) == AXUIElementGetTypeID(), !found.contains(where: { CFEqual($0, value) }) else { continue }
        found.append(value as! AXUIElement)
    }
    return found
}

/// Same effect as the standard Ctrl+Cmd+F menu shortcut, for apps that expose no usable window attribute.
func postControlCommandF() {
    let source = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kF), keyDown: down) else { continue }
        event.flags = [.maskControl, .maskCommand]
        event.post(tap: .cgSessionEventTap)
    }
}

/// What to do after asking for a change. A request that timed out may still happen, so asking another way could undo it.
enum AfterAsking { case done, stop, tryNext }
func afterAsking(_ r: AXError) -> AfterAsking { r == .success ? .done : r == .cannotComplete ? .stop : .tryNext }

/// An app whose windows may be asked. Never this one: asking our own window from the mover's thread would crash it.
struct OtherApp {
    let pid: pid_t, name: String, element: AXUIElement
    init?(_ app: NSRunningApplication?) {
        guard let app, app.processIdentifier != getpid() else { return nil }
        pid = app.processIdentifier
        name = app.localizedName ?? app.bundleIdentifier ?? "pid \(pid)"
        element = AXUIElementCreateApplication(pid)
    }
    static var inFront: OtherApp? { OtherApp(NSWorkspace.shared.frontmostApplication) }
}

func toggleFullScreen() {
    guard let front = OtherApp.inFront else { return }
    let name = front.name, app = front.element
    AXUIElementSetMessagingTimeout(app, 1.0)

    for window in candidateWindows(app) {
        AXUIElementSetMessagingTimeout(window, 1.0)     // a limit counts only for the element it is set on
        // Preferred: flip the window's own AXFullScreen attribute, which works regardless of the app's menus.
        if let current = axCopy(window, kFullScreen) as? Bool, axFullScreenViaAttribute(window) == true {
            let target = !current
            switch afterAsking(AXUIElementSetAttributeValue(window, kFullScreen, (target ? kCFBooleanTrue : kCFBooleanFalse))) {
            case .done: log("\(name): \(target ? "entered" : "left") full screen (AXFullScreen)"); return
            case .stop: log("\(name): slow to answer; full screen was asked for once and not again"); return
            case .tryNext: break
            }
        }
        if let button = axCopy(window, kFullScreenButton), CFGetTypeID(button) == AXUIElementGetTypeID() {
            AXUIElementSetMessagingTimeout(button as! AXUIElement, 1.0)
            switch afterAsking(AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)) {
            case .done: log("\(name): toggled full screen (green button)"); return
            case .stop: log("\(name): slow to answer; the green button was pressed once and not again"); return
            case .tryNext: break
            }
        }
    }
    log("\(name): no full-screen control on its window, sent Control-Command-F")
    if OtherApp.inFront?.pid == front.pid { postControlCommandF() }
}

final class Mover {
    private let queue = DispatchQueue(label: "mover", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
func toggle() {
    lock.lock()
    if busy { lock.unlock(); log("Fn-F: the last window change is still running; ignored"); return }
    busy = true
    lock.unlock()
    queue.async {
        toggleFullScreen()
        self.lock.lock()
        self.busy = false
        self.lock.unlock()
    }
}
    private let hold = ShortcutHold()
    /// Where the key listener runs. Set by the app.
    var keyLoop: () -> CFRunLoop? = { nil }

    /// Called from the main thread; the Accessibility work runs on a background queue so it never blocks the tap.
    func request(_ direction: Direction) {
        lock.lock()
        if busy { lock.unlock(); log("shortcut \(direction.rawValue): a move is in progress; not started again"); return }
        busy = true
        lock.unlock()
        let front = OtherApp.inFront
        let displays = currentDisplays()
        queue.async {
            if let front { self.move(front, direction: direction, displays: displays) }
            self.lock.lock(); self.busy = false; self.lock.unlock()
            DispatchQueue.main.async { self.hold.end() }
        }
    }

    private func move(_ front: OtherApp, direction: Direction, displays: [Display]) {
        var displays = displays
        let app = front.name, application = front.element
        AXUIElementSetMessagingTimeout(application, 2.0)
        guard let focused = axCopy(application, kAXFocusedWindowAttribute as CFString),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            log("shortcut \(direction.rawValue): \(app) has no focused window (or Accessibility is not granted)")
            return
        }
        let window = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 2.0)
        guard axBool(window, kFullScreen) == true else {
            log("shortcut \(direction.rawValue): \(app) window is not in full screen; left to Magnet")
            return
        }
        guard let fullFrame = axFrame(window), let from = displayIndex(containing: fullFrame, in: displays) else {
            return
        }
        if abs(fullFrame.width - displays[from].frame.width) > 2 {
            log("shortcut \(direction.rawValue): \(app) window is a Split View tile; skipped")
            return
        }
        var to: Int
        if displays.count > 1 {
            to = direction == .next ? (from + 1) % displays.count : (from - 1 + displays.count) % displays.count
        } else {
            log("shortcut \(direction.rawValue): \(app) is full screen but there is only one display")
            return
        }
        guard let viaAttribute = axFullScreenViaAttribute(window) else {
            log("shortcut \(direction.rawValue): \(app) window did not answer; nothing moved")
            return
        }
        DispatchQueue.main.async { self.hold.begin(on: self.keyLoop()) }
        let started = Date()
        log("move \(direction.rawValue): \(app) full screen on '\(displays[from].name)' -> '\(displays[to].name)'")
        let onDisplay = { axFrame(window).flatMap { displayIndex(containing: $0, in: displays) } }

        // Leave full screen. AXFullScreen reads false and the frame stops changing about 0.3 s after the request, but
        //    the exit animation runs on for a while: a full-screen request made during it is dropped, and when it ends
        //    macOS can put the window back where it was. So also wait until the frame has held still for 0.25 s and at
        //    least 0.65 s have passed since the request.
        let asked = axSetFullScreen(window, false, viaAttribute: viaAttribute)   // a refused or timed-out request may still reach the app: wait anyway
        var last = CGRect.null
        let stableFrame = { () -> Bool in
            let frame = axFrame(window) ?? .null
            defer { last = frame }
            return frame == last && !frame.isNull
        }
        let exited = waitUntil(timeout: 4, stableReads: 3) { axBool(window, kFullScreen) == false && stableFrame() }
        guard exited else {
            if axBool(window, kFullScreen) == false { _ = axSetFullScreen(window, true, viaAttribute: viaAttribute) }
            return fail(app, asked ? "full screen did not end within 4 s" : "could not leave full screen")
        }
        let exitedAt = Date()
        last = .null
        if !waitUntil(timeout: 2, stableReads: 5, stableFrame) {
            log("move \(direction.rawValue): \(app) window frame still changing 2 s after leaving full screen; moving it anyway")
        }
        let settled = started.addingTimeInterval(0.65).timeIntervalSinceNow
        if settled > 0 { usleep(useconds_t(settled * 1_000_000)) }
        guard let windowed = axFrame(window) else {
            _ = axSetFullScreen(window, true, viaAttribute: viaAttribute)
            return fail(app, "window frame unknown after leaving full screen")
        }

        // A screen may have gone or moved since the key was pressed.
        let now = DispatchQueue.main.sync { currentDisplays() }
        guard let there = stillThere(displays[to], in: now) else {
            _ = axSetFullScreen(window, true, viaAttribute: viaAttribute)
            return fail(app, "'\(displays[to].name)' is gone")
        }
        (displays, to) = (now, there)
        let sourceIndex = displayIndex(containing: windowed, in: displays) ?? to
        let target = mapped(windowed, from: displays[sourceIndex], to: displays[to])
        let place = { () -> Bool in
            axSetFrame(window, target)
            return waitUntil(timeout: 1.5, stableReads: 2) { onDisplay() == to }
        }
        var arrived = place()
        if !arrived {
            log("move \(direction.rawValue): \(app) window did not reach '\(displays[to].name)'; moving it again")
            arrived = place()
        }
        if !arrived { log("move \(direction.rawValue): \(app) window did not reach '\(displays[to].name)'; entering full screen where it is") }
        usleep(150_000)

        // Enter full screen again (on the display the window is now on). macOS drops a request made while it is still
        //    finishing a transition, so check, wait and ask again: up to four tries when AXFullScreen can be set (setting
        //    it to true is never a toggle), two when only the green button can be pressed (a press toggles, so it is
        //    repeated only after a long wait with the window still windowed and holding still). Before a new try, move
        //    the window back to the target display if something took it away.
        let viaButton = !viaAttribute
        // 9.9 s in all; the last wait is long for slow transitions.
        let pauses: [useconds_t] = viaButton ? [0, 500_000] : [0, 100_000, 200_000, 300_000]
        let waits: [TimeInterval] = viaButton ? [4, 4] : [0.6, 0.8, 1.2, 6.7]
        let frameText = { axFrame(window).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "?" }
        var entered = false, tries = 0
        let entryStarted = Date()
        for (attempt, pause) in pauses.enumerated() {
            let wait = waits[attempt]
            if pause > 0 {
                usleep(pause)
                // Do not reposition a window whose previous request has now taken effect.
                if axBool(window, kFullScreen) == true { entered = true; break }
                if arrived, let now = onDisplay(), now != to {
                    log("move \(direction.rawValue): \(app) window went to '\(displays[now].name)'; moving it back")
                    _ = place()
                }
                if viaButton {
                    // A second press is only safe on a windowed window that has stopped moving.
                    last = .null
                    guard waitUntil(timeout: 1.5, stableReads: 10, stableFrame) else {
                        log("move \(direction.rawValue): \(app) window still moving; not pressing the green button again")
                        break
                    }
                    if let frame = axFrame(window), let i = displayIndex(containing: frame, in: displays),
                       abs(frame.width - displays[i].frame.width) <= 2, abs(frame.height - displays[i].frame.height) <= 2 {
                        log("move \(direction.rawValue): \(app) window already fills '\(displays[i].name)'; not pressing again")
                        break
                    }
                }
                // Read the state right before asking again: an earlier request may have taken effect late.
                if axBool(window, kFullScreen) == true { entered = true; break }
            }
            tries += 1
            if !axSetFullScreen(window, true, viaAttribute: viaAttribute) {
                log("move \(direction.rawValue): \(app) try \(tries): full-screen request refused")
            }
            entered = waitUntil(timeout: wait, stableReads: 2) { axBool(window, kFullScreen) == true }
            if entered { break }
            log("move \(direction.rawValue): \(app) try \(tries)\(viaButton ? " (green button)" : ""): not full screen after \(String(format: "%.1f", wait)) s, window at \(frameText()) on '\(onDisplay().map { displays[$0].name } ?? "?")'")
        }
        let enteredAt = Date()
        if entered {
            // Let the window grow to fill its display before reporting where it landed.
            // The next key press needs this too: a window still growing looks like Split View.
            // Width only: below a camera notch the window is shorter than its screen.
            last = .null
            _ = waitUntil(timeout: 1.5, stableReads: 3) {
                guard let frame = axFrame(window), let i = displayIndex(containing: frame, in: displays) else { return false }
                return abs(frame.width - displays[i].frame.width) <= 2 && stableFrame()
            }
        }
        let end = Date()
        let landed = onDisplay()
        let ms = { (a: Date, b: Date) in Int(b.timeIntervalSince(a) * 1000) }
        let summary = "exit \(ms(started, exitedAt)) ms, total \(ms(started, end)) ms, full screen \(entered ? "yes" : "NO") after \(tries) \(tries == 1 ? "try" : "tries"), on '\(landed.map { displays[$0].name } ?? "?")'"
        log("move \(direction.rawValue): \(app) done: \(summary); entry \(ms(entryStarted, enteredAt)) ms, final settle \(ms(enteredAt, end)) ms, method \(viaButton ? "button" : "attribute")")
    }

    private func fail(_ app: String, _ why: String) {
        log("move failed: \(app): \(why)")
    }
}

/// Exists only while a window is being moved: keeps Control-Option-Command-Left/Right from Magnet, which would otherwise
/// move the briefly windowed window itself. Every other key passes through unchanged. Needs Accessibility; when the tap
/// cannot be created, the move goes ahead without it. It answers on the key listener's thread, so typing never waits
/// for the menu or the bar.
final class ShortcutHold {
    private let port = OSAllocatedUnfairLock<CFMachPort?>(uncheckedState: nil)
    private var tap: CFMachPort? {          // the key thread reads it too
        get { port.withLockUnchecked { $0 } }
        set { port.withLockUnchecked { $0 = newValue } }
    }

    func begin(on loop: CFRunLoop?) {
        guard tap == nil, let loop else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                           eventsOfInterest: mask, callback: { _, type, event, info in
            let this = Unmanaged<ShortcutHold>.fromOpaque(info!).takeUnretainedValue()
            return this.holds(type, event) ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else {
            log("shortcut hold unavailable (Accessibility?); Magnet may also act on presses during this move")
            return
        }
        tap = port
        CFRunLoopAddSource(loop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
    }

    func end() {
        guard let old = tap else { return }
        tap = nil       // first, or the key thread could turn it back on
        CGEvent.tapEnable(tap: old, enable: false)
        CFMachPortInvalidate(old)
    }

    private func holds(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type == .keyDown else { return false }
        guard case .move(let direction) = Keys.shortcut(code: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags) else { return false }
        if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            log("shortcut \(direction.rawValue): held back from Magnet, a move is in progress")
        }
        return true
    }
}
