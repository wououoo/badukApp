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

## 저장소·배포 구분 정책 (2026-12-15)

### 폴더 두 개
- **윈도우 작업 폴더** `D:\git\baduk\baduk_app`: 실제 개발·안드로이드 빌드. git 아님.
- **git 저장소** `D:\git\baduk\badukApp` = GitHub `wououoo/badukApp` (`main` 브랜치 하나). 맥북은 이것을 clone/pull 해서 iOS 빌드.
- 윈도우에서는 `bash sync_git.sh android [--push]` 로 작업 폴더 → 저장소 복사·커밋·태그. 손으로 복붙하지 않는다.

### 기록기 엔진(rec_engine)
- 원본은 윈도우 `D:\git\record-lab\dart_engine`(git 아님). 저장소에는 **사본** `packages/rec_engine` 으로 들어 있고 pubspec 경로는 상대경로(`packages/rec_engine`).
- 맥북에서 엔진을 고치지 않는다(다음 윈도우 동기화 때 덮어써짐). 엔진 수정은 윈도우 원본에서.

### 플랫폼 태그 (브랜치 분리 안 함)
- 구글 플레이에 올린 커밋: `android-<버전>` (예 `android-1.1.2+91`) — 윈도우 sync_git.sh 가 단다.
- 앱스토어에 올린 커밋: `ios-<버전>` — 맥북에서 직접 단다.
- 맥북 iOS 배포 순서: `git pull` → (버전은 pubspec 그대로, 안드로이드와 같은 번호) → iOS 빌드·업로드 → `git tag -a ios-<버전> -m "ios 스토어 배포"` → `git push origin ios-<버전>`
- 이미 있는 태그는 옮기지 않는다. 두 플랫폼 차이 확인: `git diff android-<버전> ios-<버전>`
- 맥북에서 코드를 고쳤다면 커밋·push 하고 윈도우 쪽에 알린다(윈도우 작업 폴더가 원본이라, 알리지 않으면 다음 동기화 때 사라진다).
