import AudioToolbox
import CoreAudio
import Observation
import os

/// 상단 "출력" 섹션: 출력 장치 목록/선택, 시스템 볼륨, 시스템 음소거.
@MainActor
@Observable
final class OutputDeviceController {
    struct Device: Identifiable, Hashable {
        let id: AudioObjectID
        let uid: String
        let name: String
        let transportType: UInt32

        var isAirPlay: Bool { transportType == kAudioDeviceTransportTypeAirPlay }
        var isBluetooth: Bool {
            transportType == kAudioDeviceTransportTypeBluetooth || transportType == kAudioDeviceTransportTypeBluetoothLE
        }

        var symbolName: String {
            if isAirPlay { return "airplayaudio" }
            if isBluetooth { return "headphones" }
            switch transportType {
            case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
            case kAudioDeviceTransportTypeUSB: return "cable.connector"
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "display"
            default: return "hifispeaker"
            }
        }
    }

    struct DeviceVolumeState: Equatable {
        var volume: Float = 0
        var isMuted = false
        var hasVolumeControl = false
        var hasMuteControl = false
    }

    var selectedDevice: Device? { devices.first { $0.id == selectedID } }

    private(set) var devices: [Device] = []
    private(set) var selectedID: AudioObjectID?
    /// 연결된 모든 출력 장치의 하드웨어 볼륨/음소거 상태 (다중 출력 중 장치별 개별 볼륨 제어용)
    private(set) var deviceVolumes: [AudioObjectID: DeviceVolumeState] = [:]
    /// 0...1. 장치가 볼륨 컨트롤을 지원하지 않으면 hasVolumeControl == false
    private(set) var volume: Float = 0
    private(set) var isMuted = false
    private(set) var hasVolumeControl = false
    private(set) var hasMuteControl = false
    /// 시스템 볼륨 상한 (청력 보호). nil 이면 제한 없음.
    /// 볼륨 키나 제어 센터로 올려도 리스너가 상한으로 되돌린다.
    private(set) var volumeLimit: Float?

    static let volumeLimitChoices: [Float] = [0.9, 0.8, 0.7, 0.6, 0.5]

    private let system = AudioHardwareSystem.shared
    private var systemListeners: [PropertyListener] = []
    private var deviceListeners: [AudioObjectID: [PropertyListener]] = [:]
    /// 연결 중인 블루투스 기기. HAL 에 나타나면 기본 출력으로 고른다.
    private var pendingBluetooth: (device: BluetoothAudioDevice, onAppear: () -> Void)?

    // 'vmvc' — 채널별 볼륨만 있는 장치도 HAL 이 하나의 메인 볼륨처럼 보여준다
    private let volumeSelector = kAudioHardwareServiceDeviceProperty_VirtualMainVolume

    /// 드래그 중에는 HAL 에코(지연된 리스너 콜백·블루투스 16단계 양자화)가 슬라이더를 되튀기지 않게 장치별로 무시한다
    @ObservationIgnored private var draggingDeviceIDs: Set<AudioObjectID> = []
    @ObservationIgnored private var ignoreVolumeEchoUntil: [AudioObjectID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var settleTasks: [AudioObjectID: Task<Void, Never>] = [:]

    /// HAL 볼륨 쓰기를 메인 스레드 밖에서 장치별로 직렬·병합(coalesce) 처리한다
    @ObservationIgnored private let volumeWriteQueue = DispatchQueue(label: "com.yu.Tapmix.volumeWrite", qos: .userInteractive)
    @ObservationIgnored private let pendingVolumeWrites = OSAllocatedUnfairLock<PendingVolumeWrites>(initialState: .init())

    private struct PendingVolumeWrites {
        var values: [AudioObjectID: Float] = [:]
        var isScheduled = false
    }

    init() {
        let savedLimit = UserDefaults.standard.float(forKey: "systemVolumeLimit")
        volumeLimit = savedLimit > 0 ? savedLimit : nil

        let selectors: [AudioObjectPropertySelector] = [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultOutputDevice,
        ]
        systemListeners = selectors.compactMap { selector in
            try? PropertyListener(objectID: system.id, selector: selector) { [weak self] in
                MainActor.assumeIsolated { self?.refreshDevices() }
            }
        }
        refreshDevices()
    }

    // MARK: - Devices

    func device(forUID uid: String) -> Device? {
        devices.first { $0.uid == uid }
    }

    func refreshDevices() {
        let all = (try? system.devices) ?? []
        devices = all.compactMap { device in
            guard let config = try? device.outputStreamConfiguration,
                  config.contains(where: { $0.mNumberChannels > 0 }),
                  (try? device.isHidden) != true,
                  // 우리가 만든 private aggregate ("Tapmix Tap") 는 만든 프로세스에겐 보인다 — 숨긴다
                  !Self.isOwnAggregate(device)
            else { return nil }
            return Device(
                id: device.id,
                uid: (try? device.uid) ?? "",
                name: (try? device.name) ?? String(localized: "Unknown Device"),
                transportType: Self.read(UInt32.self, device.id, PropertyAddress(kAudioDevicePropertyTransportType)) ?? 0
            )
        }

        if let current = try? system.defaultOutputDevice, Self.isOwnAggregate(current) {
            // 어쩌다 우리 aggregate 가 기본 출력이 됐다면 첫 번째 실제 장치로 되돌린다
            if let fallback = devices.first {
                try? system.setDefaultOutputDevice(AudioHardwareDevice(id: fallback.id))
            }
        }
        let previousID = selectedID
        selectedID = try? system.defaultOutputDevice?.id
        if selectedID != previousID, let previousID {
            clearDragState(for: previousID)
        }

        if let pending = pendingBluetooth,
           let match = devices.first(where: { pending.device.matches(halUID: $0.uid, halName: $0.name) }) {
            pendingBluetooth = nil
            select(deviceID: match.id)
            pending.onAppear()
        }

        watchAllDevices()
        refreshAllVolumes(force: true)
    }

    /// 블루투스 기기가 연결되어 HAL 장치로 나타나면 기본 출력으로 바꾼다
    func selectWhenConnected(_ device: BluetoothAudioDevice, onAppear: @escaping () -> Void) {
        pendingBluetooth = (device, onAppear)
    }

    func cancelPendingBluetooth() {
        pendingBluetooth = nil
    }

    func select(deviceID: AudioObjectID) {
        guard deviceID != selectedID else { return }
        try? system.setDefaultOutputDevice(AudioHardwareDevice(id: deviceID))
        // 리스너가 refreshDevices 를 다시 부르지만, UI 가 바로 반응하도록 먼저 반영
        selectedID = deviceID
        syncSelectedVolumeSummary()
    }

    func select(deviceUID: String) {
        guard let device = device(forUID: deviceUID) else { return }
        select(deviceID: device.id)
    }

    private static func isOwnAggregate(_ device: AudioHardwareDevice) -> Bool {
        ((try? device.uid) ?? "").hasPrefix(ProcessTap.aggregateUIDPrefix)
    }

    private func watchAllDevices() {
        let currentIDs = Set(devices.map(\.id))
        for id in deviceListeners.keys where !currentIDs.contains(id) {
            deviceListeners[id] = nil
            deviceVolumes[id] = nil
            clearDragState(for: id)
        }

        let selectors = [volumeSelector, kAudioDevicePropertyMute]
        for device in devices where deviceListeners[device.id] == nil {
            let id = device.id
            deviceListeners[id] = selectors.compactMap { selector in
                try? PropertyListener(objectID: id, selector: selector, scope: kAudioObjectPropertyScopeOutput) { [weak self] in
                    MainActor.assumeIsolated { self?.refreshVolume(for: id) }
                }
            }
        }
    }

    private func clearDragState(for id: AudioObjectID) {
        draggingDeviceIDs.remove(id)
        ignoreVolumeEchoUntil[id] = nil
        settleTasks[id]?.cancel()
        settleTasks[id] = nil
        pendingVolumeWrites.withLock { $0.values[id] = nil }
    }

    // MARK: - Volume / mute

    func volumeState(for deviceID: AudioObjectID) -> DeviceVolumeState {
        deviceVolumes[deviceID] ?? DeviceVolumeState()
    }

    func refreshAllVolumes(force: Bool = false) {
        for device in devices {
            refreshVolume(for: device.id, force: force)
        }
        syncSelectedVolumeSummary()
    }

    func refreshVolume(force: Bool = false) {
        if let id = selectedID {
            refreshVolume(for: id, force: force)
        } else {
            syncSelectedVolumeSummary()
        }
    }

    private func refreshVolume(for id: AudioObjectID, force: Bool = false) {
        if !force {
            if draggingDeviceIDs.contains(id) { return }
            if let deadline = ignoreVolumeEchoUntil[id], ContinuousClock.now < deadline { return }
        }
        let volumeAddress = PropertyAddress(volumeSelector, scope: kAudioObjectPropertyScopeOutput)
        let hasVolume = AudioObjectHasProperty(id, [volumeAddress])
        var currentVolume = hasVolume ? (Self.read(Float.self, id, volumeAddress) ?? 0) : 0
        if hasVolume, let limit = volumeLimit, currentVolume > limit + 0.001 {
            // 다른 곳에서 상한 위로 올렸다 — 되돌린다. 쓰기가 리스너를 다시 부르지만 그땐 상한 이하라 멈춘다.
            enqueueVolumeWrite(limit, deviceID: id)
            currentVolume = limit
        }

        let hasMute: Bool
        let muted: Bool
        if let muteAddress = Self.muteAddress(for: id) {
            hasMute = true
            muted = (Self.read(UInt32.self, id, muteAddress) ?? 0) != 0
        } else {
            hasMute = false
            muted = false
        }

        let state = DeviceVolumeState(
            volume: currentVolume,
            isMuted: muted,
            hasVolumeControl: hasVolume,
            hasMuteControl: hasMute
        )
        if deviceVolumes[id] != state {
            deviceVolumes[id] = state
        }
        if id == selectedID {
            syncSelectedVolumeSummary()
        }
    }

    private func syncSelectedVolumeSummary() {
        guard let id = selectedID, let state = deviceVolumes[id] else {
            hasVolumeControl = false
            hasMuteControl = false
            volume = 0
            isMuted = false
            return
        }
        hasVolumeControl = state.hasVolumeControl
        hasMuteControl = state.hasMuteControl
        volume = state.volume
        isMuted = state.isMuted
    }

    func setVolumeDragging(_ dragging: Bool) {
        guard let id = selectedID else { return }
        setVolumeDragging(dragging, for: id)
    }

    func setVolumeDragging(_ dragging: Bool, for id: AudioObjectID) {
        if dragging {
            draggingDeviceIDs.insert(id)
        } else {
            draggingDeviceIDs.remove(id)
        }
        settleTasks[id]?.cancel()
        if dragging {
            ignoreVolumeEchoUntil[id] = nil
        } else {
            // 손을 뗀 직후 마지막 비동기 쓰기의 에코가 지나간 뒤 실제 하드웨어 값과 한 번 맞춘다
            ignoreVolumeEchoUntil[id] = ContinuousClock.now + .milliseconds(150)
            settleTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                self?.ignoreVolumeEchoUntil[id] = nil
                self?.refreshVolume(for: id, force: true)
            }
        }
    }

    func setVolume(_ value: Float) {
        guard let id = selectedID else { return }
        setVolume(value, for: id)
    }

    func setVolume(_ value: Float, for id: AudioObjectID) {
        var state = deviceVolumes[id] ?? DeviceVolumeState()
        guard state.hasVolumeControl else { return }
        let clamped = min(max(value, 0), volumeLimit ?? 1)
        state.volume = clamped
        deviceVolumes[id] = state
        if id == selectedID {
            volume = clamped
        }
        if !draggingDeviceIDs.contains(id) {
            ignoreVolumeEchoUntil[id] = ContinuousClock.now + .milliseconds(120)
        }
        enqueueVolumeWrite(clamped, deviceID: id)
    }

    private func enqueueVolumeWrite(_ value: Float, deviceID: AudioObjectID) {
        let shouldSchedule = pendingVolumeWrites.withLock { state -> Bool in
            state.values[deviceID] = value
            if state.isScheduled { return false }
            state.isScheduled = true
            return true
        }
        guard shouldSchedule else { return }

        let selector = volumeSelector
        let lock = pendingVolumeWrites
        volumeWriteQueue.async {
            while true {
                let batch: [AudioObjectID: Float] = lock.withLock { state in
                    guard !state.values.isEmpty else {
                        state.isScheduled = false
                        return [:]
                    }
                    let copy = state.values
                    state.values.removeAll(keepingCapacity: true)
                    return copy
                }
                guard !batch.isEmpty else { break }
                for (targetID, targetValue) in batch {
                    Self.write(targetValue, targetID, PropertyAddress(selector, scope: kAudioObjectPropertyScopeOutput))
                }
            }
        }
    }

    func setVolumeLimit(_ limit: Float?) {
        volumeLimit = limit
        UserDefaults.standard.set(limit ?? 0, forKey: "systemVolumeLimit")
        refreshAllVolumes(force: true)
    }

    func toggleMute() {
        guard let id = selectedID else { return }
        toggleMute(for: id)
    }

    func toggleMute(for id: AudioObjectID) {
        guard let address = Self.muteAddress(for: id) else { return }
        var state = deviceVolumes[id] ?? DeviceVolumeState()
        let next: UInt32 = state.isMuted ? 0 : 1
        Self.write(next, id, address)
        state.isMuted = next != 0
        deviceVolumes[id] = state
        if id == selectedID {
            isMuted = state.isMuted
        }
    }

    /// 메인 엘리먼트에 mute 가 있으면 그걸, 없으면 1번 채널 것을 쓴다 (많은 USB DAC 이 그렇다)
    private static func muteAddress(for id: AudioObjectID) -> AudioObjectPropertyAddress? {
        let candidates = [
            PropertyAddress(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput),
            PropertyAddress(kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, element: 1),
        ]
        return candidates.first { AudioObjectHasProperty(id, [$0]) }
    }

    // MARK: - HAL property helpers

    nonisolated private static func read<T>(_: T.Type, _ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> T? {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        let err = AudioObjectGetPropertyData(id, &address, 0, nil, &size, pointer)
        return err == noErr ? pointer.pointee : nil
    }

    nonisolated private static func write<T>(_ value: T, _ id: AudioObjectID, _ address: AudioObjectPropertyAddress) {
        var address = address
        var value = value
        AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value)
    }
}
