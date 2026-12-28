import AppKit
import CoreBluetooth
import IOBluetooth
import Observation

/// 페어링된 블루투스 오디오 기기 (연결 여부와 무관)
struct BluetoothAudioDevice: Identifiable, Hashable {
    /// IOBluetooth 형식: "aa-bb-cc-dd-ee-ff"
    let address: String
    let name: String
    let isConnected: Bool

    var id: String { address }

    /// 비교용: 소문자 hex 12자리
    var normalizedAddress: String { Self.normalize(address) }

    var symbolName: String {
        let lowered = name.lowercased()
        guard lowered.contains("airpods") else { return "headphones" }
        if lowered.contains("max") { return "airpodsmax" }
        if lowered.contains("pro") { return "airpodspro" }
        return "airpods"
    }

    /// HAL 장치 UID ("AA-BB-CC-DD-EE-FF:output") 나 이름으로 같은 기기인지 판단
    func matches(halUID: String, halName: String) -> Bool {
        Self.normalize(halUID).contains(normalizedAddress) || halName == name
    }

    static func normalize(_ string: String) -> String {
        string.lowercased().filter(\.isHexDigit)
    }
}

/// IOBluetooth 의 페어링 목록에서 오디오 기기만 골라 보여주고, 연결을 연다.
///
/// 페어링 목록은 bluetoothd 가 들고 있는 캐시라 읽는 비용이 거의 없다 (배터리 조회 같은 외부 프로세스 없음). 폴링하지 않고
/// 팝오버가 열릴 때와 오디오 장치 목록이 바뀔 때만 다시 읽는다.
@MainActor
@Observable
final class BluetoothAudioMonitor {
    private(set) var devices: [BluetoothAudioDevice] = []
    /// 연결 시도 중인 기기 주소
    private(set) var connectingAddress: String?
    private(set) var connectError: String?
    /// 사용자가 블루투스 권한을 거부했다 — 페어링 목록이 비어 보이므로 안내가 필요하다
    private(set) var isAccessDenied = false

    /// 연결 시도마다 올린다. 늦게 도착한 이전 시도의 결과를 무시하는 데 쓴다.
    @ObservationIgnored private var connectAttempt = 0
    @ObservationIgnored private var audioWait: Task<Void, Never>?

    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsAnotherRefresh = false

    /// 페이지(무선 호출) 제한 시간. 단위는 0.625ms 슬롯: 16000 × 0.625ms = 10초.
    /// bluetoothd 가 자체 재시도를 덧붙여서, 꺼져 있거나 케이스가 닫힌 기기는 실측 약 16초 뒤 실패로 끝난다.
    nonisolated private static let pageTimeout = BluetoothHCIPageTimeout(16000)
    /// 링크가 열린 뒤 A2DP 가 붙어 HAL 출력 장치가 생기기까지 기다리는 시간 (보통 1초 안팎)
    private static let audioAppearTimeout: Duration = .seconds(10)

    func refresh() {
        guard !isRefreshing else {
            // 읽는 동안 들어온 요청을 버리면 방금 바뀐 연결 상태를 놓친다 — 끝나고 한 번 더 읽는다
            needsAnotherRefresh = true
            return
        }
        isRefreshing = true
        isAccessDenied = CBManager.authorization == .denied || CBManager.authorization == .restricted
        // 첫 호출은 블루투스 권한 응답을 기다리며 블록되므로 메인 스레드에서 부르지 않는다
        Task.detached(priority: .utility) {
            let result = Self.readPairedAudioDevices()
            await MainActor.run {
                self.isRefreshing = false
                self.devices = result
                self.isAccessDenied = CBManager.authorization == .denied || CBManager.authorization == .restricted
                if self.needsAnotherRefresh {
                    self.needsAnotherRefresh = false
                    self.refresh()
                }
            }
        }
    }

    nonisolated private static func readPairedAudioDevices() -> [BluetoothAudioDevice] {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        return paired
            .filter { $0.deviceClassMajor == BluetoothDeviceClassMajor(kBluetoothDeviceClassMajorAudio) }
            .compactMap { device in
                guard let address = device.addressString, let name = device.name else { return nil }
                return BluetoothAudioDevice(address: address, name: name, isConnected: device.isConnected())
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func device(forHALUID uid: String, name: String) -> BluetoothAudioDevice? {
        devices.first { $0.matches(halUID: uid, halName: name) }
    }

    /// 페어링만 되어 있고 연결 안 된 기기에 연결한다. 연결되면 HAL 에 오디오 장치가 생기고,
    /// 그걸 본 쪽(OutputDeviceController)이 finishConnecting() 을 부른다.
    /// 실패하거나 오디오 장치가 끝내 나타나지 않으면 onFailure 를 부른다.
    /// 이미 다른 기기에 연결 중이면 아무것도 하지 않고 false 를 돌려준다.
    @discardableResult
    func connect(_ device: BluetoothAudioDevice, onFailure: @escaping @MainActor () -> Void) -> Bool {
        guard connectingAddress == nil else { return false }

        connectAttempt += 1
        let attempt = connectAttempt
        connectError = nil
        connectingAddress = device.address
        log.info("Bluetooth connect start: \(device.name, privacy: .public)")

        // 비동기 openConnection(_:) 은 페이지 타임아웃 같은 실패 때 connectionComplete 콜백을 보내지 않는다
        // (기기가 응답하지 않으면 스피너만 돌다 끝났다). 결과를 확실히 돌려주는 동기 버전을 백그라운드에서 부른다.
        let address = device.address
        Task.detached(priority: .userInitiated) {
            let status: IOReturn
            if let bluetoothDevice = IOBluetoothDevice(addressString: address) {
                status = bluetoothDevice.openConnection(nil, withPageTimeout: Self.pageTimeout, authenticationRequired: false)
            } else {
                status = kIOReturnNotFound
            }
            await MainActor.run {
                self.connectionOpened(device, status: status, attempt: attempt, onFailure: onFailure)
            }
        }
        return true
    }

    private func connectionOpened(
        _ device: BluetoothAudioDevice,
        status: IOReturn,
        attempt: Int,
        onFailure: @escaping @MainActor () -> Void
    ) {
        // 그사이 HAL 장치가 먼저 나타나 finishConnecting() 이 불렸거나 다른 시도로 넘어갔다
        guard attempt == connectAttempt, connectingAddress == device.address else { return }

        guard status == kIOReturnSuccess else {
            log.error("Bluetooth connect failed: \(device.name, privacy: .public) status=\(String(format: "0x%08x", status), privacy: .public)")
            let message = status == kIOReturnTimeout
                ? String(localized: "\(device.name) didn't respond. Make sure it's turned on, nearby, and out of its case.")
                : String(localized: "Failed to connect to \(device.name).")
            finishConnecting(error: message)
            onFailure()
            return
        }

        // 링크는 열렸다. 오디오 프로필이 붙어 HAL 장치가 생길 때까지 잠깐 기다린다.
        log.info("Bluetooth link open, waiting for audio device: \(device.name, privacy: .public)")
        audioWait?.cancel()
        audioWait = Task { [weak self] in
            try? await Task.sleep(for: Self.audioAppearTimeout)
            guard !Task.isCancelled, let self,
                  attempt == self.connectAttempt, self.connectingAddress == device.address
            else { return }
            log.error("Bluetooth audio device never appeared: \(device.name, privacy: .public)")
            self.finishConnecting(error: String(localized: "Connected to \(device.name), but it didn't appear as an audio output."))
            onFailure()
        }
    }

    /// HAL 에 해당 기기의 오디오 장치가 나타났을 때 부른다
    func finishConnecting(error: String? = nil) {
        audioWait?.cancel()
        audioWait = nil
        connectingAddress = nil
        connectError = error
        refresh()
    }

    static func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
    }
}
