import AppKit
import Darwin
import Foundation
import IOKit

// While a game is open: mouse acceleration off, and a signal file that tells the Wi-Fi booster.
// macOS reports apps and mice by itself; only while a launcher such as Steam is open are all processes looked at, every 3 s,
// for games that are not Mac apps.

private let homeDir = NSHomeDirectory()
private let pointerStateDir = "\(homeDir)/Library/Application Support/HotbarGames"
private let stateFilePath = "\(pointerStateDir)/state"
let customGamesPath = "\(pointerStateDir)/custom-games.txt"

private let lagGuardDir = "\(homeDir)/Library/Application Support/RobloxLagGuard"
private let gameActiveFilePath = "\(lagGuardDir)/game-active"

// Apps that are launchers or utilities, NOT active games themselves.
private let excludedBundleIDs: Set<String> = [
    "com.valvesoftware.steam",
    "com.valvesoftware.steam.helper",
    "com.mojang.minecraftlauncher",
    "com.codeweavers.crossover",
    "com.now.gg.bluestacks.mim",
    "com.now.gg.bluestacksairmim",
    "local.generalarcade.gamepadtool",
    "org.prismlauncher.prismlauncher",
    "com.heroicgameslauncher.hgl",
    "com.epicgames.epicgameslauncher",
    "com.isaacmarovitz.whisky",
]

private let excludedNamesLower: Set<String> = [
    "steam",
    "steam_osx",
    "steamwebhelper",
    "crossover",
    "bluestacks air multi-instance manager",
    "gamepad-tool",
    "minecraft launcher",
]

// Launchers that can spawn non-.app game binaries (e.g., Minecraft Java, Wine, CS2).
private let launcherBundleIDs: Set<String> = [
    "com.valvesoftware.steam",
    "com.mojang.minecraftlauncher",
    "com.codeweavers.crossover",
    "org.prismlauncher.prismlauncher",
    "com.heroicgameslauncher.hgl",
]

private let launcherExecNamesLower: Set<String> = [
    "steam_osx",
    "crossover",
    "prismlauncher",
]

// Known game bundle IDs (for games missing Apple's games category / Game Mode flag).
private let knownGameBundleIDs: Set<String> = [
    "com.roblox.robloxplayer",
    "com.now.gg.bluestacks",
    "org.ryujinx.ryujinx",
    "com.alfabravo.combatmaster",
]

private let knownGameExecNamesLower: Set<String> = [
    "robloxplayer",
    "bluestacks",
    "ryujinx",
    "minecraftbedrocklauncher",
    "mcpelauncher-client",
    "cs2",
    "combatmaster",
    "combat master",
    "wine64-preloader",
    "wine-preloader",
]

private let gamePathFragmentsLower: [String] = [
    "/steam/steamapps/common/",
    "/crossover/bottles/",
    "/whisky/bottles/",
    "/epic games/",
]

struct CustomRules: Equatable {
    var include: Set<String> = []
    var exclude: Set<String> = []
}

/// The user's own list: "-Name" never counts, "+Name" or just a name always does.
func customRules(_ text: String) -> CustomRules {
    var rules = CustomRules()
    for line in text.lowercased().split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) where !line.isEmpty && !line.hasPrefix("#") {
        let name = "+-".contains(line.first!) ? line.dropFirst().trimmingCharacters(in: .whitespaces) : line
        if name.isEmpty { continue }
        if line.hasPrefix("-") { rules.exclude.insert(name) } else { rules.include.insert(name) }
    }
    return rules
}
func loadCustomRules() -> CustomRules { customRules((try? String(contentsOfFile: customGamesPath, encoding: .utf8)) ?? "") }

/// macOS's own program for services, and no other: whatever Hotbar starts gets Hotbar's permissions.
func launchctl(_ args: [String]) -> (status: Int32, stdout: String) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    proc.arguments = args
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = FileHandle.nullDevice
    do {
        try proc.run()
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        return (proc.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    } catch {
        return (-1, "")
    }
}

// Read process command line via sysctl KERN_PROCARGS2 (in-process, no subprocesses).
func processCommandLine(pid: pid_t) -> String? {
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size: Int = 0
    guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
        return nil
    }
    let cap = min(size, 65536)
    var buf = [UInt8](repeating: 0, count: cap)
    var actual = cap
    guard sysctl(&mib, 3, &buf, &actual, nil, 0) == 0, actual > MemoryLayout<Int32>.size else {
        return nil
    }
    let argc = buf.withUnsafeBytes { $0.load(as: Int32.self) }
    var idx = MemoryLayout<Int32>.size
    while idx < actual && buf[idx] != 0 { idx += 1 }
    while idx < actual && buf[idx] == 0 { idx += 1 }
    var args: [String] = []
    args.reserveCapacity(Int(min(argc, 64)))
    var count: Int32 = 0
    while idx < actual && count < argc {
        let start = idx
        while idx < actual && buf[idx] != 0 { idx += 1 }
        if idx > start, let s = String(bytes: buf[start..<idx], encoding: .utf8) {
            args.append(s)
        }
        idx += 1
        count += 1
    }
    return args.joined(separator: " ")
}

/// What is known about something that runs: of an app everything, of a process only its file.
struct Program {
    let file: String
    var bundle: String? = nil, id: String? = nil
    var name: String? = nil                 // nil only for a process
    var info: () -> [String: Any]? = { nil }, command: () -> String? = { nil }
    var base: String { (file as NSString).lastPathComponent }
    /// What the user may call it in their list. An unknown one is "", which no list holds.
    var names: Set<String> { [base.lowercased(), (id ?? "").lowercased(), (name ?? "").lowercased()] }
    /// A launcher, or a part of macOS.
    var isNeverGame: Bool {
        if excludedNamesLower.contains(base.lowercased()) { return true }
        guard bundle != nil else { return false }
        let id = (id ?? "").lowercased()
        return id.hasPrefix("com.apple.") || excludedBundleIDs.contains(id) || excludedNamesLower.contains((name ?? "").lowercased())
    }
}
extension Program {
    init(_ app: NSRunningApplication) {
        file = app.executableURL?.path ?? ""
        bundle = app.bundleURL?.path
        id = app.bundleIdentifier
        name = app.localizedName ?? app.executableURL?.lastPathComponent ?? id ?? "Game"
        info = { app.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary } }
        command = { processCommandLine(pid: app.processIdentifier) }
    }
}

/// The one rule for apps and processes: the user's list first, then ours. Nil when it is no game.
/// `ignored`: folders in which nothing counts, unless the user names it.
func game(_ p: Program, rules: CustomRules, ignored: [String] = []) -> (label: String, reason: String)? {
    let exec = p.base.lowercased(), id = (p.id ?? "").lowercased(), label = p.name ?? p.base
    if !p.names.isDisjoint(with: rules.exclude) { return nil }
    if !p.names.isDisjoint(with: rules.include) { return (label, "user-custom-game") }
    if p.isNeverGame || ignored.contains(where: p.file.lowercased().hasPrefix) { return nil }
    if knownGameBundleIDs.contains(id) { return (label, "known-bundle:\(p.id ?? id)") }
    if knownGameExecNamesLower.contains(exec) { return (label, "known-exec:\(p.base)") }
    // Beside a game, stores also start crash reporters and helpers.
    let aside = p.name == nil && (exec.contains("crash") || exec.contains("helper"))
    let place = "\(p.file)\n\(p.bundle ?? "")".lowercased()
    if !aside, let folder = gamePathFragmentsLower.first(where: { place.contains($0) }) { return (label, "game-folder:\(folder)") }
    if p.bundle != nil, let info = p.info() {
        if let kind = info["LSApplicationCategoryType"] as? String, kind.lowercased().contains("games") { return (label, "category:\(kind)") }
        for key in ["LSSupportsGameMode", "GCSupportsGameMode"] where info[key] as? Bool == true { return (label, key) }
    }
    // Minecraft runs in Java, also after its launcher has closed.
    if exec == "java", let line = p.command(), line.contains("net.minecraft.client") || line.contains("com.mojang") { return ("Minecraft Java", "java-minecraft") }
    return nil
}

/// The part of the disk that belongs to an app the user told us to ignore.
func ignoredFolder(_ app: String) -> String {
    let p = app.lowercased()
    for shop in ["/steam/steamapps/common/", "/epic games/"] {
        if let r = p.range(of: shop), let end = p[r.upperBound...].firstIndex(of: "/") { return String(p[...end]) }
    }
    return p + "/"
}
/// Only for apps that the user refused: CrossOver, which we refuse, holds the program that runs every Windows game.
func ignoredFolders(_ apps: [Program], rules: CustomRules) -> [String] {
    apps.filter { !$0.names.isDisjoint(with: rules.exclude) && !$0.isNeverGame }.compactMap { $0.bundle.map(ignoredFolder) }
}

/// The first open app that is a game.
func openGame(_ apps: [Program], rules: CustomRules) -> (label: String, reason: String)? {
    let ignored = ignoredFolders(apps, rules: rules)
    for p in apps { if let found = game(p, rules: rules, ignored: ignored) { return found } }
    return nil
}

func isLauncherRunning(_ apps: [NSRunningApplication]) -> Bool {
    for app in apps {
        if let bid = app.bundleIdentifier?.lowercased(), launcherBundleIDs.contains(bid) {
            return true
        }
        if let ex = app.executableURL?.lastPathComponent.lowercased(), launcherExecNamesLower.contains(ex) {
            return true
        }
    }
    return false
}

/// Files found to be no game, under these rules. With Steam open, everything that runs is looked at every 3 s.
private var noGames: (rules: CustomRules, ignored: [String], files: Set<String>) = (CustomRules(), [], [])

func scanNonBundleGameProcesses(rules: CustomRules, ignored: [String]) -> (label: String, reason: String)? {
    let bufSize = proc_listallpids(nil, 0)
    guard bufSize > 0 else { return nil }
    var pids = [pid_t](repeating: 0, count: Int(bufSize) + 64)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    guard count > 0 else { return nil }
    if noGames.rules != rules || noGames.ignored != ignored { noGames = (rules, ignored, []) }

    var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    for i in 0..<Int(count) {
        let pid = pids[i]
        if pid <= 1 { continue }
        let len = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        guard len > 0 else { continue }
        let p = Program(file: String(cString: pathBuf), command: { processCommandLine(pid: pid) })
        if noGames.files.contains(p.file) { continue }
        if let found = game(p, rules: rules, ignored: ignored) { return found }
        if p.base.lowercased() != "java" { noGames.files.insert(p.file) }       // Java may run anything
    }
    return nil
}

private func hidDeviceAttachedCallback(
    refCon: UnsafeMutableRawPointer?,
    iterator: io_iterator_t
) {
    // Always drain the matching iterator so future device-attach events keep firing.
    var sawDevice = false
    while true {
        let svc = IOIteratorNext(iterator)
        if svc == 0 { break }
        sawDevice = true
        IOObjectRelease(svc)
    }
    guard sawDevice, let refCon = refCon else { return }
    let watcher = Unmanaged<GameModeWatcher>.fromOpaque(refCon).takeUnretainedValue()
    watcher.handleMouseConnected()
}

/// One job for a whole burst of requests.
final class Burst {
    private var waiting = false
    func once(_ job: @escaping () -> Void) {
        guard !waiting else { return }
        waiting = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.waiting = false; job() }
    }
}

/// Tells the Wi-Fi booster about games. A game restarted 22 times within 5 s, and each time the boost went off and on.
final class BoostSignal {
    private let delay: TimeInterval, write: (String?) -> Void
    private var ending: DispatchWorkItem?
    init(delay: TimeInterval = 5, write: @escaping (String?) -> Void) { self.delay = delay; self.write = write }
    func started(_ game: String) { ending?.cancel(); ending = nil; write(game) }
    func ended() {
        guard ending == nil else { return }
        let end = DispatchWorkItem { [weak self] in self?.now() }
        ending = end
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: end)
    }
    /// Without waiting: Hotbar ends or the setting changed.
    func now() { ending?.cancel(); ending = nil; write(nil) }
}

final class GameModeWatcher {
    /// Set by the app before start().
    var mouseOn = true
    var wifiOn = true
    private var running = false
    private var observing = false
    private var stateActive = false
    private var statePrevious = "absent"
    private var currentGameLabel: String?
    private var launcherTimer: Timer?
    private var restoreRetryTimer: Timer?
    private var restoreRetryAttempt = 0
    private var restoreGaveUp = false
    private let restoreRetryDelays: [TimeInterval] = [2.0, 4.0, 8.0, 15.0, 30.0]
    private var runningAppsObserver: NSKeyValueObservation?
    private var ioNotifyPort: IONotificationPortRef?
    private var hidAttachIterator: io_iterator_t = 0
    private var hidInitialized = false
    private let changes = Burst()
    private lazy var boost = BoostSignal { [unowned self] in setGameActiveSignal($0) }
    private var noMouse = false             // looked, and there was none to change

    func readSavedState() {
        stateActive = false
        statePrevious = "absent"
        guard let content = try? String(contentsOfFile: stateFilePath, encoding: .utf8) else {
            return
        }
        for line in content.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { continue }
            if parts[0] == "active" { stateActive = (parts[1] == "1") }
            if parts[0] == "previous" { statePrevious = String(parts[1]) }
        }
    }

    func saveState(active: Bool, previous: String) {
        stateActive = active
        statePrevious = previous
        let body = "active=\(active ? "1" : "0")\nprevious=\(previous)\n"
        try? FileManager.default.createDirectory(atPath: pointerStateDir, withIntermediateDirectories: true)
        try? body.write(toFile: stateFilePath, atomically: true, encoding: .utf8)
    }

    func setGameActiveSignal(_ label: String?) {
        try? FileManager.default.createDirectory(atPath: lagGuardDir, withIntermediateDirectories: true)
        if let label = label, wifiOn {
            let clean = label.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            let content = "pid=\(getpid())\ngame=\(clean)\n"
            try? content.write(toFile: gameActiveFilePath, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(atPath: gameActiveFilePath)
        }
    }

    func cancelRestoreRetries() {
        restoreRetryTimer?.invalidate()
        restoreRetryTimer = nil
        restoreRetryAttempt = 0
        restoreGaveUp = false
    }

    func scheduleRestoreRetry(gameLabel: String) {
        restoreRetryTimer?.invalidate()
        guard restoreRetryAttempt < restoreRetryDelays.count else {
            if !restoreGaveUp {
                restoreGaveUp = true
                log("Game exited (\(gameLabel)): giving up pointer acceleration restore after \(restoreRetryDelays.count) retries; leaving state active=1 for next sync")
            }
            restoreRetryTimer = nil
            return
        }
        let delay = restoreRetryDelays[restoreRetryAttempt]
        restoreRetryAttempt += 1
        restoreRetryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.restoreRetryTimer = nil
            self?.reconcile(reason: "restore-retry", reverifyHID: false)
        }
    }

    func detectActiveGame() -> (label: String, reason: String)? {
        let rules = loadCustomRules()
        let apps = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }, programs = apps.map { Program($0) }
        if let found = openGame(programs, rules: rules) { return found }
        if isLauncherRunning(apps) { return scanNonBundleGameProcesses(rules: rules, ignored: ignoredFolders(programs, rules: rules)) }
        return nil
    }

    func updateLauncherTimerIfNeeded() {
        let apps = NSWorkspace.shared.runningApplications
        let needTimer = isLauncherRunning(apps)
        if needTimer && launcherTimer == nil {
            launcherTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
                self?.reconcile(reason: "launcher-check", reverifyHID: false)
            }
            launcherTimer?.tolerance = 1.0
        } else if !needTimer && launcherTimer != nil {
            launcherTimer?.invalidate()
            launcherTimer = nil
        }
    }

    func handleMouseConnected() {
        // Ignore initial enumeration callbacks during startup.
        guard hidInitialized else { return }
        // A game can be open with stateActive false: turning acceleration off failed when it started.
        guard stateActive || currentGameLabel != nil else { return }
        if restoreGaveUp { cancelRestoreRetries() }     // a new device deserves a full set of retries
        noMouse = false
        // Brief delay lets macOS finish binding the newly connected mouse HID service.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.reconcile(reason: "mouse-connected", reverifyHID: true)
        }
    }

    func setupMouseConnectMonitor() {
        // Use IOKit device-attach notifications instead of IOHIDManagerOpen so we NEVER
        // open mouse HID devices or subscribe to mouse-movement input reports.
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        ioNotifyPort = port
        if let rlSrc = IONotificationPortGetRunLoopSource(port)?.takeUnretainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), rlSrc, .defaultMode)
        }
        guard let matching = IOServiceMatching("IOHIDDevice") else { return }
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        var iter: io_iterator_t = 0
        let kr = IOServiceAddMatchingNotification(
            port,
            kIOFirstMatchNotification,
            matching,
            hidDeviceAttachedCallback,
            ctx,
            &iter
        )
        if kr == KERN_SUCCESS {
            hidAttachIterator = iter
            // Drain currently-attached devices to arm future notifications.
            while true {
                let svc = IOIteratorNext(iter)
                if svc == 0 { break }
                IOObjectRelease(svc)
            }
            hidInitialized = true
        }
    }

    func reconcile(reason: String, reverifyHID: Bool) {
        guard running else { return }
        readSavedState()
        updateLauncherTimerIfNeeded()

        let detected = detectActiveGame()
        if let game = detected {
            cancelRestoreRetries()
            if !mouseOn {
                // Mouse handling is switched off; stop() already put the pointer back, except after a crash; then it goes back when the game ends.
            } else if !stateActive {
                let prev = GameMouse.read(InputDevice.all())
                // Saved first: stop(), or the next start after a crash, must know what to put back.
                saveState(active: true, previous: prev)
                if GameMouse.write("1", InputDevice.all()) {
                    log("Game started (\(game.label) [\(game.reason)]): disabled pointer acceleration (saved=\(prev))")
                } else {
                    saveState(active: false, previous: "absent")
                    if currentGameLabel != game.label { log("Game started (\(game.label) [\(game.reason)]): failed to disable pointer acceleration") }
                }
            } else if reverifyHID {
                let current = GameMouse.read(InputDevice.all())
                // A new mouse may need longer than the first look, so that look does not count.
                if reason != "mouse-connected" { noMouse = current == "absent" }
                if current != "1" {
                    if GameMouse.write("1", InputDevice.all()) {
                        if current != "absent" || reason == "mouse-connected" {
                            log("Game active (\(game.label)) [\(reason)]: re-applied pointer acceleration off (was=\(current))")
                        }
                    } else if current != "absent" || reason == "mouse-connected" {
                        log("Game active (\(game.label)) [\(reason)]: failed to re-apply pointer acceleration off (was=\(current))")
                    }
                }
            }
            if currentGameLabel != game.label {
                currentGameLabel = game.label
                boost.started(game.label)
            }
        } else {
            let exitedName = currentGameLabel ?? "unknown"
            if currentGameLabel != nil || FileManager.default.fileExists(atPath: gameActiveFilePath) {
                currentGameLabel = nil
                boost.ended()
            }
            if stateActive {
                // Do not let the 3s launcher check consume the retry backoff or repeat failure logs.
                if reason == "launcher-check" && (restoreRetryTimer != nil || restoreGaveUp) {
                    return
                }
                let prev = statePrevious
                if GameMouse.write(prev, InputDevice.all()) {
                    cancelRestoreRetries()
                    saveState(active: false, previous: "absent")
                    log("Game exited (\(exitedName)): restored pointer acceleration (restored=\(prev))")
                } else {
                    // Keep active=1 saved so we retry cleanly instead of abandoning pointer state.
                    if !restoreGaveUp {
                        log("Game exited (\(exitedName)): failed to restore pointer acceleration; scheduling retry")
                    }
                    scheduleRestoreRetry(gameLabel: exitedName)
                }
            }
        }
    }

    func start() {
        guard !running else { return }
        running = true
        currentGameLabel = nil
        observe()
        reconcile(reason: "startup", reverifyHID: true)
        log("Game watching on (mouse=\(mouseOn) wifi=\(wifiOn) game=\(currentGameLabel ?? "none"))")
    }

    /// Puts the pointer back and clears the signal. Safe to call twice.
    func stop() {
        guard running else { return }
        running = false
        launcherTimer?.invalidate()
        launcherTimer = nil
        cancelRestoreRetries()
        readSavedState()
        if stateActive {
            let prev = statePrevious
            if GameMouse.write(prev, InputDevice.all()) {
                saveState(active: false, previous: "absent")
                log("Game watching off: restored pointer acceleration (restored=\(prev))")
            } else {
                log("Game watching off: failed to restore pointer acceleration; keeping state active=1")
            }
        }
        currentGameLabel = nil
        boost.now()
    }

    /// macOS announces each app that opens or closes two or three times, and some programs open several at once.
    private func appsChanged() { changes.once { [weak self] in self?.reconcile(reason: "apps changed", reverifyHID: false) } }

    private func observe() {
        guard !observing else { return }
        observing = true
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.appsChanged() }
        }
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.stateActive else { return }
            self.reconcile(reason: "activate", reverifyHID: !self.noMouse)
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reconcile(reason: "wake", reverifyHID: true)
        }

        // KVO on runningApplications catches accessory / background-policy apps that do not emit launch notifications.
        runningAppsObserver = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.appsChanged() }
        }

        setupMouseConnectMonitor()
    }
}
