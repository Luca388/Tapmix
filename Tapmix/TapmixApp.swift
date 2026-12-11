import SwiftUI

@main
struct TapmixApp: App {
    @State private var monitor: AudioProcessMonitor
    @State private var output = OutputDeviceController()
    @State private var bluetooth: BluetoothAudioMonitor
    @State private var presentation = AppPresentation()
    @State private var updater = AppUpdater()

    init() {
        let monitor = AudioProcessMonitor()
        let bluetooth = BluetoothAudioMonitor()
        _monitor = State(initialValue: monitor)
        _bluetooth = State(initialValue: bluetooth)

        // 앱 실행 시 필요한 권한(시스템 오디오 녹음 → 블루투스)을 처음에 한 번에 요청한다.
        // 앱을 열거나 볼륨을 처음 만질 때 뒤늦게 권한 창이 따로 뜨는 불편을 없앤다.
        DispatchQueue.main.async {
            monitor.requestPermissionIfNeeded {
                bluetooth.refresh()
            }
        }
    }

    private var appDisplayName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Tapmix"
    }

    var body: some Scene {
        // 1) 메뉴바 팝오버
        MenuBarExtra {
            MainPopoverView(monitor: monitor, output: output, bluetooth: bluetooth, presentation: presentation, updater: updater, mode: .popover)
        } label: {
            Image(systemName: presentation.menuBarIcon.symbolName(output: output, monitor: monitor, bluetooth: bluetooth))
        }
        .menuBarExtraStyle(.window)

        // 2) SoundSource 처럼 떼어낼 수 있는 독립 창 (기본은 항상 위에 떠 있음)
        Window(appDisplayName, id: AppPresentation.windowID) {
            MainPopoverView(monitor: monitor, output: output, bluetooth: bluetooth, presentation: presentation, updater: updater, mode: .window)
                .onAppear { presentation.windowDidAppear() }
                .onDisappear { presentation.windowDidDisappear() }
        }
        .windowResizability(.contentSize)
        .windowLevel(presentation.keepWindowOnTop ? .floating : .normal)
        .defaultPosition(.topTrailing)
        .defaultLaunchBehavior(presentation.openWindowAtLaunch ? .presented : .suppressed)
    }
}
