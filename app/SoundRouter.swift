// Sends sound to a monitor or TV instead of the Mac's own speakers.
import Foundation
import CoreAudio

private let system = AudioObjectID(kAudioObjectSystemObject)
private let output = kAudioHardwarePropertyDefaultOutputDevice
private let alerts = kAudioHardwarePropertyDefaultSystemOutputDevice
private let dellName = "DELL S2725QS"

private func address(_ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: key, mScope: scope, mElement: kAudioObjectPropertyElementMain)
}
private func number(_ id: AudioObjectID, _ key: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32? {
    var a = address(key, scope), value: UInt32 = 0, size: UInt32 = 4
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &value) == noErr else { return nil }
    return value
}
private func string(_ id: AudioObjectID, _ key: AudioObjectPropertySelector) -> String? {
    var a = address(key), ref: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout.size(ofValue: ref))
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &ref) == noErr else { return nil }
    return ref?.takeRetainedValue() as String?
}
private func devices() -> [SoundDevice]? {
    var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return nil }
    var list = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    guard !list.isEmpty, AudioObjectGetPropertyData(system, &a, 0, nil, &size, &list) == noErr else { return nil }
    return list.prefix(Int(size) / 4).compactMap { id in string(id, kAudioDevicePropertyDeviceUID).map { SoundDevice(number: id, uid: $0, name: string(id, kAudioObjectPropertyName) ?? "") } }
}
/// A monitor or TV that takes sound. AirPlay, virtual and combined devices, Hotbar's own too, are of another kind.
private func isScreen(_ device: SoundDevice) -> Bool {
    let transport = number(device.number, kAudioDevicePropertyTransportType)
    return (transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort)
        && number(device.number, kAudioDevicePropertyDeviceIsAlive) == 1
        && number(device.number, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioDevicePropertyScopeOutput) == 1
}

/// A screen that comes back may get a new number, and an old number may go to another device. So all of it must match.
struct SoundDevice: Equatable { let number: AudioObjectID, uid: String, name: String }

/// Sound leaves only the Mac's own speakers, and only when a screen appears, when Hotbar starts, or when the output in use goes away.
/// At any other time the speakers are the user's own choice.
struct SoundRule {
    static let speakers = "BuiltInSpeakerDevice"
    private var screens: [SoundDevice] = []     // the one that appeared last is last
    private var used: SoundDevice?              // the last output that was not the speakers, until they have settled
    private var onSpeakers = false              // at the last look
    private var due = false                     // one of the three moments has come

    /// Where sound should go now, if anywhere. `settled` is false right after a change: macOS may not be done, so it only takes note.
    mutating func look(all: [SoundDevice], screens now: [SoundDevice], output: AudioObjectID?, settled: Bool) -> SoundDevice? {
        let new = now.filter { !screens.contains($0) }
        // Of several at once, the Dell counts as the last, otherwise the first in macOS's list.
        screens = screens.filter(now.contains) + new.filter { $0.name != dellName }.reversed() + new.filter { $0.name == dellName }
        if !new.isEmpty { due = true }
        if let was = used, !all.contains(was) { used = nil; due = true }
        guard let output = all.first(where: { $0.number == output }) else { return nil }
        guard output.uid == SoundRule.speakers else { used = output; onSpeakers = false; return nil }
        // From an output that is still here to the speakers: the user's choice, also over a screen that came just before.
        if !onSpeakers, used != nil, new.isEmpty { due = false }
        onSpeakers = true
        // Unless macOS says a moment later that the output is gone, as it may with headphones.
        guard settled else { return nil }
        used = nil
        return due ? screens.last : nil
    }
    mutating func done() { due = false }
}

/// Checks the rule with made-up devices, one story for each thing the user may do. Nil when all is well, otherwise the story that went wrong.
func checkSoundRouting() -> String? {
    let mac = SoundDevice(number: 80, uid: SoundRule.speakers, name: "MacBook Pro Speakers"), dell = SoundDevice(number: 82, uid: "D", name: dellName), tv = SoundDevice(number: 91, uid: "T", name: "TV")
    let ears = SoundDevice(number: 95, uid: "E", name: "Headphones"), phone = SoundDevice(number: 96, uid: "P", name: "iPhone Microphone")
    let dellAgain = SoundDevice(number: 97, uid: "D", name: dellName), tvOnDellsNumber = SoundDevice(number: 82, uid: "T", name: "TV")
    typealias Step = (here: [SoundDevice], output: SoundDevice?, settled: Bool, want: SoundDevice?)
    let stories: [(String, [Step])] = [
        ("a TV is connected, then the user picks the speakers and an iPhone comes near", [([mac], mac, true, nil), ([mac, tv], mac, false, nil), ([mac, tv], mac, true, tv), ([mac, tv], tv, true, nil), ([mac, tv], mac, true, nil), ([mac, tv, phone], mac, true, nil), ([mac, tv], mac, true, nil)]),
        ("Hotbar starts with the Dell connected", [([mac, dell], mac, true, dell)]),
        ("Hotbar starts with two screens", [([mac, tv, dell], mac, true, dell)]),
        ("Hotbar starts with headphones in use, then they are pulled out", [([mac, dell, ears], ears, true, nil), ([mac, dell], mac, false, nil), ([mac, dell], mac, true, dell)]),
        ("macOS names the speakers before the headphones are gone", [([mac, dell, ears], ears, true, nil), ([mac, dell, ears], mac, false, nil), ([mac, dell], mac, false, nil), ([mac, dell], mac, true, dell)]),
        ("The user picks the speakers and later pulls out the headphones", [([mac, dell, ears], ears, true, nil), ([mac, dell, ears], mac, true, nil), ([mac, dell], mac, true, nil)]),
        ("AirPods take over by themselves while the TV is connected", [([mac], mac, true, nil), ([mac, tv], mac, false, nil), ([mac, tv, ears], ears, false, nil), ([mac, tv, ears], ears, true, nil), ([mac, tv, ears], mac, true, nil)]),
        ("the TV comes while AirPods are in use, and the user picks the speakers at once", [([mac, ears], ears, true, nil), ([mac, tv, ears], ears, false, nil), ([mac, tv, ears], mac, false, nil), ([mac, tv, ears], mac, true, nil)]),
        ("the TV comes while AirPods are in use, and they go at once", [([mac, ears], ears, true, nil), ([mac, tv, ears], ears, false, nil), ([mac, tv, ears], mac, false, nil), ([mac, tv], mac, false, nil), ([mac, tv], mac, true, tv)]),
        ("macOS picks the TV by itself, and the user goes straight back", [([mac], mac, true, nil), ([mac, tv], mac, false, nil), ([mac, tv], tv, false, nil), ([mac, tv], mac, true, nil)]),
        ("The user picks the speakers, and the TV comes at once", [([mac, ears], ears, true, nil), ([mac, ears], mac, false, nil), ([mac, tv, ears], mac, false, nil), ([mac, tv, ears], mac, true, tv)]),
        ("the TV comes after the Dell and goes again", [([mac, dell], dell, true, nil), ([mac, tv, dell], mac, true, tv), ([mac, tv, dell], tv, true, nil), ([mac, dell], mac, true, dell)]),
        ("the Dell flickers and gets a new number", [([mac, dell], dell, true, nil), ([mac, dellAgain], mac, true, dellAgain)]),
        ("the Dell flickers and keeps its number", [([mac, dell], mac, true, dell), ([mac, dell], dell, true, nil), ([mac, dell], mac, true, nil), ([mac], mac, false, nil), ([mac, dell], mac, true, dell)]),
        ("a TV gets the number the Dell had", [([mac, dell], dell, true, nil), ([mac, dell], mac, true, nil), ([mac, tvOnDellsNumber], mac, true, tvOnDellsNumber)]),
        ("there is no output for a while", [([mac, dell], nil, true, nil), ([mac, dell], mac, true, dell)]),
        ("no screen", [([mac, ears], mac, true, nil), ([mac], mac, true, nil), ([], nil, true, nil)]),
    ]
    for (story, steps) in stories {
        var rule = SoundRule()
        for (n, s) in steps.enumerated() {
            let to = rule.look(all: s.here, screens: s.here.filter { [dell, tv].map(\.name).contains($0.name) }, output: s.output?.number, settled: s.settled)
            if to != s.want { return "\(story), step \(n + 1): to \(to?.name ?? "nowhere") instead of \(s.want?.name ?? "nowhere")" }
            if to != nil { rule.done() }
        }
    }
    return nil
}

private func selectDevice(_ id: AudioObjectID, for key: AudioObjectPropertySelector) -> Bool {
    var a = address(key), value = id
    return AudioObjectSetPropertyData(system, &a, 0, nil, 4, &value) == noErr
}

final class SoundRouter {
    private var enabled = false
    private var observed = Set<AudioObjectPropertySelector>()
    private var rule = SoundRule()
    private var generation = 0

    func start() {
        guard !enabled else { return }
        enabled = true
        rule = SoundRule()
        for key in [kAudioHardwarePropertyDevices, output] where !observed.contains(key) {
            var a = address(key)
            if AudioObjectAddPropertyListenerBlock(system, &a, .main, { [weak self] _, _ in self?.changed() }) == noErr { observed.insert(key) }
        }
        changed()
    }
    func stop() { enabled = false; generation += 1 }

    private func changed() {
        guard enabled else { return }
        generation += 1
        let ticket = generation
        // Observe disappearance immediately, even on a quick unplug and replug.
        _ = look(settled: false)
        // Let Core Audio finish enumerating devices and restoring headphone routes.
        for delay in [0.8, 2.0, 5.0] { attempt(ticket, after: delay) }
    }
    private func attempt(_ ticket: Int, after delay: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            guard ticket == generation else { return }
            // A monitor that was unplugged while it was loud is turned down first.
            if dc_sound_calm() { attempt() } else { attempt(ticket, after: 1) }
        }
    }
    private func look(settled: Bool) -> SoundDevice? {
        guard let all = devices() else { return nil }
        return rule.look(all: all, screens: all.filter(isScreen), output: number(system, output), settled: settled)
    }

    private func attempt() {
        guard let target = look(settled: true), let source = number(system, output),
              string(source, kAudioDevicePropertyDeviceUID) == SoundRule.speakers, isScreen(target) else { return }
        let alertsFollow = number(system, alerts) == source
        guard selectDevice(target.number, for: output) else { return }
        rule.done()
        if alertsFollow, number(system, alerts) == source, number(system, output) == target.number,
           number(target.number, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, kAudioDevicePropertyScopeOutput) == 1 {
            _ = selectDevice(target.number, for: alerts)
        }
    }
}
