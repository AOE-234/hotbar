// Whether Hotbar ends when a signal asks for it.
import AppKit

enum Ending {
    /// One look at what was asked, 64 at most, so that a flood cannot hold the app up: the rest wakes it again.
    /// `ends` comes after the reading: whoever found the pipe full had said so before.
    static func look(_ pipe: Int32) -> (asked: [DCSignal], ends: Bool) {
        var asked: [DCSignal] = [], s = DCSignal()
        while asked.count < 64, read(pipe, &s, MemoryLayout<DCSignal>.size) == MemoryLayout<DCSignal>.size { asked.append(s) }
        return (asked, dc_must_end())
    }

    private static var source: DispatchSourceRead?
    static func listen() {
        let pipe = dc_signals()
        guard pipe >= 0 else { return }     // then a signal ends Hotbar at once, and the guard brings the screen back
        source = DispatchSource.makeReadSource(fileDescriptor: pipe, queue: .main)
        source?.setEventHandler {
            let (asked, ends) = look(pipe)
            for s in asked { log("asked to end by process \(s.pid) (user \(s.uid), signal \(s.number)), \(dc_obeys(s) ? "obeyed" : "not obeyed")") }
            if ends { NSApp.terminate(nil) }
        }
        source?.resume()
    }
}
