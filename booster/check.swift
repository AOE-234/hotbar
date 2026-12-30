// Checks for booster.swift, on a pretend Mac: no command is run and nothing outside a scratch folder is touched.
// booster/check.zsh builds the two together with -D CHECK. None of this is in the real booster.
import Darwin
import Foundation

let checkFolder: String = {
    let made = FileManager.default.temporaryDirectory.appendingPathComponent("booster-check-\(getpid())").path
    try! FileManager.default.createDirectory(atPath: made + "/switches", withIntermediateDirectories: true)
    return String(cString: realpath(made, nil)!)     // the booster refuses links on the way
}()
var pretendRoute: (iface: String?, router: String?) = (homeInterface, homeGateway)

/// The parts of a Mac the booster changes, with macOS's own values at first.
struct PretendMac {
    var settings = ["net.inet.tcp.l4s": "0", "net.inet.udp.recvspace": "786896", "kern.ipc.maxsockbuf": "8388608", "net.inet.tcp.autorcvbufmax": "4194304",
                    "net.inet.tcp.autosndbufmax": "4194304", "net.inet.tcp.pacing": "1", "net.inet.tcp.tso": "1"]
    var holders = Set<String>(), next = 100        // who keeps the packet filter on
    var rules = "anchor \"com.apple/*\" all\n", anchors = "  com.apple\n"
    var limit = false, pipe = false, reloaded = false, stuck = false      // stuck: rules cannot be cleared
}
var mac = PretendMac()
var meanwhile: (() -> Void)?       // happens once, after the next command has answered and before it has ended
func pretend(_ path: String, _ args: [String]) -> (status: Int32, stdout: String) {
    defer { if let m = meanwhile { meanwhile = nil; m() } }
    switch (path.split(separator: "/").last!, args) {
    case ("sysctl", let a) where a[0] == "-n": return (0, mac.settings[a[1]]! + "\n")
    case ("sysctl", let a): let p = a[1].split(separator: "=").map(String.init); mac.settings[p[0]] = p[1]
    case ("dnctl", let a): if a.contains("config") { mac.pipe = true } else if a.contains("delete") { mac.pipe = false } else { return (0, mac.pipe ? "00001: 200.000 Mbit/s\n" : "") }
    case ("pfctl", ["-s", "Anchors"]): return (0, mac.anchors)
    case ("pfctl", ["-s", "rules"]), ("pfctl", ["-s", "nat"]): return (0, mac.rules)
    case ("pfctl", ["-s", "info"]): return (0, mac.holders.isEmpty ? "Status: Disabled\n" : "Status: Enabled for 0 days\n")
    case ("pfctl", let a) where a.contains("/etc/pf.conf"): mac.reloaded = true; mac.anchors = "  com.apple\n"; mac.rules = "anchor\n"
    case ("pfctl", let a) where a.contains("-E"): mac.next += 1; mac.holders.insert("\(mac.next)"); return (0, a.contains("-q") ? "" : "pf enabled\nToken : \(mac.next)\n")
    case ("pfctl", let a) where a.contains("-X"): mac.holders.remove(a.last!)
    case ("pfctl", let a) where a.contains("-F"): if mac.stuck { return (1, "") }; mac.limit = false
    case ("pfctl", let a) where a.contains("-f"): mac.limit = true
    case ("pfctl", let a) where a.contains("dummynet"): return (0, mac.limit ? "dummynet out quick on \(homeInterface) all pipe 1\n" : "")
    case ("ifconfig", _): break
    default: print("FAIL booster: unexpected command \(path) \(args)"); exit(1)
    }
    return (0, "")
}

func checkBooster() -> Never {
    let a = CommandLine.arguments       // from check.zsh: what Settings would offer, by the app's own rule
    if a.count == 5, a[1] == "offer" { print(BoosterNeed(have: a[2], new: a[3], gone: BoosterNeed.gone(Int32(a[4])!)).rawValue); exit(0) }
    var bad = false
    func expect(_ ok: Bool, _ what: String) { if !ok { print("FAIL booster: \(what)"); bad = true } }
    let fm = FileManager.default, off = checkFolder + "/switches/disable", record = checkFolder + "/before.txt", log = checkFolder + "/log"
    func again(off isOff: Bool, _ m: PretendMac = PretendMac()) { mac = m; try? fm.removeItem(atPath: record); try? fm.removeItem(atPath: off); if isOff { fm.createFile(atPath: off, contents: nil) } }
    func begin() -> GamingNetGuard { let g = GamingNetGuard(); g.clearLeftovers(); g.reconcile(); return g }
    let own = PretendMac().settings

    again(off: true); _ = begin()
    expect(mac.settings == own, "settings were changed although it is switched off")

    again(off: false); var g = begin()
    expect(mac.settings["net.inet.tcp.l4s"] == "1" && mac.limit && mac.holders.count == 1, "it did not switch on")
    fm.createFile(atPath: off, contents: nil); g.reconcile()
    expect(mac.settings == own, "settings were not put back when switched off")
    expect(mac.holders.isEmpty && !mac.limit, "the packet filter stayed on when switched off")

    again(off: false); g = begin(); g.putBack()
    expect(mac.settings == own && mac.holders.isEmpty, "a normal stop did not put everything back")

    again(off: false); _ = begin(); g = begin(); g.putBack()      // the first run was killed
    expect(mac.settings == own && mac.holders.isEmpty, "after a killed run the old state was lost")

    again(off: false); g = begin(); mac.settings["net.inet.tcp.pacing"] = "7"; g.putBack()
    expect(mac.settings["net.inet.tcp.pacing"] == "7", "somebody else's change was undone")

    again(off: false); g = begin(); mac.stuck = true; g.putBack()
    expect(mac.limit && mac.pipe && mac.holders.isEmpty, "the pipe was deleted while rules still send traffic to it")

    var shared = PretendMac(); shared.holders = ["5"]
    again(off: false, shared); g = begin(); g.putBack()
    expect(mac.holders == ["5"], "the packet filter was taken from another program")

    again(off: false); try! "boot=another\nnet.inet.tcp.l4s=9\npf=5\n".write(toFile: record, atomically: true, encoding: .utf8)
    g = begin(); g.putBack()
    expect(mac.settings == own, "a record from before a restart was used")

    // The network arrives during the very first command. Waiting for a command runs the main loop, as here.
    again(off: false); let home = pretendRoute; pretendRoute = (nil, nil); g = GamingNetGuard()
    meanwhile = { pretendRoute = home; DispatchQueue.main.async { g.reconcile() }; RunLoop.main.run(until: Date() + 0.05) }
    g.begin(); RunLoop.main.run(until: Date() + 0.2)
    expect(mac.limit && mac.holders.count == 1, "the start was interrupted: the limit is on, the packet filter is not held")

    var vpn = PretendMac(); vpn.anchors = ""; vpn.rules = "block drop all\n"
    again(off: false, vpn); _ = begin()
    expect(!mac.reloaded, "another program's filter rules were thrown out")
    var bare = PretendMac(); bare.anchors = ""; bare.rules = ""
    again(off: false, bare); _ = begin()
    expect(mac.reloaded && mac.limit, "it did not start on a Mac without any filter rules")

    try? fm.removeItem(atPath: log)
    try! Data(String(repeating: "an old line of the log\n", count: 23_500).utf8).write(to: URL(fileURLWithPath: log))
    chmod(log, 0o644)
    note("the newest line")
    let size = (try! fm.attributesOfItem(atPath: log)[.size]) as! Int, text = try! String(contentsOfFile: log, encoding: .utf8)
    expect(size < 300_000 && size > 200_000, "the log has no limit")
    expect(text.hasPrefix("an old line") && text.hasSuffix("the newest line\n"), "the log lost its end")
    expect((try! fm.attributesOfItem(atPath: log)[.posixPermissions]) as! Int == 0o640, "every account can read the log")

    try? fm.removeItem(atPath: checkFolder)
    print(bad ? "booster has faults" : "booster ok")
    exit(bad ? 1 : 0)
}
