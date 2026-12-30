import SwiftUI

struct SettingsView: View {
    @Bindable var model: Model
    var height: CGFloat = 640
    @AppStorage("light") private var light = 1
    @AppStorage(Pref.darkKeyboard) private var darkKeyboard = true
    @AppStorage(Pref.macScreenKey) private var macScreenKey = true
    @AppStorage(Pref.monitorPowerKey) private var monitorPowerKey = true
    @AppStorage(Pref.mediaKeys) private var mediaKeys = true
    @AppStorage(Pref.bestColor) private var bestColor = true
    @AppStorage(Pref.monitorSound) private var monitorSound = true
    @AppStorage(Pref.stayAwake) private var stayAwake = true
    @AppStorage(Pref.onlyPluggedIn) private var onlyPluggedIn = true
    @AppStorage(Pref.fullScreenKey) private var fullScreenKey = true
    @AppStorage(Pref.moveKeys) private var moveKeys = true
    @AppStorage(Pref.gameMouse) private var gameMouse = true
    @AppStorage(Pref.gameWifi) private var gameWifi = true

    var body: some View {
        Form {
            if model.needsKeys || model.needsSound {
                Section("Permissions") {
                    if model.needsKeys { LabeledContent("Needed for all shortcuts, brightness and volume keys") { Button("Allow…") { model.act(.allowKeys) } } }
                    if model.needsSound { LabeledContent("Needed for monitor volume") { Button("Allow…") { model.act(.allowSound) } } }
                }
            }
            Section("Mac screen") {
                Toggle("Use only the external screen", isOn: Binding(get: { model.onlyExternal }, set: { model.act(.onlyExternal($0)) }))
                Toggle("Keep the Mac's keyboard dark while its screen is off", isOn: $darkKeyboard)
                key("Turn the Mac's screen off or on", "⌃⌥⌘M", $macScreenKey)
            }
            Section("External monitor") {
                key("Turn the monitor off or on", "⌃⌥⌘↓  ⌃⌥⌘↑", $monitorPowerKey)
                Toggle("Volume keys for the monitor; brightness follows your pointer", isOn: $mediaKeys)
                Toggle("Keep RGB full-range color (Dell S2725QS)", isOn: $bestColor)
            }
            Section("Sound") {
                Toggle("Send sound to the monitor or TV instead of the Mac's speakers", isOn: $monitorSound)
            }
            Section("Stay awake") {
                Toggle("Don't let the Mac fall asleep while a Dell S2725QS is connected", isOn: $stayAwake)
                Toggle("Only when plugged in to power", isOn: $onlyPluggedIn).disabled(!stayAwake)
            }
            Section("Full-screen windows") {
                key("Enter or leave full screen", "Fn F", $fullScreenKey)
                key("Move to the previous or next screen", "⌃⌥⌘←  ⌃⌥⌘→", $moveKeys)
            }
            Section {
                Toggle("Turn off mouse acceleration", isOn: $gameMouse)
                LabeledContent("Games it should know, or ignore") { Button("Edit List…") { model.act(.editGames) } }
            } header: { Text("While a game is open") }
            Section {
                Toggle("Reduce Wi-Fi lag by capping uploads at home", isOn: Binding(get: { model.boosterOn }, set: { model.act(.boosterOn($0)) }))
                Toggle("Pause AirDrop during games to prevent lag spikes", isOn: $gameWifi).disabled(!model.boosterOn)
                Toggle("Keep AirDrop paused on home Wi-Fi all the time", isOn: Binding(get: { model.boosterFull }, set: { model.act(.boosterFull($0)) })).disabled(!model.boosterOn)
                LabeledContent("Status", value: model.boosterStatus)
                if model.boosterNeed != .nothing {
                    LabeledContent(model.boosterNeed == .install ? "The Wi-Fi lag helper is not installed" : model.boosterNeed == .start ? "The Wi-Fi lag helper is not running" : "An update for the Wi-Fi lag helper is ready") {
                        Button(model.boosterNeed == .update ? "Update…" : model.boosterNeed == .start ? "Start…" : "Install…") { model.act(.boosterInstall) }.disabled(model.boosterBusy)
                    }
                }
                if !model.boosterProblem.isEmpty { Text(model.boosterProblem).foregroundStyle(.secondary) }
            } header: { Text("Wi-Fi lag protection") } footer: {
                Text("On home Wi-Fi, capping big uploads keeps them from causing lag, and pausing AirDrop stops lag spikes. Turning the top switch on also adjusts some Mac network settings on every network.")
            }
            Section("App") {
                Picker("Brightness bar color", selection: $light) { ForEach(Light.all.indices, id: \.self) { Text(Light.all[$0].name).tag($0) } }
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.act(.openAtLogin($0)) }))
                LabeledContent("What it has been doing") { Button("Show Log") { model.act(.showLog) } }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: height)
        .onChange(of: [darkKeyboard, macScreenKey, monitorPowerKey, mediaKeys, bestColor, monitorSound, stayAwake, onlyPluggedIn, fullScreenKey, moveKeys, gameMouse, gameWifi]) { model.act(.settingsChanged) }
    }
    private func key(_ title: String, _ keys: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) { HStack { Text(title); Spacer(); Text(keys).foregroundStyle(.secondary) } }
    }
}
