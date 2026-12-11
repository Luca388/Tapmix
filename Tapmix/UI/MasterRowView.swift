import SwiftUI

/// 앱 목록 맨 위의 "모든 앱" 마스터 슬라이더. 모든 앱 볼륨에 곱해진다 (앱 사이 비율 유지).
/// 시스템 볼륨과 달리 출력 장치 볼륨은 건드리지 않는다.
struct MasterRowView: View {
    let monitor: AudioProcessMonitor

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7))

            VStack(alignment: .leading, spacing: 5) {
                Text("All Apps")
                    .fontWeight(.medium)

                HStack(spacing: 8) {
                    MuteButton(isMuted: monitor.isMasterMuted) {
                        monitor.toggleMasterMute()
                    }
                    Slider(
                        value: Binding(get: { monitor.masterVolume }, set: { monitor.setMasterVolume($0) }),
                        in: 0...1
                    )
                    PercentLabel(value: monitor.masterVolume)
                        .onTapGesture(count: 2) { monitor.resetMaster() }
                        .help("Double-click to reset to default (100%)")
                    ResetButton(isVisible: monitor.isMasterActive) {
                        monitor.resetMaster()
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .opacity(monitor.isMasterMuted ? 0.6 : 1)
        .help("Scale all app volumes together while keeping their relative ratios")
        .contentShape(Rectangle())
        .contextMenu {
            Button("Reset Master Volume to Default") { monitor.resetMaster() }
                .disabled(!monitor.isMasterActive)
            Divider()
            Button("Exit Global Multi-Output") { monitor.resetGlobalMultiOutput() }
                .disabled(!monitor.isGlobalMultiOutputActive)
            Button("Reset All Multi-Output (Global + Apps)") { monitor.resetAllOutputs() }
                .disabled(!monitor.hasAnyMultiOutput)
            Divider()
            Button("Reset All Volumes for This Device") { monitor.resetAllVolumes() }
                .disabled(!monitor.hasAnyCustomVolume)
            Button("Reset All Settings") { monitor.resetEverything() }
                .disabled(!monitor.hasAnyCustomSetting)
        }
    }
}
