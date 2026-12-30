import AppKit
import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// Keeps the Mac and its screens awake while the Dell is connected; with "Only when plugged in", only on power.
// macOS reports every change, nothing is polled.

private let targetDisplayMatch = "DELL S2725QS"

func isOnACPower() -> Bool {
    guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else {
        return false
    }
    guard let src = IOPSGetProvidingPowerSourceType(snap)?.takeUnretainedValue() as String? else {
        return false
    }
    return src == kIOPMACPowerKey
}

func connectedScreenNames() -> [String] {
    NSScreen.screens.map { $0.localizedName }
}

func isDellConnected() -> Bool {
    connectedScreenNames().contains { $0.localizedCaseInsensitiveContains(targetDisplayMatch) }
}

private func powerSourceChangedCallback(_ context: UnsafeMutableRawPointer?) {
    guard let context = context else { return }
    let controller = Unmanaged<StayAwakeDell>.fromOpaque(context).takeUnretainedValue()
    DispatchQueue.main.async {
        controller.reconcile(reason: "power-change")
    }
}

final class StayAwakeDell {
    var enabled = false
    /// Set by the app before start().
    var onlyPluggedIn = true
    private var observing = false
    private var displayAssertionID: IOPMAssertionID?
    private var systemAssertionID: IOPMAssertionID?
    private var powerRunLoopSource: CFRunLoopSource?

    private var anyHolding: Bool {
        displayAssertionID != nil || systemAssertionID != nil
    }

    var keepsScreenOn: Bool { displayAssertionID != nil }

    private var fullyHolding: Bool {
        displayAssertionID != nil && systemAssertionID != nil
    }

    func acquireAssertions() {
        let reason = "Keep awake while \(targetDisplayMatch) is connected" as CFString
        if displayAssertionID == nil {
            var id: IOPMAssertionID = 0
            let kr = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if kr == kIOReturnSuccess {
                displayAssertionID = id
            } else {
                log("ERROR: failed to create display sleep assertion (kr=\(kr))")
            }
        }
        if systemAssertionID == nil {
            var id: IOPMAssertionID = 0
            let kr = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason,
                &id
            )
            if kr == kIOReturnSuccess {
                systemAssertionID = id
            } else {
                log("ERROR: failed to create system sleep assertion (kr=\(kr))")
            }
        }
    }

    func releaseAssertions() {
        if let id = displayAssertionID {
            _ = IOPMAssertionRelease(id)
            displayAssertionID = nil
        }
        if let id = systemAssertionID {
            _ = IOPMAssertionRelease(id)
            systemAssertionID = nil
        }
    }

    func reconcile(reason: String) {
        let onAC = isOnACPower()
        let dell = isDellConnected()
        let wantHold = enabled && dell && (onAC || !onlyPluggedIn)

        if wantHold && !fullyHolding {
            let wasHolding = anyHolding
            acquireAssertions()
            if fullyHolding {
                log("STAY AWAKE ON [\(reason)] (onAC=\(onAC), dell=\(dell))")
            } else if anyHolding && !wasHolding {
                log("STAY AWAKE PARTIAL [\(reason)] (display=\(displayAssertionID != nil), system=\(systemAssertionID != nil)) — will retry missing lock on next event")
            }
        } else if !wantHold && anyHolding {
            releaseAssertions()
            log("STAY AWAKE OFF [\(reason)] (onAC=\(onAC), dell=\(dell)) — normal sleep allowed")
        }
    }

    func start() {
        enabled = true
        guard !observing else { reconcile(reason: "settings"); return }
        observing = true

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconcile(reason: "display-change")
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconcile(reason: "wake")
        }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource(powerSourceChangedCallback, ctx)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
            powerRunLoopSource = src
        }

        reconcile(reason: "startup")
    }

    func stop() {
        enabled = false
        reconcile(reason: "switched off")
    }
}
