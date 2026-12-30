<img src="logo/logo.png" width="128" alt="Hotbar logo">

# Hotbar

Hotbar is a small Mac menu bar app for using a MacBook with an external monitor. It lets you turn off the built-in screen while keeping the lid open, control monitor brightness, volume, and power from your keyboard, and handle a few everyday desktop and gaming annoyances in one place.

The core engine is written in Rust (`core/`) and the menu, shortcuts, and settings are in Swift (`app/`), with no third-party dependencies.

## What it does

- **Built-in screen off, lid open:** Turns off the MacBook's screen (and keyboard backlight) while a cabled external monitor is connected, keeping the built-in microphone usable. A separate guard process turns the Mac's screen back on with retries if the monitor disconnects or Hotbar exits. Toggle any time with `⌃⌥⌘M`.
- **Monitor brightness, volume, and power:** Brightness keys follow the pointer (using hardware DDC and software dimming below 50%), volume keys control HDMI/DisplayPort monitor audio in software when macOS cannot, and `⌃⌥⌘↓` / `⌃⌥⌘↑` turns the monitor off or on. In Settings, two sliders let you tune the first volume step and the monitor's maximum volume (when the monitor allows it). Brightness keys and monitor volume control pause automatically while BetterDisplay is open.
- **RGB full-range color:** Keeps a Dell S2725QS in SDR RGB full-range mode at native resolution and its highest fixed refresh rate.
- **Automatic audio routing:** Moves sound from the Mac's built-in speakers to a connected HDMI/DisplayPort monitor or TV, while respecting manual switches back to speakers or headphones.
- **Keep the screen on:** A menu and Settings switch (off by default) that keeps the display from turning off, starting the screen saver, or locking when idle. It also shows on for `caffeinate -d`/`-u` from Terminal, the Dell stay-awake rule, or macOS display sleep set to Never; switching it off ends those (changing Never needs your Mac password). It shows on, too, while an app holds the screen (a playing video, for example) or `caffeinate` runs as administrator; those are only named, never stopped.
- **Stay awake:** Prevents idle display and system sleep while a Dell S2725QS is connected (on AC power only by default).
- **Full-screen window shortcuts:** `Fn F` toggles full screen; `⌃⌥⌘←` and `⌃⌥⌘→` move a full-screen window to the previous or next screen.
- **Game mode mouse:** Turns off mouse acceleration while a game is open (with an editable custom include/ignore list) and restores it afterward.
- **Optional Wi-Fi lag protection (`booster/`):** A separate administrator-level background helper (`Wi-Fi lag helper`) that reduces Wi-Fi lag on your home network (it does not make Wi-Fi faster).

## Setup assumptions

Hotbar was built for one specific setup: an **Apple Silicon** MacBook on **macOS 27** with a **Dell S2725QS**. Screen toggling, monitor brightness, volume, power, audio routing, window shortcuts, and game mode work more broadly, while RGB color locking and stay-awake specifically look for `"DELL S2725QS"` and may need edits for other displays.

It also relies on **private macOS calls** (for display power, DDC, brightness, keyboard backlight, color modes, and mouse acceleration), so future macOS updates can break parts of it.

## Optional Wi-Fi lag protection

Hotbar works fine without installing the Wi-Fi lag helper. Because it runs as administrator (`launchd`), read `booster/booster.swift` before installing it:

- **Adjusts seven Mac network settings everywhere:** While the top switch is on, it changes seven macOS `sysctl` network settings (`sysctlSettings`) system-wide on **any** network, including away from home.
- **Caps big uploads at home (with exemptions):** On your home Wi-Fi, it caps outgoing traffic at `upBandwidth` (default `200Mbit/s`) using `pf`/`dummynet` to help keep large uploads from causing lag (if another tool, such as a VPN, has replaced macOS's default `pf` rules, the helper leaves them alone). Exempt from the cap: ICMP/ICMPv6, TCP connection setup (`SYN`), TCP to ports 53, 853, and 25565, and all UDP except outgoing UDP to port 443 and UDP to or from ports 22000 and 22067.
- **Pauses AirDrop to help reduce lag spikes:** On your home Wi-Fi, it turns off the direct wireless link AirDrop uses (`awdl0` and `llw0`) while a game is open, restoring it when the game closes — or keeps AirDrop paused on home Wi-Fi all the time if you turn on that switch manually in Settings.
- **Home detection is simple:** It recognises home only by interface (`homeInterface`, default `en0`) and router IP (`homeGateway`, default `192.168.1.1`), not by Wi-Fi name. Many routers use `192.168.1.1`, so it can mistake another network for home.
- **Controlled by account ID 501:** The helper obeys control files belonging to `expectedUserUID` (default `501`, usually the first macOS account). That must be the account running Hotbar.
- **Restoring settings is best-effort:** When switched off, stopped, or removed, it tries to restore the `sysctl` values, packet filter state, and AirDrop link it changed, but restoration is best-effort, not guaranteed. Restarting your Mac clears any leftover network changes.

Before building, edit `homeInterface`, `homeGateway`, `upBandwidth`, and `expectedUserUID` in `booster/booster.swift` to match your setup.

To remove the Wi-Fi lag helper later:

```sh
sudo /bin/zsh -f booster/remove.sh
```

## Build and install

You need Xcode Command Line Tools, Rust, and an **"Apple Development"** signing certificate in your keychain (`build.zsh` signs the app with it).

```sh
./build.zsh      # runs automated tests and builds build/Hotbar.app
./install.zsh    # builds and installs to ~/Applications
```

Open Hotbar from the menu bar and click **Allow…** to grant its two permissions: **Accessibility** (for shortcuts and brightness/volume keys) and **Audio** (for monitor volume).

## License

MIT — see [LICENSE](LICENSE).
