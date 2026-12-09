# Tapmix

**English** | [한국어](README.ko.md)

A per-app volume mixer for macOS. Built on Core Audio's **Process Tap** API, so it works with no kernel extensions and no virtual audio drivers.

- Requirements: macOS 15+ (Swift-native `AudioHardwareSystem` API)
- Development: Xcode 16+

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshot-light.png">
    <img src="docs/screenshot-dark.png" alt="Tapmix popover screenshot" width="380">
  </picture>
</p>

## Features

- **Output control (macOS Sound menu replacement)**: System volume slider and mute, output device switcher, one-click connect for paired but disconnected Bluetooth headphones/AirPods, AirPlay route picker, and shortcut to Sound Settings
- **Per-app volume & boost**: Individual app volume (up to 100% / 150% / 200% boost), mute, real-time dB level meter, and automatic grouping of helper processes (such as Safari's `WebKit.GPU`) under their parent app
- **All-apps master volume**: Scales every app's volume together while preserving relative ratios (independent of system output volume)
- **Per-device profiles**: App volumes, mute states, master volume, and recent-adjustment order are stored separately per output device (UID) and switched automatically when the default output changes
- **Recently adjusted sorting & quick reset**: Recently adjusted apps float to the top of the list; restore 100% via the row reset button, double-clicking the percentage label, right-click context menu, or "Reset All"
- **System volume cap**: Hearing-protection limit (50%–90%) that immediately pulls system volume back down even when raised via hardware keys or Control Center
- **Flexible presentation**: Menu bar popover by default, or detach into a floating window (always-on-top, optional Dock icon, open window at launch, launch at login)
- **Low-overhead on-demand taps**: Apps left at 100% (unmuted) are not tapped at all, keeping macOS's "System Audio Recording" indicator off and letting audio hardware sleep normally

## Installation

1. Download the latest [Tapmix.dmg](https://github.com/Luca388/Tapmix/releases/latest/download/Tapmix.dmg) and drag `Tapmix.app` into `Applications`.
2. Because the app is ad-hoc signed, Gatekeeper may block it on first launch. Open it via **Right-click › Open** in Finder, or remove the quarantine attribute in Terminal:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Tapmix.app
   ```

3. Once launched, a **mixer fader icon** appears in the menu bar.

Permissions:
- **System Audio Recording**: Requested lazily the **first time you adjust an app's volume or mute**, not at launch. Required for per-app volume control. (*System Settings › Privacy & Security › Screen & System Audio Recording*)
- **Bluetooth** (optional): Used to list paired but disconnected headphones/AirPods and connect them in one click.
- Because the app is ad-hoc signed, its code signature changes on updates or rebuilds, so macOS may re-prompt for System Audio Recording permission (signing with a Developer ID certificate avoids this).

Automatic updates:
- Powered by [Sparkle](https://sparkle-project.org). Checks automatically once a day, or manually via the gear menu › **Check for Updates…**.

## Usage

### Window & Settings

- **Menu bar popover** (default): Click the mixer fader icon in the menu bar.
- **Standalone window**: Click the window icon at the top right of the popover to detach into an independent window (floats above other windows by default).
- **Gear menu**: Show Dock icon / Keep window on top / Open window at launch / Max app volume / System volume cap / Launch at login / Check for updates & automatic checks / Open permission settings.

### Volume Ranges & Reset

- **All Apps** (top of the app list): Master slider applied across all apps so their relative balance stays intact. When below 100% or muted, apps without individual overrides share a single master tap.
- **Volume curve**: Sliders use a perceptual cubic curve (`position³` for 0–100%, so 50% ≈ −18 dB) rather than linear gain, and an even dB curve above 100% (200% = +6 dB).
- **Max app volume**: `100%` / `150%` / `200%`. Above 100% (boost), the slider turns orange and the IOProc clips samples to `±1` to prevent overflow (pushing too high can cause distortion).
- **System volume cap**: Hearing protection shown as an orange tick mark on the system volume slider. Raising volume above the cap (including via volume keys or Control Center) snaps it back to the limit.
- **Reset**: For any non-default app or master row, click the reset button on the right, double-click the percentage label, or use the right-click context menu. Use **Reset All** in the Apps header to reset the current output device's master and all app volumes to 100% (other devices' profiles remain untouched).

### Replacing the macOS Sound Menu

- The upper section mirrors Control Center's Sound menu: system volume slider, output device list (accent-colored circle for the selected device), and a link to Sound Settings.
- Paired but disconnected headphones/AirPods also appear (via `IOBluetooth` paired cache, no polling). Clicking one initiates a connection and switches the default output as soon as the device appears in HAL.
- Battery indicators and AirPods submenus (ANC, etc.) are intentionally omitted.
- The menu bar icon uses a mixer fader glyph (`slider.vertical.3`) to stay distinct from the system speaker icon.
- The top AirPlay button uses macOS's system AirPlay picker (`AVRoutePickerView`), since public Core Audio APIs do not expose AirPlay receivers. Selecting a receiver creates an AirPlay HAL device and Tapmix rebuilds taps automatically.
- Enable **Launch at login** in the gear menu and set *System Settings › Control Center › Sound* to **Don't Show in Menu Bar** to use Tapmix as your primary sound menu.

## Development & Building

```bash
open Tapmix.xcodeproj
```

Press ⌘R in Xcode to run.

CLI build:

```bash
xcodebuild -project Tapmix.xcodeproj -scheme Tapmix -configuration Debug build
```

Debugging: Tapmix logs via `os_log` under the `com.yu.Tapmix` subsystem:

```bash
log stream --predicate 'subsystem == "com.yu.Tapmix"' --style compact
```

This prints permission status, detected apps, tap creation/failures, tap formats, and (in `DEBUG` builds) playing app levels every 2 seconds.

## Release & Distribution

- Appcast feed: `https://github.com/Luca388/Tapmix/releases/latest/download/appcast.xml` (`SUFeedURL` in `Info.plist`)
- Download URL: Always [releases/latest/download/Tapmix.dmg](https://github.com/Luca388/Tapmix/releases/latest/download/Tapmix.dmg) (no version number in the DMG filename).
- Updates are EdDSA-signed. The public key lives in `Info.plist` (`SUPublicEDKey`) and the private key is stored in the release Mac's login keychain. **Back up the private key — losing it prevents shipping updates to existing users:**

  ```bash
  build/release/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt
  ```

Releasing a new version:

1. Bump `MARKETING_VERSION` (e.g., `0.8`) and `CURRENT_PROJECT_VERSION` (build number, +1 each release) in Xcode. Sparkle compares build numbers to detect newer versions.
2. Commit and push to `origin/main`.
3. Write release notes as an HTML fragment (displayed directly in the Sparkle update dialog) and run:

   ```bash
   scripts/release.sh notes.html
   ```

   This builds Release → packages `dist/Tapmix.dmg` → signs with Sparkle → generates `dist/appcast.xml` → publishes a GitHub Release (`v<version>`, marked Latest). Existing users receive the update prompt as soon as it becomes Latest.

To build only the DMG, run `scripts/make-dmg.sh`. If you have a Developer ID certificate, pass `SIGN_IDENTITY` and `NOTARY_PROFILE` environment variables for signing and notarization (see comments at the top of the script).

## Architecture & How It Works

```text
Tapmix/
  TapmixApp.swift                MenuBarExtra + Window scenes
  AppPresentation.swift          Window/Dock visibility, activation policy, launch at login
  AppUpdater.swift               Sparkle auto-update wrapper (manual & automatic checks)
  Audio/
    AudioProcessMonitor.swift    App grouping, tap lifecycle, volume/mute, per-device profiles
    ProcessTap.swift             Seamless tap attach/detach + aggregate device + IOProc (gain/clip/peak)
    OutputDeviceController.swift Output device list/selection, system volume ('vmvc'), mute, volume cap
    BluetoothAudioMonitor.swift  Paired Bluetooth audio device lookup & one-click connect (IOBluetooth)
    AudioCapturePermission.swift TCC audio capture permission preflight/request (dlsym)
    PropertyListener.swift       Closure wrapper for Core Audio property change listeners
  UI/
    MainPopoverView.swift        Main popover/window (output section, app list, permission banner, settings)
    MasterRowView.swift          "All Apps" master volume/mute/reset row
    OutputSectionView.swift      Output device list, system volume slider, shared controls (Mute/Percent/Reset)
    AirPlayButton.swift          System AirPlay route picker (AVRoutePickerView)
    AppRowView.swift             Single app row: icon, name, level meter/waveform, mute, slider, reset
    LevelMeterView.swift         Horizontal level meter (dB scale -60...0 dB)
  Assets.xcassets                App icon (generated by scripts/make-icon.swift)
Config/
  Info.plist                     LSUIElement, usage descriptions (audio capture/Bluetooth), Sparkle config
scripts/
  make-dmg.sh                    Release build → dist/Tapmix.dmg
  release.sh                     DMG + Sparkle signing + appcast → GitHub Release
  make-icon.swift                Generates app icon PNGs (mixer faders)
```

How it works:

1. **Process grouping**: Reads registered Core Audio processes via `AudioHardwareSystem.shared.processes` and resolves helper processes (e.g., Safari's `WebKit.GPU`) to their responsible parent PID via `responsibility_get_pid_responsible_for_pid`. Only regular Dock apps or processes actively producing audio are shown.
2. **Seamless tap attach/detach**: Creates a `CATapDescription(stereoMixdownOfProcesses:)` and a private aggregate device taking the tap as input. The tap starts `.unmuted` so the original path stays audible until the IOProc begins running, then switches to `.muted` and fades in. On detach, the original path is unmuted first while the tap output ramps to 0 before teardown—eliminating dropouts. Process list changes are updated in-place via `updateProcessIDs(_:)` without recreating the aggregate device.
3. **Real-time audio processing**: The IOProc (real-time thread) applies per-buffer linear gain ramping via `vDSP_vrampmul` to prevent clicks, and hard-clips boost (`> 1.0`) to `±1` via `vDSP_vclip`. Slider positions are mapped through a perceptual `VolumeCurve` (`position³` below 100%, `2^(position - 1)` above 100%), volume and mute share a single `TapControl.gain` atomic, and peak levels are passed via `Atomic<Float>` to the main thread for 30 Hz dB metering.
4. **On-demand & shared master taps**: Only apps with a **non-unity volume (not 100%) or mute** receive an individual tap. When the master volume is below 100% or muted, all other registered apps are routed through a single shared `masterTap` so they are covered even before playback begins. Untapped playing apps display a `waveform` icon instead of a live meter. Customized apps keep their tap even when paused so audio does not burst at full volume upon resuming; values near 100% snap cleanly to `1.0` and delay tap cleanup by 0.8s to avoid thrashing while scrubbing.
5. **Per-device profiles & output switching**: App volumes/mutes, master volume, and recent-adjustment order are stored per output device UID in `UserDefaults` (`deviceProfiles`). When the default output device changes, Tapmix loads the new device's profile and rebuilds all taps against the new aggregate output.
6. **Permission guard**: Creating a `.muted` tap without audio capture TCC permission silences the app, so taps are only created when `AudioCapturePermission.status == .granted`.

### Real-Time Thread Rules

Inside `ProcessTap`'s IOProc block, never allocate memory, acquire locks, send ObjC messages, log, or instantiate Swift classes. Do not capture `self`—only `TapControl`.

## Known Limitations & Future Ideas

- Routing through a tap adds one buffer of latency (256 frames ≈ 5 ms).
- DRM-protected audio (e.g., Apple Music, Netflix) may produce silence through a process tap.
- Boost uses hard clipping, which distorts at high levels (a lookahead limiter would be cleaner).
- When the master volume is below 100%, a freshly launched process that has not yet registered with Core Audio may briefly play at its original volume before joining the master tap.
- Per-app output routing: Possible by setting each app's aggregate `mainSubDevice` individually.
- Per-app EQ: Possible by inserting `vDSP_biquad` inside the IOProc.
- On macOS 26+, `CATapDescription.bundleIDs` + `processRestoreEnabled` could allow pre-registering apps before they launch.

## License

Copyright (C) 2026 Luca388

Distributed under the [GNU General Public License v3.0](LICENSE). If you distribute a modified version or a program incorporating this code, you must release its source under the same GPL-3.0 license.
