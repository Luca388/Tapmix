import AppKit
import CoreAudio
import Observation

/// UI 의 앱 한 줄. 헬퍼 프로세스(Safari 의 WebKit.GPU 등)는 부모 앱으로 묶는다.
struct AudioApp: Identifiable {
    /// 책임 프로세스(부모 앱)의 pid — 그룹 키
    let id: pid_t
    let bundleID: String?
    let name: String
    let icon: NSImage?
    /// 이 앱에 속한 HAL process object 들
    var processIDs: [AudioObjectID]
    var isPlaying: Bool
    /// 0...1 표시용 레벨 (감쇠 적용)
    var level: Float = 0
    /// 슬라이더 위치 (0...maxAppVolume). 실제 게인은 VolumeCurve.gain(for:) 로 바꿔서 쓴다.
    var volume: Float = 1
    var isMuted = false
    /// 앱별 개별 출력 장치 UID 목록. nil 이면 상단의 기본/전체 다중 출력을 따른다.
    var customOutputUIDs: [String]? = nil

    var settingsKey: String { bundleID ?? name }
    /// 사용자가 이 앱의 볼륨/음소거를 바꿨는지. 원음 그대로(100%, 음소거 아님)면 볼륨용 탭이 필요 없다.
    var hasCustomVolume: Bool { isMuted || volume != 1 }
    /// 사용자가 이 앱에 개별 출력 장치(단일 또는 다중)를 지정했는지
    var hasCustomOutput: Bool { !(customOutputUIDs ?? []).isEmpty }
}

/// 슬라이더 위치 → 게인(진폭 배율). 귀는 소리 크기를 dB(로그)로 느끼므로 위치를 그대로 곱하면
/// 위쪽 절반에서는 거의 안 줄어들고 변화가 맨 아래에 몰린다.
/// - 0...1: 위치³ (50% ≈ −18 dB, 25% ≈ −36 dB). 오디오 페이더에서 흔히 쓰는 근사.
/// - 1 초과(부스트): 위치 1 늘 때마다 +6 dB (200% = 게인 2), dB 기준으로 고르게.
enum VolumeCurve {
    static func gain(for position: Float) -> Float {
        position <= 1 ? position * position * position : exp2(position - 1)
    }

    static func position(for gain: Float) -> Float {
        gain <= 1 ? cbrt(gain) : 1 + log2(gain)
    }
}

private struct AppAudioSettings: Codable {
    var volume: Float
    var isMuted: Bool
}

/// 출력 장치 하나에 대한 설정. 장치(UID)마다 따로 저장되어, 장치를 바꾸면 그 장치의 설정으로 전환된다.
private struct DeviceProfile: Codable {
    var apps: [String: AppAudioSettings] = [:]
    var masterVolume: Float = 1
    var isMasterMuted = false
    var recentlyAdjusted: [String] = []
}

/// Core Audio 에 등록된 프로세스를 앱 단위로 묶어 추적하고,
/// 볼륨을 바꾸거나 음소거한 앱에만 탭을 걸어 볼륨/음소거/레벨을 처리한다.
///
/// 모든 앱에 탭을 상시로 걸면 macOS 의 "시스템 오디오 녹음" 표시가 항상 켜지고
/// 오디오 하드웨어가 잠들지 못해 배터리도 먹는다. 그래서 필요한 앱에만 건다.
/// 볼륨을 바꾼 앱은 재생 중이 아니어도 탭을 유지한다 — 재생 시작 순간 원래 볼륨으로 튀는 걸 막기 위해.
///
/// 앱 볼륨/음소거, 마스터, 최근 조절 순서는 출력 장치마다 따로 기억한다 (예: 스피커에선 Spotify 40%,
/// AirPods 에선 100%). 처음 쓰는 장치는 전부 100% 에서 시작한다.
@MainActor
@Observable
final class AudioProcessMonitor {
    private(set) var apps: [AudioApp] = []
    private(set) var errorMessage: String?
    let permission = AudioCapturePermission()

    /// 모든 앱 볼륨에 곱해지는 마스터 볼륨 (0...1). 앱 사이의 비율은 그대로 유지된다.
    private(set) var masterVolume: Float
    private(set) var isMasterMuted: Bool
    /// 앱 슬라이더 최대치. 1 보다 크면 부스트 (클리핑은 ProcessTap 에서 막는다).
    private(set) var maxAppVolume: Float

    static let maxAppVolumeChoices: [Float] = [1, 1.5, 2]

    /// 지금 설정이 적용되는 출력 장치 이름 (UI 표시용)
    private(set) var deviceName: String?
    /// 현재 기본 출력 장치의 UID
    private(set) var deviceUID: String
    /// 현재 연결된 실제 출력 장치 UID 집합 (연결/해제 즉시 반응용)
    private(set) var connectedOutputUIDs: Set<String> = []
    /// 전체 다중 출력에 포함된 장치 UID 목록. 비어 있으면 기본 출력 장치 하나만 사용한다.
    private(set) var globalMultiOutputUIDs: [String] = []
    /// 앱별(settingsKey) 개별 출력 장치 UID 목록. 장치별 볼륨 프로필과 별도로 유지된다.
    private var appOutputRoutes: [String: [String]] = [:]

    private let system = AudioHardwareSystem.shared
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    private var taps: [pid_t: ProcessTap] = [:]
    /// 마스터 또는 전체 다중 출력이 켜져 있을 때 개별 설정이 없는 모든 앱을 한 번에 처리하는 공유 탭
    private var masterTap: ProcessTap?
    private var systemListeners: [PropertyListener] = []
    private var processListeners: [AudioObjectID: PropertyListener] = [:]
    /// Core Audio 에 등록된 (자기 자신 제외) 모든 프로세스 ID.
    /// macOS 에서 kAudioProcessPropertyIsRunningOutput 리스너가 발화하지 않는 경우가 있어
    /// 주기적으로 재생 상태 변화를 확인하는 데 쓴다.
    private var trackedProcessIDs: [AudioObjectID] = []
    private var playingProcessIDs: Set<AudioObjectID> = []
    private var playbackPollTick = 0
    private var meterTimer: Timer?
    // 아래 settings / recentlyAdjusted / masterVolume / isMasterMuted 는 현재 장치(deviceUID)의 값이다.
    // 저장할 때 profiles[deviceUID] 에 되돌려 쓰고, 장치가 바뀌면 새 장치의 프로필을 불러온다.
    private var profiles: [String: DeviceProfile] = [:]
    private var settings: [String: AppAudioSettings]
    /// 볼륨/음소거를 조절한 앱의 settingsKey, 최근 것부터. 목록 맨 위에 이 순서로 쌓인다.
    private var recentlyAdjusted: [String]
    private static let recentlyAdjustedLimit = 50
    private var isRequestingPermission = false
    private var permissionWaiters: [@MainActor () -> Void] = []
    private var pendingTapCleanup: DispatchWorkItem?
    /// UI 에서 기본 출력을 직접 바꿀 때 미리 전환한 장치 UID (뒤따르는 HAL 콜백에서 중복 재생성 방지)
    private var lastPreSwitchedUID: String?
    private var lastPreSwitchedAt: Date?

    private static let profilesKey = "deviceProfiles"
    private static let globalMultiOutputKey = "globalMultiOutputUIDs"
    private static let appOutputRoutesKey = "appOutputRoutes"

    init() {
        maxAppVolume = UserDefaults.standard.object(forKey: "maxAppVolume") as? Float ?? 1
        let (uid, name) = Self.currentOutputDevice()
        deviceUID = uid
        deviceName = name
        connectedOutputUIDs = Self.connectedOutputDeviceUIDs()
        globalMultiOutputUIDs = UserDefaults.standard.stringArray(forKey: Self.globalMultiOutputKey) ?? []
        if let data = UserDefaults.standard.data(forKey: Self.appOutputRoutesKey),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            appOutputRoutes = decoded
        }

        let loaded = Self.loadProfiles(currentUID: uid)
        profiles = loaded
        let profile = loaded[uid] ?? DeviceProfile()
        settings = profile.apps
        masterVolume = profile.masterVolume
        isMasterMuted = profile.isMasterMuted
        recentlyAdjusted = profile.recentlyAdjusted

        let processListSelector = kAudioHardwarePropertyProcessObjectList
        let outputDeviceSelector = kAudioHardwarePropertyDefaultOutputDevice
        let devicesSelector = kAudioHardwarePropertyDevices
        systemListeners = [
            try? PropertyListener(objectID: system.id, selector: processListSelector) { [weak self] in
                MainActor.assumeIsolated { self?.refresh() }
            },
            try? PropertyListener(objectID: system.id, selector: outputDeviceSelector) { [weak self] in
                MainActor.assumeIsolated { self?.outputDeviceChanged() }
            },
            try? PropertyListener(objectID: system.id, selector: devicesSelector) { [weak self] in
                MainActor.assumeIsolated { self?.devicesChanged() }
            },
        ].compactMap { $0 }

        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateLevels() }
        }

        // 초기 프로세스 목록을 읽는다. 권한 요청은 앱 시작 시 TapmixApp 에서 블루투스 권한과 함께 한 번에 진행한다.
        refresh()
    }

    // MARK: - Public controls

    func setVolume(_ value: Float, for pid: pid_t) {
        guard let index = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[index].volume = Self.snapToUnity(min(max(value, 0), maxAppVolume), range: maxAppVolume)
        applyGain(apps[index])
    }

    func setMasterVolume(_ value: Float) {
        masterVolume = Self.snapToUnity(min(max(value, 0), 1), range: 1)
        saveSettings()
        applyMaster()
    }

    func toggleMasterMute() {
        isMasterMuted.toggle()
        saveSettings()
        applyMaster()
    }

    /// 최대치를 줄이면 그보다 큰 앱 볼륨은 새 최대치로 내린다
    func setMaxAppVolume(_ value: Float) {
        maxAppVolume = value
        UserDefaults.standard.set(value, forKey: "maxAppVolume")
        for index in apps.indices where apps[index].volume > value {
            apps[index].volume = value
            applyGain(apps[index])
        }
        for (key, saved) in settings where saved.volume > value {
            settings[key]?.volume = value
        }
        // 다른 장치의 프로필도 새 최대치에 맞춘다
        for (uid, profile) in profiles where uid != deviceUID {
            for (key, saved) in profile.apps where saved.volume > value {
                profiles[uid]?.apps[key]?.volume = value
            }
        }
        saveSettings()
    }

    /// 마스터가 원음이 아니면(100% 미만 또는 음소거) 개별 볼륨이 없는 모든 앱에 마스터 탭이 필요하다
    var isMasterActive: Bool { isMasterMuted || masterVolume < 1 }

    private var masterGain: Float {
        isMasterMuted ? 0 : VolumeCurve.gain(for: masterVolume)
    }

    func gain(for app: AudioApp) -> Float {
        (app.isMuted || isMasterMuted) ? 0 : VolumeCurve.gain(for: app.volume) * VolumeCurve.gain(for: masterVolume)
    }

    /// 100% 근처는 정확히 1 로 붙인다. 슬라이더로 정확히 1.0 을 맞추기 어려운데, 1 이어야 탭이 해제된다.
    private static func snapToUnity(_ value: Float, range: Float) -> Float {
        abs(value - 1) < range * 0.01 ? 1 : value
    }

    private func applyMaster() {
        if isMasterActive {
            pendingTapCleanup?.cancel()
            pendingTapCleanup = nil
        }
        for app in apps {
            taps[app.id]?.control.gain.store(gain(for: app), ordering: .relaxed)
        }
        masterTap?.control.gain.store(masterGain, ordering: .relaxed)
        if isMasterActive {
            syncTaps()
        } else {
            scheduleTapCleanup()
        }
    }

    func isTapped(_ pid: pid_t) -> Bool {
        taps[pid] != nil
    }

    func toggleMute(for pid: pid_t) {
        guard let index = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[index].isMuted.toggle()
        applyGain(apps[index])
        markAdjusted(pid)
    }

    /// 앱 하나를 기본값(100%, 음소거 해제)으로 되돌린다. 원음이 되므로 탭은 잠시 뒤 해제되고,
    /// 최근 조절 목록에서도 빠져 원래 정렬 위치로 돌아간다.
    func resetVolume(for pid: pid_t) {
        guard let index = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[index].volume = 1
        apps[index].isMuted = false
        recentlyAdjusted.removeAll { $0 == apps[index].settingsKey }
        applyGain(apps[index])
        apps = sorted(apps)
    }

    /// 마스터만 기본값(100%, 음소거 해제)으로 되돌린다. 앱별 볼륨은 그대로.
    func resetMaster() {
        masterVolume = 1
        isMasterMuted = false
        saveSettings()
        applyMaster()
    }

    /// 현재 출력 장치의 마스터와 모든 앱 볼륨을 기본값으로 되돌린다.
    /// 지금 목록에 없는 앱의 저장값도 지운다. 다른 장치의 프로필은 건드리지 않는다.
    func resetAllVolumes() {
        for index in apps.indices {
            apps[index].volume = 1
            apps[index].isMuted = false
        }
        settings = [:]
        recentlyAdjusted = []
        apps = sorted(apps)
        resetMaster()
    }

    /// 마스터나 앱 중 하나라도 기본 볼륨이 아닌지
    var hasAnyCustomVolume: Bool {
        isMasterActive || !settings.isEmpty
    }

    // MARK: - Multi-output & per-app routing

    /// 현재 연결된 장치 기준으로 실제로 적용 중인 전체 출력 장치 UID 목록.
    /// 항상 기본 출력 장치(deviceUID)가 맨 앞(클럭 마스터)에 온다.
    var activeGlobalOutputUIDs: [String] {
        var result: [String] = []
        if !deviceUID.isEmpty, connectedOutputUIDs.contains(deviceUID) {
            result.append(deviceUID)
        }
        for uid in globalMultiOutputUIDs where connectedOutputUIDs.contains(uid) && !result.contains(uid) {
            result.append(uid)
        }
        if result.isEmpty, !deviceUID.isEmpty {
            result.append(deviceUID)
        }
        return result
    }

    /// 전체 다중 출력이 실제로 2개 이상 장치로 활성화되어 있는지
    var isGlobalMultiOutputActive: Bool {
        activeGlobalOutputUIDs.count > 1
    }

    /// 특정 앱에 개별 출력 지정이 하나라도 있는지
    var hasAnyCustomAppOutput: Bool {
        !appOutputRoutes.isEmpty
    }

    /// 전체 다중 출력 또는 앱별 출력 지정이 하나라도 설정되어 있는지
    var hasAnyMultiOutput: Bool {
        isGlobalMultiOutputActive || !globalMultiOutputUIDs.isEmpty || hasAnyCustomAppOutput
    }

    /// 볼륨 또는 출력 설정 중 하나라도 기본값이 아닌지
    var hasAnyCustomSetting: Bool {
        hasAnyCustomVolume || hasAnyMultiOutput
    }

    /// 권한 배너 표시 여부: 탭이 하나라도 필요한 상태인지
    var needsAnyTap: Bool {
        isMasterActive || isGlobalMultiOutputActive || apps.contains { needsIndividualTap(for: $0) }
    }

    func isInGlobalMultiOutput(uid: String) -> Bool {
        activeGlobalOutputUIDs.contains(uid)
    }

    /// 앱의 개별 출력 설정 중 현재 연결된 장치가 하나라도 있는지
    func hasConnectedCustomOutput(for app: AudioApp) -> Bool {
        guard let custom = app.customOutputUIDs, !custom.isEmpty else { return false }
        return custom.contains { connectedOutputUIDs.contains($0) }
    }

    /// 이 앱에 실제로 적용할 출력 장치 UID 목록 (개별 지정이 모두 연결 해제됐으면 전체 출력으로 폴백)
    func effectiveOutputUIDs(for app: AudioApp) -> [String] {
        if let custom = app.customOutputUIDs, !custom.isEmpty {
            let connected = custom.filter { connectedOutputUIDs.contains($0) }
            if !connected.isEmpty {
                // 시스템 기본 출력이 포함되어 있으면 클럭 마스터로 맨 앞에 둔다
                if connected.contains(deviceUID) {
                    return [deviceUID] + connected.filter { $0 != deviceUID }
                }
                return connected
            }
        }
        return activeGlobalOutputUIDs
    }

    /// 전체 다중 출력에서 특정 장치를 추가하거나 제외한다.
    /// 기본 출력 장치를 체크 해제하면 남은 첫 번째 장치로 기본 출력을 옮긴다.
    func toggleGlobalMultiOutput(uid: String) {
        guard !uid.isEmpty, !uid.hasPrefix(ProcessTap.aggregateUIDPrefix) else { return }
        var list = activeGlobalOutputUIDs
        if list.isEmpty, !deviceUID.isEmpty {
            list = [deviceUID]
        }

        if list.contains(uid) {
            list.removeAll { $0 == uid }
            guard let nextPrimary = list.first else { return }
            if uid == deviceUID {
                // 기본 장치를 제외한 경우: 남은 목록을 먼저 저장한 뒤 기본 출력을 남은 장치로 무중단 전환한다
                globalMultiOutputUIDs = list.count > 1 ? list : []
                saveGlobalMultiOutput()
                let nextName = Self.outputDeviceName(forUID: nextPrimary)
                switchOutputDevice(toUID: nextPrimary, name: nextName) {
                    self.setSystemDefaultOutputDevice(uid: nextPrimary)
                }
                return
            } else {
                globalMultiOutputUIDs = list.count > 1 ? list : []
            }
        } else {
            list.append(uid)
            globalMultiOutputUIDs = list
        }

        saveGlobalMultiOutput()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// 전체 다중 출력을 해제하고 현재 기본 출력 장치 단일 출력으로 되돌린다.
    /// 각 장치의 볼륨 프로필과 개별 앱 출력 지정은 유지한다.
    func resetGlobalMultiOutput() {
        guard !globalMultiOutputUIDs.isEmpty else { return }
        globalMultiOutputUIDs = []
        saveGlobalMultiOutput()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// 특정 앱의 개별 출력 장치 목록에서 장치를 추가/제거한다.
    /// 마지막 장치를 해제하면 "기본 출력 따르기" 로 자동 복귀한다.
    func toggleAppOutput(uid: String, for pid: pid_t) {
        guard !uid.isEmpty, !uid.hasPrefix(ProcessTap.aggregateUIDPrefix),
              let index = apps.firstIndex(where: { $0.id == pid })
        else { return }

        var list = apps[index].customOutputUIDs ?? []
        if list.contains(uid) {
            list.removeAll { $0 == uid }
        } else {
            list.append(uid)
        }

        if list.isEmpty {
            apps[index].customOutputUIDs = nil
            appOutputRoutes[apps[index].settingsKey] = nil
        } else {
            apps[index].customOutputUIDs = list
            appOutputRoutes[apps[index].settingsKey] = list
        }
        saveAppOutputRoutes()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// 특정 앱의 출력을 "기본 출력 따르기" 로 초기화한다. (볼륨 설정은 유지)
    func resetAppOutput(for pid: pid_t) {
        guard let index = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[index].customOutputUIDs = nil
        appOutputRoutes[apps[index].settingsKey] = nil
        saveAppOutputRoutes()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// 특정 앱의 볼륨과 개별 출력 설정을 모두 기본값으로 되돌린다.
    func resetAppAll(for pid: pid_t) {
        guard let index = apps.firstIndex(where: { $0.id == pid }) else { return }
        apps[index].customOutputUIDs = nil
        appOutputRoutes[apps[index].settingsKey] = nil
        saveAppOutputRoutes()
        resetVolume(for: pid)
        syncTaps()
    }

    /// 전체 다중 출력과 모든 앱의 개별 출력 지정을 초기화한다. (각 기기별 볼륨 프로필은 유지)
    func resetAllOutputs() {
        globalMultiOutputUIDs = []
        appOutputRoutes = [:]
        for index in apps.indices {
            apps[index].customOutputUIDs = nil
        }
        saveGlobalMultiOutput()
        saveAppOutputRoutes()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// 현재 장치의 모든 볼륨 + 모든 다중 출력/앱별 출력 지정을 초기화한다.
    /// 다른 장치의 저장된 볼륨 프로필은 건드리지 않는다.
    func resetEverything() {
        globalMultiOutputUIDs = []
        appOutputRoutes = [:]
        for index in apps.indices {
            apps[index].customOutputUIDs = nil
        }
        saveGlobalMultiOutput()
        saveAppOutputRoutes()
        resetAllVolumes()
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        syncTaps()
    }

    /// UI 등에서 기본 출력 장치를 바꿀 때 호출한다.
    /// 시스템 기본 출력을 바꾸기 *전에* 새 장치용 탭을 미리 `.muted` 로 붙이고,
    /// 더 이상 필요 없는 옛 탭은 기본 출력이 바뀐 *뒤에* 해제해 전환 순간 100% 원음이 튀지 않게 한다.
    func switchOutputDevice(toUID uid: String, name: String?, performSwitch: () -> Void) {
        connectedOutputUIDs = Self.connectedOutputDeviceUIDs()
        guard uid != deviceUID, !uid.isEmpty, !uid.hasPrefix(ProcessTap.aggregateUIDPrefix) else {
            performSwitch()
            return
        }

        applyOutputDeviceProfileSwitch(toUID: uid, name: name)
        lastPreSwitchedUID = uid
        lastPreSwitchedAt = Date()

        // 1. 기본 출력 전환 전에 새 장치용 탭을 먼저 확보하고, 제거될 옛 탭은 음소거를 유지한 채 출력만 끈다
        let obsoleteTaps = syncTaps(preferImmediateMute: true, deferRemoval: true)

        // 2. 실제 macOS 기본 출력 장치 전환
        performSwitch()

        // 3. coreaudiod 가 새 기본 장치로 스트림을 넘긴 직후, 더 이상 필요 없는 옛 탭의 음소거를 풀어 원음 복귀
        if !obsoleteTaps.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                for tap in obsoleteTaps {
                    tap.release()
                }
            }
        }
    }

    private func setSystemDefaultOutputDevice(uid: String) {
        guard let devices = try? system.devices,
              let target = devices.first(where: { (try? $0.uid) == uid })
        else { return }
        try? system.setDefaultOutputDevice(target)
    }

    private func needsIndividualTap(for app: AudioApp) -> Bool {
        if app.hasCustomVolume { return true }
        if hasConnectedCustomOutput(for: app) {
            let targets = effectiveOutputUIDs(for: app)
            if targets == [deviceUID] && !isMasterActive { return false }
            return true
        }
        return false
    }

    /// 조절한 앱을 목록 맨 위로 올린다. 슬라이더는 드래그가 끝났을 때 부른다 —
    /// 드래그 중에 행이 움직이면 포인터 아래에서 슬라이더가 빠져나가 버린다.
    func markAdjusted(_ pid: pid_t) {
        guard let app = apps.first(where: { $0.id == pid }) else { return }
        recentlyAdjusted.removeAll { $0 == app.settingsKey }
        recentlyAdjusted.insert(app.settingsKey, at: 0)
        if recentlyAdjusted.count > Self.recentlyAdjustedLimit {
            recentlyAdjusted.removeLast(recentlyAdjusted.count - Self.recentlyAdjustedLimit)
        }
        saveSettings()
        apps = sorted(apps)
    }

    private func applyGain(_ app: AudioApp) {
        if let tap = taps[app.id] {
            tap.control.gain.store(gain(for: app), ordering: .relaxed)
        }

        if app.hasCustomVolume {
            pendingTapCleanup?.cancel()
            pendingTapCleanup = nil
            if taps[app.id] == nil { syncTaps() }
        } else if taps[app.id] != nil {
            // 100% 로 돌아왔으면 개별 탭을 뗀다 (마스터가 켜져 있으면 마스터 탭으로 합류).
            // 슬라이더를 100% 근처에서 흔들 때 탭을 반복 생성/해제하지 않도록 잠깐 기다린다.
            scheduleTapCleanup()
        }

        if app.hasCustomVolume {
            settings[app.settingsKey] = AppAudioSettings(volume: app.volume, isMuted: app.isMuted)
        } else {
            settings[app.settingsKey] = nil
        }
        saveSettings()
    }

    private func scheduleTapCleanup() {
        pendingTapCleanup?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.pendingTapCleanup = nil
                self?.syncTaps()
            }
        }
        pendingTapCleanup = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    /// 앱 시작 시 아직 결정되지 않은 오디오 녹음 권한을 미리 요청한다.
    /// 이미 결정된 상태면 즉시 completion 을 부른다.
    func requestPermissionIfNeeded(completion: @escaping @MainActor () -> Void) {
        permission.refresh()
        guard permission.status == .unknown else {
            completion()
            return
        }
        requestPermission(completion: completion)
    }

    /// 사용자가 배너에서 직접 권한을 요청하거나, 시작 시/탭 생성 시 권한이 필요할 때
    func requestPermission(completion: (@MainActor () -> Void)? = nil) {
        if let completion {
            permissionWaiters.append(completion)
        }
        guard !isRequestingPermission else { return }
        isRequestingPermission = true
        permission.request { [weak self] in
            guard let self else { return }
            self.isRequestingPermission = false
            self.syncTaps()
            let waiters = self.permissionWaiters
            self.permissionWaiters = []
            for waiter in waiters {
                waiter()
            }
        }
    }

    // MARK: - Process list

    func refresh() {
        let processes: [AudioHardwareProcess]
        do {
            processes = try system.processes
        } catch {
            errorMessage = String(localized: "Failed to list audio processes: \(error.localizedDescription)")
            return
        }

        // pid 별로 그룹핑
        struct Group {
            var processIDs: [AudioObjectID] = []
            var isPlaying = false
            var running: NSRunningApplication?
            var fallbackBundleID: String?
        }
        var groups: [pid_t: Group] = [:]
        var allTrackedIDs: [AudioObjectID] = []
        var currentPlayingIDs = Set<AudioObjectID>()

        for process in processes {
            guard let pid = try? process.pid, pid != ownPID else { continue }
            let owner = Self.responsiblePID(for: pid)
            guard owner != ownPID else { continue }

            allTrackedIDs.append(process.id)
            registerProcessListener(for: process.id)

            let isPlaying = (try? process.isRunningOutput) ?? false
            if isPlaying {
                currentPlayingIDs.insert(process.id)
            }
            let running = NSRunningApplication(processIdentifier: owner)
            // Dock 에 뜨는 일반 앱이거나 지금 소리를 내는 것만. 데몬/헬퍼 수십 개는 숨긴다.
            guard isPlaying || running?.activationPolicy == .regular else { continue }

            var group = groups[owner] ?? Group()
            group.processIDs.append(process.id)
            group.isPlaying = group.isPlaying || isPlaying
            group.running = group.running ?? running
            if group.fallbackBundleID == nil, let bundleID = try? process.bundleID, !bundleID.isEmpty {
                group.fallbackBundleID = bundleID
            }
            groups[owner] = group
        }

        var next: [AudioApp] = []
        for (pid, group) in groups {
            let bundleID = group.running?.bundleIdentifier ?? group.fallbackBundleID
            let (name, icon) = Self.displayInfo(pid: pid, bundleID: bundleID, running: group.running)
            let previous = apps.first { $0.id == pid }
            let settingsKey = bundleID ?? name
            let saved = settings[settingsKey]
            let savedRoute = appOutputRoutes[settingsKey]

            next.append(AudioApp(
                id: pid,
                bundleID: bundleID,
                name: name,
                icon: icon,
                processIDs: group.processIDs.sorted(),
                isPlaying: group.isPlaying,
                level: previous?.level ?? 0,
                volume: min(previous?.volume ?? saved?.volume ?? 1, maxAppVolume),
                isMuted: previous?.isMuted ?? saved?.isMuted ?? false,
                customOutputUIDs: previous?.customOutputUIDs ?? savedRoute
            ))
        }
        apps = sorted(next)
        log.notice("refresh: \(next.count, privacy: .public) apps, playing=\(next.filter(\.isPlaying).map(\.name).joined(separator: ","), privacy: .public) permission=\(String(describing: self.permission.status), privacy: .public)")

        trackedProcessIDs = allTrackedIDs
        playingProcessIDs = currentPlayingIDs
        let trackedSet = Set(allTrackedIDs)
        for id in processListeners.keys where !trackedSet.contains(id) {
            processListeners[id] = nil
        }
        syncTaps()
    }

    /// 최근에 조절한 앱이 맨 위 (최근 순), 나머지는 재생 중인 앱 먼저, 그다음 이름 순
    private func sorted(_ list: [AudioApp]) -> [AudioApp] {
        let rank = Dictionary(recentlyAdjusted.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
        return list.sorted { lhs, rhs in
            switch (rank[lhs.settingsKey], rank[rhs.settingsKey]) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): break
            }
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    private func registerProcessListener(for id: AudioObjectID) {
        guard processListeners[id] == nil else { return }
        processListeners[id] = try? PropertyListener(objectID: id, selector: kAudioProcessPropertyIsRunningOutput) { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: - Taps

    /// 볼륨/음소거 또는 개별 출력을 지정한 앱은 개별 탭으로, 마스터나 전체 다중 출력이 켜져 있을 때
    /// 나머지 모든 앱은 마스터 탭 하나로 묶어 관리한다.
    /// 기존 탭을 교체할 때는 먼저 이전 탭의 출력만 끄고(원래 경로 음소거 유지), 새 탭을 `.muted` 로 붙인 뒤
    /// 이전 탭을 `supersede()` 로 정리해 출력 전환·다중 출력 변경 시 원음(100%)이 잠깐 튀는 현상을 막는다.
    @discardableResult
    private func syncTaps(
        preferImmediateMute: Bool = false,
        forceRecreateAll: Bool = false,
        deferRemoval: Bool = false
    ) -> [ProcessTap] {
        let defaultTargets = activeGlobalOutputUIDs
        let globalMulti = defaultTargets.count > 1

        let needed = apps.filter { needsIndividualTap(for: $0) }
        let neededPIDs = Set(needed.map(\.id))
        let masterApps = apps.filter { !neededPIDs.contains($0.id) && !hasConnectedCustomOutput(for: $0) }
        let masterProcessIDs: [AudioObjectID] = (isMasterActive || globalMulti)
            ? Array(Set(masterApps.flatMap(\.processIDs))).sorted()
            : []

        guard !needed.isEmpty || !masterProcessIDs.isEmpty else {
            let obsolete = detachAllTaps(deferRelease: deferRemoval)
            errorMessage = nil
            return obsolete
        }

        switch permission.status {
        case .granted:
            break
        case .unknown:
            requestPermission()
            return []
        case .denied:
            let obsolete = detachAllTaps(deferRelease: deferRemoval)
            return obsolete
        }

        var failure: String?
        var deferredObsolete: [ProcessTap] = []

        // 1. 개별 볼륨/음소거/개별 출력 앱의 탭을 먼저 확보 (마스터 탭에서 빠지기 전에 뮤트를 이어받도록)
        for app in needed {
            let targets = effectiveOutputUIDs(for: app)
            let targetGain = gain(for: app)
            if let existing = taps[app.id] {
                existing.control.gain.store(targetGain, ordering: .relaxed)
                if !forceRecreateAll && existing.outputDeviceUIDs == targets {
                    if existing.processIDs == app.processIDs { continue }
                    do {
                        try existing.updateProcessIDs(app.processIDs)
                        log.notice("tap updated for \(app.name, privacy: .public) procs=\(app.processIDs, privacy: .public)")
                        continue
                    } catch {
                        // 아래 재생성 경로로 진행
                    }
                }
                // 이전 장치 소리를 즉시 차단하되 원래 경로 음소거는 유지한 채 새 탭을 먼저 붙인다
                existing.silence()
                do {
                    let replacement = try ProcessTap(
                        processIDs: app.processIDs,
                        outputDeviceUIDs: targets,
                        gain: targetGain,
                        initiallyMuted: true,
                        waitForStart: false
                    )
                    existing.supersede()
                    taps[app.id] = replacement
                    log.notice("tap recreated for \(app.name, privacy: .public) procs=\(app.processIDs, privacy: .public) outputs=\(targets, privacy: .public)")
                } catch {
                    existing.release()
                    taps[app.id] = nil
                    failure = "\(app.name): \(error.localizedDescription)"
                    log.error("tap FAILED for \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
                continue
            }

            let immediateMute = preferImmediateMute || !app.isPlaying
            do {
                taps[app.id] = try ProcessTap(
                    processIDs: app.processIDs,
                    outputDeviceUIDs: targets,
                    gain: targetGain,
                    initiallyMuted: immediateMute,
                    waitForStart: !immediateMute
                )
                log.notice("tap OK for \(app.name, privacy: .public) procs=\(app.processIDs, privacy: .public) outputs=\(targets, privacy: .public)")
            } catch {
                taps[app.id] = nil
                failure = "\(app.name): \(error.localizedDescription)"
                log.error("tap FAILED for \(app.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }

        // 2. 마스터 탭 갱신 (개별 탭이 해제되기 전에 합류시켜 100% 튐 방지)
        if masterProcessIDs.isEmpty {
            if let existing = masterTap {
                masterTap = nil
                let coveredByIndividual = Set(taps.values.flatMap(\.processIDs))
                let allCovered = !existing.processIDs.isEmpty && existing.processIDs.allSatisfy { coveredByIndividual.contains($0) }
                if allCovered {
                    existing.supersede()
                } else if deferRemoval {
                    existing.silence()
                    deferredObsolete.append(existing)
                } else {
                    existing.release()
                }
                log.notice("master tap removed")
            }
        } else if let existing = masterTap {
            existing.control.gain.store(masterGain, ordering: .relaxed)
            let needsRecreate: Bool
            if forceRecreateAll || existing.outputDeviceUIDs != defaultTargets {
                needsRecreate = true
            } else if existing.processIDs != masterProcessIDs {
                do {
                    try existing.updateProcessIDs(masterProcessIDs)
                    log.notice("master tap updated procs=\(masterProcessIDs, privacy: .public)")
                    needsRecreate = false
                } catch {
                    needsRecreate = true
                }
            } else {
                needsRecreate = false
            }

            if needsRecreate {
                existing.silence()
                do {
                    let replacement = try ProcessTap(
                        processIDs: masterProcessIDs,
                        outputDeviceUIDs: defaultTargets,
                        gain: masterGain,
                        initiallyMuted: true,
                        waitForStart: false
                    )
                    existing.supersede()
                    masterTap = replacement
                    log.notice("master tap recreated procs=\(masterProcessIDs, privacy: .public) outputs=\(defaultTargets, privacy: .public)")
                } catch {
                    existing.release()
                    masterTap = nil
                    failure = failure ?? String(localized: "All Apps: \(error.localizedDescription)")
                    log.error("master tap FAILED: \(error.localizedDescription, privacy: .public)")
                }
            }
        } else {
            let anyMasterAppPlaying = masterApps.contains(where: \.isPlaying)
            let immediateMute = preferImmediateMute || !anyMasterAppPlaying
            do {
                masterTap = try ProcessTap(
                    processIDs: masterProcessIDs,
                    outputDeviceUIDs: defaultTargets,
                    gain: masterGain,
                    initiallyMuted: immediateMute,
                    waitForStart: !immediateMute
                )
                log.notice("master tap OK procs=\(masterProcessIDs, privacy: .public) outputs=\(defaultTargets, privacy: .public)")
            } catch {
                masterTap = nil
                failure = failure ?? String(localized: "All Apps: \(error.localizedDescription)")
                log.error("master tap FAILED: \(error.localizedDescription, privacy: .public)")
            }
        }

        // 3. 더 이상 개별 탭이 필요 없는 앱의 탭 정리
        //    마스터 탭으로 합류한 앱은 원래 경로 음소거를 풀지 않도록 supersede() 를 쓴다.
        let masterProcessSet = Set(masterTap?.processIDs ?? [])
        for pid in taps.keys where !neededPIDs.contains(pid) {
            guard let oldTap = taps.removeValue(forKey: pid) else { continue }
            let movedToMaster = !oldTap.processIDs.isEmpty && oldTap.processIDs.allSatisfy { masterProcessSet.contains($0) }
            if movedToMaster {
                oldTap.supersede()
            } else if deferRemoval {
                oldTap.silence()
                deferredObsolete.append(oldTap)
            } else {
                oldTap.release()
            }
            log.notice("tap removed for pid \(pid, privacy: .public)")
        }

        errorMessage = failure
        return deferredObsolete
    }

    private func detachAllTaps(deferRelease: Bool) -> [ProcessTap] {
        var detached: [ProcessTap] = []
        for tap in taps.values {
            if deferRelease {
                tap.silence()
                detached.append(tap)
            } else {
                tap.release()
            }
        }
        taps = [:]
        if let masterTap {
            self.masterTap = nil
            if deferRelease {
                masterTap.silence()
                detached.append(masterTap)
            } else {
                masterTap.release()
            }
        }
        return detached
    }

    private var debugTick = 0

    private func updateLevels() {
        playbackPollTick += 1
        if playbackPollTick >= 15 {
            playbackPollTick = 0
            checkPlaybackChanges()
        }
        #if DEBUG
        debugTick += 1
        if debugTick % 60 == 0 {
            let playing = apps.filter(\.isPlaying).map { "\($0.name)=\(String(format: "%.2f", $0.level))" }
            log.notice("levels: \(playing.joined(separator: " "), privacy: .public)")
        }
        #endif
        for index in apps.indices {
            let peak = taps[apps[index].id]?.control.peak.load(ordering: .relaxed) ?? 0
            // 올라갈 땐 즉시, 내려올 땐 천천히 (VU 미터 느낌)
            let decayed = apps[index].level * 0.85
            var next = min(1, max(peak, decayed))
            if next < 0.0005 { next = 0 }
            // 값이 같으면 쓰지 않는다 — @Observable 이라 쓰기만 해도 매 프레임 다시 그려진다
            if next != apps[index].level {
                apps[index].level = next
            }
        }
    }

    private func checkPlaybackChanges() {
        var currentPlaying = Set<AudioObjectID>()
        for id in trackedProcessIDs {
            if (try? AudioHardwareProcess(id: id).isRunningOutput) == true {
                currentPlaying.insert(id)
            }
        }
        if currentPlaying != playingProcessIDs {
            refresh()
        }
    }

    // MARK: - Settings

    /// 출력 장치 목록이 바뀌었을 때 (블루투스/USB 연결·해제): 연결된 장치 집합을 갱신하고 탭을 동기화한다.
    private func devicesChanged() {
        let updated = Self.connectedOutputDeviceUIDs()
        guard updated != connectedOutputUIDs else { return }
        connectedOutputUIDs = updated
        log.notice("output devices changed: \(updated.count, privacy: .public) connected")
        syncTaps()
    }

    /// 기본 출력 장치가 바뀌었을 때: 이전 장치 설정을 저장하고 새 장치의 설정으로 전환한 뒤
    /// 기존 탭을 먼저 떼지 않고(원음 튐 방지) 새 탭으로 무중단 교체한다.
    private func outputDeviceChanged() {
        connectedOutputUIDs = Self.connectedOutputDeviceUIDs()
        let (uid, name) = Self.currentOutputDevice()
        guard !uid.hasPrefix(ProcessTap.aggregateUIDPrefix) else { return }

        if uid != deviceUID {
            lastPreSwitchedUID = nil
            lastPreSwitchedAt = nil
            applyOutputDeviceProfileSwitch(toUID: uid, name: name)
            syncTaps(preferImmediateMute: true)
            return
        }

        // UI 의 switchOutputDevice 에서 이미 새 장치용 탭으로 교체한 직후의 HAL 알림이면 중복 재생성을 건너뛴다.
        if lastPreSwitchedUID == uid,
           let at = lastPreSwitchedAt,
           Date().timeIntervalSince(at) < 2.0 {
            lastPreSwitchedUID = nil
            lastPreSwitchedAt = nil
            if let name { deviceName = name }
            syncTaps(preferImmediateMute: true)
            return
        }

        // 같은 UID 로 재알림된 경우(예: AirPlay/BT 재구성)에도 기존 탭을 먼저 떼지 않고 make-before-break 로 갱신한다.
        syncTaps(preferImmediateMute: true, forceRecreateAll: true)
    }

    private func applyOutputDeviceProfileSwitch(toUID uid: String, name: String?) {
        saveSettings()
        deviceUID = uid
        deviceName = name ?? Self.outputDeviceName(forUID: uid)
        let profile = profiles[uid] ?? DeviceProfile()
        settings = profile.apps
        masterVolume = profile.masterVolume
        isMasterMuted = profile.isMasterMuted
        recentlyAdjusted = profile.recentlyAdjusted
        for index in apps.indices {
            let saved = settings[apps[index].settingsKey]
            apps[index].volume = min(saved?.volume ?? 1, maxAppVolume)
            apps[index].isMuted = saved?.isMuted ?? false
        }
        apps = sorted(apps)
        // 다중 출력 그룹 밖의 새 장치로 전환한 경우(예: AirPods 착용) 전체 다중 출력을 깔끔하게 해제한다.
        // 그룹 안의 장치로 기준 장치만 바꾼 경우에는 다중 출력을 유지한 채 기준 장치 프로필만 전환한다.
        if !globalMultiOutputUIDs.isEmpty, !globalMultiOutputUIDs.contains(uid) {
            globalMultiOutputUIDs = []
            saveGlobalMultiOutput()
        }
        pendingTapCleanup?.cancel()
        pendingTapCleanup = nil
        log.notice("output device → \(self.deviceName ?? uid, privacy: .public), \(self.settings.count, privacy: .public) app settings")
    }

    private static func outputDeviceName(forUID uid: String) -> String? {
        guard let all = try? AudioHardwareSystem.shared.devices,
              let match = all.first(where: { (try? $0.uid) == uid })
        else { return nil }
        return try? match.name
    }

    private static func currentOutputDevice() -> (uid: String, name: String?) {
        let device = try? AudioHardwareSystem.shared.defaultOutputDevice
        return ((try? device?.uid) ?? "", try? device?.name)
    }

    private static func connectedOutputDeviceUIDs() -> Set<String> {
        let all = (try? AudioHardwareSystem.shared.devices) ?? []
        var result = Set<String>()
        for device in all {
            guard let config = try? device.outputStreamConfiguration,
                  config.contains(where: { $0.mNumberChannels > 0 }),
                  (try? device.isHidden) != true,
                  let uid = try? device.uid,
                  !uid.isEmpty,
                  !uid.hasPrefix(ProcessTap.aggregateUIDPrefix)
            else { continue }
            result.insert(uid)
        }
        return result
    }

    private func saveGlobalMultiOutput() {
        UserDefaults.standard.set(globalMultiOutputUIDs, forKey: Self.globalMultiOutputKey)
    }

    private func saveAppOutputRoutes() {
        guard let data = try? JSONEncoder().encode(appOutputRoutes) else { return }
        UserDefaults.standard.set(data, forKey: Self.appOutputRoutesKey)
    }

    private func saveSettings() {
        profiles[deviceUID] = DeviceProfile(
            apps: settings,
            masterVolume: masterVolume,
            isMasterMuted: isMasterMuted,
            recentlyAdjusted: recentlyAdjusted
        )
        guard let data = try? JSONEncoder().encode(profiles) else { return }
        UserDefaults.standard.set(data, forKey: Self.profilesKey)
    }

    /// 볼륨 커브 도입 전에는 게인을 그대로 저장했다. 한 번만 슬라이더 위치로 바꿔서 들리는 크기를 유지한다.
    private static let curveMigrationKey = "volumeCurveMigrated"

    private static func loadProfiles(currentUID: String) -> [String: DeviceProfile] {
        var profiles = loadStoredProfiles(currentUID: currentUID)
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: curveMigrationKey) else { return profiles }

        // 부스트 구간은 위치가 게인보다 커질 수 있다 (게인 1.5 → 위치 1.58). 최대치로 자른다.
        let maxPosition = defaults.object(forKey: "maxAppVolume") as? Float ?? 1
        profiles = profiles.mapValues { profile in
            var converted = profile
            converted.masterVolume = VolumeCurve.position(for: profile.masterVolume)
            converted.apps = profile.apps.mapValues { saved in
                AppAudioSettings(
                    volume: min(VolumeCurve.position(for: saved.volume), maxPosition),
                    isMuted: saved.isMuted
                )
            }
            return converted
        }
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesKey)
        }
        defaults.set(true, forKey: curveMigrationKey)
        return profiles
    }

    /// 장치별 프로필을 읽는다. 장치별 저장 이전(0.3 까지)의 설정이 있으면 현재 장치의 프로필로 옮긴다.
    private static func loadStoredProfiles(currentUID: String) -> [String: DeviceProfile] {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: profilesKey),
           let decoded = try? JSONDecoder().decode([String: DeviceProfile].self, from: data) {
            return decoded
        }

        var legacy = DeviceProfile()
        if let data = defaults.data(forKey: "appAudioSettings"),
           let apps = try? JSONDecoder().decode([String: AppAudioSettings].self, from: data) {
            legacy.apps = apps
        }
        legacy.masterVolume = defaults.object(forKey: "masterVolume") as? Float ?? 1
        legacy.isMasterMuted = defaults.bool(forKey: "masterMuted")
        legacy.recentlyAdjusted = defaults.stringArray(forKey: "recentlyAdjusted") ?? []
        for key in ["appAudioSettings", "masterVolume", "masterMuted", "recentlyAdjusted"] {
            defaults.removeObject(forKey: key)
        }

        let profiles = [currentUID: legacy]
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: profilesKey)
        }
        return profiles
    }

    // MARK: - Helpers

    private typealias ResponsibleFn = @convention(c) (pid_t) -> pid_t
    private static let responsibleFn: ResponsibleFn? = dlsym(
        UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
        "responsibility_get_pid_responsible_for_pid"
    ).map { unsafeBitCast($0, to: ResponsibleFn.self) }

    /// 헬퍼 프로세스의 부모 앱 pid. 실패하면 자기 자신.
    private static func responsiblePID(for pid: pid_t) -> pid_t {
        guard let fn = responsibleFn else { return pid }
        let owner = fn(pid)
        return owner > 0 ? owner : pid
    }

    private static func displayInfo(
        pid: pid_t,
        bundleID: String?,
        running: NSRunningApplication?
    ) -> (String, NSImage?) {
        if let running, let name = running.localizedName {
            return (name, running.icon)
        }
        if let bundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path)
                .replacingOccurrences(of: ".app", with: "")
            return (name, NSWorkspace.shared.icon(forFile: url.path))
        }
        if let bundleID {
            return (bundleID.components(separatedBy: ".").last ?? bundleID, nil)
        }
        return ("PID \(pid)", nil)
    }
}
