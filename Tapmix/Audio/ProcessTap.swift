import Accelerate
import CoreAudio
import Synchronization

/// Aggregate 출력 버퍼 하나가 소속 서브 장치 내에서 어떤 채널 위치에 해당하는지 나타낸다.
struct OutputBufferMapping {
    /// 소속 서브 장치의 출력 채널 시작 인덱스 (예: non-interleaved 스테레오의 두 번째 버퍼는 1)
    let localChannelOffset: Int
    /// 소속 서브 장치의 전체 출력 채널 수 (1 이면 모노 다운믹스)
    let subDeviceTotalChannels: Int
}

/// 실시간 오디오 스레드와 메인 스레드가 공유하는 상태.
/// IOProc 블록은 self 대신 이 객체만 캡처하므로 ProcessTap 의 deinit 이 정상 동작한다.
final class TapControl: @unchecked Sendable {
    /// 메인 스레드가 쓰고 실시간 스레드가 읽는 목표 게인 (0 = 음소거, 1 = 원음, 1 초과 = 부스트)
    let gain: Atomic<Float>
    /// 마지막 IO 사이클의 출력 피크 (게인 적용 후)
    let peak = Atomic<Float>(0)
    /// 우리 출력이 원래 경로를 대신하고 있는지. false 면 게인 0 으로 램프한다 (탭을 붙이고 떼는 순간의 전환용).
    let isLive = Atomic<Bool>(false)
    /// IOProc 이 한 번이라도 불렸는지 — 출력이 실제로 돌기 시작한 뒤에 원래 경로를 음소거하기 위해
    let hasStarted = Atomic<Bool>(false)
    /// 직전 사이클이 끝난 시점의 게인. 실시간 스레드만 만진다 (램프 시작점). 0 에서 페이드인한다.
    var lastGain: Float = 0

    /// IOProc 시작 전에 한 번만 채우고, 실시간 스레드에서는 읽기만 하는 고정 버퍼 매핑 테이블.
    private var mappingPointer: UnsafeMutablePointer<OutputBufferMapping>?
    private var mappingCount: Int = 0

    init(gain: Float) {
        self.gain = Atomic(gain)
    }

    deinit {
        if let mappingPointer {
            mappingPointer.deinitialize(count: mappingCount)
            mappingPointer.deallocate()
        }
    }

    /// 반드시 aggregate.start(IOProcID:) 호출 전에 한 번만 설정한다.
    func setOutputBufferMappings(_ mappings: [OutputBufferMapping]) {
        if let mappingPointer {
            mappingPointer.deinitialize(count: mappingCount)
            mappingPointer.deallocate()
            self.mappingPointer = nil
            self.mappingCount = 0
        }
        guard !mappings.isEmpty else { return }
        let pointer = UnsafeMutablePointer<OutputBufferMapping>.allocate(capacity: mappings.count)
        pointer.initialize(from: mappings, count: mappings.count)
        self.mappingPointer = pointer
        self.mappingCount = mappings.count
    }

    @inline(__always)
    func mapping(forBufferIndex index: Int) -> OutputBufferMapping? {
        guard let mappingPointer, index >= 0, index < mappingCount else { return nil }
        return mappingPointer[index]
    }
}

/// 프로세스 그룹(보통 앱 하나 또는 마스터 공유 그룹)의 출력을 Core Audio Process Tap 으로 가로채,
/// 원래 경로는 `.muted` 로 끊고 게인을 곱해서 지정한 하나 이상의 출력 장치로 내보낸다.
///
/// 즉 앱 → (tap, muted) → 우리 IOProc (× gain) → 1개 이상의 출력 장치 (단일/다중 출력).
/// 다중 출력 시 첫 장치가 클럭 마스터가 되고 나머지 서브 장치에는 drift compensation 을 켠다.
///
/// 붙이고 뗄 때 소리가 끊기지 않도록, 탭은 음소거 없이 만들어 우리 출력이 돌기 시작한 뒤에야
/// 원래 경로를 음소거하고, 뗄 때는 원래 경로를 먼저 살린 뒤 정리한다. 처음부터 `.muted` 로 만들거나
/// 정리부터 하면 aggregate 생성/파괴(coreaudiod 왕복, 수십~수백 ms) 동안 소리가 끊긴다.
final class ProcessTap {
    /// 우리가 만드는 aggregate device 의 UID 접두사. 장치 목록에서 자기 자신을 걸러낼 때 쓴다.
    static let aggregateUIDPrefix = "com.yu.Tapmix.tap."

    private(set) var processIDs: [AudioObjectID]
    /// 이 탭이 출력 대상으로 삼은 장치 UID 목록 (순서 유지)
    let outputDeviceUIDs: [String]
    let control: TapControl

    private let system = AudioHardwareSystem.shared
    private var tap: AudioHardwareTap?
    private var tapDescription: CATapDescription?
    private var aggregate: AudioHardwareAggregateDevice?
    private var ioProcID: AudioDeviceIOProcID?
    private let ioQueue = DispatchQueue(label: "Tapmix.tap.io", qos: .userInteractive)

    init(
        processIDs: [AudioObjectID],
        outputDeviceUIDs: [String],
        gain: Float,
        initiallyMuted: Bool = false,
        waitForStart: Bool = true
    ) throws {
        self.processIDs = processIDs
        self.outputDeviceUIDs = outputDeviceUIDs
        self.control = TapControl(gain: gain)
        do {
            try activate(initiallyMuted: initiallyMuted, waitForStart: waitForStart)
        } catch {
            invalidate()
            throw error
        }
    }

    deinit {
        invalidate()
    }

    private func activate(initiallyMuted: Bool, waitForStart: Bool) throws {
        // 1. 출력 대상 UID 들을 실제 물리 서브 장치 목록으로 풀어낸다 (중복/자기 aggregate 제거, 사용자 aggregate 평탄화)
        let resolvedDevices = try resolveSubDevices(for: outputDeviceUIDs)
        guard let primary = resolvedDevices.first else {
            throw TapError.noOutputDevice
        }

        // 2. 탭 생성 — 기존 탭 교체·출력 전환·정지 중인 앱은 처음부터 .muted 로 걸어 원음 튐과 대기를 없애고,
        //    재생 중인 앱에 처음 탭을 붙일 때만 .unmuted 로 시작해 IOProc 시작 직후 음소거한다.
        let description = CATapDescription(stereoMixdownOfProcesses: processIDs)
        description.uuid = UUID()
        description.name = "Tapmix \(processIDs.map(String.init).joined(separator: ","))"
        description.muteBehavior = initiallyMuted ? .muted : .unmuted
        description.isPrivate = true

        guard let tap = try system.makeProcessTap(description: description) else {
            throw TapError.tapCreationFailed
        }
        self.tap = tap
        self.tapDescription = description
        if let format = try? tap.format {
            log.notice("tap format: \(format.mSampleRate, privacy: .public)Hz ch=\(format.mChannelsPerFrame, privacy: .public) flags=\(format.mFormatFlags, privacy: .public) bytesPerFrame=\(format.mBytesPerFrame, privacy: .public)")
        }

        // 3. 탭을 입력, 하나 이상의 출력 장치를 서브 장치로 갖는 private aggregate device
        //    첫 번째 장치가 클럭 마스터이고, 추가 장치들은 drift compensation 을 켠다.
        let subDeviceList: [[String: Any]] = resolvedDevices.enumerated().map { index, item in
            var entry: [String: Any] = [kAudioSubDeviceUIDKey: item.uid]
            if index > 0 {
                entry[kAudioSubDeviceDriftCompensationKey] = true
                entry[kAudioSubDeviceDriftCompensationQualityKey] = kAudioAggregateDriftCompensationHighQuality
            }
            return entry
        }

        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Tapmix Tap",
            kAudioAggregateDeviceUIDKey: Self.aggregateUIDPrefix + description.uuid.uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: primary.uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: subDeviceList,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: description.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        guard let aggregate = try system.makeAggregateDevice(description: composition) else {
            throw TapError.aggregateCreationFailed
        }
        self.aggregate = aggregate

        // 각 서브 장치의 출력 스트림 구성을 확인해, aggregate 의 각 출력 버퍼가
        // 어느 서브 장치의 몇 번 채널인지 매핑한다. 다중 출력 시 모든 서브 장치에 스테레오를 복제하기 위함.
        let expectedMappings = Self.buildOutputBufferMappings(for: resolvedDevices)
        if let aggregateStreams = try? aggregate.outputStreamConfiguration {
            let activeAggregateStreams = aggregateStreams.filter { $0.mNumberChannels > 0 }
            if activeAggregateStreams.count == expectedMappings.count {
                control.setOutputBufferMappings(expectedMappings)
            } else {
                log.notice("aggregate output stream count mismatch: actual=\(activeAggregateStreams.count, privacy: .public) expected=\(expectedMappings.count, privacy: .public); using per-buffer fallback")
            }
        } else if !expectedMappings.isEmpty {
            control.setOutputBufferMappings(expectedMappings)
        }

        // 지연을 줄이기 위해 버퍼를 작게. 실패해도 치명적이지 않으니 무시.
        try? aggregate.setBufferFrameSize(256)

        // 4. IOProc 등록. 실시간 스레드: 할당/락/ObjC/로깅 금지, self 캡처 금지.
        let control = self.control
        var procID: AudioDeviceIOProcID?
        let err = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregate.id, ioQueue) { _, inInputData, _, outOutputData, _ in
            Self.render(input: inInputData, output: outOutputData, control: control)
        }
        guard err == noErr, let procID else { throw AudioHardwareError(err) }
        self.ioProcID = procID

        try aggregate.start(IOProcID: procID)
        let targetList = resolvedDevices.map(\.uid).joined(separator: ", ")
        log.notice("aggregate \(aggregate.id, privacy: .public) started, outputs=[\(targetList, privacy: .public)]")

        // 5. 처음부터 .muted 로 만든 탭은 바로 라이브로 켜고, .unmuted 로 만든 탭은
        //    우리 출력이 실제로 돌기 시작하면 원래 경로를 음소거하고 페이드인한다.
        if initiallyMuted {
            control.isLive.store(true, ordering: .relaxed)
        } else {
            if waitForStart {
                let deadline = Date().addingTimeInterval(0.08)
                while !control.hasStarted.load(ordering: .relaxed), Date() < deadline {
                    usleep(2_000)
                }
            }
            try setMuted(true)
            control.isLive.store(true, ordering: .relaxed)
        }
    }

    private func resolveSubDevices(for requestedUIDs: [String]) throws -> [(uid: String, device: AudioHardwareDevice)] {
        let allDevices = (try? system.devices) ?? []
        var byUID: [String: AudioHardwareDevice] = [:]
        for device in allDevices {
            if let uid = try? device.uid, !uid.isEmpty {
                byUID[uid] = device
            }
        }

        var result: [(uid: String, device: AudioHardwareDevice)] = []
        var seen = Set<String>()

        func appendDevice(uid: String, visiting: inout Set<String>) {
            guard !uid.isEmpty,
                  !uid.hasPrefix(Self.aggregateUIDPrefix),
                  !seen.contains(uid),
                  !visiting.contains(uid),
                  let device = byUID[uid]
            else { return }

            visiting.insert(uid)
            defer { visiting.remove(uid) }

            // 사용자가 Audio MIDI Setup 으로 만든 Aggregate/Multi-Output 장치는 중첩할 수 없으므로
            // 내부 서브 장치 UID 목록으로 펼쳐서 넣는다.
            if Self.isAggregateDevice(device.id),
               let subUIDs = Self.subDeviceUIDs(of: device.id),
               !subUIDs.isEmpty {
                for subUID in subUIDs {
                    appendDevice(uid: subUID, visiting: &visiting)
                }
                return
            }

            // 출력 채널이 실제로 있는 장치만 추가
            guard let config = try? device.outputStreamConfiguration,
                  config.contains(where: { $0.mNumberChannels > 0 })
            else { return }

            seen.insert(uid)
            result.append((uid, device))
        }

        var visiting = Set<String>()
        for uid in requestedUIDs {
            appendDevice(uid: uid, visiting: &visiting)
        }

        // 요청 목록이 비어 있거나 모두 연결 해제됐으면 기본 출력으로 폴백 시도
        if result.isEmpty, let defaultOutput = try? system.defaultOutputDevice, let uid = try? defaultOutput.uid {
            appendDevice(uid: uid, visiting: &visiting)
        }

        return result
    }

    private static func buildOutputBufferMappings(
        for devices: [(uid: String, device: AudioHardwareDevice)]
    ) -> [OutputBufferMapping] {
        var mappings: [OutputBufferMapping] = []
        for item in devices {
            guard let streams = try? item.device.outputStreamConfiguration else { continue }
            let activeStreams = streams.filter { $0.mNumberChannels > 0 }
            let totalChannels = activeStreams.reduce(0) { $0 + Int($1.mNumberChannels) }
            var offset = 0
            for stream in activeStreams {
                mappings.append(OutputBufferMapping(
                    localChannelOffset: offset,
                    subDeviceTotalChannels: totalChannels
                ))
                offset += Int(stream.mNumberChannels)
            }
        }
        return mappings
    }

    private static func isAggregateDevice(_ deviceID: AudioObjectID) -> Bool {
        var address = PropertyAddress(kAudioObjectPropertyClass)
        var classID: AudioClassID = 0
        var size = UInt32(MemoryLayout<AudioClassID>.size)
        let err = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &classID)
        return err == noErr && classID == kAudioAggregateDeviceClassID
    }

    private static func subDeviceUIDs(of aggregateID: AudioObjectID) -> [String]? {
        var address = PropertyAddress(kAudioAggregateDevicePropertyFullSubDeviceList)
        var cfArray: Unmanaged<CFArray>?
        var size = UInt32(MemoryLayout<Unmanaged<CFArray>?>.size)
        let err = AudioObjectGetPropertyData(aggregateID, &address, 0, nil, &size, &cfArray)
        guard err == noErr, let array = cfArray?.takeRetainedValue() as? [String] else { return nil }
        return array
    }

    private func setMuted(_ muted: Bool) throws {
        guard let tap, let tapDescription else { return }
        tapDescription.muteBehavior = muted ? .muted : .unmuted
        try tap.setDescription(tapDescription)
    }

    /// 기존 탭의 대상 프로세스 목록을 제자리에서 갱신한다 (aggregate 재생성 없이).
    func updateProcessIDs(_ newProcessIDs: [AudioObjectID]) throws {
        guard newProcessIDs != processIDs else { return }
        guard let tap, let tapDescription else { throw TapError.tapCreationFailed }
        let previous = tapDescription.processes
        tapDescription.processes = newProcessIDs
        do {
            try tap.setDescription(tapDescription)
            processIDs = newProcessIDs
        } catch {
            tapDescription.processes = previous
            throw error
        }
    }

    /// 원래 경로의 음소거는 유지한 채 우리 출력만 0 으로 페이드아웃한다 (출력 전환 중 이전 장치 소리 차단용).
    func silence() {
        control.isLive.store(false, ordering: .relaxed)
    }

    /// 새 탭이 이 탭을 대체할 때 호출한다. 원래 경로의 음소거를 풀지 않고(원음 튐 방지)
    /// 우리 출력만 0 으로 램프한 뒤 정리한다.
    func supersede() {
        guard tap != nil, aggregate != nil else {
            invalidate()
            return
        }
        control.isLive.store(false, ordering: .relaxed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.invalidate()
        }
    }

    /// 소리를 끊지 않고 탭을 뗀다 (원래 OS 경로로 복귀할 때). 원래 경로의 음소거를 먼저 풀고 우리 출력은 0 으로 램프한 뒤,
    /// 램프가 돌 시간을 주고 정리한다. 그동안 이 객체는 클로저가 붙잡아 둔다.
    func release() {
        guard tap != nil, aggregate != nil else {
            invalidate()
            return
        }
        try? setMuted(false)
        control.isLive.store(false, ordering: .relaxed)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            self.invalidate()
        }
    }

    @inline(__always)
    private static func findInputChannel(
        _ targetChannel: Int,
        in inputBuffers: UnsafeMutableAudioBufferListPointer
    ) -> (pointer: UnsafePointer<Float>, stride: Int, frames: Int)? {
        var inputFlatChannel = 0
        for inputBuffer in inputBuffers {
            let inputChannels = Int(inputBuffer.mNumberChannels)
            defer { inputFlatChannel += inputChannels }
            guard inputChannels > 0,
                  targetChannel >= inputFlatChannel,
                  targetChannel < inputFlatChannel + inputChannels,
                  let inputData = inputBuffer.mData
            else { continue }

            let inputFrames = Int(inputBuffer.mDataByteSize) / (inputChannels * MemoryLayout<Float>.size)
            let source = UnsafePointer(inputData.assumingMemoryBound(to: Float.self)) + (targetChannel - inputFlatChannel)
            return (source, inputChannels, inputFrames)
        }
        return nil
    }

    /// 입력(탭 스테레오 L/R) → 각 출력 서브 장치의 채널 0/1 로 게인을 곱해 복사한다.
    /// 서브 장치가 모노(1ch)면 (L+R)*0.5 로 다운믹스하고, 3번 이후 채널은 무음으로 비운다.
    /// 게인은 버퍼 안에서 lastGain → gain 으로 선형 램프를 걸어 클릭음을 막는다.
    /// 부스트(게인 > 1) 중에는 ±1 로 잘라 출력 장치에서 샘플이 넘치지 않게 한다.
    private static func render(
        input: UnsafePointer<AudioBufferList>,
        output: UnsafeMutablePointer<AudioBufferList>,
        control: TapControl
    ) {
        let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outputBuffers = UnsafeMutableAudioBufferListPointer(output)
        control.hasStarted.store(true, ordering: .relaxed)
        let targetGain = control.isLive.load(ordering: .relaxed) ? control.gain.load(ordering: .relaxed) : 0
        let startGain = control.lastGain
        control.lastGain = targetGain
        let isBoosting = max(startGain, targetGain) > 1
        var clipLow: Float = -1
        var clipHigh: Float = 1
        var peak: Float = 0

        let inCh0 = findInputChannel(0, in: inputBuffers)
        let inCh1 = findInputChannel(1, in: inputBuffers)

        for bufferIndex in 0..<outputBuffers.count {
            let outputBuffer = outputBuffers[bufferIndex]
            let outputChannels = Int(outputBuffer.mNumberChannels)
            guard outputChannels > 0, let outputData = outputBuffer.mData else { continue }
            let outputFrames = Int(outputBuffer.mDataByteSize) / (outputChannels * MemoryLayout<Float>.size)
            guard outputFrames > 0 else { continue }
            let outputSamples = outputData.assumingMemoryBound(to: Float.self)

            let mapping = control.mapping(forBufferIndex: bufferIndex)
                ?? OutputBufferMapping(localChannelOffset: 0, subDeviceTotalChannels: outputChannels)

            for channel in 0..<outputChannels {
                let localChannel = mapping.localChannelOffset + channel
                let destination = outputSamples + channel

                if mapping.subDeviceTotalChannels == 1 {
                    // 모노 출력 장치: 스테레오 입력이 있으면 (L + R) * 0.5 로 다운믹스
                    if let ch0 = inCh0, let ch1 = inCh1 {
                        let frames = min(min(ch0.frames, ch1.frames), outputFrames)
                        if frames > 0 {
                            let step = (targetGain - startGain) / Float(frames)
                            var g = startGain
                            var channelPeak: Float = 0
                            for frame in 0..<frames {
                                var sample = (ch0.pointer[frame * ch0.stride] + ch1.pointer[frame * ch1.stride]) * 0.5 * g
                                if isBoosting {
                                    sample = min(max(sample, -1), 1)
                                }
                                destination[frame * outputChannels] = sample
                                let magnitude = abs(sample)
                                if magnitude > channelPeak { channelPeak = magnitude }
                                g += step
                            }
                            peak = max(peak, channelPeak)
                        }
                        if frames < outputFrames {
                            vDSP_vclr(destination + frames * outputChannels, outputChannels, vDSP_Length(outputFrames - frames))
                        }
                    } else if let ch0 = inCh0 {
                        let frames = min(ch0.frames, outputFrames)
                        if frames > 0 {
                            var gain = startGain
                            var step = (targetGain - startGain) / Float(frames)
                            vDSP_vrampmul(ch0.pointer, ch0.stride, &gain, &step, destination, outputChannels, vDSP_Length(frames))
                            if isBoosting {
                                vDSP_vclip(destination, outputChannels, &clipLow, &clipHigh, destination, outputChannels, vDSP_Length(frames))
                            }
                            var channelPeak: Float = 0
                            vDSP_maxmgv(destination, outputChannels, &channelPeak, vDSP_Length(frames))
                            peak = max(peak, channelPeak)
                        }
                        if frames < outputFrames {
                            vDSP_vclr(destination + frames * outputChannels, outputChannels, vDSP_Length(outputFrames - frames))
                        }
                    } else {
                        vDSP_vclr(destination, outputChannels, vDSP_Length(outputFrames))
                    }
                    continue
                }

                // 스테레오 이상 출력 장치: 서브 장치의 0번 채널 ← L, 1번 채널 ← R (모노 입력이면 L 복제)
                let source: (pointer: UnsafePointer<Float>, stride: Int, frames: Int)?
                switch localChannel {
                case 0: source = inCh0
                case 1: source = inCh1 ?? inCh0
                default: source = nil
                }

                if let source {
                    let frames = min(source.frames, outputFrames)
                    if frames > 0 {
                        var gain = startGain
                        var step = (targetGain - startGain) / Float(frames)
                        vDSP_vrampmul(source.pointer, source.stride, &gain, &step, destination, outputChannels, vDSP_Length(frames))
                        if isBoosting {
                            vDSP_vclip(destination, outputChannels, &clipLow, &clipHigh, destination, outputChannels, vDSP_Length(frames))
                        }
                        var channelPeak: Float = 0
                        vDSP_maxmgv(destination, outputChannels, &channelPeak, vDSP_Length(frames))
                        peak = max(peak, channelPeak)
                    }
                    if frames < outputFrames {
                        vDSP_vclr(destination + frames * outputChannels, outputChannels, vDSP_Length(outputFrames - frames))
                    }
                } else {
                    vDSP_vclr(destination, outputChannels, vDSP_Length(outputFrames))
                }
            }
        }

        control.peak.store(peak, ordering: .relaxed)
    }

    /// 탭/aggregate/IOProc 를 역순으로 정리한다. 여러 번 불러도 안전.
    func invalidate() {
        if let aggregate {
            if let ioProcID {
                try? aggregate.stop(IOProcID: ioProcID)
                AudioDeviceDestroyIOProcID(aggregate.id, ioProcID)
            }
            try? system.destroyAggregateDevice(aggregate)
        }
        if let tap {
            try? system.destroyProcessTap(tap)
        }
        ioProcID = nil
        aggregate = nil
        tap = nil
        tapDescription = nil
    }

    enum TapError: LocalizedError {
        case tapCreationFailed
        case noOutputDevice
        case aggregateCreationFailed

        var errorDescription: String? {
            switch self {
            case .tapCreationFailed: String(localized: "Failed to create process tap.")
            case .noOutputDevice: String(localized: "Could not find an output device.")
            case .aggregateCreationFailed: String(localized: "Failed to create aggregate device.")
            }
        }
    }
}
