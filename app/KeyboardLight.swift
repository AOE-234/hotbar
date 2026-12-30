// Keeps the Mac's keyboard dark while its screen is off, then puts the light back as it was.
import Foundation

enum KeyboardLight {
    private static let saved = "keyboardLightBefore", auto = "keyboardLightAutomatic"
    private static let client: NSObject? = {
        dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        return (NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type)?.init()
    }()
    private typealias Get = @convention(c) (NSObject, Selector, UInt64) -> Float
    private typealias Ask = @convention(c) (NSObject, Selector, UInt64) -> Bool
    private typealias Set = @convention(c) (NSObject, Selector, Float, UInt64) -> Bool
    private typealias Auto = @convention(c) (NSObject, Selector, Bool, UInt64) -> Bool

    private static func method<T>(_ name: String, _ type: T.Type) -> (NSObject, Selector, T)? {
        let s = NSSelectorFromString(name)
        guard let c = client, c.responds(to: s) else { return nil }
        return (c, s, unsafeBitCast(c.method(for: s), to: type))
    }
    private static func builtIn() -> UInt64? {
        let s = NSSelectorFromString("copyKeyboardBacklightIDs")
        guard let c = client, c.responds(to: s), let ids = c.perform(s)?.takeRetainedValue() as? [NSNumber],
              let (o, t, f) = method("isKeyboardBuiltIn:", Ask.self) else { return nil }
        return ids.map(\.uint64Value).first { f(o, t, $0) }
    }

    static func dark(_ on: Bool) {
        let d = UserDefaults(suiteName: "io.github.aoe-234.hotbar.keyboard")!
        // A saved level means we darkened it; do each change only once so the user's own changes stick.
        guard on != (d.object(forKey: saved) != nil), let id = builtIn(),
              let (o, s, set) = method("setBrightness:forKeyboard:", Set.self),
              let (a, t, setAuto) = method("enableAutoBrightness:forKeyboard:", Auto.self) else { return }
        if on {
            guard let (g, u, get) = method("brightnessForKeyboard:", Get.self), let (q, v, isAuto) = method("isAutoBrightnessEnabledForKeyboard:", Ask.self) else { return }
            d.set(isAuto(q, v, id), forKey: auto)
            d.set(get(g, u, id), forKey: saved)
            _ = setAuto(a, t, false, id)
            _ = set(o, s, 0, id)
        } else {
            _ = set(o, s, d.float(forKey: saved), id)
            _ = setAuto(a, t, d.bool(forKey: auto), id)
            d.removeObject(forKey: saved)
        }
        d.synchronize()
    }
}
