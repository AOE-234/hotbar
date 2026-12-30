// "Keep the screen on": Hotbar's own hold, and what others told macOS, from a Terminal command to its own settings.
// A screen that does not turn off by itself does not lock by itself either, and no screen saver starts.
import AppKit
import IOKit.ps
import IOKit.pwr_mgt

private let caffeinate = "/usr/bin/caffeinate"

struct ScreenKept: Equatable {
    var own = false, dell = false
    /// `caffeinate` started by this user, which Hotbar may end. One started by an administrator it may not.
    var commands: [Int32] = [], foreign = false
    /// macOS is set to never turn the screen off on the power source in use.
    var never = false
    /// Apps and other programs that hold it themselves, for a video say. The switch shows it, but they are only named: Hotbar never closes an app.
    var apps: [String] = []

    var on: Bool { own || dell || !commands.isEmpty || foreign || never || !apps.isEmpty }
    /// Only held by what Hotbar cannot stop. It may end at any moment, so Hotbar's own hold is offered beside the switch.
    var onlyOthers: Bool { on && !own && !dell && commands.isEmpty && !never }
    var detail: String {
        if foreign { return "A command run as administrator keeps it on. Hotbar can't stop it." }
        if never { return "Set to never turn off in macOS. Turning this off needs your Mac password." }
        if own { return "Won't turn off or lock by itself." }
        if dell { return "On from the Dell stay-awake setting. Turning this off switches that off too." }
        if !commands.isEmpty { return "Kept on by a Terminal command." }
        return apps.isEmpty ? "Turns off and locks as usual." : "Kept on for now: \(apps.joined(separator: ", ")). Hotbar can't stop it."
    }
    /// What should be left once the switch went off. The next look tells the truth.
    func after() -> ScreenKept { var s = self; s.commands = []; return s }

    /// What a process is: this user's `caffeinate`, somebody else's, or anything else with its name.
    enum Holder { case command, foreign, app(String) }
    /// `list` is macOS's own: for each process, what it asked for.
    static func read(_ list: [Int32: [[String: Any]]], who: (Int32) -> Holder?) -> ScreenKept {
        var s = ScreenKept()
        for (pid, claims) in list.sorted(by: { $0.key < $1.key }) {
            for c in claims where (c["AssertLevel"] as? Int ?? 0) != 0 {
                let kind = c["AssertType"] as? String ?? "", display = ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains(kind)
                guard display || kind == "UserIsActive" else { continue }      // the last also comes from every key press, but from `caffeinate -u` it is meant
                switch who(pid) {
                case .command: if !s.commands.contains(pid) { s.commands.append(pid) }
                case .foreign: s.foreign = true
                case .app(let name):
                    // A service of macOS may hold it for an app.
                    var shown = name
                    if let real = c["AssertionOnBehalfOfPID"] as? Int32, case .app(let n)? = who(real) { shown = n }
                    if display, !s.apps.contains(shown) { s.apps.append(shown) }
                case nil: break
                }
            }
        }
        return s
    }
    static func now(own: Bool, dell: Bool) -> ScreenKept {
        var copy: Unmanaged<CFDictionary>?
        let ok = IOPMCopyAssertionsByProcess(&copy) == kIOReturnSuccess
        var s = read(ok ? copy?.takeRetainedValue() as? [Int32: [[String: Any]]] ?? [:] : [:], who: ScreenKeeper.who)
        s.own = own; s.dell = dell
        s.never = ScreenKeeper.minutes() == 0
        return s
    }
}

final class ScreenKeeper {
    private var id: IOPMAssertionID?
    var holds: Bool { id != nil }

    /// While the screen is on, the Mac does not fall asleep by itself either. macOS drops this when Hotbar ends, however it ends.
    func hold(_ on: Bool) {
        if on, id == nil {
            var new: IOPMAssertionID = 0
            let kr = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Keep the screen on" as CFString, &new)
            if kr == kIOReturnSuccess { id = new; log("screen kept on") } else { log("the screen cannot be kept on (\(kr))") }
        } else if !on, let old = id {
            IOPMAssertionRelease(old)
            id = nil
            log("screen no longer kept on")
        }
    }

    static func who(_ pid: Int32) -> ScreenKept.Holder? {
        if pid == getpid() { return nil }
        var path = [CChar](repeating: 0, count: 4096)
        proc_pidpath(pid, &path, 4096)
        if path.withUnsafeBufferPointer({ String(cString: $0.baseAddress!) }) == caffeinate { return owner(pid) == getuid() ? .command : .foreign }
        var name = [CChar](repeating: 0, count: 256)
        let app = NSRunningApplication(processIdentifier: pid)?.localizedName
        guard app != nil || proc_name(pid, &name, 256) > 0 else { return nil }
        return .app(app ?? name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
    }
    private static func owner(_ pid: Int32) -> uid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size ? info.pbsi_uid : nil
    }
    /// Each number is looked at again just before the signal. A command that `caffeinate` was started with goes on: `caffeinate` is its child, not its parent.
    static func end(_ commands: [Int32]) {
        for pid in commands { if case .command? = who(pid) { log("ending caffeinate \(pid): \(kill(pid, SIGTERM) == 0 ? "done" : String(cString: strerror(errno)))") } }
    }

    private static let flags = ["AC Power": "-c", "Battery Power": "-b", "UPS Power": "-u"]
    private static func source() -> String? {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }
        return IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String?
    }
    /// After how many minutes macOS turns the screen off on the power source in use; 0 is never. The call is not in Apple's headers.
    static func minutes() -> Int? {
        typealias Copy = @convention(c) () -> Unmanaged<CFDictionary>?
        guard let call = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "IOPMCopyActivePMPreferences"), let source = source(),
              let all = unsafeBitCast(call, to: Copy.self)()?.takeRetainedValue() as? [String: [String: Any]], let n = all[source]?["Display Sleep Timer"] as? Int else { return nil }
        if n > 0, UserDefaults.standard.integer(forKey: "minutes " + source) != n { UserDefaults.standard.set(n, forKey: "minutes " + source) }     // to go back to
        return n
    }
    private static var asking = false
    /// Puts "never" back to the last known minutes. macOS lets only an administrator change that, so its own window asks for the password.
    static func letScreenSleep(_ done: @escaping () -> Void) {
        guard !asking, let source = source(), let flag = flags[source] else { return done() }
        let known = UserDefaults.standard.integer(forKey: "minutes " + source)
        asking = true
        Booster.asAdministrator(Booster.appleScript(["/usr/bin/pmset", flag, "displaysleep", String(known > 0 ? known : 10)]) + " with prompt \"Hotbar wants to let the screen turn off again.\" with administrator privileges") { status, text in
            asking = false
            log("screen may turn off again: \(status == 0 ? "set" : text)")
            done()
        }
    }
}

/// The rule on made-up lists, then on real commands that this check starts itself. It ends no others.
func checkScreenKept() -> String? {
    func claim(_ kind: String, level: Int = 255, for app: Int32? = nil) -> [String: Any] { var c: [String: Any] = ["AssertType": kind, "AssertLevel": level]; c["AssertionOnBehalfOfPID"] = app; return c }
    let display = "PreventUserIdleDisplaySleep"
    let who: (Int32) -> ScreenKept.Holder? = { [1: .command, 2: .foreign, 3: .app("Chrome"), 4: .app("service")][$0] }
    let cases: [(String, [Int32: [[String: Any]]], ScreenKept)] = [
        ("nothing", [:], ScreenKept()),
        ("caffeinate -d", [1: [claim("PreventUserIdleSystemSleep"), claim(display)]], ScreenKept(commands: [1])),
        ("caffeinate -u", [1: [claim("UserIsActive")]], ScreenKept(commands: [1])),
        ("caffeinate -i", [1: [claim("PreventUserIdleSystemSleep")]], ScreenKept()),
        ("one that ran out", [1: [claim(display, level: 0)]], ScreenKept()),
        ("sudo caffeinate -d", [2: [claim(display)]], ScreenKept(foreign: true)),
        ("a video", [3: [claim("NoDisplaySleepAssertion"), claim(display)]], ScreenKept(apps: ["Chrome"])),
        ("typing", [4: [claim("UserIsActive")]], ScreenKept()),
        ("a video through a service", [4: [claim(display, for: 3)]], ScreenKept(apps: ["Chrome"])),
        ("Hotbar itself", [9: [claim(display)]], ScreenKept())]
    for (what, list, want) in cases where ScreenKept.read(list, who: who) != want { return "\(what) is read as \(ScreenKept.read(list, who: who))" }
    guard ScreenKept(own: true).on, ScreenKept(dell: true).on, ScreenKept(commands: [1]).on, ScreenKept(foreign: true).on, ScreenKept(never: true).on, ScreenKept(apps: ["Chrome"]).on, !ScreenKept().on else { return "the switch shows the wrong side" }
    guard ScreenKept(apps: ["Chrome"]).onlyOthers, ScreenKept(foreign: true).onlyOthers, !ScreenKept(own: true, apps: ["Chrome"]).onlyOthers, !ScreenKept(commands: [1], apps: ["Chrome"]).onlyOthers, !ScreenKept().onlyOthers else { return "Hotbar's own hold is offered at the wrong time" }
    guard ScreenKeeper.minutes() != nil else { return "macOS no longer says when the screen turns off" }

    func start(_ words: [String]) -> Process? { let p = Process(); p.executableURL = URL(fileURLWithPath: caffeinate); p.arguments = words; return (try? p.run()) == nil ? nil : p }
    func soon(_ true_: () -> Bool) -> Bool { for _ in 0..<60 { if true_() { return true }; usleep(50_000) }; return false }
    let before = Set(ScreenKept.now(own: false, dell: false).commands)
    func new() -> [Int32] { ScreenKept.now(own: false, dell: false).commands.filter { !before.contains($0) } }
    guard let plain = start(["-d", "-t", "20"]) else { return "caffeinate did not start" }
    defer { if plain.isRunning { plain.terminate() } }
    guard soon({ new().contains(plain.processIdentifier) }) else { return "a caffeinate from outside is not seen" }
    ScreenKeeper.end([plain.processIdentifier])
    guard soon({ !new().contains(plain.processIdentifier) }) else { return "a caffeinate from outside cannot be ended" }
    // A command that caffeinate was started with must live on.
    guard let work = start(["-d", "/bin/sleep", "20"]) else { return "caffeinate did not start" }
    defer { if work.isRunning { work.terminate() } }
    func parent(_ pid: Int32) -> Int32 { var i = proc_bsdshortinfo(); let n = Int32(MemoryLayout<proc_bsdshortinfo>.size); return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &i, n) == n ? Int32(i.pbsi_ppid) : 0 }
    var its: [Int32] = []
    guard soon({ its = new().filter { parent($0) == work.processIdentifier }; return !its.isEmpty }) else { return "caffeinate around a command is not seen" }
    ScreenKeeper.end(its)
    guard soon({ !new().contains(where: its.contains) }), work.isRunning else { return "ending caffeinate also ended the command it was started with" }
    // The app's own hold, read back from macOS.
    let own = ScreenKeeper()
    func held() -> Bool {
        var copy: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&copy) == kIOReturnSuccess, let all = copy?.takeRetainedValue() as? [Int32: [[String: Any]]] else { return false }
        return all[getpid()]?.contains { $0["AssertType"] as? String == display } == true
    }
    own.hold(true); own.hold(true)
    guard held() else { return "Hotbar's own hold does not reach macOS" }
    own.hold(false)
    return held() ? "Hotbar's own hold stays" : nil
}
