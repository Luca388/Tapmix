import SwiftUI

/// 앱 한 줄: 아이콘, 이름, 개별 출력 선택 버튼, 레벨미터, 음소거 버튼, 볼륨 슬라이더 + (펼침 시) 개별 출력 장치 서랍
struct AppRowView: View {
    /// 기본 접힌 상태 행 높이 (팝오버 높이 계산에 쓰인다)
    static let height: CGFloat = 58
    private static let drawerRowHeight: CGFloat = 24

    static func expandedDrawerHeight(deviceCount: Int, disconnectedCount: Int) -> CGFloat {
        // 헤더(20) + 기본 출력 따르기(26) + 구분선(9) + 장치 행들 + 패딩(24)
        let rows = max(deviceCount, 1) + disconnectedCount
        return 79 + CGFloat(rows) * drawerRowHeight
    }

    let app: AudioApp
    let monitor: AudioProcessMonitor
    let output: OutputDeviceController
    let isOutputExpanded: Bool
    let onToggleOutputExpanded: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                appIcon
                    .frame(width: 28, height: 28)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .fontWeight(.medium)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        outputBadgeButton
                        playbackIndicator
                    }

                    HStack(spacing: 8) {
                        MuteButton(isMuted: app.isMuted) {
                            monitor.toggleMute(for: app.id)
                        }
                        Slider(value: volumeBinding, in: 0...monitor.maxAppVolume) { editing in
                            if !editing { monitor.markAdjusted(app.id) }
                        }
                            // 100% 초과(부스트) 구간은 주황색으로 알린다
                            .tint(app.volume > 1 ? .orange : nil)
                        PercentLabel(value: app.volume)
                            .onTapGesture(count: 2) { monitor.resetVolume(for: app.id) }
                            .help("Double-click to reset to default (100%)")
                        ResetButton(isVisible: app.hasCustomVolume) {
                            monitor.resetVolume(for: app.id)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .frame(height: Self.height)
            .opacity(app.isMuted ? 0.6 : 1)

            if isOutputExpanded {
                outputDrawer
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Reset Volume to Default") { monitor.resetVolume(for: app.id) }
                .disabled(!app.hasCustomVolume)
            Button("Reset Output (Follow Default)") { monitor.resetAppOutput(for: app.id) }
                .disabled(!app.hasCustomOutput)
            Divider()
            Button("Reset All Settings for This App") { monitor.resetAppAll(for: app.id) }
                .disabled(!app.hasCustomVolume && !app.hasCustomOutput)
        }
    }

    // MARK: - Output badge & drawer

    private var customUIDs: [String] { app.customOutputUIDs ?? [] }

    private var connectedCustomDevices: [OutputDeviceController.Device] {
        customUIDs.compactMap { output.device(forUID: $0) }
    }

    private var disconnectedCustomUIDs: [String] {
        customUIDs.filter { output.device(forUID: $0) == nil }
    }

    private var outputBadgeButton: some View {
        Button(action: onToggleOutputExpanded) {
            if !app.hasCustomOutput {
                Image(systemName: isOutputExpanded ? "chevron.up.circle.fill" : "hifispeaker.2")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isOutputExpanded ? Color.accentColor : Color.secondary)
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            } else if connectedCustomDevices.count >= 2 {
                HStack(spacing: 3) {
                    Image(systemName: "hifispeaker.2.fill")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Multi \(connectedCustomDevices.count)")
                        .font(.caption2)
                        .fontWeight(.semibold)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(isOutputExpanded ? 0.24 : 0.14), in: Capsule())
            } else if let single = connectedCustomDevices.first {
                HStack(spacing: 3) {
                    Image(systemName: single.symbolName)
                        .font(.system(size: 9, weight: .semibold))
                    Text(single.name)
                        .font(.caption2)
                        .fontWeight(.medium)
                        .lineLimit(1)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .frame(maxWidth: 94)
                .background(Color.accentColor.opacity(isOutputExpanded ? 0.24 : 0.14), in: Capsule())
            } else {
                HStack(spacing: 3) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text("Fallback")
                        .font(.caption2)
                        .fontWeight(.medium)
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.orange.opacity(0.14), in: Capsule())
            }
        }
        .buttonStyle(.plain)
        .help(outputBadgeTooltip)
    }

    private var outputBadgeTooltip: String {
        if !app.hasCustomOutput {
            return String(localized: "Choose output device(s) for this app (single or multi-output)")
        }
        if !connectedCustomDevices.isEmpty {
            let names = connectedCustomDevices.map(\.name).joined(separator: ", ")
            return connectedCustomDevices.count > 1
                ? String(localized: "Multi-output: \(names)")
                : String(localized: "Custom output: \(names)")
        }
        return String(localized: "Selected output device is disconnected; falling back to default output")
    }

    private var globalOutputSummary: String {
        let names = monitor.activeGlobalOutputUIDs.compactMap { output.device(forUID: $0)?.name }
        if names.isEmpty { return monitor.deviceName ?? String(localized: "Default Device") }
        return names.joined(separator: " + ")
    }

    private var outputDrawer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Output Devices (Multi-Select)")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Spacer()
                if app.hasCustomOutput {
                    Button("Reset") {
                        monitor.resetAppOutput(for: app.id)
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                    .help("Return to following default output")
                }
            }
            .padding(.bottom, 2)

            // 기본 출력 따르기 (전체 출력 설정 그대로)
            Button {
                monitor.resetAppOutput(for: app.id)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: app.hasCustomOutput ? "circle" : "checkmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(app.hasCustomOutput ? Color.secondary : Color.accentColor)
                        .frame(width: 16)
                    Text("Follow Default Output")
                        .font(.caption)
                        .fontWeight(app.hasCustomOutput ? .regular : .medium)
                    Text("(\(globalOutputSummary))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .frame(height: Self.drawerRowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider()
                .padding(.vertical, 2)

            if output.devices.isEmpty {
                Text("No output devices connected")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(height: Self.drawerRowHeight)
            } else {
                ForEach(output.devices) { device in
                    let isChecked = customUIDs.contains(device.uid)
                    Button {
                        monitor.toggleAppOutput(uid: device.uid, for: app.id)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                                .font(.system(size: 12))
                                .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                                .frame(width: 16)
                            Image(systemName: device.symbolName)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(width: 14)
                            Text(device.name)
                                .font(.caption)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .frame(height: Self.drawerRowHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            ForEach(disconnectedCustomUIDs, id: \.self) { uid in
                Button {
                    monitor.toggleAppOutput(uid: uid, for: app.id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.square.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                            .frame(width: 16)
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .frame(width: 14)
                        Text("Disconnected Device")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text("Remove")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(height: Self.drawerRowHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Click to remove disconnected device (\(uid))"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - Playback & icon

    /// 탭이 걸린 앱만 실제 레벨을 알 수 있다. 원음(100%)으로 두어 탭이 없는 앱은 재생 여부만 표시.
    @ViewBuilder
    private var playbackIndicator: some View {
        if monitor.isTapped(app.id) {
            LevelMeterView(level: app.level, isActive: app.isPlaying && !app.isMuted)
                .frame(width: 44)
        } else if app.isPlaying {
            Image(systemName: "waveform")
                .font(.caption)
                .foregroundStyle(.green)
                .help("Playing")
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        if let icon = app.icon {
            Image(nsImage: icon).resizable()
        } else {
            Image(systemName: "app.dashed")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private var volumeBinding: Binding<Float> {
        Binding(get: { app.volume }, set: { monitor.setVolume($0, for: app.id) })
    }
}
