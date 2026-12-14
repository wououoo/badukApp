import 'dart:async';
import 'package:flutter/foundation.dart';
import 'features/recorder/rec_models.dart';
import 'features/analysis/katago/katago_bench.dart';
import 'features/recorder/rec_app_config.dart';
import 'features/recorder/recorder_dnd.dart';
import 'features/recorder/recorder_live.dart';
import 'features/recorder/recorder_log.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'core/oss_licenses.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kakao_flutter_sdk/kakao_flutter_sdk.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_naver_map/flutter_naver_map.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'core/theme/app_colors.dart';
import 'core/theme/app_theme.dart';
import 'core/error/error_handler.dart';
import 'data/providers/auth_provider.dart';
import 'data/providers/theme_provider.dart';
import 'routing/app_router.dart';
import 'features/recorder/device_mode.dart';

// 조건부 import (웹에서는 stub 사용)
import 'data/services/notification_service_stub.dart'
    if (dart.library.io) 'data/services/notification_service.dart';

// 백그라운드 메시지 핸들러
@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  debugPrint('[FCM] 백그라운드 메시지 수신: ${message.messageId}');
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // ⚠️ 앱 재설치 후 stale 데이터 제거
  // - iOS: Keychain은 앱 삭제와 무관하게 남음 (FlutterSecureStorage가 사용) → 재설치 시 stale 토큰 잔존
  // - Android: allowBackup=false로 막아도 안전망 차원에서 같이 처리
  // SharedPreferences는 iOS/Android 모두 앱 삭제 시 함께 삭제되므로
  // "초기화 플래그가 없음 = 첫 실행(재설치 직후)"로 판별 가능.
  if (!kIsWeb) {
    try {
      final prefs = await SharedPreferences.getInstance();
      const initFlagKey = 'app_initialized_v1';
      if (prefs.getBool(initFlagKey) != true) {
        debugPrint('[INIT] 첫 실행 감지 → SecureStorage 전체 정리 (재설치 stale 데이터 방지)');
        try {
          const storage = FlutterSecureStorage();
          await storage.deleteAll();
        } catch (e) {
          debugPrint('[INIT] SecureStorage 정리 실패 (무시): $e');
        }
        await prefs.setBool(initFlagKey, true);
      }
    } catch (e) {
      debugPrint('[INIT] 첫 실행 처리 실패 (무시): $e');
    }
  }

  // Android WebView 플랫폼 초기화
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
    WebViewPlatform.instance = AndroidWebViewPlatform();
  }

  // Firebase 초기화 (웹 제외)
  if (!kIsWeb) {
    try {
      await Firebase.initializeApp();

      // FCM 설정
      FirebaseMessaging messaging = FirebaseMessaging.instance;

      // 알림 권한 요청
      try {
        NotificationSettings settings = await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        debugPrint('[FCM] 권한 상태: ${settings.authorizationStatus}');
      } catch (e) {
        debugPrint('[FCM] 권한 요청 실패 (무시): $e');
      }

      // FCM 토큰 가져오기 (실패해도 앱은 계속 실행)
      try {
        String? token = await messaging.getToken();
        debugPrint('[FCM] 토큰: ${token?.substring(0, 20)}...');
      } catch (e) {
        debugPrint('[FCM] 토큰 가져오기 실패 (무시): $e');
      }

      // 백그라운드 핸들러 등록
      try {
        FirebaseMessaging.onBackgroundMessage(_firebaseMessagingBackgroundHandler);
      } catch (e) {
        debugPrint('[FCM] 백그라운드 핸들러 등록 실패 (무시): $e');
      }

      // 로컬 알림 서비스 초기화 (포그라운드 알림 표시)
      try {
        await NotificationService().initialize();
      } catch (e) {
        debugPrint('[NotificationService] 초기화 실패 (무시): $e');
      }
    } catch (e) {
      debugPrint('[Firebase] 초기화 실패 (무시하고 앱 계속 실행): $e');
    }

    // 네이버 지도 SDK 초기화 (Maps 상품 - AndroidManifest NCP_KEY_ID로 인증)
    try {
      await NaverMapSdk.instance.initialize(
        onAuthFailed: (error) {
          debugPrint('[네이버맵] 인증 실패: $error');
        },
      );
    } catch (e) {
      debugPrint('[네이버맵] 초기화 실패 (무시): $e');
    }
  }

  // 카카오 SDK 초기화 (빌드 시 --dart-define으로 주입)
  const kakaoNativeKey = String.fromEnvironment(
    'KAKAO_NATIVE_APP_KEY',
    defaultValue: 'e50cfb50ae0d4424f60fc863d0e0b7e4',
  );
  const kakaoJsKey = String.fromEnvironment(
    'KAKAO_JS_APP_KEY',
    defaultValue: 'f32424db5aca3d957e09d0f945efc805',
  );
  KakaoSdk.init(
    nativeAppKey: kakaoNativeKey,
    javaScriptAppKey: kakaoJsKey,
  );

  // 키 해시 출력 (카카오 개발자 콘솔 등록용 - 등록 후 삭제)
  try {
    var keyHash = await KakaoSdk.origin;
    debugPrint('[Kakao] KeyHash: $keyHash');
  } catch (e) {
    debugPrint('[Kakao] KeyHash 조회 실패: $e');
  }

  // 대회 모드(관리형 운영 장비)는 앱을 껐다 켜도 유지된다: 라우터가 처음부터 /device 로 보내게 먼저 읽는다
  await DeviceMode.instance.load();
  // 날짜 한국어 자료를 먼저 읽는다: 없으면 DateFormat(…, 'ko')가 터져 대국 기록 목록이 회색 화면이 된다(12-14)
  await initializeDateFormatting('ko');
  registerNativeLicenses(); // KataGo 등 네이티브 라이브러리 라이선스(설정 → 오픈소스 라이선스)
  // 화면 오류(회색 화면)·잡히지 않은 오류를 기록기 로그로 서버에 보낸다(배포판에서도 원인을 보려고)
  final prevOnError = FlutterError.onError;
  FlutterError.onError = (d) {
    RecLog.instance.error('flutter', d.exception, d.stack);
    unawaited(RecLog.instance.flush());
    prevOnError?.call(d);
  };
  PlatformDispatcher.instance.onError = (e, st) {
    RecLog.instance.error('uncaught', e, st);
    unawaited(RecLog.instance.flush());
    return false;
  };
  runApp(const ProviderScope(child: BadukApp()));

  // 기록기 엔진 자가 시험(12-12 시험판): 켠 뒤 잠깐 기다렸다가 한 번. 결과는 서버 로그(ev=selftest)
  if (!kIsWeb) {
    // 기록기 AI 모델(12-13): 서버에 새 버전이 있으면 뒤에서 받는다(다 받고 sha256 이 맞을 때만 교체). 그 뒤 자가 시험
    Future.delayed(const Duration(seconds: 8), () => RecModels.instance.autoUpdate().whenComplete(RecorderLive.instance.selfTest));
    // KataGo 폰 속도 측정(12-13, 1단계): 켜고 30초 뒤 뒤에서, 앱 버전마다 한 번. 결과는 서버 로그(ev=katago_bench)
    KataGoBench.instance.scheduleOnce();
    // 서버 앱 설정(요금제 기능·분석 파라미터·문구, 12-13): 켤 때·포그라운드 복귀 때 다시 받는다
    RecAppConfig.instance.start();
    // 지난번 촬영 중 앱이 죽었으면 방해금지를 원래대로(12-13)
    unawaited(RecDnd.restoreIfLeft());
  }
}

class BadukApp extends ConsumerStatefulWidget {
  const BadukApp({super.key});

  @override
  ConsumerState<BadukApp> createState() => _BadukAppState();
}

class _BadukAppState extends ConsumerState<BadukApp> {
  @override
  void initState() {
    super.initState();
    _setupFcmTokenRefresh();
  }

  /// FCM 토큰 갱신 리스너 설정
  void _setupFcmTokenRefresh() {
    if (kIsWeb) return;

    // 토큰 갱신 시 서버에 업데이트 (FCM 사용 불가 환경에서도 앱 시작 막지 않음)
    try {
      FirebaseMessaging.instance.onTokenRefresh.listen(
        (newToken) {
          debugPrint('[FCM] 토큰 갱신됨');
          ref.read(authProvider.notifier).registerFcmToken();
        },
        onError: (error) {
          debugPrint('[FCM] 토큰 갱신 리스너 에러 (무시): $error');
        },
      );
    } catch (e) {
      debugPrint('[FCM] 토큰 갱신 리스너 등록 실패 (무시): $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    // 라이트 모드 고정
    AppColors.setDarkMode(false);

    return MaterialApp.router(
      title: '바둑대회',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      themeMode: ThemeMode.light,
      routerConfig: router,
      scaffoldMessengerKey: rootScaffoldMessengerKey,
      builder: (context, child) {
        // 시스템 글자 크기 확대 시 UI 깨짐 방지 (항상 1.0 고정)
        final mediaQuery = MediaQuery.of(context);
        const clampedTextScaler = TextScaler.linear(1.0);
        // 안드로이드 15부터 앱이 시스템 버튼 줄(뒤로·홈) 밑까지 그려져서, 화면 아래 버튼이 그 줄의
        // 검은 그림자에 가려 누르기 어려웠다(12-12). 앱 맨 바깥에서 그 줄 높이만큼 비워 모든 화면을 한 번에 올린다.
        // SafeArea 가 아래 여백을 써 버리므로 안쪽 화면들의 SafeArea·하단 탭이 두 번 띄우지는 않는다.
        return MediaQuery(
          data: mediaQuery.copyWith(textScaler: clampedTextScaler),
          child: ColoredBox(
            color: Colors.white,
            child: SafeArea(top: false, left: false, right: false, child: child!),
          ),
        );
      },
    );
  }
}
