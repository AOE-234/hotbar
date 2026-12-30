// Hotbar: the menu, the on-screen bar and the keys. The work itself is in the Rust engine.
import AppKit
import SwiftUI

let old = "pro.betterdisplay.BetterDisplay"

func screenName(_ id: UInt32) -> String {
    if CGDisplayIsBuiltin(id) != 0 { return "Mac screen" }
    return NSScreen.screens.first { $0.id == id }?.localizedName ?? "Monitor"
}
/// Both are estimates: the Mac's is macOS's share of light times its limit (`Screens::nits` in `lib.rs`), a monitor's comes from `rules.rs`.
func nitsText(_ nits: Float) -> String { "\(Int(nits.rounded())) nits" }
extension NSScreen { var id: UInt32 { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 } }

final class App: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static let shared = App()
    let model = Model(), keys = Keys(), bezel = BezelWindow(), popover = NSPopover()
    var item: NSStatusItem!
    var retry: Timer?
    let mover = Mover(), awake = StayAwakeDell(), keeper = ScreenKeeper(), sound = SoundRouter(), color = ColorKeeper(), games = GameModeWatcher()
    let relabel = KeyRelabel()
    let handover = DispatchQueue(label: "handover")
    var ready = Set<OldHelper>()
    var settingsWindow: NSWindow?
    var screenLook: Timer?
    var boosterGone = false         // what macOS last said
    var apps: NSKeyValueObservation?

    func applicationDidFinishLaunching(_ note: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "switch.2", accessibilityDescription: "Hotbar")
        item.button?.target = self
        item.button?.action = #selector(toggle)
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: Panel(model: model))
        model.act = { [weak self] in self?.act($0) }
        Ending.listen()
        dc_start(supportFolder) { kind, display, value, nits in
            DispatchQueue.main.async { App.shared.heard(kind, display, value, nits) }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in dc_displays_changed() }
        let w = NSWorkspace.shared.notificationCenter
        w.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in dc_displays_changed(); dc_woke(); if let r = self?.relabel, r.brightnessOn || r.volumeOn { r.apply() } }
        // macOS sends no launch or quit message for an app like BetterDisplay, but this list does change.
        apps = NSWorkspace.shared.observe(\.runningApplications) { [weak self] _, _ in DispatchQueue.main.async { self?.otherChanged() } }
        mover.keyLoop = { [weak self] in self?.keys.loop }
        keys.onFullScreen = { [weak self] in self?.mover.toggle() }
        keys.onMove = { [weak self] in self?.mover.request($0) }
        keys.onMacScreen = { [weak self] in self?.flipMacScreen() }
        model.opensAtLogin = Login.isOn
        // A copy that crashed may have left the keyboards changed. Not while BetterDisplay is open: its entries could look like ours.
        if isInstalled && !betterDisplayOpen() { relabel.apply() }
        keeper.hold(Pref.on(Pref.screenOn))
        settle()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in if self?.keys.lostPermission() == true { self?.settle() } }.tolerance = 2
        takeOver([.stayAwake, .sound, .color, .games])
    }

    /// Stops the old separate helpers, then starts the built-in versions. Never both at once.
    func takeOver(_ helpers: [OldHelper]) {
        guard isInstalled else { return }
        let waiting = helpers.filter { !ready.contains($0) }
        guard !waiting.isEmpty else { return }
        handover.async {
            for h in waiting {
                let gone = h.retire()
                DispatchQueue.main.async { if gone { self.ready.insert(h); self.applyFeatures() } }
            }
        }
    }

    func applyFeatures() {
        awake.onlyPluggedIn = Pref.on(Pref.onlyPluggedIn)
        if ready.contains(.stayAwake) && Pref.on(Pref.stayAwake) { awake.start() } else { awake.stop() }
        if ready.contains(.sound) && Pref.on(Pref.monitorSound) { sound.start() } else { sound.stop() }
        if ready.contains(.color) && Pref.on(Pref.bestColor) { color.start() } else { color.stop() }
        let mouse = Pref.on(Pref.gameMouse), wifi = Pref.on(Pref.gameWifi)
        if games.mouseOn != mouse || games.wifiOn != wifi { games.stop(); games.mouseOn = mouse; games.wifiOn = wifi }
        if ready.contains(.games) && (mouse || wifi) { games.start() } else { games.stop() }
        applyKeys()
        KeyboardLight.dark(model.macOff && Pref.on(Pref.darkKeyboard))
    }

    func applyKeys() {
        let windows = ready.contains(.windows)
        // Volume keys are only taken over while the monitor needs it; otherwise macOS handles them as usual.
        let media = isInstalled && !model.waiting && !model.needsKeys && Pref.on(Pref.mediaKeys)
        if !model.waiting { relabel.set(brightness: media, volume: media && model.volumeReady) }
        keys.choices = KeyChoices(media: !model.waiting && Pref.on(Pref.mediaKeys), brightnessRelabeled: relabel.brightnessOn, volumeRelabeled: relabel.volumeOn, monitorPower: Pref.on(Pref.monitorPowerKey), macScreen: Pref.on(Pref.macScreenKey),
                                  fullScreen: windows && Pref.on(Pref.fullScreenKey), moveWindow: windows && Pref.on(Pref.moveKeys))
    }

    func flipMacScreen() {
        let asked = model.flipMacScreen()
        if let asked { dc_set_only_external(asked) }        // first of all, whether or not there is a screen for the bar
        guard let screen = NSScreen.screens.first(where: { CGDisplayIsBuiltin($0.id) == 0 }) ?? NSScreen.main else { return }
        guard let off = asked else {
            bezel.show(Bezel(symbol: "display.trianglebadge.exclamationmark", title: "Connect a monitor first", value: nil, detail: ""), on: screen)
            return
        }
        bezel.show(Bezel(symbol: off ? "laptopcomputer.slash" : "laptopcomputer", title: off ? "Mac screen off" : "Mac screen on", value: nil, detail: ""), on: screen)
    }

    func readBooster() {
        showBooster()
        Booster.askGone { [weak self] gone in
            guard let self, gone != boosterGone else { return }
            boosterGone = gone
            showBooster()
        }
    }
    private func showBooster() {
        model.boosterOn = Booster.isOn; model.boosterFull = Booster.alwaysFull
        model.boosterNeed = Booster.need(gone: boosterGone); model.boosterStatus = Booster.status(model.boosterNeed)
    }
    /// Shows the switch at once, then what the booster made of it.
    func boosterSoon() {
        readBooster()
        for delay in [1.0, 3.0] { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.readBooster() } }
    }

    func showSettings() {
        readBooster()
        popover.performClose(nil)
        if settingsWindow == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            w.title = "Hotbar Settings"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.center()
            settingsWindow = w
        }
        NSApp.activate()
        settingsWindow?.makeKeyAndOrderFront(nil)
        watchScreen()
    }

    /// What keeps the screen on, whoever started it. Looked at only while the menu or Settings can be seen.
    func lookAtScreen() {
        let now = ScreenKept.now(own: keeper.holds, dell: awake.keepsScreenOn)
        if model.screen != now { model.screen = now }
    }
    func watchScreen() {
        lookAtScreen()
        guard screenLook == nil else { return }
        screenLook = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
            guard let self, popover.isShown || settingsWindow?.isVisible == true else { t.invalidate(); self?.screenLook = nil; return }
            if popover.isShown || settingsWindow?.occlusionState.contains(.visible) == true { lookAtScreen() }
        }
        screenLook?.tolerance = 0.5
    }
    func keepScreenOn(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Pref.screenOn)
        keeper.hold(on)
        guard !on else { return lookAtScreen() }
        // Off means off: also what the Dell rule, a command or macOS's own setting holds.
        if awake.keepsScreenOn { UserDefaults.standard.set(false, forKey: Pref.stayAwake); applyFeatures() }
        let now = ScreenKept.now(own: keeper.holds, dell: awake.keepsScreenOn)
        ScreenKeeper.end(now.commands)
        model.screen = now.after()
        if now.never { ScreenKeeper.letScreenSleep { [weak self] in self?.lookAtScreen() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.lookAtScreen() }      // whether they really went
    }

    func betterDisplayOpen() -> Bool { NSRunningApplication.runningApplications(withBundleIdentifier: old).contains { !$0.isTerminated } }
    func otherChanged() {
        let open = betterDisplayOpen()
        guard open != model.waiting else { return }
        if open { settle() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.settle() } }
    }

    /// Has a missing permission been given?
    static func given(needsKeys: Bool, keys: Bool, needsSound: Bool, sound: Bool) -> Bool { needsKeys && keys || needsSound && sound }

    /// Two apps must never handle the same keys or sound, so wait while BetterDisplay is open.
    func settle() {
        let busy = betterDisplayOpen()
        // Give the keys back at once, before it makes its own change. Later could remove its entries.
        if busy { relabel.set(brightness: false, volume: false) }
        model.waiting = busy
        model.needsKeys = !keys.start()
        applyKeys()
        // An older window helper keeps its shortcuts until this app is allowed to listen for them.
        if !model.needsKeys { takeOver([.windows]) }
        model.needsSound = !busy && !dc_sound_allowed()
        dc_take_over(!busy)
        retry?.invalidate(); retry = nil
        guard model.needsKeys || model.needsSound else { return }
        retry = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            guard let self, App.given(needsKeys: self.model.needsKeys, keys: AXIsProcessTrusted(), needsSound: self.model.needsSound, sound: dc_sound_allowed()) else { return }
            self.settle()
        }
    }

    func act(_ a: Model.Action) {
        switch a {
        case .onlyExternal(let on): model.onlyExternal = on; dc_set_only_external(on)
        case .screenOn(let on): keepScreenOn(on)
        case .brightness(let id, let v):
            if let i = model.rows.firstIndex(where: { $0.id == id }) { model.rows[i].level = v }
            dc_set_brightness(id, v)
        case .volume(let v): model.volume = v; model.muted = false; dc_set_volume(v)
        case .quietest(let v): model.quietest = v; dc_set_quietest(v)
        case .loudest(let v): model.loudest = v; dc_set_loudest(v)
        case .mute: dc_toggle_mute()
        case .power(let on): dc_monitor_power(on)
        case .allowKeys:
            // macOS shows its own message only sometimes, so always open the page with the switch.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            popover.performClose(nil)
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        case .allowSound: askForSound()
        case .settings: showSettings()
        case .settingsChanged: applyFeatures()
        case .openAtLogin(let on): Login.set(on); model.opensAtLogin = Login.isOn
        case .boosterOn(let on): Booster.setOn(on); boosterSoon()
        case .boosterFull(let on): Booster.setAlwaysFull(on); boosterSoon()
        case .boosterInstall:
            model.boosterBusy = true
            model.boosterProblem = ""
            Booster.install { [weak self] problem in
                self?.model.boosterBusy = false
                self?.model.boosterProblem = problem ?? ""
                self?.boosterSoon()
            }
        case .editGames:
            if !FileManager.default.fileExists(atPath: customGamesPath) { FileManager.default.createFile(atPath: customGamesPath, contents: Data("# One per line (app name, bundle ID, or process name): +Name counts as a game, -Name never does\n".utf8)) }
            NSWorkspace.shared.open([URL(fileURLWithPath: customGamesPath)], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
        case .showLog: NSWorkspace.shared.open(logURL)
        case .quit: NSApp.terminate(nil)
        }
    }

    private func askForSound() {
        typealias Ask = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
        guard let h = dlopen("/System/Library/PrivateFrameworks/TCC.framework/TCC", RTLD_NOW), let s = dlsym(h, "TCCAccessRequest") else { return }
        unsafeBitCast(s, to: Ask.self)("kTCCServiceAudioCapture" as CFString, nil) { ok in
            DispatchQueue.main.async {
                if !ok { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
                App.shared.settle()
            }
        }
    }

    func heard(_ kind: UInt32, _ display: UInt32, _ value: Float, _ nits: Float) {
        let mouse = NSEvent.mouseLocation
        let here = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        switch kind {
        case DC_BRIGHTNESS:
            if let s = NSScreen.screens.first(where: { $0.id == display }) ?? here { bezel.show(Bezel(symbol: value < 0.25 ? "sun.min.fill" : "sun.max.fill", title: screenName(display), value: value, detail: nitsText(nits)), on: s) }
        case DC_VOLUME:
            if let s = here { bezel.show(Bezel(symbol: value == 0 ? "speaker.slash.fill" : value < 0.34 ? "speaker.wave.1.fill" : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill", title: "Monitor volume", value: value, detail: value == 0 ? "Muted" : "\(Int((value * 100).rounded()))%"), on: s) }
        default: reload()
        }
    }

    func reload() {
        var s = dc_state()
        model.rows = withUnsafeBytes(of: &s.displays) { raw in
            raw.bindMemory(to: DCDisplay.self).prefix(Int(s.count)).filter(\.adjustable).map { Row(id: $0.id, name: screenName($0.id), builtin: $0.builtin, level: $0.brightness, nits: $0.nits) }
        }
        if model.macOff != s.mac_screen_off { log("Mac screen \(s.mac_screen_off ? "off" : "on") (monitor connected: \(s.has_external))") }
        model.onlyExternal = s.only_external; model.hasExternal = s.has_external; model.macOff = s.mac_screen_off; model.monitorOff = s.monitor_off
        KeyboardLight.dark(s.mac_screen_off && Pref.on(Pref.darkKeyboard))
        let volumeWas = model.volumeReady
        model.volumeReady = s.volume_ready; model.muted = s.muted; model.volume = s.volume
        model.quietest = s.quietest; model.loudest = s.loudest; model.loudestReady = s.loudest_ready
        if volumeWas != model.volumeReady { applyKeys() }
        model.note = withUnsafeBytes(of: &s.note) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    @objc func toggle() {
        guard let b = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        dc_displays_changed()
        watchScreen()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func applicationWillTerminate(_ note: Notification) {
        relabel.set(brightness: false, volume: false)
        keys.choices = KeyChoices()
        games.stop(); awake.stop(); keeper.hold(false); sound.stop(); color.stop()
        dc_stop()
        KeyboardLight.dark(false)
    }
}

func savePicture(_ path: String, settings: Bool) {
    let m = Model()
    m.rows = [Row(id: 4, name: "DELL S2725QS", builtin: false, level: 0.94, nits: 264)]
    m.onlyExternal = true; m.hasExternal = true; m.macOff = true; m.volumeReady = true; m.volume = 0.5; m.quietest = 0.59; m.loudest = 15; m.loudestReady = true; m.screen = settings ? ScreenKept(own: true) : ScreenKept(apps: ["Google Chrome"])
    let view = VStack(spacing: 26) {
        BezelFace(bezel: Bezel(symbol: "sun.max.fill", title: "DELL S2725QS", value: 0.94, detail: "264 nits")).background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
        Panel(model: m).background(RoundedRectangle(cornerRadius: 14).fill(Color(nsColor: .windowBackgroundColor)))
    }.padding(36).background(LinearGradient(colors: [Color(red: 0.24, green: 0.36, blue: 0.5), Color(red: 0.12, green: 0.17, blue: 0.28)], startPoint: .top, endPoint: .bottom))
    m.opensAtLogin = true
    m.boosterStatus = "Uploads capped"
    let host: NSView = settings ? NSHostingView(rootView: SettingsView(model: m, height: 1490).background(Color(nsColor: .windowBackgroundColor))) : NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: .darkAqua)
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let w = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.appearance = host.appearance
    w.contentView = host
    RunLoop.main.run(until: Date().addingTimeInterval(1.2))
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(host.bounds.width * 2), pixelsHigh: Int(host.bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    rep.size = host.bounds.size
    host.cacheDisplay(in: host.bounds, to: rep)
    do { try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path)) } catch { print(error); exit(1) }
}

let args = CommandLine.arguments
Pref.register()
if args.count == 4, args[1] == "--guard", let p = Int32(args[2]), let d = UInt32(args[3]) { dc_guard(p, d); KeyboardLight.dark(false); exit(0) }
if args.contains("--status") { dc_print_status(); print("keys allowed=\(AXIsProcessTrusted())"); exit(0) }
if args.contains("--best-color") { exit(dc_best_color(false)) }
if args.contains("--color-status") { exit(dc_best_color(true)) }
if args.contains("--check-keys") {
    // Builds real key events and checks they are read correctly. Sends nothing to the system.
    for (key, down) in [(0, true), (1, true), (2, true), (3, false), (7, true)] {
        let data = key << 16 | (down ? 0x0A : 0x0B) << 8
        let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data, data2: -1)!
        let back = NSEvent(cgEvent: e.cgEvent!)!
        let r = Keys.media(subtype: Int(back.subtype.rawValue), data: back.data1)
        guard e.cgEvent!.type.rawValue == 14, r?.key == key, r?.down == down else { print("FAIL key \(key)"); exit(1) }
    }
    let all: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
    let cases: [(Int64, CGEventFlags, Keys.Shortcut?)] = [
        (46, all, .macScreen), (46, [.maskCommand], nil), (46, all.union(.maskShift), nil), (125, all.union(.maskSecondaryFn), .monitor(on: false)), (126, all, .monitor(on: true)),
        (124, all, .move(.next)), (123, all, .move(.previous)), (3, .maskSecondaryFn, .fullScreen), (3, [], nil), (3, [.maskSecondaryFn, .maskCommand], nil), (3, all, nil), (0, all, nil)]
    for (code, flags, want) in cases where Keys.shortcut(code: code, flags: flags) != want { print("FAIL shortcut \(code)"); exit(1) }
    let mine = KeyRelabel.brightness, other: [String: UInt64] = ["HIDKeyboardModifierMappingSrc": 0x7_0000_0039, "HIDKeyboardModifierMappingDst": 0x7_0000_0029]
    let once = KeyRelabel.merged([other], with: mine)
    guard once.count == 5, KeyRelabel.merged(once, with: mine) == once, KeyRelabel.merged(once, with: []) == [other] else { print("FAIL relabel"); exit(1) }
    // A VPN can stop the cap while AirDrop still pauses: the status may only name what the booster itself reported.
    let paused = "\nx GAMING TURBO ON (a)", over = "\nx GAMING TURBO OFF", failed = "x SHAPER FAILED: y"
    for (said, want) in [("x SHAPER ON", "Uploads capped"), ("x SHAPER ON" + paused, "Uploads capped, AirDrop paused"), ("x SHAPER ON" + paused + over, "Uploads capped"),
                         (failed, "Uploads not capped"), (failed + paused, "Uploads not capped, AirDrop paused"), (failed + paused + over, "Uploads not capped"), (failed + "\nx SHAPER ON", "Uploads capped"),
                         ("x SHAPER OFF", "Not on home Wi-Fi"), ("x SHAPER ON\n" + failed, "Uploads not capped"), ("", "On"), (paused, "AirDrop paused"), (paused + over, "On")] where Booster.read(said) != want {
        print("FAIL booster status: \"\(Booster.read(said))\" instead of \"\(want)\" after \(said)"); exit(1)
    }
    guard Keys.permission(allowed: true, misses: 1) == (false, 0), Keys.permission(allowed: false, misses: 0) == (false, 1), Keys.permission(allowed: false, misses: 1).drop else { print("FAIL permission"); exit(1) }
    let k = Keys()
    k.choices = KeyChoices(fullScreen: true)
    func f(_ down: Bool, fn: Bool, again: Bool = false) -> Bool {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kF), keyDown: down)!
        e.flags = fn ? .maskSecondaryFn : []
        e.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
        return k.typed(down ? .keyDown : .keyUp, e)
    }
    guard f(true, fn: true), f(true, fn: true, again: true), f(false, fn: true) else { print("FAIL Fn-F"); exit(1) }
    // Its release never arrives; the next plain F must reach the app in front.
    guard f(true, fn: true), !f(true, fn: false), !f(true, fn: false, again: true), !f(false, fn: false) else { print("FAIL plain F after a missed release"); exit(1) }
    let notOff = "The Mac screen did not turn off.", quiet = "Monitor volume: needs permission."
    guard Panel.shown(notOff, needsSound: true) == notOff, Panel.shown(quiet, needsSound: true) == "", Panel.shown(quiet, needsSound: false) == quiet else { print("FAIL notes"); exit(1) }
    guard afterAsking(.success) == .done, afterAsking(.cannotComplete) == .stop, afterAsking(.attributeUnsupported) == .tryNext else { print("FAIL after asking for full screen"); exit(1) }
    for before in ["x SHAPER ON\nx GAMING TURBO ON (a)", "x SHAPER ON"] {
        guard Booster.read(before + "\nx GamingNetGuard started") == "Not on home Wi-Fi" else { print("FAIL booster after a sudden restart"); exit(1) }
    }
    guard !App.given(needsKeys: true, keys: false, needsSound: true, sound: false), !App.given(needsKeys: false, keys: true, needsSound: true, sound: false), !App.given(needsKeys: true, keys: false, needsSound: false, sound: true),
          App.given(needsKeys: true, keys: true, needsSound: true, sound: false), App.given(needsKeys: false, keys: true, needsSound: true, sound: true) else { print("FAIL waiting for a permission"); exit(1) }
    guard ColorKeeper.badEnd(signal: true, code: 6, said: "x") != nil, ColorKeeper.badEnd(signal: false, code: 1, said: "") != nil, ColorKeeper.badEnd(signal: false, code: 1, said: "x") == nil, ColorKeeper.badEnd(signal: false, code: 0, said: "") == nil else { print("FAIL end of the color check"); exit(1) }
    guard believable(CGRect(x: -1309, y: 28, width: 1309, height: 800)) != nil, believable(CGRect(x: 0, y: 0, width: CGFloat.nan, height: 1)) == nil, believable(CGRect(x: 0, y: -CGFloat.infinity, width: 1, height: 1)) == nil else { print("FAIL impossible window sizes"); exit(1) }
    guard OtherApp(.current) == nil else { print("FAIL Fn-F would ask Hotbar's own window"); exit(1) }
    guard Booster.isWhole else { print("FAIL the booster in this app is not the one it was built with"); exit(1) }
    if let wrong = checkMadeUpInputs() { print("FAIL \(wrong)"); exit(1) }
    if let wrong = checkScreenKept() { print("FAIL screen on: \(wrong)"); exit(1) }
    if let wrong = checkSoundRouting() { print("FAIL sound: \(wrong)"); exit(1) }
    print("keys and sound routing ok"); exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let i = args.firstIndex(of: "--picture"), args.count > i + 1 { savePicture(args[i + 1], settings: false); exit(0) }
if let i = args.firstIndex(of: "--settings-picture"), args.count > i + 1 { savePicture(args[i + 1], settings: true); exit(0) }
// One copy at a time. The lock goes away by itself when the app ends, however it ends.
try? FileManager.default.createDirectory(atPath: supportFolder, withIntermediateDirectories: true)
let lock = open("\(supportFolder)/running.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
if lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) != 0 { exit(0) }
app.delegate = App.shared
app.run()
