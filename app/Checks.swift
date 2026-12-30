// Rules tried on many made-up inputs, as part of --check-keys. The same inputs every time, so a failure repeats.
// Each one stands for a bug that got through once.
import AppKit

struct Dice: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {        // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func one(in n: Int) -> Bool { Int.random(in: 0..<n, using: &self) == 0 }
}

/// Nil when every rule held, otherwise what went wrong.
func checkMadeUpInputs() -> String? {
    if let wrong = staysOpenForStrangers() ?? quickPressesOfM() ?? gamesListIsReadRight() ?? gamesAreRecognised() ?? ignoredAppsStayIgnored() ?? aNewListCountsAtOnce() ?? oneLookPerBurst() ?? typingStaysLight() ?? movesFollowTheScreens() ?? quickRestartsKeepTheBoost() { return wrong }
    if let wrong = nothingGetsInWhileAMouseIsAsked() { return wrong }
    for round in 0..<400 {
        var dice = Dice(state: UInt64(round))
        for check in [keysNeverStick, soundStaysWhereUserPutIt, boosterStartsFresh, sizesCanBeWritten, onlyMiceAreSteadied] {
            if let wrong = check(&dice) { return "\(wrong) (round \(round))" }
        }
    }
    return nil
}

/// A signal from an ordinary program must not close Hotbar; one from the installer or the system must. Real signals, sent to this check itself.
private func staysOpenForStrangers() -> String? {
    for (what, s, want) in [("one of the user's programs", DCSignal(number: SIGTERM, pid: 900, uid: 501), false), ("the installer", DCSignal(number: SIGINT, pid: 900, uid: 501), true),
                            ("launchd", DCSignal(number: SIGTERM, pid: 1, uid: 0), true), ("another program of the system", DCSignal(number: SIGTERM, pid: 900, uid: 0), true), ("somebody unknown", DCSignal(number: SIGTERM, pid: 0, uid: 501), true)] where dc_obeys(s) != want {
        return "asked to end by \(what): \(want ? "not obeyed" : "obeyed")"
    }
    let pipe = dc_signals()
    guard pipe >= 0 else { return "signals cannot be heard" }
    func send(_ s: Int32, times: Int = 1) { for _ in 0..<times { kill(getpid(), s) }; usleep(20_000) }
    send(SIGTERM); send(SIGHUP)
    let (heard, ends) = Ending.look(pipe)
    guard heard.map(\.number) == [SIGTERM], heard[0].pid == getpid(), heard[0].uid == getuid(), !ends else { return "macOS does not say who sent a signal: \(heard), ends: \(ends)" }
    // More than the pipe holds, all from a stranger; then the installer.
    send(SIGTERM, times: 20_000)
    if Ending.look(pipe).ends { return "a flood of requests that do not count ends Hotbar" }
    send(SIGTERM, times: 1_000)
    send(SIGINT)
    guard Ending.look(pipe).ends else { return "the installer is not heard behind a flood of other requests" }
    while case let more = Ending.look(pipe).asked, !more.isEmpty { if more.contains(where: { $0.number == SIGINT }) { return "the pipe was not full, so this check showed nothing" } }
    return nil
}

/// Control-Option-Command-M twice, faster than the engine answers. The second press repeated the first.
private func quickPressesOfM() -> String? {
    // Both screens on; dark; dark although "on" was asked for; the same without a monitor; the Mac alone.
    for (only, off, monitor, want) in [(false, false, true, [true, false]), (true, true, true, [false, false]), (false, true, true, [false, false]), (false, true, false, [false, false]), (false, false, false, [nil, nil])] {
        let m = Model()
        (m.onlyExternal, m.macOff, m.hasExternal) = (only, off, monitor)
        let got = [m.flipMacScreen(), m.flipMacScreen()]
        if got != want { return "M pressed twice asks for \(got), not \(want)" }
    }
    return nil
}

/// When an app got the press of a key, it must get the release too, or a game sees the key as held for ever.
/// Releases go missing and settings change at any moment, as in life. F after Fn-F.
private func keysNeverStick(_ dice: inout Dice) -> String? {
    let keys = Keys()
    let codes: [CGKeyCode] = [3, 0, 46, 123, 125] + Keys.relabeled.keys.sorted().map { CGKeyCode($0) }
    let mods: [CGEventFlags] = [[], .maskSecondaryFn, [.maskControl, .maskCommand], [.maskControl, .maskAlternate, .maskCommand], .maskShift]
    func send(_ code: CGKeyCode, _ down: Bool, _ flags: CGEventFlags = [], again: Bool = false) -> Bool {
        let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)!
        e.flags = flags
        e.setIntegerValueField(.keyboardEventAutorepeat, value: again ? 1 : 0)
        return !keys.typed(down ? .keyDown : .keyUp, e)
    }
    var got: [CGKeyCode: Bool] = [:]       // keys that are down, and whether the app in front was told, by the press or a repeat
    for _ in 0..<60 {
        if dice.one(in: 8) { keys.choices = KeyChoices(media: dice.one(in: 2), brightnessRelabeled: dice.one(in: 2), volumeRelabeled: dice.one(in: 2), monitorPower: dice.one(in: 2), macScreen: dice.one(in: 2), fullScreen: !dice.one(in: 3), moveWindow: dice.one(in: 2)) }
        let code = codes.randomElement(using: &dice)!, flags = mods.randomElement(using: &dice)!
        guard let told = got[code] else { got[code] = send(code, true, flags); continue }
        if dice.one(in: 3) { got[code] = send(code, true, flags, again: true) || told; continue }
        got[code] = nil
        if dice.one(in: 4) { continue }     // this release never arrives
        if told && !send(code, false) { return "key \(code) stays pressed" }
        if !told { _ = send(code, false) }
    }
    return nil
}

/// Sound goes to a monitor or TV only from the Mac's speakers, and only when one appears, at a start, or when the output in use goes away.
/// A pretend Mac tells its news in any order and reuses numbers. Every start of Hotbar moved the sound, whatever the user had picked.
/// A screen that came just before the user picked the speakers still took the sound.
private func soundStaysWhereUserPutIt(_ dice: inout Dice) -> String? {
    let speakers = SoundDevice(number: 80, uid: SoundRule.speakers, name: "speakers"), names = ["TV", "DELL S2725QS", "Headphones", "AirPods", "iPhone Microphone"], screens = names.prefix(2)
    var here = [speakers], out: SoundDevice? = speakers, rule = SoundRule()
    var left: SoundDevice?      // what the user just left for the speakers. If it goes at once, macOS may have left it, so that counts as going away
    var order: [SoundDevice] = [], moment = true, story: [String] = []       // what the rule should know: the screens by age, and whether one of the three moments has come
    func look(_ settled: Bool = false) -> SoundDevice? { rule.look(all: here, screens: here.filter { screens.contains($0.name) }, output: out?.number, settled: settled) }
    func plug(_ name: String) {
        let d = SoundDevice(number: (90..<97).filter { n in !here.contains { $0.number == n } }.randomElement(using: &dice)!, uid: name, name: name)
        here.append(d)
        if screens.contains(name) { order.append(d); moment = true }
    }
    func unplug(_ d: SoundDevice) {
        here.removeAll { $0 == d }; order.removeAll { $0 == d }
        guard out == d || left == d else { return }
        moment = true; left = nil
        guard out == d else { return }
        if dice.one(in: 2) { here.append(d); out = speakers; _ = look(); here.removeAll { $0 == d } } else { out = nil; _ = look() }
        out = dice.one(in: 6) ? nil : dice.one(in: 6) ? here.randomElement(using: &dice) : speakers
        if out?.name == names[4] { out = speakers }
    }
    for _ in 0..<40 {
        let name = names.randomElement(using: &dice)!, there = here.first { $0.name == name }
        var chosen = false
        switch Int.random(in: 0..<7, using: &dice) {
        case 0, 1:
            story.append("\(name) \(there == nil ? "comes" : "goes")")
            if let there { unplug(there) } else { plug(name); if name != names[4], dice.one(in: 2) { _ = look(); out = here.last } }
        case 2:
            guard let there else { continue }
            story.append("\(name) flickers")
            unplug(there); _ = look(); plug(name)
        case 3:
            story.append("Hotbar starts")
            rule = SoundRule(); moment = true
            order = here.filter { $0.name == names[0] } + here.filter { $0.name == names[1] }
        case 4: if out == nil { story.append("macOS finds the speakers"); out = speakers }
        default:
            let was = out
            out = dice.one(in: 2) || name == names[4] ? speakers : there ?? speakers
            story.append("The user picks \(out!.name)")
            if out == speakers, let was, was != speakers { chosen = true; left = was; moment = false }
        }
        if out != speakers { left = nil }
        if !chosen || !dice.one(in: 3) { _ = look() }           // the choice may be news only at the next look
        if dice.one(in: 3) { continue }                         // the next thing happens before macOS is done
        let to = look(true), want = moment && out == speakers ? order.last : nil
        if to != want { return "sound goes to \(to?.name ?? "nothing new") instead of \(want?.name ?? "nothing new") after: \(story.suffix(6).joined(separator: ", "))" }
        if let to, !dice.one(in: 5) { story.append("sound to \(to.name)"); out = to; rule.done(); _ = look(); moment = false }       // now and then macOS refuses
        if let out, out != speakers { moment = false }
        left = nil
    }
    return nil
}

/// Whatever the booster did before it was started again is over. Once it said "Full boost on" after a sudden restart.
private func boosterStartsFresh(_ dice: inout Dice) -> String? {
    let lines = ["SHAPER ON (200Mbit/s)", "SHAPER OFF (no cap)", "SHAPER FAILED: x", "GAMING TURBO ON (a)", "GAMING TURBO OFF", "AWDL came back up", "GamingNetGuard stopped cleanly", "GamingNetGuard started (x)"]
    let start = "GamingNetGuard started (x)"
    let before = (0..<Int.random(in: 0..<9, using: &dice)).map { _ in lines.randomElement(using: &dice)! }
    let after = [start] + (0..<Int.random(in: 0..<5, using: &dice)).map { _ in lines.randomElement(using: &dice)! }
    let all = Booster.read((before + after).joined(separator: "\n")), fresh = Booster.read(after.joined(separator: "\n"))
    return all == fresh ? nil : "booster: \"\(all)\" instead of \"\(fresh)\" after \(before + after)"
}

/// Another app may report any number as its window's place or size. An endless one ended Hotbar when it was written out.
private func sizesCanBeWritten(_ dice: inout Dice) -> String? {
    func number() -> CGFloat { [CGFloat(Double(bitPattern: dice.next())), .nan, .infinity, -.infinity, CGFloat(Int.random(in: -9000..<9000, using: &dice))].randomElement(using: &dice)! }
    for _ in 0..<20 {
        let r = CGRect(x: number(), y: number(), width: number(), height: number())
        if let ok = believable(r), [ok.origin.x, ok.origin.y, ok.size.width, ok.size.height].contains(where: { Int(exactly: $0.rounded()) == nil }) { return "window: \(r) was believed" }
    }
    return nil
}

/// The user's own games list, as they may write it.
private func gamesListIsReadRight() -> String? {
    let r = customRules("# a remark\n+Example Game\nplain.game\n- Spotify\n  -com.maker.App  \n#-not.this\n+\n-\n\n+ Spaced ")
    return r.include == ["example game", "plain.game", "spaced"] && r.exclude == ["spotify", "com.maker.app"] ? nil : "the games list is read as \(r)"
}

/// What counts as a game, by name and place. Nothing is opened. The list has one app to ignore.
private func gamesAreRecognised() -> String? {
    let shop = "/Users/example/Library/Application Support/Steam/steamapps/common/", wine = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine64-preloader"
    let list = "+local.example.game\n+Own Tool\n-com.maker.tool\n-Shown Name\n-toolbin\n-com.now.gg.bluestacks", minecraft = "java -cp x net.minecraft.client.main.Main"
    func app(_ id: String?, _ name: String, _ place: String, _ file: String, _ info: [String: Any] = [:], line: String? = nil) -> Program {
        Program(file: "\(place)/Contents/MacOS/\(file)", bundle: place, id: id, name: name, info: { info }, command: { line })
    }
    func process(_ file: String, line: String? = nil) -> Program { Program(file: file, command: { line }) }
    let sport: [String: Any] = ["LSApplicationCategoryType": "public.app-category.games"]
    let cases: [(Program, String?)] = [
        (app("local.example.game", "Example Game", "/Applications/Example Game.app", "example"), "Example Game"),
        (app("a.native", "Native Game", "/Applications/Native Game.app", "NativeGame", sport), "Native Game"),
        (app("a.mode", "Mode", "/Applications/Mode.app", "mode", ["GCSupportsGameMode": true]), "Mode"),
        (app("a.mode", "Mode", "/Applications/Mode.app", "mode", ["LSSupportsGameMode": false]), nil),
        (app("com.roblox.RobloxPlayer", "Roblox", "/Applications/Roblox.app", "RobloxPlayer"), "Roblox"),
        (app("other.id", "Ryujinx", "/Applications/Ryujinx.app", "Ryujinx"), "Ryujinx"),
        (app("com.apple.Chess", "Chess", "/System/Applications/Chess.app", "Chess", sport), nil),
        (app("com.valvesoftware.steam", "Steam", "/Applications/Steam.app", "steam_osx", sport), nil),
        (app("com.codeweavers.CrossOver", "CrossOver", "/Applications/CrossOver.app", "CrossOver"), nil),
        (app("x.y", "Notes", "/Applications/Notes.app", "Notes"), nil),
        (app("x.cs", "Counter-Strike 2", shop + "CS/CS.app", "csgo"), "Counter-Strike 2"),
        (app("x.cr", "Crash Bandicoot", shop + "Crash/Crash.app", "crash"), "Crash Bandicoot"),
        // The user's own word comes before every other rule.
        (app("com.maker.tool", "Tool", shop + "Tool/Tool.app", "t", sport), nil),
        (app("x.1", "Shown Name", "/Applications/A.app", "a", sport), nil),
        (app("x.2", "B", "/Applications/B.app", "toolbin", sport), nil),
        (app("com.now.gg.bluestacks", "BlueStacks", "/Applications/BlueStacks.app", "b"), nil),
        (app("com.apple.x", "Own Tool", "/Applications/O.app", "o"), "Own Tool"),
        (app("net.java", "java", "/L/jre.bundle", "java", line: minecraft), "Minecraft Java"),
        // Windows programs in CrossOver carry the shown name of the program, "Steam" too, and have no bundle.
        (Program(file: wine, name: "Steam"), "Steam"), (Program(file: "/usr/local/bin/java", name: "java", command: { minecraft }), "Minecraft Java"),
        (process(wine), "wine64-preloader"), (process("/Users/example/CrossOver/Bottles/G/wine"), "wine"),
        (process(shop + "CS/cs2"), "cs2"), (process(shop + "CS/game_thing"), "game_thing"),
        (process(shop + "CS/CrashReporter"), nil), (process(shop + "CS/steam helper"), nil), (process("/Applications/Steam.app/steam_osx"), nil),
        (process("/usr/bin/java", line: minecraft), "Minecraft Java"), (process("/usr/bin/java", line: "java -jar work.jar"), nil), (process("/usr/bin/java"), nil),
        (process("/x/toolbin"), nil), (process("/x/Own Tool"), "Own Tool"), (process("/usr/sbin/cron"), nil)]
    for (p, want) in cases where game(p, rules: customRules(list))?.label != want { return "\(p.file) \(p.name.map { "(\($0))" } ?? "") should count as \(want ?? "no game")" }
    return nil
}

/// What was no game under the old list may be one under the new. This program itself plays the game.
private func aNewListCountsAtOnce() -> String? {
    _ = scanNonBundleGameProcesses(rules: customRules(""), ignored: [])
    let me = (CommandLine.arguments[0] as NSString).lastPathComponent
    return scanNonBundleGameProcesses(rules: customRules(me), ignored: []) == nil ? "a game just added to the list is not seen" : nil
}

/// Every app that opened or closed was looked for games two or three times; 5.4 of 5.7 s of work in 7 minutes.
private func oneLookPerBurst() -> String? {
    let burst = Burst()
    var looks = 0
    for want in [1, 2] {
        for _ in 0..<20 { burst.once { looks += 1 } }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        if looks != want { return "\(looks) looks for games after \(want) bursts of news" }
    }
    return nil
}

/// Every key the user types waits for this. Counted in instructions, which a busy Mac does not change: about 800, press and release.
private func typingStaysLight() -> String? {
    func used() -> UInt64 {
        var r = rusage_info_v4()
        _ = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
        return r.ri_instructions
    }
    let k = Keys(), a = [true, false].map { CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: $0)! }
    k.choices = KeyChoices(media: true, monitorPower: true, macScreen: true, fullScreen: true, moveWindow: true)
    let before = used()
    for _ in 0..<1000 { _ = k.typed(.keyDown, a[0]); _ = k.typed(.keyUp, a[1]) }
    let each = (used() - before) / 1000
    return each > 10_000 ? "each letter typed costs \(each) instructions" : nil
}

/// A screen that went or moved during a window move was still used by its old place in the list.
private func movesFollowTheScreens() -> String? {
    func screen(_ id: UInt32, _ x: CGFloat) -> Display { let r = CGRect(x: x, y: 0, width: 100, height: 100); return Display(id: id, name: "the same name", frame: r, visible: r) }
    let dell = screen(2, 100)
    if stillThere(dell, in: [screen(1, 0)]) != nil { return "a window would move to a screen that is gone" }
    return stillThere(dell, in: [screen(2, -100), screen(1, 0)]) == 0 ? nil : "a window would move to the wrong screen"
}

/// A game that closes and opens again within moments keeps the Wi-Fi boost; one that stays closed, or Hotbar ending, stops it.
private func quickRestartsKeepTheBoost() -> String? {
    var said: [String?] = []
    let boost = BoostSignal(delay: 0.2) { said.append($0) }
    func wait() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
    boost.started("Example Game"); boost.ended(); boost.ended(); boost.started("Example Game"); wait()
    if said != ["Example Game", "Example Game"] { return "a quick restart of a game tells the Wi-Fi booster \(said)" }
    boost.ended(); wait()
    if said != ["Example Game", "Example Game", nil] { return "a closed game tells the Wi-Fi booster \(said)" }
    boost.started("Example Game"); boost.ended(); boost.now(); wait()
    return said == ["Example Game", "Example Game", nil, "Example Game", nil] ? nil : "Hotbar ending tells the Wi-Fi booster \(said)"
}

/// The mouse setting for games, on made-up devices: none, one or several mice beside trackpads and keyboards, some without the setting, some that refuse.
private func onlyMiceAreSteadied(_ dice: inout Dice) -> String? {
    final class Made { var kind: Any?, value: Any?, inside: Any?, refuses = false, got: [NSNumber] = [] }
    let values: [(Any?, String)] = [(NSNumber(value: 1), "1"), (true, "1"), (NSNumber(value: 0), "0"), (false, "0"), (NSNumber(value: 2), "absent"), ("1", "absent"), (nil, "absent")]
    var made: [Made] = [], first: String?
    for _ in 0..<Int.random(in: 0..<6, using: &dice) {
        let d = Made(), (value, means) = values.randomElement(using: &dice)!, mouse = dice.one(in: 2)
        d.kind = mouse ? "HIDMouseAcceleration" : [nil, "HIDTrackpadAcceleration", "HIDPointerAcceleration", 1].randomElement(using: &dice)!
        // Some keep it only in their second list; the first place counts when both have it.
        if value == nil || dice.one(in: 2) { d.inside = value.map { ["HIDUseLinearScalingMouseAcceleration": $0] } ?? [["Other": 1], "no list", nil].randomElement(using: &dice)! } else { d.value = value; d.inside = ["HIDUseLinearScalingMouseAcceleration": dice.one(in: 2)] }
        d.refuses = dice.one(in: 4)
        if mouse, first == nil { first = means }
        made.append(d)
    }
    let all = made.map { d in
        InputDevice(get: { ["HIDPointerAccelerationType": d.kind, "HIDUseLinearScalingMouseAcceleration": d.value, "HIDEventServiceProperties": d.inside][$0] ?? nil },
                    set: { key, to in if key == "HIDUseLinearScalingMouseAcceleration" { d.got.append(to) }; return !d.refuses })
    }
    let what = made.map { "\($0.kind ?? "no kind"): \($0.value ?? $0.inside ?? "nothing")\($0.refuses ? ", refuses" : "")" }
    if case let read = GameMouse.read(all), read != first ?? "absent" { return "mouse: \(read) read from \(what)" }
    for (mode, want) in [("1", 1), ("0", 0), ("absent", 0)] {
        made.forEach { $0.got = [] }
        let done = GameMouse.write(mode, all), mice = made.map { $0.kind as? String == "HIDMouseAcceleration" }
        // A number, as the old program wrote it, not yes or no.
        for (d, mouse) in zip(made, mice) where d.got.map({ "\($0.intValue) \(CFGetTypeID($0) == CFNumberGetTypeID())" }) != (mouse ? ["\(want) true"] : []) { return "mouse: \(mode) writes \(d.got) to \(d.kind ?? "no kind") among \(what)" }
        if done == zip(made, mice).contains(where: { $0.refuses && $1 }) { return "mouse: writing \(mode) \(done ? "worked" : "failed") on \(what)" }
    }
    return GameMouse.read(nil) == "absent" && !GameMouse.write("1", nil) ? nil : "mouse: macOS gave no list, and that passes for done"
}

/// Asks the real devices, changes nothing. While the old mouse program ran, other events got in, and the game rules had to guard against that.
private func nothingGetsInWhileAMouseIsAsked() -> String? {
    var others = 0
    DispatchQueue.main.async { others += 1 }
    let t = Timer.scheduledTimer(withTimeInterval: 0, repeats: true) { _ in others += 1 }
    defer { t.invalidate() }
    guard let all = InputDevice.all(), !all.isEmpty else { return "macOS no longer lists mice and keyboards" }
    _ = GameMouse.read(all)
    return others == 0 ? nil : "other events get in while a mouse is asked"
}

/// An app that the user ignores must not come back as a game through its processes, and must take no other game with it.
/// Ignored by its app name or ID, it still counted while Steam was open.
private func ignoredAppsStayIgnored() -> String? {
    let shop = "/Users/example/Library/Application Support/Steam/steamapps/common/", wine = "/Applications/CrossOver.app/Contents/SharedSupport/CrossOver/bin/wine64-preloader"
    let rules = customRules("-com.maker.tool\n-Little App\n-CrossOver")
    let apps = [Program(file: shop + "Tool/Tool.app/Contents/MacOS/t", bundle: shop + "Tool/Tool.app", id: "com.maker.tool", name: "Tool"),
                Program(file: "/Applications/Little.app/Contents/MacOS/l", bundle: "/Applications/Little.app", id: "x.little", name: "Little App"),
                Program(file: "/Applications/CrossOver.app/Contents/MacOS/CrossOver", bundle: "/Applications/CrossOver.app", id: "com.codeweavers.crossover", name: "CrossOver")]
    let folders = ignoredFolders(apps, rules: rules)
    for (file, want) in [(shop + "Tool/Tool.app/Contents/MacOS/t", false), (shop + "Tool/second", false), (shop + "Game/Game", true), (shop + "Tool 2/Game", true), (wine, true),
                         ("/Applications/Little.app/Contents/MacOS/cs2", false), ("/Applications/Other.app/Contents/MacOS/cs2", true)] {
        if (game(Program(file: file), rules: rules, ignored: folders) != nil) != want { return "\(file) should \(want ? "" : "not ")count although some apps are ignored" }
    }
    // A second app from the folder of an ignored one, unless the user names it.
    let second = Program(file: shop + "Tool/Helper.app/Contents/MacOS/h", bundle: shop + "Tool/Helper.app", id: "x.helper", name: "Helper")
    if openGame(apps + [second], rules: rules) != nil { return "an app beside an ignored one should not count" }
    return openGame(apps + [second], rules: customRules("-com.maker.tool\n-Little App\n+Helper"))?.label == "Helper" ? nil : "The user's own word should count inside an ignored folder"
}
