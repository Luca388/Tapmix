import CoreAudio
import SwiftUI

/// macOS 제어 센터의 "사운드" 메뉴와 같은 모양의 출력 섹션:
/// 볼륨 슬라이더 / 출력 장치 목록 (단일 선택 + 전체 다중 출력) / 사운드 설정…
struct OutputSectionView<Accessory: View>: View {
    let output: OutputDeviceController
    let monitor: AudioProcessMonitor
    let bluetooth: BluetoothAudioMonitor
    @ViewBuilder let accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Sound")
                    .font(.headline)
                Spacer()
                AirPlayButton()
                    .frame(width: 20, height: 20)
                    .help("AirPlay")
                accessory
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // 단일 출력일 때는 상단에 제어 센터 스타일 메인 볼륨 슬라이더를 두고,
            // 전체 다중 출력 중에는 각 활성 장치 행 아래에서 기기별 하드웨어 볼륨을 개별 조절한다.
            if !monitor.isGlobalMultiOutputActive {
                volumeRow
                    .padding(.horizontal, 14)

                Divider()
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
            } else {
                Divider()
                    .padding(.horizontal, 14)
                    .padding(.bottom, 8)
            }

            outputHeader
                .padding(.horizontal, 14)
                .padding(.bottom, 4)

            VStack(spacing: 2) {
                ForEach(output.devices) { device in
                    let pairedInfo = bluetooth.device(forHALUID: device.uid, name: device.name)
                    let isPrimary = device.id == output.selectedID
                    let isMultiActive = monitor.isGlobalMultiOutputActive
                    let isActive = isMultiActive ? monitor.isInGlobalMultiOutput(uid: device.uid) : isPrimary
                    let showMultiToggle = output.devices.count > 1 && (isMultiActive || !isPrimary)

                    OutputDeviceRow(
                        symbolName: pairedInfo?.symbolName ?? device.symbolName,
                        title: device.name,
                        isSelected: isActive,
                        isPrimaryBadge: isMultiActive && isPrimary,
                        isConnecting: false,
                        multiToggleState: showMultiToggle ? (isActive ? .included : .available) : .hidden,
                        inlineVolume: isMultiActive && isActive ? output.volumeState(for: device.id) : nil,
                        volumeLimit: output.volumeLimit,
                        onSelect: {
                            monitor.switchOutputDevice(toUID: device.uid, name: device.name) {
                                output.select(deviceID: device.id)
                            }
                        },
                        onToggleMulti: {
                            monitor.toggleGlobalMultiOutput(uid: device.uid)
                        },
                        onSetVolume: { value in
                            output.setVolume(value, for: device.id)
                        },
                        onVolumeEditingChanged: { dragging in
                            output.setVolumeDragging(dragging, for: device.id)
                        },
                        onToggleMute: {
                            output.toggleMute(for: device.id)
                        }
                    )
                }

                ForEach(disconnectedBluetooth) { device in
                    OutputDeviceRow(
                        symbolName: device.symbolName,
                        title: device.name,
                        isSelected: false,
                        isPrimaryBadge: false,
                        isConnecting: bluetooth.connectingAddress == device.address,
                        multiToggleState: .hidden,
                        inlineVolume: nil,
                        volumeLimit: nil,
                        onSelect: {
                            connect(device)
                        },
                        onToggleMulti: {},
                        onSetVolume: { _ in },
                        onVolumeEditingChanged: { _ in },
                        onToggleMute: {}
                    )
                }
            }
            .padding(.horizontal, 6)

            if let message = bluetooth.connectError {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
            }

            if bluetooth.isAccessDenied {
                Button {
                    BluetoothAudioMonitor.openPrivacySettings()
                } label: {
                    Text("Bluetooth access is off, so disconnected headphones can't be listed. Click to open Privacy settings.")
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.top, 4)
            }

            Divider()
                .padding(.horizontal, 14)
                .padding(.vertical, 6)

            MenuRowButton(title: "Sound Settings…") {
                AppPresentation.openSoundSettings()
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .onAppear {
            bluetooth.refresh()
            bluetooth.beginProximityScan()
        }
        .onDisappear { bluetooth.endProximityScan() }
        .onChange(of: output.devices) { bluetooth.refresh() }
    }

    private var outputHeader: some View {
        HStack(spacing: 6) {
            Text("Output")
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)

            if monitor.isGlobalMultiOutputActive {
                Text("Multi \(monitor.activeGlobalOutputUIDs.count)")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .help("Outputting simultaneously to all selected devices. Adjust each device's hardware volume independently.")
            }

            Spacer(minLength: 4)

            if monitor.isGlobalMultiOutputActive {
                Button("Exit Multi-Output") {
                    monitor.resetGlobalMultiOutput()
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Disable global multi-output and use only the primary output device")
            }
        }
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Button {
                output.toggleMute()
            } label: {
                Image(systemName: output.isMuted ? "speaker.slash.fill" : "speaker.fill")
                    .frame(width: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(output.isMuted ? .red : .secondary)
            .disabled(!output.hasMuteControl)
            .help(output.isMuted ? LocalizedStringKey("Unmute") : LocalizedStringKey("Mute"))

            SystemVolumeSlider(
                value: Binding(get: { output.volume }, set: { output.setVolume($0) }),
                limit: output.volumeLimit,
                onEditingChanged: { output.setVolumeDragging($0) }
            )
            .help(output.volumeLimit.map { String(localized: "Limit \(Int($0 * 100))%") } ?? "")
            .disabled(!output.hasVolumeControl)
            .opacity(output.hasVolumeControl ? 1 : 0.4)

            Image(systemName: "speaker.wave.3.fill")
                .foregroundStyle(.secondary)
                .frame(width: 24)
        }
    }

    /// 페어링은 됐지만 지금 오디오 장치로 연결되어 있지 않은 헤드폰/AirPods 중 근처에서 잡히는 것.
    /// 꺼져 있거나 케이스에 들어 있는 기기는 눌러도 연결되지 않으므로 보여 주지 않는다.
    private var disconnectedBluetooth: [BluetoothAudioDevice] {
        bluetooth.devices.filter { paired in
            bluetooth.isNearby(paired)
                && !output.devices.contains { paired.matches(halUID: $0.uid, halName: $0.name) }
        }
    }

    private func connect(_ device: BluetoothAudioDevice) {
        // 다른 기기 연결이 진행 중이면 그 기기의 "나타나면 선택" 대기를 덮어쓰지 않는다
        guard bluetooth.connectingAddress == nil else { return }
        output.selectWhenConnected(device) {
            bluetooth.finishConnecting()
        }
        bluetooth.connect(device) {
            output.cancelPendingBluetooth()
        }
    }
}

// MARK: - Rows

/// 원형 아이콘 + 이름 + (선택적) 다중 출력 토글 + (다중 출력 중) 인라인 기기별 볼륨 슬라이더.
struct OutputDeviceRow: View {
    enum MultiToggleState { case hidden, available, included }

    let symbolName: String
    let title: String
    let isSelected: Bool
    let isPrimaryBadge: Bool
    let isConnecting: Bool
    let multiToggleState: MultiToggleState
    let inlineVolume: OutputDeviceController.DeviceVolumeState?
    let volumeLimit: Float?
    let onSelect: () -> Void
    let onToggleMulti: () -> Void
    let onSetVolume: (Float) -> Void
    let onVolumeEditingChanged: (Bool) -> Void
    let onToggleMute: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.1))
                        Image(systemName: symbolName)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                    }
                    .frame(width: 28, height: 28)

                    Text(title)
                        .lineLimit(1)

                    if isPrimaryBadge {
                        Text("Primary")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                            .help("Primary output device — used for app volume profiles and clock sync")
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)

                if isConnecting {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    switch multiToggleState {
                    case .hidden:
                        EmptyView()
                    case .available:
                        Button(action: onToggleMulti) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 15))
                                .foregroundStyle(isHovering ? Color.accentColor : Color.secondary)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Add to global multi-output")
                    case .included:
                        Button(action: onToggleMulti) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 22, height: 22)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove from global multi-output")
                    }
                }
            }

            if let volumeState = inlineVolume {
                HStack(spacing: 8) {
                    MuteButton(isMuted: volumeState.isMuted, isEnabled: volumeState.hasMuteControl, action: onToggleMute)

                    SystemVolumeSlider(
                        value: Binding(get: { volumeState.volume }, set: onSetVolume),
                        limit: volumeLimit,
                        height: 16,
                        onEditingChanged: onVolumeEditingChanged
                    )
                    .help(volumeState.hasVolumeControl
                          ? (volumeLimit.map { String(localized: "Limit \(Int($0 * 100))%") } ?? "")
                          : String(localized: "This device does not support system volume control"))
                    .disabled(!volumeState.hasVolumeControl)
                    .opacity(volumeState.hasVolumeControl ? 1 : 0.4)

                    if volumeState.hasVolumeControl {
                        PercentLabel(value: volumeState.volume)
                    } else {
                        Text("Fixed")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .frame(width: 36, alignment: .trailing)
                    }
                }
                .padding(.leading, 38)
                .padding(.bottom, 2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovering ? Color.primary.opacity(0.08) : .clear)
        )
        .onHover { isHovering = $0 }
    }
}

/// "사운드 설정…" 처럼 메뉴 항목 모양의 버튼
struct MenuRowButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Text(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovering ? Color.primary.opacity(0.08) : .clear)
            )
            .contentShape(Rectangle())
            .onTapGesture(perform: action)
            .onHover { isHovering = $0 }
    }
}

// MARK: - Shared controls

/// 제어 센터 스타일의 굵은 캡슐 슬라이더 (value 0...1)
struct SystemVolumeSlider: View {
    @Binding var value: Float
    /// 상한이 있으면 그 위치에 눈금을 그린다
    var limit: Float? = nil
    var height: CGFloat = 22
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var isDragging = false

    var body: some View {
        GeometryReader { geo in
            let travel = max(geo.size.width - height, 1)
            let x = CGFloat(min(max(value, 0), 1)) * travel

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: x + height)
                if let limit {
                    Capsule()
                        .fill(Color.orange)
                        .frame(width: 2, height: height - 8)
                        .offset(x: CGFloat(limit) * travel + height / 2 - 1)
                }
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .frame(width: height, height: height)
                    .offset(x: x)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !isDragging {
                            isDragging = true
                            onEditingChanged(true)
                        }
                        let fraction = (drag.location.x - height / 2) / travel
                        value = Float(min(max(fraction, 0), 1))
                    }
                    .onEnded { _ in
                        if isDragging {
                            isDragging = false
                            onEditingChanged(false)
                        }
                    }
            )
            .onDisappear {
                if isDragging {
                    isDragging = false
                    onEditingChanged(false)
                }
            }
        }
        .frame(height: height)
    }
}

struct MuteButton: View {
    let isMuted: Bool
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.fill")
                .frame(width: 18, height: 18)
                .foregroundStyle(isMuted ? .red : .secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(isMuted ? LocalizedStringKey("Unmute") : LocalizedStringKey("Mute"))
    }
}

struct PercentLabel: View {
    let value: Float

    var body: some View {
        Text("\(Int((value * 100).rounded()))%")
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .frame(width: 36, alignment: .trailing)
    }
}

/// 볼륨을 기본값(100%, 음소거 해제)으로 되돌리는 버튼. 기본값일 땐 숨기되 자리는 유지한다 —
/// 나타났다 사라지며 슬라이더 폭이 바뀌면 드래그 중인 손잡이가 포인터에서 어긋난다.
struct ResetButton: View {
    let isVisible: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 16, height: 18)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isVisible ? 1 : 0)
        .disabled(!isVisible)
        .help("Reset to default (100%)")
    }
}
