// What Settings offers for the Wi-Fi booster. A file of its own, because booster/check.zsh tries it together with the installer.
enum BoosterNeed: String {
    case nothing, install, update, start

    /// `have` is the fingerprint of the installed booster, `new` the one of the booster in this app.
    init(have: String?, new: String, gone: Bool) {
        self = have == nil ? .install : new.isEmpty ? .nothing : have != new ? .update : gone ? .start : .nothing
    }
    /// How `launchctl print` ended. 113 means that macOS knows no such service. Anything else, no answer included, is no reason for an alarm.
    static func gone(_ status: Int32) -> Bool { status == 113 }
}
