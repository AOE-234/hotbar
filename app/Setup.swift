// Saved choices, opening at login, keeping the Dell's color mode, and taking over from the separate helpers this app replaces.
import AppKit

enum Pref {
    static let darkKeyboard = "darkKeyboard", macScreenKey = "macScreenKey", monitorPowerKey = "monitorPowerKey", mediaKeys = "mediaKeys"
    static let bestColor = "bestColor", monitorSound = "monitorSound", stayAwake = "stayAwake", onlyPluggedIn = "onlyPluggedIn"
    static let fullScreenKey = "fullScreenKey", moveKeys = "moveKeys", gameMouse = "gameMouse", gameWifi = "gameWifi"
    /// Off until chosen, unlike the others: a Mac that never locks itself must be somebody's wish.
    static let screenOn = "screenOn"
    static let all = [darkKeyboard, macScreenKey, monitorPowerKey, mediaKeys, bestColor, monitorSound, stayAwake, onlyPluggedIn, fullScreenKey, moveKeys, gameMouse, gameWifi]
    static func on(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }
    static func register() { UserDefaults.standard.register(defaults: Dictionary(uniqueKeysWithValues: all.map { ($0, true) }).merging(["light": 1]) { a, _ in a }) }
}

private let home = NSHomeDirectory()
private let agents = "\(home)/Library/LaunchAgents"
let supportFolder = "\(home)/Library/Application Support/Hotbar"

/// Only the installed copy may change login items or replace helpers. A test build must not.
let isInstalled = Bundle.main.bundlePath == "\(home)/Applications/Hotbar.app"

enum Login {
    static let label = "io.github.aoe-234.hotbar"
    static var path: String { "\(agents)/\(label).plist" }
    static var isOn: Bool { FileManager.default.fileExists(atPath: path) }
    static func set(_ on: Bool) {
        guard isInstalled else { return }
        do {
            if on {
                // Restarts after a crash if macOS opened this copy at login; stays closed after Quit. ExitTimeOut: tidying up can take longer
                // than macOS's own 5 seconds. A change here counts once "Open at login" is switched off and on, from the next login.
                let job: [String: Any] = ["Label": label, "ProgramArguments": [Bundle.main.executablePath!], "RunAtLoad": true, "KeepAlive": ["SuccessfulExit": false], "ExitTimeOut": 15, "ProcessType": "Interactive", "LimitLoadToSessionType": "Aqua"]
                try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: URL(fileURLWithPath: path), options: .atomic)
            } else if isOn { try FileManager.default.removeItem(atPath: path) }
        } catch { log("open at login could not change: \(error.localizedDescription)") }
    }
}

enum OldHelper: String, CaseIterable {
    case stayAwake = "io.github.aoe-234.hotbar.old-awake", sound = "io.github.aoe-234.hotbar.old-sound", color = "io.github.aoe-234.hotbar.old-color"
    case games = "io.github.aoe-234.hotbar.old-games", windows = "io.github.aoe-234.hotbar.old-windows"

    private var service: String { "gui/\(getuid())/\(rawValue)" }
    private func loaded() -> Bool { launchctl(["print", service]).status == 0 }

    /// Stops the old helper and moves its login file aside, where it can be put back. True once it is really gone.
    func retire() -> Bool {
        let plist = "\(agents)/\(rawValue).plist", shelf = "\(supportFolder)/Old helpers", kept = "\(shelf)/\(rawValue).plist"
        let fm = FileManager.default
        // Without a login file none can have opened at login, so macOS need not be asked at every start.
        guard fm.fileExists(atPath: plist) else { return true }
        if loaded() {
            _ = launchctl(["bootout", service])
            for _ in 0..<50 where loaded() { usleep(100_000) }
            guard !loaded() else { log("\(rawValue) would not stop; its replacement stays off"); return false }
            log("\(rawValue) stopped; this app does its job now")
        }
        do {
            try fm.createDirectory(atPath: shelf, withIntermediateDirectories: true)
            if fm.fileExists(atPath: kept) { try fm.moveItem(atPath: kept, toPath: "\(kept).\(Int(Date().timeIntervalSince1970))") }
            try fm.moveItem(atPath: plist, toPath: kept)
            return true
        } catch { log("\(rawValue) login file could not move: \(error.localizedDescription)"); return false }
    }
}

/// Keeps the Dell in its best color mode by running this program briefly whenever the display setup changes.
final class ColorKeeper {
    private var watch: DispatchSourceFileSystemObject?
    private var seen: Date?
    private var pending: DispatchWorkItem?
    private var process: Process?
    private let file = "/Library/Preferences/com.apple.windowserver.displays.plist"
    private(set) var enabled = false

    func start() {
        guard !enabled else { return }
        enabled = true
        seen = stamp()
        let fd = open("/Library/Preferences", O_EVTONLY)
        if fd >= 0 {
            let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            s.setEventHandler { [weak self] in
                guard let self, self.stamp() != self.seen else { return }
                self.seen = self.stamp()
                self.check()
            }
            s.setCancelHandler { close(fd) }
            s.resume()
            watch = s
        }
        check()
    }
    func stop() { enabled = false; watch?.cancel(); watch = nil; pending?.cancel() }
    private func stamp() -> Date? { (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date }

    func check() {
        guard enabled else { return }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.run() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
    /// What to add to the log about how it ended. An error it explained itself needs no second line.
    static func badEnd(signal: Bool, code: Int32, said: String) -> String? {
        signal ? "the check was ended by signal \(code)" : code != 0 && said.isEmpty ? "the check failed with code \(code)" : nil
    }
    private func run() {
        guard enabled else { return }
        if process?.isRunning == true { check(); return }
        let p = Process(), out = Pipe()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["--best-color"]
        p.standardOutput = out
        p.terminationHandler = { p in
            let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { log("color: \(text)") }
            if let bad = ColorKeeper.badEnd(signal: p.terminationReason == .uncaughtSignal, code: p.terminationStatus, said: text) { log("color: \(bad)") }
        }
        do { try p.run(); process = p } catch { log("color check did not start: \(error.localizedDescription)") }
    }
}
