// Runs as administrator, separately from the app.
import Darwin
import Foundation
import SystemConfiguration

// Event-driven GamingNetGuard (native replacement for /usr/local/libexec/roblox-lag-guard/guard.sh).
// Runs as root via launchd (com.local.roblox-lag-guard).
// Once the state directory is available, no polling is scheduled while Gaming Turbo is off.
// Preserves the measured Gaming Turbo behavior:
//   1. Everyday Express Mode (on home Wi-Fi 192.168.1.1 via en0):
//      - Triggered instantly by macOS SCDynamicStore on State:/Network/Global/IPv4.
//      - Applies the exact 200Mbit/s / 250Kbytes dummynet shaper + Express-Lane bypass,
//        verifying exit status and reading back the loaded anchor rules before reporting ON.
//   2. Gaming Turbo Mode (AWDL awdl0/llw0 down while gaming on home Wi-Fi):
//      - Triggered instantly by kqueue (EVFILT_VNODE) watching RobloxLagGuard's state directory
//        for `game-active` (written by game-mode-watcher) or `force-on` / `disable`.
//      - The user owns every folder on the way to those files, so root refuses a link anywhere in the path,
//        reads only small regular files, and never creates or deletes anything there.
//      - Watches AWDL events via SCDynamicStore, and only while a game is actively running on home Wi-Fi adds
//        a 0.75s in-process check (getifaddrs + watcher PID liveness, no subprocess unless either interface comes up)
//        with rate-limited logging. The check stops completely the moment the game quits.

let homeInterface = "en0"
let homeGateway = "192.168.1.1"
private let anchorName = "com.apple/250.RobloxLagGuard"
private let pipeID = "1"
private let upBandwidth = "200Mbit/s"
private let queueSize = "250Kbytes"

#if CHECK   // booster/check.swift: a scratch folder and stand-in commands
private let expectedUserUID = getuid()
private let stateDir = checkFolder + "/switches", ownFolder = checkFolder, logFile = checkFolder + "/log"
#else
private let expectedUserUID: uid_t = 501
private let userHome: String = {
    guard let user = getpwuid(expectedUserUID) else { exit(1) }      // launchd tries again
    return String(cString: user.pointee.pw_dir)
}()
private let stateDir = "\(userHome)/Library/Application Support/RobloxLagGuard"
private let ownFolder = "/usr/local/libexec/roblox-lag-guard", logFile = "/Library/Logs/RobloxLagGuard.log"
#endif
private let forceFile = "\(stateDir)/force-on"
private let disableFile = "\(stateDir)/disable"
private let gameActiveFile = "\(stateDir)/game-active"
private let logLimit = 512 * 1024       // then the older half goes

private let sysctlSettings: [(String, String)] = [
    ("net.inet.tcp.l4s", "1"),
    ("net.inet.udp.recvspace", "2097152"),
    ("kern.ipc.maxsockbuf", "8388608"),
    ("net.inet.tcp.autorcvbufmax", "6291456"),
    ("net.inet.tcp.autosndbufmax", "2097152"),
    ("net.inet.tcp.pacing", "0"),
    ("net.inet.tcp.tso", "1"),
]

func logTimestamp() -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return f.string(from: Date())
}

/// For root and administrators only: the log tells which games are played and when the user is home.
func note(_ msg: String) {
    func add(_ data: Data, to path: String) -> off_t {
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o640)
        guard fd >= 0 else { return 0 }
        defer { close(fd) }
        _ = fchown(fd, 0, 80)
        _ = fchmod(fd, 0o640)
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        return lseek(fd, 0, SEEK_END)
    }
    guard add(Data("\(logTimestamp()) \(msg)\n".utf8), to: logFile) > logLimit, let all = FileManager.default.contents(atPath: logFile) else { return }
    let half = all.suffix(logLimit / 2), short = logFile + ".new"
    unlink(short)
    _ = add(half.suffix(from: half.firstIndex(of: 10).map { $0 + 1 } ?? half.startIndex), to: short)
    rename(short, logFile)
}

@discardableResult
func runCmd(_ path: String, _ args: [String], stdinText: String? = nil, errorsToo: Bool = false) -> (status: Int32, stdout: String) {
#if CHECK
    return pretend(path, args)
#else
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: path)
    proc.arguments = args
    let outPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errorsToo ? outPipe : FileHandle.nullDevice
    if let text = stdinText {
        let inPipe = Pipe()
        proc.standardInput = inPipe
        do {
            try proc.run()
            if let data = text.data(using: .utf8) {
                try? inPipe.fileHandleForWriting.write(contentsOf: data)
            }
            try? inPipe.fileHandleForWriting.close()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: out, encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    } else {
        do {
            try proc.run()
            let out = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            return (proc.terminationStatus, String(data: out, encoding: .utf8) ?? "")
        } catch {
            return (-1, "")
        }
    }
#endif
}

/// What was there before the booster changed it, so it can be put back. A restart of the Mac undoes the changes by itself,
/// so a record from before one no longer counts.
struct Before {
    static let file = ownFolder + "/before.txt"
    static func bootName() -> String {
        var text = [CChar](repeating: 0, count: 64), size = 64
        return sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 ? String(cString: text) : ""
    }
    private(set) var values: [String: String] = [:]
    init() {
        let lines = ((try? String(contentsOfFile: Before.file, encoding: .utf8)) ?? "").split(separator: "\n").map { $0.split(separator: "=", maxSplits: 1).map(String.init) }
        let read = Dictionary(lines.filter { $0.count == 2 }.map { ($0[0], $0[1]) }, uniquingKeysWith: { $1 })
        let boot = Before.bootName()
        if !boot.isEmpty, read["boot"] == boot { values = read }
    }
    /// Saved at once: a run that is killed cannot save it later.
    subscript(_ key: String) -> String? {
        get { values[key] }
        set {
            values[key] = newValue
            values["boot"] = Before.bootName()
            try? values.map { "\($0)=\($1)\n" }.sorted().joined().write(toFile: Before.file, atomically: true, encoding: .utf8)
        }
    }
}

// Fast in-process interface flag check (ZERO subprocess forks).
func isInterfaceUp(_ name: String) -> Bool {
    var ifap: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifap) == 0, let first = ifap else { return false }
    defer { freeifaddrs(first) }
    var cur: UnsafeMutablePointer<ifaddrs>? = first
    while let ptr = cur {
        let ifa = ptr.pointee
        if let cname = ifa.ifa_name, String(cString: cname) == name {
            return (ifa.ifa_flags & UInt32(IFF_UP)) != 0
        }
        cur = ifa.ifa_next
    }
    return false
}

func currentIPv4Route(_ store: SCDynamicStore?) -> (iface: String?, router: String?) {
#if CHECK
    return pretendRoute
#else
    guard let s = store,
          let dict = SCDynamicStoreCopyValue(s, "State:/Network/Global/IPv4" as CFString) as? [String: Any] else {
        return (nil, nil)
    }
    return (dict["PrimaryInterface"] as? String, dict["Router"] as? String)
#endif
}

func isProcessAlive(_ pid: pid_t) -> Bool {
    if pid <= 1 { return false }
    if kill(pid, 0) == 0 { return true }
    return errno == EPERM
}

func onHomeWiFi(_ store: SCDynamicStore?) -> Bool {
    let route = currentIPv4Route(store)
    return route.iface == homeInterface && route.router == homeGateway
}

// Opens a regular file without following a link anywhere in its path. The caller closes it.
func openRegularFile(_ path: String) -> (fd: Int32, info: stat)? {
    let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { close(fd); return nil }
    return (fd, st)
}

// A switch file counts whether the user or root (sudo touch) made it.
func safeFlagExists(_ path: String) -> Bool {
    guard let file = openRegularFile(path) else { return false }
    defer { close(file.fd) }
    return file.info.st_uid == expectedUserUID || file.info.st_uid == 0
}

func openStateDir() -> Int32 {
    open(stateDir, O_EVTONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
}

// Strip ANSI escape sequences and control characters before writing to root log.
func sanitizeLogLabel(_ raw: String) -> String {
    // Drop ESC[... final-byte ANSI CSI sequences first.
    var stripped = ""
    let scalars = Array(raw.unicodeScalars)
    var i = 0
    while i < scalars.count {
        let s = scalars[i]
        if s.value == 0x1B {
            i += 1
            if i < scalars.count && scalars[i].value == 0x5B { // '['
                i += 1
                while i < scalars.count {
                    let v = scalars[i].value
                    i += 1
                    if v >= 0x40 && v <= 0x7E { break }
                }
            }
            continue
        }
        if s.value >= 0x20 && s.value != 0x7F && !CharacterSet.controlCharacters.contains(s) {
            stripped.unicodeScalars.append(s)
        } else if s == "\t" {
            stripped.append(" ")
        }
        i += 1
    }
    let trimmed = stripped.trimmingCharacters(in: .whitespaces)
    if trimmed.isEmpty { return "game" }
    return String(trimmed.prefix(80))
}

// Only the user's own files are read, so root never copies a line of a root-only file into its log.
func safeReadSmallUserFile(_ path: String, maxBytes: Int = 4096) -> String? {
    guard let (fd, st) = openRegularFile(path) else { return nil }
    defer { close(fd) }
    guard st.st_uid == expectedUserUID, st.st_size > 0, st.st_size <= off_t(maxBytes) else { return nil }

    var buf = [UInt8](repeating: 0, count: Int(st.st_size))
    let n = read(fd, &buf, buf.count)
    guard n > 0 else { return nil }
    return String(bytes: buf[0..<n], encoding: .utf8)
}

func readActiveGameReason() -> String? {
    if safeFlagExists(forceFile) {
        return "manual force-on"
    }
    guard let text = safeReadSmallUserFile(gameActiveFile) else {
        return nil
    }
    var watcherPid: pid_t = 0
    var gameName = "game"
    for line in text.split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: "=", maxSplits: 1)
        guard parts.count == 2 else { continue }
        if parts[0] == "pid", let p = pid_t(parts[1].trimmingCharacters(in: .whitespaces)) {
            watcherPid = p
        } else if parts[0] == "game" {
            gameName = sanitizeLogLabel(String(parts[1]))
        }
    }
    // A file that names no living watcher is stale or broken. The watcher replaces or removes it when it starts.
    return isProcessAlive(watcherPid) ? gameName : nil
}

final class GamingNetGuard {
    private var store: SCDynamicStore?
    private var dirSource: DispatchSourceFileSystemObject?
    private var awdlTimer: DispatchSourceTimer?

    private var shaperOn = false
    private var gameOn = false
    private var activeGameLabel = ""

    // Rate-limit repeated AWDL suppression logs (max once per 30s if macOS fights back).
    private var lastAwdlLogTime: Date?
    private var suppressedAwdlLogCount = 0
    private var isReconciling = false
    private var pendingReconcile = false

    private var before = Before()
    private var settingsOn = false

    private func setting(_ key: String) -> String {
        runCmd("/usr/sbin/sysctl", ["-n", key]).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func applySysctls() {
        guard !settingsOn else { return }
        settingsOn = true
        for (k, v) in sysctlSettings {
            let now = setting(k)
            guard now != v else { continue }
            if before[k] == nil, !now.isEmpty { before[k] = now }
            _ = runCmd("/usr/sbin/sysctl", ["-w", "\(k)=\(v)"])
        }
    }

    func restoreSysctls() {
        settingsOn = false
        for (k, v) in sysctlSettings {
            guard let old = before[k] else { continue }
            // Somebody else's later change is left alone.
            if setting(k) == v { _ = runCmd("/usr/sbin/sysctl", ["-w", "\(k)=\(old)"]) }
            before[k] = nil
        }
    }

    /// The packet filter stays on while anyone holds it. This holds it for the booster; `releaseFilter` lets go.
    func holdFilter() -> Int32 {
        if !runCmd("/sbin/pfctl", ["-s", "info"]).stdout.contains("Status: Enabled") { before["pf"] = nil }
        if before["pf"] != nil { return 0 }
        let res = runCmd("/sbin/pfctl", ["-E"], errorsToo: true)
        before["pf"] = res.stdout.split(separator: "\n").first { $0.hasPrefix("Token : ") }.map { String($0.dropFirst(8)) }
        return res.status
    }

    func releaseFilter() {
        guard let token = before["pf"] else { return }
        _ = runCmd("/sbin/pfctl", ["-q", "-X", token])
        before["pf"] = nil
    }

    /// Traffic sent to a pipe that is gone would be lost, so the pipe stays if its rules could not be cleared.
    func clearLimit() {
        if runCmd("/sbin/pfctl", ["-q", "-a", anchorName, "-F", "all"]).status == 0 {
            _ = runCmd("/usr/sbin/dnctl", ["-q", "pipe", "delete", pipeID])
        } else {
            note("the rules of the limit could not be cleared, so its pipe stays")
        }
    }

    func rollbackShaperOnFailure() {
        clearLimit()
        releaseFilter()
        shaperOn = false
    }

    func enableShaper() {
        let dnRes = runCmd("/usr/sbin/dnctl", ["pipe", pipeID, "config", "bw", upBandwidth, "queue", queueSize, "noerror"])
        if dnRes.status != 0 {
            note("SHAPER FAILED: dnctl pipe config exited \(dnRes.status)")
            rollbackShaperOnFailure()
            return
        }

        let anchors = runCmd("/sbin/pfctl", ["-s", "Anchors"]).stdout
        if !anchors.contains("com.apple") {
            // Loading the standard rules throws out whatever is there, such as a VPN's, so only when nothing is.
            guard ["rules", "nat"].allSatisfy({ runCmd("/sbin/pfctl", ["-s", $0]).stdout.isEmpty }), anchors.isEmpty else {
                note("SHAPER FAILED: another program's packet filter rules are in use; left alone")
                rollbackShaperOnFailure()
                return
            }
            let pfConf = runCmd("/sbin/pfctl", ["-q", "-f", "/etc/pf.conf"])
            if pfConf.status != 0 {
                note("SHAPER FAILED: pfctl -f /etc/pf.conf exited \(pfConf.status)")
                rollbackShaperOnFailure()
                return
            }
        }

        let rules = """
        dummynet out quick on \(homeInterface) proto udp from any to any port { 443, 22000, 22067 } pipe \(pipeID)
        dummynet out quick on \(homeInterface) proto udp from any port { 22000, 22067 } to any pipe \(pipeID)
        no dummynet out quick on \(homeInterface) proto { icmp, icmp6 } all
        no dummynet out quick on \(homeInterface) proto udp all
        no dummynet out quick on \(homeInterface) proto tcp from any to any port { 53, 853, 25565 }
        no dummynet out quick on \(homeInterface) proto tcp all flags S/SA
        dummynet out quick on \(homeInterface) all pipe \(pipeID)

        """
        let loadRes = runCmd("/sbin/pfctl", ["-q", "-a", anchorName, "-f", "-"], stdinText: rules)
        if loadRes.status != 0 {
            note("SHAPER FAILED: pfctl load anchor \(anchorName) exited \(loadRes.status)")
            rollbackShaperOnFailure()
            return
        }

        let held = holdFilter()
        if held != 0 {
            note("SHAPER FAILED: pfctl -E exited \(held)")
            rollbackShaperOnFailure()
            return
        }

        // Verify the dummynet anchor rules, pipe, and PF status actually loaded before reporting ON.
        let verifyRules = runCmd("/sbin/pfctl", ["-a", anchorName, "-s", "dummynet"]).stdout
        let verifyPipe = runCmd("/usr/sbin/dnctl", ["pipe", "show"]).stdout
        let verifyInfo = runCmd("/sbin/pfctl", ["-s", "info"]).stdout
        let rulesLoaded = verifyRules.contains("pipe \(pipeID)")
        let pipeLoaded = verifyPipe.contains("0000\(pipeID):")
        let pfEnabled = verifyInfo.contains("Status: Enabled")
        guard rulesLoaded, pipeLoaded, pfEnabled else {
            note("SHAPER FAILED: verification failed (rulesLoaded=\(rulesLoaded), pipeLoaded=\(pipeLoaded), pfEnabled=\(pfEnabled))")
            rollbackShaperOnFailure()
            return
        }

        shaperOn = true
        note("SHAPER ON (\(upBandwidth), queue \(queueSize), Express-Lane bypass active on \(homeInterface))")
    }

    func disableShaper(reason: String? = nil) {
        clearLimit()
        releaseFilter()
        shaperOn = false
        note("SHAPER OFF (no cap)")
        if let reason = reason {
            note(reason)
        }
    }

    func awdlDisable() {
        _ = runCmd("/sbin/ifconfig", ["awdl0", "down"])
        _ = runCmd("/sbin/ifconfig", ["llw0", "down"])
    }

    func awdlRestore() {
        _ = runCmd("/sbin/ifconfig", ["awdl0", "up"])
        _ = runCmd("/sbin/ifconfig", ["llw0", "up"])
    }

    func logAwdlResuppressed(_ label: String) {
        let now = Date()
        if let last = lastAwdlLogTime, now.timeIntervalSince(last) < 30.0 {
            suppressedAwdlLogCount += 1
            return
        }
        let extra = suppressedAwdlLogCount > 0 ? " (+\(suppressedAwdlLogCount) suppressed in last 30s)" : ""
        suppressedAwdlLogCount = 0
        lastAwdlLogTime = now
        note("AWDL came back up during \(label); suppressed immediately\(extra)")
    }

    func startActiveGameAwdlGuard() {
        guard awdlTimer == nil else { return }
        // Runs ONLY while a game is open on home Wi-Fi; uses in-process getifaddrs + watcher PID check.
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + .milliseconds(750), repeating: .milliseconds(750), leeway: .milliseconds(150))
        t.setEventHandler { [weak self] in
            guard let self = self, self.gameOn else { return }
            // Recheck watcher PID liveness so a dead watcher cannot leave Turbo stuck ON.
            guard let currentReason = readActiveGameReason() else {
                self.reconcile()
                return
            }
            self.activeGameLabel = currentReason
            if isInterfaceUp("awdl0") || isInterfaceUp("llw0") {
                self.awdlDisable()
                self.logAwdlResuppressed(self.activeGameLabel)
            }
        }
        t.resume()
        awdlTimer = t
    }

    func stopActiveGameAwdlGuard() {
        awdlTimer?.cancel()
        awdlTimer = nil
        lastAwdlLogTime = nil
        suppressedAwdlLogCount = 0
    }

    // A run that was killed cannot tidy up, and a new run does not know what it left. Called once, before the first reconcile.
    func clearLeftovers() {
        let everythingOff = safeFlagExists(disableFile) || !onHomeWiFi(store)
        if everythingOff, runCmd("/sbin/pfctl", ["-a", anchorName, "-s", "dummynet"]).stdout.contains("pipe \(pipeID)") {
            disableShaper(reason: "Startup: removed the limit an earlier run left on")
        }
        if everythingOff { releaseFilter() }
        if everythingOff || readActiveGameReason() == nil, !isInterfaceUp("awdl0") || !isInterfaceUp("llw0") {
            awdlRestore()
            note("Startup: restored AWDL")
        }
    }

    func reconcile() {
        if isReconciling {
            pendingReconcile = true
            return
        }
        isReconciling = true
        defer {
            isReconciling = false
            if pendingReconcile {
                pendingReconcile = false
                DispatchQueue.main.async { [weak self] in
                    self?.reconcile()
                }
            }
        }

        let disabled = safeFlagExists(disableFile)
        if disabled {
            restoreSysctls()
            if shaperOn { disableShaper() }
            if gameOn {
                stopActiveGameAwdlGuard()
                awdlRestore()
                gameOn = false
                activeGameLabel = ""
                note("GAMING TURBO OFF (disabled switch)")
            }
            return
        }

        applySysctls()
        if onHomeWiFi(store) {
            if !shaperOn {
                enableShaper()
            }
            if let gameReason = readActiveGameReason() {
                if !gameOn {
                    awdlDisable()
                    gameOn = true
                    activeGameLabel = gameReason
                    startActiveGameAwdlGuard()
                    note("GAMING TURBO ON (\(gameReason)) — AWDL down (event-driven guard)")
                } else {
                    activeGameLabel = gameReason
                    if isInterfaceUp("awdl0") || isInterfaceUp("llw0") {
                        awdlDisable()
                        logAwdlResuppressed(gameReason)
                    }
                }
            } else if gameOn {
                stopActiveGameAwdlGuard()
                awdlRestore()
                gameOn = false
                activeGameLabel = ""
                note("GAMING TURBO OFF — AWDL restored (Everyday Express Mode remains active)")
            }
        } else {
            if shaperOn {
                disableShaper(reason: "Left home Wi-Fi; shaper auto-disabled")
            }
            if gameOn {
                stopActiveGameAwdlGuard()
                awdlRestore()
                gameOn = false
                activeGameLabel = ""
                note("GAMING TURBO OFF — left home Wi-Fi; AWDL restored")
            }
        }
    }

    func armDirectoryWatcher() {
        // Cancel previous source cleanly; its cancel handler is the SOLE owner that closes the fd (no double-close).
        if let existing = dirSource {
            dirSource = nil
            existing.cancel()
        }

        // A folder made by root would lock the user's watcher out, so wait until the watcher has made it.
        let fd = openStateDir()
        guard fd >= 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                guard let self = self else { return }
                self.armDirectoryWatcher()
                if self.dirSource != nil { self.reconcile() }   // files may have arrived before the watch began
            }
            return
        }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .attrib, .rename, .delete],
            queue: .main
        )
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            let flags = src.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.armDirectoryWatcher()
            }
            self.reconcile()
        }
        src.setCancelHandler {
            close(fd)
        }
        dirSource = src
        src.resume()
    }

    func setupDynamicStore() {
        var ctx = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: SCDynamicStoreCallBack = { _, _, info in
            guard let info = info else { return }
            let guardObj = Unmanaged<GamingNetGuard>.fromOpaque(info).takeUnretainedValue()
            guardObj.reconcile()
        }
        guard let sc = SCDynamicStoreCreate(nil, "com.local.roblox-lag-guard" as CFString, callback, &ctx) else {
            return
        }
        store = sc
        let keys: [CFString] = [
            "State:/Network/Global/IPv4" as CFString,
            "State:/Network/Interface/awdl0/Link" as CFString,
            "State:/Network/Interface/awdl0/IPv6" as CFString,
        ]
        SCDynamicStoreSetNotificationKeys(sc, keys as CFArray, nil)
        SCDynamicStoreSetDispatchQueue(sc, DispatchQueue.main)
    }

    func putBack() {
        stopActiveGameAwdlGuard()
        if shaperOn { disableShaper() }
        if gameOn { awdlRestore() }
        restoreSysctls()
    }

    /// Not straight away: until dispatchMain() runs, a wait for a command lets other events in, which would find this half done.
    func begin() {
        DispatchQueue.main.async { [self] in
            clearLeftovers()
            reconcile()
        }
    }

    func start() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let termSrc = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        let intSrc = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        let shutdown: () -> Void = { [weak self] in
            self?.putBack()
            note("GamingNetGuard stopped cleanly")
            exit(0)
        }
        termSrc.setEventHandler(handler: shutdown)
        intSrc.setEventHandler(handler: shutdown)
        termSrc.resume()
        intSrc.resume()

        setupDynamicStore()
        armDirectoryWatcher()
        note("GamingNetGuard started (event-driven, zero idle polling)")

        begin()
        dispatchMain()
    }
}

#if CHECK
checkBooster()
#else
if CommandLine.arguments.contains("--status") {
    let sc = SCDynamicStoreCreate(nil, "gaming-net-guard-status" as CFString, nil, nil)
    let route = currentIPv4Route(sc)
    let disabled = safeFlagExists(disableFile)
    let game = readActiveGameReason()
    print("PrimaryInterface=\(route.iface ?? "none") Router=\(route.router ?? "none") onHomeWiFi=\(onHomeWiFi(sc))")
    print("disabled=\(disabled) activeGame=\(game ?? "none") awdl0Up=\(isInterfaceUp("awdl0")) llw0Up=\(isInterfaceUp("llw0"))")
    exit(0)
}

let netGuard = GamingNetGuard()
netGuard.start()
#endif
