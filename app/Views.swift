import SwiftUI

struct Row: Identifiable { let id: UInt32; let name: String; let builtin: Bool; var level: Float; var nits: Float }

@Observable final class Model {
    var rows: [Row] = []
    var onlyExternal = false
    var hasExternal = false
    var macOff = false
    var screen = ScreenKept()
    var monitorOff = false
    var volumeReady = false
    var muted = false
    var volume: Float = 0
    var quietest: Float = 0
    var loudest: Float = 5
    var loudestReady = false
    var note = ""
    var waiting = false
    var needsKeys = false
    var needsSound = false
    var opensAtLogin = false
    var boosterOn = true
    var boosterFull = false
    var boosterStatus = ""
    var boosterNeed = BoosterNeed.nothing
    var boosterBusy = false
    var boosterProblem = ""
    /// Control-Option-Command-M: true turns the Mac's screen off, nil means that there is no monitor.
    /// While that screen is dark it always means "on": the user sees nothing yet and presses again. The choice counts at once, before the engine is done.
    func flipMacScreen() -> Bool? {
        let dark = onlyExternal || macOff
        guard hasExternal || dark else { return nil }
        onlyExternal = !dark
        return !dark
    }
    var act: (Action) -> Void = { _ in }
    enum Action { case onlyExternal(Bool), screenOn(Bool), brightness(UInt32, Float), volume(Float), quietest(Float), loudest(Float), mute, power(Bool), allowKeys, allowSound, settings, settingsChanged, openAtLogin(Bool), boosterOn(Bool), boosterFull(Bool), boosterInstall, editGames, showLog, quit }
}

struct Panel: View {
    @Bindable var model: Model
    /// The permission row already says this one. Every other note must be seen.
    static func shown(_ note: String, needsSound: Bool) -> String { needsSound && note.hasPrefix("Monitor volume:") ? "" : note }
    var body: some View {
        let note = Panel.shown(model.note, needsSound: model.needsSound)
        VStack(alignment: .leading, spacing: 14) {
            Toggle(isOn: Binding(get: { model.onlyExternal }, set: { model.act(.onlyExternal($0)) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Use only the external screen").font(.headline)
                    Text(status).font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Toggle(isOn: Binding(get: { model.screen.on }, set: { model.act(.screenOn($0)) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep the screen on").font(.headline)
                    Text(model.screen.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            if model.screen.onlyOthers { Button("Keep On") { model.act(.screenOn(true)) }.controlSize(.small) }
            Divider()
            ForEach(model.rows) { row in
                level(row.name, detail: nitsText(row.nits), low: "sun.min", high: "sun.max", value: row.level) { model.act(.brightness(row.id, $0)) }
            }
            if model.volumeReady {
                level("Monitor volume", detail: model.muted ? "Muted" : "\(Int((model.volume * 100).rounded()))%", low: model.muted ? "speaker.slash" : "speaker", high: "speaker.wave.3", value: model.muted ? 0 : model.volume, tapLow: { model.act(.mute) }) { model.act(.volume($0)) }
            }
            if model.waiting {
                Text("BetterDisplay is open, so it still handles brightness keys and monitor volume. Quit it and Hotbar will take over.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if model.needsKeys { ask("Your shortcuts and keys need permission.") { model.act(.allowKeys) } }
            if model.needsSound { ask("Monitor volume needs permission.") { model.act(.allowSound) } }
            if !note.isEmpty { Label(note, systemImage: "exclamationmark.triangle").font(.caption).fixedSize(horizontal: false, vertical: true) }
            Divider()
            HStack {
                Button(model.monitorOff ? "Turn Monitor On" : "Turn Monitor Off") { model.act(.power(model.monitorOff)) }.disabled(!model.hasExternal)
                Spacer()
                Button("Settings…") { model.act(.settings) }
                Button("Quit") { model.act(.quit) }.help("Turns the Mac's screen back on and stops shortcuts, stay-awake, game settings, and monitor volume keys. Hotbar lowers the monitor's own volume to 5 when it can.")
            }
        }
        .padding(16).frame(width: 320)
    }
    private var status: String {
        if model.macOff { return "The Mac's screen is off. Its microphone works while the lid is open." }
        if model.onlyExternal { return model.hasExternal ? "Turning the Mac's screen off…" : "Waiting for a monitor." }
        return "Turns the Mac's screen off with the lid open."
    }
    private func ask(_ text: String, _ go: @escaping () -> Void) -> some View {
        HStack { Text(text).font(.caption); Spacer(); Button("Allow…", action: go).controlSize(.small) }
    }
    private func level(_ title: String, detail: String, low: String, high: String, value: Float, tapLow: (() -> Void)? = nil, set: @escaping (Float) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title); Spacer(); Text(detail).foregroundStyle(.secondary).monospacedDigit() }.font(.subheadline)
            HStack(spacing: 8) {
                Image(systemName: low).frame(width: 18).onTapGesture { tapLow?() }
                    .help(tapLow == nil ? "" : "Mute or unmute").accessibilityLabel("Mute or unmute").accessibilityHidden(tapLow == nil)
                Slider(value: Binding(get: { value }, set: set), in: 0...1).accessibilityLabel(title)
                Image(systemName: high).frame(width: 22)
            }.foregroundStyle(.secondary)
        }
    }
}

/// What the bar at the top of the screen says.
struct Bezel: Equatable { var symbol: String, title: String, value: Float?, detail: String }

/// The light's color, from a pale tint when dim to the full hue when bright. Never blended through gray, which turns it muddy.
struct Light {
    let name: String, pale: Color, full: Color, start: Color
    static let all = [
        Light(name: "Butter", pale: Color(red: 1, green: 0.88, blue: 0.58), full: Color(red: 1, green: 0.8, blue: 0.24), start: Color(red: 1, green: 0.9, blue: 0.62)),
        Light(name: "Peach", pale: Color(red: 1, green: 0.8, blue: 0.68), full: Color(red: 1, green: 0.62, blue: 0.43), start: Color(red: 1, green: 0.8, blue: 0.68)),
        Light(name: "Sunrise", pale: Color(red: 1, green: 0.74, blue: 0.7), full: Color(red: 1, green: 0.76, blue: 0.3), start: Color(red: 1, green: 0.5, blue: 0.52)),
        Light(name: "Daylight", pale: Color(red: 0.62, green: 0.82, blue: 1), full: Color(red: 0.2, green: 0.6, blue: 1), start: Color(red: 0.55, green: 0.82, blue: 1)),
        Light(name: "Golden Peach", pale: Color(red: 1, green: 0.78, blue: 0.64), full: Color(red: 1, green: 0.76, blue: 0.33), start: Color(red: 1, green: 0.68, blue: 0.52))]
    static var chosen: Light { all[min(max(UserDefaults.standard.integer(forKey: "light"), 0), all.count - 1)] }
    func at(_ lit: Double) -> Color { pale.mix(with: full, by: min(max(lit, 0), 1)) }
}

/// A flat fill in a recessed groove, as in Control Center.
struct Track: View {
    let value: Float
    var colors = [Color.white]
    var body: some View {
        GeometryReader { g in
            let level = CGFloat(min(max(value, 0), 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.13))
                Capsule().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)).frame(width: level == 0 ? 0 : max(g.size.height, g.size.width * level))
                    .shadow(color: .black.opacity(0.18), radius: 1, y: 0.5)
            }
        }.frame(height: 7)
    }
}

/// The focal point. As the level rises the core warms from its pale tint to the full color and the rays reach out.
struct Sun: View {
    let lit: Double
    let light: Light
    var body: some View {
        let color = light.at(lit)
        ZStack {
            Circle().fill(color).frame(width: 10 + 2 * lit, height: 10 + 2 * lit)
            ForEach(0..<8, id: \.self) { i in
                Capsule().fill(color).opacity(0.4 + 0.6 * lit)
                    .frame(width: 2.2, height: 2.2 + 3.6 * lit)
                    .offset(y: -(9.4 + 1.8 * lit))
                    .rotationEffect(.degrees(Double(i) * 45))
            }
        }
        .frame(width: 30, height: 30)
        .accessibilityHidden(true)
    }
}

struct BezelFace: View {
    let bezel: Bezel
    var light = Light.chosen
    @State private var lit = 0.0
    private var isSun: Bool { bezel.symbol.hasPrefix("sun") }
    var body: some View {
        HStack(spacing: 12) {
            if isSun, bezel.value != nil { Sun(lit: lit, light: light) } else {
                Image(systemName: bezel.symbol).font(.system(size: 21, weight: .medium)).frame(width: 30).foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
            }
            if let value = bezel.value {
                VStack(spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(bezel.title).fontWeight(.semibold).foregroundStyle(.primary).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(bezel.detail).foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText(value: Double(value)))
                    }.font(.system(size: 14))
                    Track(value: value, colors: isSun ? [light.start, light.at(lit)] : [.white])
                }
            } else { Text(bezel.title).font(.system(size: 15, weight: .semibold)).lineLimit(1).fixedSize() }
        }
        // Side margins follow the capsule's curve, with a touch more on the text side to look centered.
        .padding(.leading, 21).padding(.trailing, 29)
        .frame(width: bezel.value == nil ? nil : 336, height: 62)
        .onAppear { withAnimation(.easeInOut(duration: 0.8)) { lit = Double(bezel.value ?? 0) } }
        .onChange(of: bezel.value) { withAnimation(.easeInOut(duration: 0.6)) { lit = Double(bezel.value ?? 0) } }
    }
}

@Observable final class BezelState {
    var shown = false
    var bezel = Bezel(symbol: "sun.max.fill", title: "", value: 0, detail: "")
}

struct BezelStage: View {
    let state: BezelState
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        GlassEffectContainer {
            if state.shown {
                BezelFace(bezel: state.bezel)
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectTransition(.materialize)
                    .transition(calm ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top)).combined(with: .offset(y: -5)))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 8)
    }
}

/// The bar that appears at the top of the screen when a key is pressed. Clicks go straight through it.
final class BezelWindow {
    private let panel: NSPanel
    private let state = BezelState()
    private var hide: DispatchWorkItem?
    private let size = NSSize(width: 410, height: 110)
    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = .screenSaver
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: BezelStage(state: state))
    }
    func show(_ bezel: Bezel, on screen: NSScreen) {
        // Below the menu bar, and below the camera notch when an app is in full screen.
        let top = min(screen.visibleFrame.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let frame = NSRect(x: (screen.frame.midX - size.width / 2).rounded(), y: top - size.height, width: size.width, height: size.height)
        if panel.frame != frame {
            // On another screen it should appear fresh, not slide across the desk.
            var still = Transaction(); still.disablesAnimations = true
            withTransaction(still) { state.shown = false }
            panel.setFrame(frame, display: true)
        }
        panel.orderFrontRegardless()
        if state.shown {
            withAnimation(.smooth(duration: 0.22)) { state.bezel = bezel }
        } else {
            state.bezel = bezel
            withAnimation(.smooth(duration: 0.25)) { state.shown = true }
        }
        hide?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            withAnimation(.smooth(duration: 0.35)) { self.state.shown = false } completion: { [weak self] in
                guard let self, !self.state.shown else { return }
                self.panel.orderOut(nil)
            }
        }
        hide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}
