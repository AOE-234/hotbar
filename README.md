# Hotbar

A Mac menu bar app for a MacBook used with an external monitor. The engine is Rust (`core/`), the menu and keys are Swift (`app/`). No outside packages.

## What it does

- Turns the Mac's own screen off while an external monitor is connected, and turns it back on by itself, with retries, if the monitor goes away
- Brightness and volume keys for the monitor, and turning the monitor off or on with a shortcut
- Keeps the monitor in RGB full range color
- Sends sound to the monitor or TV instead of the Mac's speakers
- Keeps the Mac awake while the Dell is connected (by default only on power)
- Shortcuts for full screen and for moving full-screen windows between screens
- Turns mouse acceleration off while a game is open
- Optional Wi-Fi booster for games (`booster/`), a separate background program with administrator rights

## Before you use it

This was made for one setup: an Apple Silicon MacBook on macOS 27 with a Dell S2725QS. Other monitors may need changes. It uses private macOS calls, so a macOS update can break it.

### The Wi-Fi booster

The app works without it. It runs as administrator, so read `booster/booster.swift` before you install it.

- **Everywhere, for the whole Mac:** while it is switched on it changes seven macOS network settings (`sysctlSettings`), on any network, also away from home.
- **On the home network:** it limits uploads to `upBandwidth` (200 Mbit/s). While a game is open it also turns off the connection AirDrop uses.
- **How it knows home:** only by the connection (`en0`) and the router's address (`homeGateway`). It does not check the Wi-Fi name, and many networks use the same address, so it can mistake another network for yours.
- **Who controls it:** the Mac's account with ID 501, usually the first one. That must be the account that runs Hotbar.

Set `homeInterface`, `homeGateway`, `upBandwidth` and `expectedUserUID` in `booster/booster.swift` to fit your Mac before you build. Switched off or stopped, it puts back what it changed. To remove it: `sudo /bin/zsh -f booster/remove.sh`.

## Build

You need Xcode's command line tools, Rust, and an "Apple Development" signing certificate (`build.zsh` uses the one in your keychain).

```sh
./build.zsh      # runs the automated tests, then builds build/Hotbar.app
./install.zsh    # builds, then installs to ~/Applications
```

Then open Hotbar from the menu bar and choose Allow… for the two permissions it needs: Accessibility for the shortcuts, and audio for the monitor's volume.

## License

MIT, see [LICENSE](LICENSE).
