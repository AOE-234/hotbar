// Switches for the Wi-Fi booster. The booster itself needs administrator rights, so it runs separately;
// it watches a small folder, and these switches are files in that folder.
import AppKit
import CryptoKit
import MachO

enum Booster {
    private static let folder = "\(NSHomeDirectory())/Library/Application Support/RobloxLagGuard"
    private static let installed = "/usr/local/libexec/roblox-lag-guard/gaming-net-guard"
    private static let logPath = "/Library/Logs/RobloxLagGuard.log"
    private static var bundled: String { Bundle.main.resourcePath! + "/gaming-net-guard" }
    private static func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: "\(folder)/\(name)") }

    static var isOn: Bool { !exists("disable") }
    static var alwaysFull: Bool { exists("force-on") }
    static func setOn(_ on: Bool) { put("disable", !on) }
    static func setAlwaysFull(_ on: Bool) { put("force-on", on) }
    private static func put(_ name: String, _ there: Bool) {
        let fm = FileManager.default, path = "\(folder)/\(name)"
        do {
            try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            if there { if !fm.fileExists(atPath: path) { try Data().write(to: URL(fileURLWithPath: path)) } }
            else if fm.fileExists(atPath: path) { try fm.removeItem(atPath: path) }
            log("Wi-Fi booster: \(name) \(there ? "set" : "cleared")")
        } catch { log("Wi-Fi booster switch failed: \(error.localizedDescription)") }
    }

    /// The installer's text and the booster's fingerprint, put into this program by build.zsh. Its signature covers them,
    /// so what runs with the password does not come from files that can be changed.
    static func builtIn(_ name: String) -> String {
        var size: UInt = 0
        guard let start = getsectiondata(#dsohandle.assumingMemoryBound(to: mach_header_64.self), "__TEXT", name, &size) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: start, count: Int(size)), as: UTF8.self)
    }
    static func fingerprint(_ path: String) -> String? {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
    /// The copy inside the app is the one this program was built with.
    static var isWhole: Bool { !builtIn("installer").isEmpty && fingerprint(bundled) == builtIn("booster_sum") }

    static func need(gone: Bool) -> BoosterNeed { BoosterNeed(have: fingerprint(installed), new: builtIn("booster_sum"), gone: gone) }

    private static let asking = DispatchQueue(label: "booster")
    /// Asks macOS whether it knows the booster's service at all, away from the menu, and answers there. An installer that was cut off
    /// can leave the right file in place with nothing running.
    static func askGone(_ answer: @escaping (Bool) -> Void) {
        asking.async {
            let gone = BoosterNeed.gone(launchctl(["print", "system/com.local.roblox-lag-guard"]).status)
            DispatchQueue.main.async { answer(gone) }
        }
    }

    /// What it last reported, in plain words.
    static func status(_ need: BoosterNeed) -> String {
        if need == .install { return "Not installed" }
        if !isOn || need == .start { return "Off" }
        guard let h = FileHandle(forReadingAtPath: logPath) else { return "On" }
        defer { try? h.close() }
        let end = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: end > 64_000 ? end - 64_000 : 0)
        return read(String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self))
    }
    static func read(_ text: String) -> String {
        enum Cap { case unknown, on, failed, away }     // unknown: the log's end does not say
        var cap = Cap.unknown, paused = false
        for line in text.split(separator: "\n") {
            if line.contains("GamingNetGuard started") { cap = .away; paused = false }     // whatever ran before is over
            if line.contains("SHAPER ON") { cap = .on }
            if line.contains("SHAPER OFF") { cap = .away }
            if line.contains("SHAPER FAILED") { cap = .failed }
            if line.contains("GAMING TURBO ON") { paused = true }
            if line.contains("GAMING TURBO OFF") || line.contains("stopped cleanly") { paused = false }
        }
        switch cap {
        case .on: return paused ? "Uploads capped, AirDrop paused" : "Uploads capped"
        case .failed: return paused ? "Uploads not capped, AirDrop paused" : "Uploads not capped"
        case .away: return paused ? "AirDrop paused" : "Not on home Wi-Fi"
        case .unknown: return paused ? "AirDrop paused" : "On"
        }
    }

    /// One command for `do shell script`, with every part quoted for the shell and then for AppleScript.
    static func appleScript(_ command: [String]) -> String {
        let shell = command.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ") + " 2>&1"
        return "do shell script \"" + shell.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// Asks for the Mac password in macOS's own window, then installs the copy inside this app.
    static func install(_ done: @escaping (String?) -> Void) {
        guard isWhole else { log("booster install: the booster in this app is not the one it was built with"); return done("This copy of Hotbar is damaged. Install Hotbar again.") }
        let script = appleScript(["/bin/zsh", "-f", "-c", builtIn("installer"), "install-booster", bundled, builtIn("booster_sum")]) + " with prompt \"Hotbar wants to set up its Wi-Fi lag helper.\" with administrator privileges"
        asAdministrator(script) { status, text in
            guard let status else { log("booster install: \(text)"); return done("The installer did not start.") }
            guard status != 0 else { log("booster installed"); return done(nil) }
            log("booster install: \(text)")
            done(text.contains("-128") ? "" : "The Wi-Fi lag helper could not be set up. Check the log for details.")
        }
    }

    /// Runs a finished script that asks for the password. No status: it did not start.
    static func asAdministrator(_ script: String, _ done: @escaping (Int32?, String) -> Void) {
        DispatchQueue.global().async {
            let p = Process(), err = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", script]
            p.standardError = err
            p.standardOutput = FileHandle.nullDevice
            var status: Int32?, text = ""
            do {
                try p.run()
                text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                status = p.terminationStatus
            } catch { text = error.localizedDescription }
            DispatchQueue.main.async { [status, text] in done(status, text) }
        }
    }
}
