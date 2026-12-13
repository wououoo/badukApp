# 바둑패스 iOS 빌드 순서 (맥북)

윈도우에서는 iOS 빌드를 못 하므로 코드만 준비해 두었다(2026-12-13). 아래를 맥에서 차례로.

## 0. 준비물
- macOS 14 이상, **Xcode 16 이상**(App Store), 한 번 열어서 추가 구성요소 설치 → `sudo xcodebuild -license accept`
- Flutter: 윈도우와 같은 판(`flutter --version` 으로 맞춤, 지금 3.41 계열)
- **CocoaPods 1.15 이상**: `brew install cocoapods`
- 카타고 빌드용: `brew install cmake ninja` (cmake 3.24+)
- Apple Developer 계정(유료, 팀 ID), 실기기 아이폰(iOS 15 이상)

## 1. 소스 옮기기 — 먼저 고칠 것(막힘)
`pubspec.yaml` 에 윈도우 절대 경로가 두 개 있다. 맥에서는 그대로는 `flutter pub get` 이 실패한다.
- `rec_engine: path: D:/git/record-lab/dart_engine`
- `dependency_overrides: native_toolchain_cmake: path: D:/git/record-lab/dart_engine/third_party/native_toolchain_cmake`

→ record-lab 저장소도 맥에 받고, 두 경로를 맥 경로(또는 상대 경로 `../../record-lab/...`)로 바꾼다.
  (윈도우 쪽 플레이스토어 작업과 충돌하지 않게, 맥 작업본에서만 바꾸거나 상대 경로로 통일하는 것은 상의 후)

## 2. 첫 pub get / pod install
```sh
cd baduk_app
flutter pub get
cd ios && pod install && cd ..   # Podfile 이 없으면 flutter build 가 처음에 만든다 → 그 뒤 pod install
```
- Podfile 맨 위 `platform :ios, '15.0'` 로 맞춘다(camera·mobile_scanner·카타고 Metal 이 15 이상 기준).
- Firebase: `ios/Runner/GoogleService-Info.plist` 를 Firebase 콘솔(iOS 앱 등록)에서 받아 Xcode 의 Runner 에 넣는다.

## 3. 카타고(폰 분석 엔진) 빌드
```sh
chmod +x ios/katago/build_katago_ios.sh
ios/katago/build_katago_ios.sh EIGEN     # 먼저 CPU 판으로 확실히 돌게
# 된 뒤 GPU: ios/katago/build_katago_ios.sh METAL
```
- 결과 `ios/katago/KataGoFFI.xcframework`.
- Podfile 의 `target 'Runner' do` 안에 한 줄 넣고 `pod install`:
  ```ruby
  pod 'KataGoFFI', :path => 'katago'
  ```
- 이 podspec 이 `-force_load` 와 `STRIP_STYLE=non-global` 을 걸어 준다(Dart 가 `DynamicLibrary.process()` 로 `kg_start` 등을 찾으므로 심볼이 남아 있어야 함).
- 확인: `nm -gU ~/build/katago-ios/out/libkatago_ffi.a | grep kg_` 에 kg_start/kg_send/kg_version 이 보여야 한다.
- 실기기(arm64) 전용이다. **시뮬레이터에서는 카타고가 없다**(앱은 "엔진이 들어 있지 않음"으로 분석만 실패, 나머지는 돎).
- 카타고를 아직 안 붙였어도 앱은 빌드·실행된다(분석만 안 됨).

## 4. 서명
`open ios/Runner.xcworkspace` →
- Runner → Signing & Capabilities → Team 선택, Bundle Identifier 확인(안드로이드 applicationId 와 맞출지 결정)
- Capabilities: **Sign in with Apple**, **Associated Domains**(applinks:swissbaduk.org) 는 이미 entitlements 에 있음
- 푸시 알림을 iOS 에서도 쓰려면 **Push Notifications** 추가 + **Background Modes → Remote notifications** 체크, Firebase 콘솔에 APNs 키(.p8) 등록
- 그 외 백그라운드 모드는 켜지 않는다(기록기 업로드는 앱이 앞에 있을 때만, 끊기면 다음 실행 때 이어 올림)

## 5. 실기기 실행
```sh
flutter run --release -d <아이폰>
```
확인할 것(맥·실기기에서만 확인 가능):
1. 기록기 촬영 화면: 카메라 권한 창 문구, 촬영 시작 때 "집중 모드를 켜 주세요" 안내 + [설정 열기]
2. 기록기 실시간 수 읽기: 서버 로그 `live_engine.camera` 에 `planes` 가 2개(NV12)로 찍히고 `live_moves` 가 올라가는지
3. 로그 `snapshot`: battery/thermal/freeMB/memFreeMB/pssMB 가 차는지(iOS 는 batteryTempC 없음)
4. 폰 카타고 분석: 한 판 분석이 끝까지 도는지, 로그의 백엔드(eigen/metal)
5. dartcv4(OpenCV) 가 iOS 용으로 빌드되는지 — 첫 빌드가 길다. 실패하면 record-lab 의 native_toolchain_cmake 가 iOS 를 지원하는지부터 볼 것

## 6. TestFlight
```sh
flutter build ipa --release
```
- `build/ios/ipa/*.ipa` → Xcode **Organizer** 또는 **Transporter** 앱으로 업로드
- App Store Connect → 앱 등록(번들 ID), TestFlight → 내부 테스터 추가
- 수출 규정 질문: Info.plist 에 `ITSAppUsesNonExemptEncryption = false` 로 넣어 두었음(HTTPS 만 사용)
- 버전/빌드 번호는 pubspec 의 `version` 을 따른다(안드로이드와 공유)
