import SwiftUI

struct MainPopoverView: View {
    enum Mode { case popover, window }

    let monitor: AudioProcessMonitor
    let output: OutputDeviceController
    let bluetooth: BluetoothAudioMonitor
    let presentation: AppPresentation
    let updater: AppUpdater
    let mode: Mode

    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OutputSectionView(output: output, bluetooth: bluetooth) {
                if mode == .popover {
                    detachButton
                }
            }

            Divider()

            appsHeader
            MasterRowView(monitor: monitor)
            permissionBanner

            if monitor.apps.isEmpty {
                Text("Apps playing audio appear here.\nPlay some music or video to get started.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 90)
            } else {
                // MenuBarExtra 팝오버는 뷰의 "이상적 크기"로 창을 잡는데 ScrollView 의 이상적 높이는 0 이라
                // 목록이 접혀버린다. 행 높이가 고정이므로 개수로 높이를 직접 계산해 준다.
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(monitor.apps) { app in
                            AppRowView(app: app, monitor: monitor)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .frame(height: min(CGFloat(monitor.apps.count) * AppRowView.height + 6, 440))
                .animation(.snappy(duration: 0.25), value: monitor.apps.map(\.id))
            }

            if let message = presentation.launchAtLoginError {
                Divider()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }

            if let message = monitor.errorMessage {
                Divider()
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }

            Divider()
            footer
        }
        .frame(width: 340)
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    /// "앱 · AirPods Pro" — 아래 볼륨들이 어느 출력 장치의 설정인지 보여준다 (장치마다 따로 저장됨)
    private var appsHeader: some View {
        HStack(spacing: 6) {
            sectionHeader("Apps")
            if let name = monitor.deviceName {
                Text(name)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .padding(.leading, -12)
                    .help("App volumes are remembered separately per output device")
            }
            Spacer(minLength: 8)
            if monitor.hasAnyCustomVolume {
                Button("Reset All") { monitor.resetAllVolumes() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 10)
                    .padding(.bottom, 4)
                    .padding(.trailing, 12)
                    .help("Reset master and all app volumes for this output device to 100%")
            }
        }
    }

    @ViewBuilder
    private var permissionBanner: some View {
        switch monitor.permission.status {
        case .granted:
            EmptyView()
        case .unknown:
            // 권한은 볼륨을 처음 바꿀 때 요청한다. 그 전에는 배너를 띄울 이유가 없다.
            if monitor.isMasterActive || monitor.apps.contains(where: \.hasCustomVolume) {
                banner(
                    icon: "hourglass",
                    text: "System Audio Recording permission is required to adjust per-app volume. Please allow it in the prompt.",
                    buttonTitle: "Request Again"
                ) {
                    monitor.permission.refresh()
                    monitor.requestPermission()
                }
            }
        case .denied:
            banner(
                icon: "exclamationmark.triangle.fill",
                text: "System Audio Recording permission is required for per-app volume control.",
                buttonTitle: "Open Settings"
            ) {
                AudioCapturePermission.openSystemSettings()
            }
        }
    }

    private func banner(icon: String, text: LocalizedStringKey, buttonTitle: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.orange)
            Text(text)
                .font(.caption)
            Spacer(minLength: 0)
            Button(buttonTitle, action: action)
                .font(.caption)
                .controlSize(.small)
        }
        .padding(10)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
    }

    /// "창으로 열기" 버튼 (SoundSource 의 detach 와 같은 역할)
    private var detachButton: some View {
        Button {
            openWindow(id: AppPresentation.windowID)
            dismiss()
        } label: {
            Image(systemName: "macwindow.on.rectangle")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Open in Window")
    }

    private var footer: some View {
        HStack {
            Menu {
                Toggle("Show Icon in Dock", isOn: Binding(
                    get: { presentation.showInDock },
                    set: { presentation.showInDock = $0 }
                ))
                Toggle("Keep Window on Top", isOn: Binding(
                    get: { presentation.keepWindowOnTop },
                    set: { presentation.keepWindowOnTop = $0 }
                ))
                Toggle("Open Window at Launch", isOn: Binding(
                    get: { presentation.openWindowAtLaunch },
                    set: { presentation.openWindowAtLaunch = $0 }
                ))
                Divider()
                Picker("Max App Volume", selection: Binding(
                    get: { monitor.maxAppVolume },
                    set: { monitor.setMaxAppVolume($0) }
                )) {
                    ForEach(AudioProcessMonitor.maxAppVolumeChoices, id: \.self) { value in
                        let percent = Int(value * 100)
                        if value > 1 {
                            Text("\(percent)% (Boost)").tag(value)
                        } else {
                            Text("\(percent)%").tag(value)
                        }
                    }
                }
                Picker("System Volume Limit", selection: Binding(
                    get: { output.volumeLimit },
                    set: { output.setVolumeLimit($0) }
                )) {
                    Text("No Limit").tag(Float?.none)
                    ForEach(OutputDeviceController.volumeLimitChoices, id: \.self) { value in
                        Text("\(Int(value * 100))%").tag(Float?.some(value))
                    }
                }
                Divider()
                Toggle("Launch at Login", isOn: Binding(
                    get: { presentation.launchAtLogin },
                    set: { presentation.setLaunchAtLogin($0) }
                ))
                Divider()
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                Toggle("Automatically Check for Updates", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.automaticallyChecksForUpdates = $0 }
                ))
                Divider()
                Button("Open Permission Settings") { AudioCapturePermission.openSystemSettings() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .foregroundStyle(.secondary)

            Spacer()

            if mode == .window {
                Button("Dock to Menu Bar") {
                    dismiss()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.trailing, 10)
            }

            Button("Quit") { NSApplication.shared.terminate(nil) }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
