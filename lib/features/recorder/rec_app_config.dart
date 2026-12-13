import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import 'recorder_api.dart';

/// 서버가 내려 주는 앱 설정(12-13). 앱에 숫자·문구·조건을 박지 않고 여기서 받아 쓴다(앱 배포 없이 서버에서 바꿈).
/// 서버: record-server settings.py app_config — 기록기 설정 + features + plan + analysis + texts.
/// 앱 시작·포그라운드 복귀 때, 그리고 [refresh] 를 부르는 화면(로그인 뒤 처음 여는 기록 화면 등)에서 다시 받는다.
/// 못 받으면 기기에 저장된 마지막 값을 쓰고, 그것도 없으면 아래 기본값(기능은 모두 꺼짐).
class RecAppConfig extends ChangeNotifier with WidgetsBindingObserver {
  RecAppConfig._();
  static final instance = RecAppConfig._();

  Map<String, dynamic> _c = const {};
  bool _started = false;
  Future<void>? _loading;

  /// 앱 시작 때 한 번(main.dart)
  void start() {
    if (_started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadCache().then((_) => refresh()));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) unawaited(refresh());
  }

  Future<File> _file() async => File('${(await getApplicationSupportDirectory()).path}/rec_app_config.json');

  Future<void> _loadCache() async {
    try {
      final f = await _file();
      if (await f.exists()) {
        _c = Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map);
        notifyListeners();
      }
    } catch (_) {}
  }

  /// 서버에서 다시 받는다(동시에 한 번만). 실패하면 마지막 값 유지.
  Future<void> refresh() => _loading ??= _refresh().whenComplete(() => _loading = null);

  Future<void> _refresh() async {
    try {
      final c = await RecorderApi.instance.meFeatures();
      _c = c;
      notifyListeners();
      final f = await _file();
      await f.writeAsString(jsonEncode(c), flush: true);
    } catch (_) {
      // 오프라인·로그인 전: 마지막 값 그대로
    }
  }

  /// 유료 기능이 켜져 있는지(서버가 요금제·사용자 덮어쓰기로 계산한 값만 믿는다)
  bool feature(String name) => (_c['features'] as Map?)?[name] == true;

  /// 앱에 보이는 글(서버 texts). 없으면 [dflt]
  String text(String key, [String dflt = '']) => '${(_c['texts'] as Map?)?[key] ?? dflt}';

  /// 묶음(recorder / analysis / share / texts) 값
  Map<String, dynamic> group(String g) => Map<String, dynamic>.from((_c[g] as Map?) ?? const {});

  Map<String, dynamic> get analysis => group('analysis');

  /// 분석 파라미터 숫자(없거나 이상하면 [dflt])
  double analysisNum(String key, double dflt) => double.tryParse('${analysis[key] ?? ''}') ?? dflt;

  /// 기록기 값(문자열). 받은 적 없으면 [dflt]
  String recorder(String key, String dflt) => '${group('recorder')[key] ?? _c[key] ?? dflt}';
  bool recorderOn(String key, bool dflt) => recorder(key, dflt ? '1' : '0') == '1';

  /// 받은 원본 전체(기록기 옛 키 포함)
  Map<String, dynamic> get raw => Map<String, dynamic>.from(_c);

  String planLabel() => '${(_c['plan'] as Map?)?['label'] ?? ''}';
}
