import AppKit
import Observation
import ServiceManagement
import SwiftUI

/// 메뉴바에 표시할 아이콘 스타일. macOS 기본 사운드 메뉴를 완전히 대체할 때 취향대로 고를 수 있다.
enum MenuBarIconStyle: String, CaseIterable, Identifiable {
    case mixer
    case systemSound
    case outputDevice
    case speaker
    case waveform
    case horizontalSliders

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .mixer: "Mixer Faders"
        case .systemSound: "Sound (Dynamic Volume)"
        case .outputDevice: "Current Output Device"
        case .speaker: "Speaker"
        case .waveform: "Waveform"
        case .horizontalSliders: "Horizontal Sliders"
        }
    }

    var previewSymbolName: String {
        switch self {
        case .mixer: "slider.vertical.3"
        case .systemSound: "speaker.wave.3.fill"
        case .outputDevice: "airpodspro"
        case .speaker: "speaker.wave.2.fill"
        case .waveform: "waveform"
        case .horizontalSliders: "slider.horizontal.3"
        }
    }

    @MainActor
    func symbolName(
        output: OutputDeviceController,
        monitor: AudioProcessMonitor,
        bluetooth: BluetoothAudioMonitor
    ) -> String {
        switch self {
        case .mixer:
            return "slider.vertical.3"
        case .systemSound:
            if output.isMuted || (output.hasVolumeControl && output.volume <= 0.001) {
                return "speaker.slash.fill"
            }
            if !output.hasVolumeControl {
                return "speaker.wave.2.fill"
            }
            switch output.volume {
            case ..<0.33: return "speaker.wave.1.fill"
            case ..<0.66: return "speaker.wave.2.fill"
            default: return "speaker.wave.3.fill"
            }
        case .outputDevice:
            if monitor.isGlobalMultiOutputActive {
                return "hifispeaker.2.fill"
            }
            if let device = output.selectedDevice {
                if let bt = bluetooth.device(forHALUID: device.uid, name: device.name) {
                    return bt.symbolName
                }
                return device.symbolName
            }
            return "speaker.wave.2.fill"
        case .speaker:
            return "speaker.wave.2.fill"
        case .waveform:
            return "waveform"
        case .horizontalSliders:
            return "slider.horizontal.3"
        }
    }
}

/// 앱이 어떻게 보이는지 (메뉴바만 / 창 / Dock 아이콘) 를 관리한다.
@MainActor
@Observable
final class AppPresentation {
    static let windowID = "main"

    /// 메뉴바 아이콘 스타일
    var menuBarIcon: MenuBarIconStyle {
        didSet { UserDefaults.standard.set(menuBarIcon.rawValue, forKey: "menuBarIcon") }
    }

    /// Dock 에 항상 아이콘 표시 (꺼져 있어도 창이 열려 있는 동안엔 표시된다)
    var showInDock: Bool {
        didSet {
            UserDefaults.standard.set(showInDock, forKey: "showInDock")
            applyActivationPolicy()
        }
    }
    /// 창을 다른 앱 위에 항상 띄우기
    var keepWindowOnTop: Bool {
        didSet { UserDefaults.standard.set(keepWindowOnTop, forKey: "keepWindowOnTop") }
    }
    /// 앱 시작 시 창을 바로 열기
    var openWindowAtLaunch: Bool {
        didSet { UserDefaults.standard.set(openWindowAtLaunch, forKey: "openWindowAtLaunch") }
    }

    private(set) var isWindowOpen = false

    /// 로그인 시 자동 실행. 시스템 사운드 메뉴를 대체하려면 켜 두는 게 좋다.
    /// 상태는 시스템(SMAppService)이 들고 있으므로 UserDefaults 에 저장하지 않는다.
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled
    private(set) var launchAtLoginError: String?

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLoginError = nil
        } catch {
            launchAtLoginError = String(localized: "Failed to update Launch at Login: \(error.localizedDescription)")
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    static func openSoundSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
    }

    init() {
        let defaults = UserDefaults.standard
        menuBarIcon = defaults.string(forKey: "menuBarIcon").flatMap(MenuBarIconStyle.init(rawValue:)) ?? .mixer
        showInDock = defaults.bool(forKey: "showInDock")
        keepWindowOnTop = defaults.object(forKey: "keepWindowOnTop") as? Bool ?? true
        openWindowAtLaunch = defaults.bool(forKey: "openWindowAtLaunch")
        applyActivationPolicy()
    }

    func windowDidAppear() {
        isWindowOpen = true
        applyActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowDidDisappear() {
        isWindowOpen = false
        applyActivationPolicy()
    }

    /// LSUIElement 앱이라 기본은 .accessory (Dock 없음). 창이 열리거나 설정이 켜지면 .regular 로 올린다.
    private func applyActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = (showInDock || isWindowOpen) ? .regular : .accessory
        if NSApp.activationPolicy() != policy {
            NSApp.setActivationPolicy(policy)
        }
    }
}
