# Tapmix

[English](README.md) | **한국어**

macOS 앱별 음량 조절기. Core Audio **Process Tap** API 기반이라 커널 익스텐션이나 가상 오디오 드라이버 없이 동작한다.

- 요구사항: macOS 15+ (Swift 네이티브 `AudioHardwareSystem` API)
- 개발 환경: Xcode 16+

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/screenshot-ko-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/screenshot-ko-light.png">
    <img src="docs/screenshot-ko-dark.png" alt="Tapmix 팝오버 스크린샷" width="380">
  </picture>
</p>

## 주요 기능

- **출력 제어 (macOS 사운드 메뉴 대체)**: 시스템 볼륨 슬라이더·음소거, 출력 장치 전환, 페어링된 미연결 블루투스 헤드폰/AirPods 바로 연결, AirPlay 수신기 선택, 사운드 설정 바로가기
- **전체 및 앱별 다중 출력 라우팅**: 여러 오디오 장치로 전체 오디오를 동시 출력(활성 기기마다 개별 하드웨어 볼륨·음소거 조절)하거나, 각 기기별 앱 볼륨 프로필을 유지한 채 특정 앱만 원하는 단일/다중 장치로 따로 라우팅
- **앱별 음량 조절 및 부스트**: 앱별 볼륨(최대 100% / 150% / 200% 부스트)·음소거·실시간 dB 레벨미터, 헬퍼 프로세스(Safari 의 WebKit.GPU 등) 자동 병합
- **모든 앱 마스터 볼륨**: 앱 사이 비율을 유지한 채 전체 앱 볼륨을 한 번에 조절 (시스템 출력 볼륨과는 별개)
- **출력 장치별 프로필**: 앱 볼륨·음소거·마스터·최근 조절 순서를 출력 장치(UID)마다 따로 저장하고, 기본 출력 전환 시 100% 원음 튐 없이 해당 장치 설정으로 자동 전환
- **최근 조절 앱 상단 정렬 & 유연한 초기화**: 방금 조절한 앱을 목록 맨 위로 올리며, 개별 볼륨·출력 초기화, 전체 다중 출력 해제, 볼륨/다중 출력 분리 및 통합 초기화를 지원
- **시스템 볼륨 상한**: 청력 보호용 상한 설정(50%~90%). 볼륨 키나 제어 센터로 올려도 즉시 상한으로 되돌림
- **유연한 보기 방식**: 메뉴바 팝오버(기본) 또는 독립 창으로 분리(항상 위 고정, Dock 아이콘 표시, 시작 시 창 열기, 로그인 시 실행)
- **저부하 온디맨드 탭**: 다중 출력이나 개별 지정 없이 원음(100%) 그대로인 앱에는 탭을 걸지 않아 평소 "시스템 오디오 녹음" 표시가 뜨지 않고 오디오 하드웨어도 잠들 수 있음

## 설치

1. 최신 [Tapmix.dmg](https://github.com/Luca388/Tapmix/releases/latest/download/Tapmix.dmg) 를 받아 `Tapmix.app` 을 `Applications` 로 끌어다 놓는다.
2. ad-hoc 서명이라 처음 실행할 때 Gatekeeper 가 막을 수 있다. Finder 에서 **우클릭 › 열기**로 열거나 터미널에서 격리 속성을 제거한다:

   ```bash
   xattr -dr com.apple.quarantine /Applications/Tapmix.app
   ```

3. 실행하면 메뉴바에 **믹서 페이더 아이콘**이 뜬다.

권한 안내:
- **시스템 오디오 녹음** · **Bluetooth**: 아직 결정되지 않은 권한은 **앱을 처음 켤 때 순차적으로 한 번에 요청**하므로, 나중에 팝오버를 열거나 슬라이더를 건드릴 때 권한 창이 따로 뜨지 않는다.
  - **시스템 오디오 녹음** (시스템 설정 › 개인정보 보호 및 보안 › 화면 및 시스템 오디오 녹음): 앱별 볼륨 조절과 다중 출력에 필수다.
  - **Bluetooth** (선택): 팝오버에 페어링된 미연결 헤드폰/AirPods 를 표시하고 클릭 한 번으로 연결하기 위해 사용한다.
- ad-hoc 서명 특성상 업데이트하거나 재빌드할 때마다 서명이 바뀌어 "시스템 오디오 녹음" 권한을 다시 물어볼 수 있다 (Developer ID 로 서명하면 사라진다).

자동 업데이트:
- [Sparkle](https://sparkle-project.org) 로 하루 한 번 자동 확인하며, 톱니바퀴 › **업데이트 확인…** 으로 바로 확인할 수 있다.

## 사용 가이드

### 보기 방식 및 설정

- **메뉴바 팝오버** (기본): 메뉴바 믹서 페이더 아이콘 클릭
- **독립 창**: 팝오버 우상단 창 아이콘 클릭 시 독립 창으로 분리되며, 기본으로 항상 위에 뜬다.
- **톱니바퀴 메뉴**: Dock 에 아이콘 표시 / 창을 항상 위에 / 시작할 때 창 열기 / 앱 볼륨 최대치 / 시스템 볼륨 상한 / 로그인 시 실행 / 업데이트 확인 및 자동 확인 / 권한 설정 열기

### 볼륨 조절과 초기화

- **모든 앱** (앱 목록 맨 위): 마스터 슬라이더. 모든 앱 볼륨에 곱해지므로 앱 사이 비율은 유지된다. 100% 미만이나 음소거 상태면 개별 설정이 없는 앱들을 하나의 공유 마스터 탭으로 함께 처리한다.
- **볼륨 커브**: 사람의 청감에 맞게 0~100% 구간은 3제곱 커브(`위치³`, 50% ≈ −18 dB), 100% 초과 부스트 구간은 dB 기준으로 고르게(200% = +6 dB) 매핑한다.
- **앱 볼륨 최대치**: `100%` / `150%` / `200%`. 100% 를 넘는 부스트 구간은 슬라이더가 주황색으로 바뀌며, IOProc 에서 샘플을 ±1 로 클리핑해 넘치지 않게 한다 (크게 올리면 소리가 찌그러질 수 있다).
- **시스템 볼륨 상한**: 청력 보호용. 슬라이더에 주황 눈금으로 표시되며, 볼륨 키나 제어 센터로 상한 이상 올려도 바로 되돌린다.
- **초기화**: 기본값(100%, 음소거 해제)이 아닌 앱/마스터 행 오른쪽의 되돌리기 버튼 클릭, 퍼센트 숫자 더블클릭, 행 우클릭 컨텍스트 메뉴를 사용할 수 있으며, 앱 섹션 우상단에서 **볼륨만 초기화**, **다중 출력만 초기화**, 또는 **모두 초기화**를 선택할 수 있다 (다른 장치의 볼륨 프로필은 유지된다).

### 다중 출력 및 앱별 출력 지정

- **전체 다중 출력**: 출력 장치가 2대 이상 연결되어 있으면 **출력** 섹션 각 기기 오른쪽의 `+` 버튼을 눌러 전체 다중 출력에 추가할 수 있다 (`✓`로 제외). 다중 출력 중에는 활성 기기마다 아래쪽에 개별 하드웨어 볼륨·음소거 슬라이더가 나타나며, 앱 볼륨은 **기본** 배지가 붙은 기준 장치의 프로필을 따른다 (그룹 내 다른 기기를 클릭하면 다중 출력을 유지한 채 기준 장치 프로필만 전환). 헤더의 **다중 출력 해제**로 단일 출력으로 바로 복귀한다.
- **특정 앱별 출력 지정**: 각 앱 행의 출력 아이콘/배지를 누르면 인라인 출력 장치 서랍이 열린다. **기본 출력 따르기**를 유지하거나 원하는 기기 하나 이상을 체크해 전체 출력과 무관하게 해당 앱만 단일/다중 출력으로 보낼 수 있다. 지정한 기기가 연결 해제되면 기본 출력으로 자동 폴백했다가 재연결 시 복원된다.
- **다중 출력 초기화**: 앱 서랍 안의 **초기화** 또는 우클릭 › **출력 초기화 (기본 출력 따르기)** 로 앱별 출력을 되돌릴 수 있고, 출력 헤더의 **다중 출력 해제**나 앱 헤더·마스터 우클릭 메뉴에서 전체/앱별 다중 출력을 한 번에 초기화할 수 있다.

### macOS 사운드 메뉴 대신 쓰기

- 팝오버 위쪽은 제어 센터의 "사운드" 메뉴와 같은 구성이다: 시스템 볼륨 슬라이더, 출력 장치 목록(선택된 장치는 강조색 원), "사운드 설정…".
- 페어링만 되어 있고 연결되지 않은 헤드폰/AirPods 는 근처에서 잡혀 연결할 수 있을 때만 목록에 나온다. 팝오버나 창이 열려 있는 동안 BLE 광고를 스캔한다 (AirPods 는 케이스 뚜껑을 열면 나타나고, 닫으면 10초쯤 뒤 사라진다). 클릭하면 연결한 뒤 HAL 에 장치가 나타나는 즉시 기본 출력으로 전환한다.
- 배터리 표시와 AirPods 하위 메뉴(노이즈 캔슬링 등)는 넣지 않았다.
- 메뉴바 아이콘은 믹서 페이더 모양(`slider.vertical.3`)이라 시스템 사운드 아이콘과 구분된다.
- 상단 AirPlay 버튼은 시스템 AirPlay 메뉴(`AVRoutePickerView`)를 띄운다. 공개 Core Audio API 로는 AirPlay 수신기 목록을 얻을 수 없어 시스템 뷰를 빌려 쓰며, 수신기를 고르면 HAL 에 장치가 생기고 탭이 자동으로 재구성된다.
- 톱니바퀴 › **로그인 시 실행**을 켜고, 시스템 설정 › 제어 센터 › 사운드 를 **"메뉴 막대에서 보기 안 함"** 으로 바꾸면 기본 사운드 메뉴를 대체할 수 있다.

## 개발 및 빌드

```bash
open Tapmix.xcodeproj
```

Xcode 에서 ⌘R 로 실행한다.

CLI 빌드:

```bash
xcodebuild -project Tapmix.xcodeproj -scheme Tapmix -configuration Debug build
```

Debug 빌드는 `Tapmix_debug.app` (`com.yu.Tapmix.debug`)으로 생성되어, 설치된 Release `Tapmix.app`의 설정 및 TCC 권한과 분리해 테스트할 수 있다.

디버깅: 앱이 `com.yu.Tapmix` 서브시스템으로 `os_log` 를 남긴다.

```bash
log stream --predicate 'subsystem == "com.yu.Tapmix"' --style compact
```

권한 상태, 앱 목록, 탭 생성/실패, 탭 포맷, (DEBUG) 2초마다 재생 중인 앱의 레벨이 찍힌다.

## 배포 / 릴리스

- 앱캐스트 피드: `https://github.com/Luca388/Tapmix/releases/latest/download/appcast.xml` (`Info.plist` 의 `SUFeedURL`)
- 다운로드 링크: 항상 [releases/latest/download/Tapmix.dmg](https://github.com/Luca388/Tapmix/releases/latest/download/Tapmix.dmg) (DMG 파일명에 버전을 넣지 않는다).
- 업데이트 파일은 EdDSA 로 서명한다. 공개 키는 `Info.plist` 의 `SUPublicEDKey`, 개인 키는 릴리스하는 Mac 의 로그인 키체인에 있다. **개인 키를 잃으면 기존 사용자에게 업데이트를 보낼 수 없으므로 반드시 백업해 둔다:**

  ```bash
  build/release/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x sparkle-private-key.txt
  ```

새 버전 릴리스 절차:

1. Xcode 에서 `MARKETING_VERSION` (예: `0.8`) 과 `CURRENT_PROJECT_VERSION` (빌드 번호, 매번 +1) 을 올린다. Sparkle 은 빌드 번호로 새 버전을 판단한다.
2. 커밋하고 `origin/main` 에 push 한다.
3. 릴리스 노트를 HTML 조각으로 작성해 실행한다 (업데이트 창에 그대로 표시된다):

   ```bash
   scripts/release.sh notes.html
   ```

   Release 빌드 → `dist/Tapmix.dmg` → Sparkle 서명 → `dist/appcast.xml` → GitHub Release (`v<버전>`, Latest) 까지 자동으로 처리한다. Latest 로 올라가는 순간 기존 사용자에게 업데이트가 뜬다.

DMG 만 만들려면 `scripts/make-dmg.sh` 를 실행한다. Developer ID 가 있으면 `SIGN_IDENTITY`, `NOTARY_PROFILE` 환경변수로 서명·공증까지 수행한다 (스크립트 상단 주석 참고).

## 구조 및 동작 원리

```text
Tapmix/
  TapmixApp.swift                MenuBarExtra + Window 씬, 시작 시 순차 권한 요청
  AppPresentation.swift          창/Dock 표시, activation policy 전환, 로그인 시 실행
  AppUpdater.swift               Sparkle 업데이트 (수동/자동 확인)
  Audio/
    AudioProcessMonitor.swift    앱 단위 그룹핑, 탭 생명주기, 볼륨/음소거, 장치별 프로필, 다중 출력 라우팅
    ProcessTap.swift             다중 출력 aggregate + 무중단 탭 연결/교체/해제 + IOProc (게인·클리핑·피크)
    OutputDeviceController.swift 출력 장치 목록/선택, 장치별 하드웨어 볼륨('vmvc')/음소거, 볼륨 상한
    BluetoothAudioMonitor.swift  페어링된 블루투스 오디오 기기 조회, 근처 감지 (CoreBluetooth), 원클릭 연결 (IOBluetooth)
    AudioCapturePermission.swift TCC 오디오 캡처 권한 preflight/request (dlsym)
    PropertyListener.swift       AudioObject 프로퍼티 변경 알림 래퍼
  UI/
    MainPopoverView.swift        전체 팝오버/창 (출력 섹션 / 앱 목록 / 초기화 메뉴 / 권한 배너 / 설정 메뉴)
    MasterRowView.swift          "모든 앱" 마스터 볼륨/음소거/초기화
    OutputSectionView.swift      장치 목록, 전체 다중 출력 토글, 기기별 볼륨 슬라이더, 공용 컨트롤
    AirPlayButton.swift          시스템 AirPlay 경로 선택 버튼 (AVRoutePickerView)
    AppRowView.swift             앱 한 줄: 아이콘, 이름, 출력 배지/서랍, 미터/재생 표시, 음소거, 슬라이더, 초기화
    LevelMeterView.swift         가로 레벨미터 (dB 스케일 -60...0 dB)
  Assets.xcassets                앱 아이콘 (scripts/make-icon.swift 로 생성)
Config/
  Info.plist                     LSUIElement, 권한 설명(오디오 캡처/블루투스), Sparkle 설정
scripts/
  make-dmg.sh                    Release 빌드 → dist/Tapmix.dmg
  release.sh                     DMG + Sparkle 서명 + appcast → GitHub Release
  make-icon.swift                앱 아이콘 PNG 생성 (믹서 페이더)
```

동작 원리:

1. **프로세스 그룹핑**: `AudioHardwareSystem.shared.processes` 로 Core Audio 등록 프로세스를 가져오고, `responsibility_get_pid_responsible_for_pid` 로 헬퍼 프로세스(Safari 의 WebKit.GPU 등)를 부모 앱 PID 로 묶는다. Dock 에 뜨는 일반 앱이거나 현재 소리를 내는 앱만 표시한다.
2. **다중 출력 aggregate & 무중단 탭 교체**: `CATapDescription(stereoMixdownOfProcesses:)` 와 하나 이상의 물리 출력 서브 장치를 묶은 private unstacked aggregate device 를 만든다 (사용자 aggregate 장치는 평탄화하고, 추가 서브 장치에는 고품질 drift compensation 을 적용한다). 재생 중인 앱에 처음 탭을 붙일 때는 `.unmuted` 로 시작해 IOProc 시작 직후 `.muted` 로 전환하며 페이드인한다. 출력 전환이나 다중 출력 변경으로 기존 탭을 교체할 때는 새 `.muted` 탭을 먼저 붙인 뒤 기존 탭의 원래 경로 음소거를 풀지 않고 `supersede()` 로 정리(make-before-break)해 전환 순간 100% 원음이 튀지 않게 한다. 프로세스 구성 변경은 `updateProcessIDs(_:)` 로 제자리에서 갱신한다.
3. **실시간 오디오 처리**: IOProc(실시간 스레드)가 탭 스테레오 입력을 각 서브 장치 출력 채널에 매핑(모노 장치는 `(L+R)*0.5` 다운믹스, 미사용 채널 무음 처리)하고, `vDSP_vrampmul` 로 버퍼 내 선형 램프를 걸어 클릭음 없이 게인을 곱하며 부스트(> 1.0) 구간은 `vDSP_vclip` 으로 ±1 클리핑한다. 슬라이더 위치는 청감 `VolumeCurve`(100% 이하 `위치³`, 초과 `2^(위치 - 1)`)로 게인에 매핑되며, 볼륨/음소거는 `TapControl.gain` 하나로 처리하고 피크는 `Atomic<Float>` 로 메인 스레드에 전달해 30Hz 로 dB 레벨미터를 그린다.
4. **온디맨드 개별 탭 & 공유 마스터 탭**: **원음(100%)이 아니거나 음소거, 또는 개별 출력 지정이 있는 앱**에만 개별 탭을 건다. 마스터 볼륨이 100% 미만이거나 음소거, 혹은 전체 다중 출력이 켜져 있으면 나머지 앱들은 하나의 공유 `masterTap` 으로 함께 처리한다. 개별 탭이 없는 앱은 레벨미터 대신 재생 중 표시(`waveform` 아이콘)만 보인다. 볼륨을 바꾼 앱은 재생 중이 아니어도 탭을 유지해 재생 시작 순간 원래 볼륨으로 튀는 것을 막고, 100% 근처는 정확히 1.0 으로 스냅한 뒤 0.8초 대기 후 탭을 정리해 슬라이더 조작 중 불필요한 재생성을 피한다.
5. **장치별 프로필 & 무중단 출력 전환**: 앱 볼륨/음소거, 마스터, 최근 조절 순서는 출력 장치(UID)마다 따로 `UserDefaults` (`deviceProfiles`)에 저장되고, 전체 다중 출력(`globalMultiOutputUIDs`)과 앱별 출력 지정(`appOutputRoutes`)은 별도 저장되어 기기별 프로필이 보존된다. UI 에서 기본 출력을 바꿀 때는 OS 기본 출력을 전환하기 전에 새 장치용 `.muted` 탭을 미리 붙이고 전환 직후 불필요한 옛 탭을 해제해 원음 튐을 방지한다.
6. **권한 보호**: 오디오 캡처 TCC 권한이 없는 상태에서 `.muted` 탭을 걸면 앱이 무음이 되므로, `AudioCapturePermission.status == .granted` 일 때만 탭을 만든다.

### 실시간 스레드 규칙

`ProcessTap` 의 IOProc 블록 안에서는 절대로 메모리 할당, 락, ObjC 메시지, 로깅, Swift 클래스 인스턴스 생성을 하지 않는다. `self` 도 캡처하지 않고 `TapControl` 만 캡처한다.

## 알려진 한계 / 향후 과제

- 탭 → 재생 경로 때문에 버퍼(256 프레임 ≈ 5ms)만큼 지연이 추가된다.
- Apple Music, Netflix 등 DRM 오디오는 탭 출력이 무음으로 나올 수 있다.
- 부스트는 하드 클리핑이라 크게 올리면 찌그러진다 (룩어헤드 리미터로 개선 가능).
- 마스터가 100% 미만이거나 전체 다중 출력이 켜져 있을 때 새로 실행되어 아직 Core Audio 에 등록되지 않은 프로세스는 마스터 탭에 합류하기 전 아주 잠깐 원래 경로로 나올 수 있다.
- 앱별 EQ: IOProc 안에 `vDSP_biquad` 를 삽입해 구현 가능.
- macOS 26+ 에서는 `CATapDescription.bundleIDs` + `processRestoreEnabled` 로 아직 실행되지 않은 앱도 미리 등록할 수 있다.

## 라이선스

Copyright (C) 2026 Luca388

[GNU General Public License v3.0](LICENSE) 으로 배포된다. 이 코드를 수정하거나 포함한 프로그램을 배포하려면 그 소스도 같은 GPL-3.0 으로 공개해야 한다.
