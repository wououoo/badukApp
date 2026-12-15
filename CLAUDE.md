# Baduk 프로젝트 - 모바일/웹 아키텍처 가이드

## 프로젝트 구조

| 프로젝트 | 용도 | 경로 |
|----------|------|------|
| **Flutter App** | 모바일 앱 (iOS/Android) | `baduk_app/` |
| **React App** | 웹 프론트엔드 | `badukDistribution/src/main/frontend/my-app/` |
| **Spring Boot** | 백엔드 API | `badukDistribution/src/main/java/` |

---

## 핵심 원칙
**모바일 백엔드 수정 시 웹 백엔드에 영향을 주지 않는다!**

---

## 백엔드 API 구분

### 모바일 전용 API (`/api/mobile/*`)
Flutter 앱에서만 호출. 수정해도 React 웹에 영향 없음.

| 엔드포인트 | 컨트롤러 | 설명 |
|------------|----------|------|
| `/mobile/auth/otp/*` | `MobileAuthController.java` | OTP 인증 |
| `/mobile/contests` | `MobileContestController.java` | 대회 목록 (ContestHomepage 기반) |
| `/mobile/contests/{id}` | `MobileContestController.java` | 대회 상세 |
| `/mobile/users/*` | `MobileUserController.java` | 모바일 사용자 관리 |

### 웹 전용 API (`/api/live/*`, `/api/contest/*` 등)
React 웹에서만 호출. 모바일 작업 시 절대 수정 금지!

| 엔드포인트 | 컨트롤러 | 설명 |
|------------|----------|------|
| `/live/contests` | `LiveContestController.java` | 라이브 대회 목록 |
| `/live/contests/{id}/sorts/*` | `LiveContestController.java` | 순위표/대진표 |
| `/contest/*` | `ContestController.java` | 대회 관리 |
| `/gameroom/*` | 각종 GameRoom 컨트롤러 | 대회 운영 |

---

## 백엔드 파일 구분

### 모바일 전용 (수정 가능)

```
src/main/java/badukContest/system/
├── controller/
│   ├── MobileAuthController.java      # 모바일 OTP 인증
│   ├── MobileContestController.java   # 모바일 대회 API
│   └── MobileUserController.java      # 모바일 사용자 API
├── service/mobile/
│   ├── MobileAuthService.java         # OTP 인증 로직
│   └── MobileUserService.java         # 모바일 사용자 로직
└── entity/dto/mobile/
    └── MobileAuthResponseDTO.java     # 모바일 인증 응답
```

### 웹 전용 (모바일 작업 시 수정 금지!)

```
src/main/java/badukContest/system/
├── controller/
│   ├── LiveContestController.java     # 웹 라이브 API
│   ├── ContestController.java         # 웹 대회 관리
│   ├── FullLeagueController.java      # 풀리그
│   ├── TeamLeagueController.java      # 단체전
│   └── 기타 GameRoom 컨트롤러들
├── service/
│   ├── LiveContestService.java
│   ├── ContestService.java
│   └── 기타 서비스들
└── function/mcmahon/                  # 맥마흔 관련
```

---

## 데이터베이스 테이블 역할

### 모바일에서 사용하는 테이블 (ContestHomepage 기반)

| 테이블 | 역할 | 설명 |
|--------|------|------|
| `contest_homepage` | 대회 홈페이지 | **모바일 대회 목록의 기준**. isPublished=true인 것만 모바일에 노출 |
| `contest_category` | 참가 부문 | 부문명, 기력제한, 최대인원, 참가비 등 |
| `contest_category_prize` | 상금 정보 | 순위별 상금/상품 |
| `contest_game_method` | 게임 방식 | 대국방식, 제한시간, 핸디캡 |
| `homepage_registration` | 참가신청 | 모바일에서 신청한 참가자 |
| `homepage_contest_mapping` | 매핑 | 홈페이지 ↔ Contest 연결 |
| `mobile_user` | 모바일 사용자 | OTP 인증된 사용자 |
| `mobile_refresh_token` | 토큰 | 모바일 JWT 리프레시 토큰 |

### 웹에서 사용하는 테이블 (Contest 기반)

| 테이블 | 역할 |
|--------|------|
| `contest` | 실제 대회 (대회 운영의 핵심) |
| `contest_sort` | 대회 부문 (운영용) |
| `mcmahon_player` | 맥마흔 참가자 |
| `mcmahon_match` | 맥마흔 대국 기록 |
| `swiss_*` | 스위스리그 관련 |
| `team_*` | 단체전 관련 |
| `game_room_*` | 게임룸 관련 |

---

## 데이터 흐름

```
┌─────────────────────────────────────────────────────────────┐
│                     contest_homepage                         │
│              (모바일 대회 홈페이지 - 공개용)                  │
└─────────────────────────────────────────────────────────────┘
         │                    │                    │
         ▼                    ▼                    ▼
   contest_category    contest_category_prize   contest_game_method
   (참가 부문)          (상금 정보)              (게임 방식)
         │
         ▼
   homepage_registration (모바일 참가신청)
         │
         │  homepage_contest_mapping (연결)
         ▼
┌─────────────────────────────────────────────────────────────┐
│                        contest                               │
│                (실제 대회 - 운영용)                          │
└─────────────────────────────────────────────────────────────┘
         │
         ▼
   contest_sort → mcmahon_player → mcmahon_match
   (부문)         (참가자)          (대국)
         │
         ▼
   [웹 관리자 페이지에서 운영]
```

---

## 모바일 기능 추가 시 체크리스트

### 백엔드
1. [ ] `/api/mobile/*` 엔드포인트 사용
2. [ ] `Mobile*Controller.java`에서 작업
3. [ ] `contest_homepage` 관련 테이블 사용
4. [ ] **LiveContestController, ContestController 등 수정하지 않음**

### Flutter
1. [ ] `api_constants.dart`에서 `/mobile/*` 엔드포인트 사용
2. [ ] 필요시 `mobile_*.dart` 파일 생성

---

## 주의사항

1. **LiveContestController.java 수정 금지** - 웹 전용
2. **ContestController.java 수정 금지** - 웹 전용
3. **contest 테이블 직접 조회 금지** - 모바일은 contest_homepage 사용
4. 모바일 API는 반드시 `/mobile/` prefix 사용
5. 새 모바일 컨트롤러는 `Mobile` prefix 붙이기

---

## Flutter 앱 릴리즈 빌드 (Android AAB)

`build_release.sh` 스크립트로 자동화. **Windows에서는 Git Bash로 실행** (sed 사용).

### 사용법

```bash
cd D:\git\baduk\baduk_app
bash build_release.sh
```

### 자동 처리 단계

| # | 작업 | 상세 |
|---|------|------|
| 1 | **API URL 자동 전환** | `lib/core/constants/api_constants.dart`의 `baseUrl`/`webUrl`을 `localhost` → `swissbaduk.org`로 sed 치환. 이미 운영 URL이면 스킵. localhost가 남아있으면 빌드 중단(에러). |
| 2 | **빌드번호 자동 +1** | `pubspec.yaml`의 `version: x.y.z+N`에서 N을 자동 증가. |
| 3 | **AAB 빌드** | `flutter build appbundle --release` 실행 → `build/app/outputs/bundle/release/app-release.aab` 생성. |
| 4 | **빌드 정보 기록** | `api_constants.dart` 파일 끝에 `// [마지막 릴리즈] x.y.z+N (YYYY-MM-DD HH:MM)` 주석 추가 (이전 기록은 자동 제거). |

### 주의사항

- **sed 사용** → Windows PowerShell에서 동작 X. Git Bash 또는 WSL 필요.
- 스크립트가 working tree의 코드를 직접 수정함 (`api_constants.dart`, `pubspec.yaml`). 빌드 후 commit 잊지 말 것.
- 다시 로컬 개발하려면 `api_constants.dart`의 주석 처리된 `localhost` 라인을 수동으로 활성화 + `swissbaduk.org` 라인을 다시 주석 처리.
- 빌드 실패 시 working tree가 운영 URL 상태로 남으므로 git 상태 확인 후 `git checkout` 으로 되돌리기.

### 결과물

- **AAB**: `build/app/outputs/bundle/release/app-release.aab` → Play Console 업로드
- **iOS**: 별도 (`flutter build ios --release` 또는 `flutter build ipa`)
- **Web**: 별도 (`flutter build web --release` → `build/web/` 호스팅)

### 배포 전 체크리스트

1. [ ] 변경된 모든 코드 commit
2. [ ] `pubspec.yaml` versionName(`x.y.z`) 필요 시 수동 변경 (스크립트는 빌드번호만 +1)
3. [ ] Git Bash에서 `bash build_release.sh` 실행
4. [ ] 빌드 성공 확인 후 Play Console에 AAB 업로드
5. [ ] `pubspec.yaml` + `api_constants.dart` 변경분 commit & push

## 저장소·배포 구분 정책 (2026-12-15 통합)

### 저장소 하나
- 윈도우 `D:\git\baduk\baduk_app` 이 곧 git 저장소 = GitHub `wououoo/badukApp` (`main` 브랜치 하나). 맥북은 같은 GitHub 저장소를 pull 해서 iOS 빌드.
- 예전 복붙용 사본 `D:\git\baduk\badukApp` 은 더 쓰지 않는다(`badukApp_old` 로 보관 후 삭제 예정). `sync_git.sh` 도 없어졌다.

### 기록기 엔진(rec_engine)
- 원본은 윈도우 `D:\git\record-lab\dart_engine`(git 아님). 앱은 저장소 안 **사본** `packages/rec_engine` 을 쓴다(pubspec 상대경로, 맥북도 같음).
- 엔진 원본을 고친 뒤 앱에 반영하려면 윈도우에서 `bash tool/sync_engine.sh`. `build_release.sh` 는 빌드 전에 자동으로 돌린다 → 커밋에 빌드한 엔진이 남는다.
- `packages/rec_engine` 을 직접 고치지 않는다(다음 sync 때 덮어써짐). 맥북에서도 엔진은 고치지 않는다.

### 플랫폼 태그 (브랜치 분리 안 함)
- 구글 플레이에 올린 커밋: `android-<버전>` (예 `android-1.1.2+91`). 윈도우에서 빌드·업로드 후 커밋하고 태그.
- 앱스토어에 올린 커밋: `ios-<버전>` — 맥북에서 단다.
- **버전은 플랫폼마다 따로 간다.** `pubspec.yaml` 의 `version` 은 안드로이드(구글 플레이) 번호다(예 `1.1.2+91`). iOS 는 App Store 에 이미 1.3.x 가 나가 있어 그보다 낮은 번호로는 올릴 수 없으므로, pubspec 은 건드리지 않고 빌드할 때 지정한다:
  `flutter build ipa --release --build-name=<iOS 버전> --build-number=<iOS 빌드번호> --export-options-plist=ios/ExportOptions.plist`
  - 지난 iOS 번호는 `git tag -l 'ios-*'` 로 확인하고 그보다 올린다. (2026-12 기준 iOS: 1.3.6+27 출시, 1.3.7+28 준비)
- 맥북 iOS 배포 순서: `git pull` → `ios/katago/build_katago_ios.sh EIGEN`(카타고를 고쳤거나 그 맥에서 처음일 때) → `cd ios && pod install` → 위 명령으로 빌드·업로드 → `git tag -a ios-<iOS 버전> -m "ios 스토어 배포"` → `git push origin ios-<iOS 버전>`
- iOS 출시 전 확인: 구형 iOS(15·16)에서 켜지는지. iOS 에 없는 함수가 섞이면 켜자마자 죽는다(1.3.6 `quick_exit` 사고). 맥북에서 iOS 16.4 시뮬레이터로 확인할 수 있다.

### 플랫폼마다 다른 코드
- 안드로이드·iOS 차이는 브랜치나 복사본으로 나누지 않고 코드 안에서 나눈다: `isIOS`(`lib/features/auth/screens/platform_helper.dart`), `Platform.isAndroid`, 또는 `android/`·`ios/` 폴더.
  - 예: Apple 로그인 버튼은 iOS 에서만 보임(`login_screen.dart`), Apple 로그인 사용자는 문자 인증(`identity_verification_screen.dart` 의 `isAppleUser`), 방해금지 모드는 안드로이드만(`recorder_dnd.dart`).
- 공통 로그인 코드(`auth_provider.dart`, `auth_service.dart`, `login_screen.dart`, `identity_verification_screen.dart`, `apple_sign_in_helper.dart`)는 Apple 로그인도 쓴다. 윈도우에서 고치면 맥북에서 Apple 로그인을 확인한다.
- iOS 에서 아직 낼 수 없는 기능은 서버 설정이나 `isIOS` 로 꺼 둔다(브랜치를 나누지 않는다).
- 커밋은 기능 하나에 하나, 메시지에 내용을 쓴다("1" 금지). 일부만 iOS 로 내야 할 때 `ios-<버전>` 태그에서 브랜치를 따서 골라 체리픽할 수 있게.
- 이미 있는 태그는 옮기지 않는다. 두 플랫폼 차이 확인: `git diff android-<버전> ios-<버전>`
- 맥북에서 코드를 고쳤으면 커밋·push 하고, 윈도우는 작업 전에 `git pull`.
- `api_constants.dart` 의 baseUrl 을 개발용(localhost)으로 바꾼 채 커밋하지 않는다.
