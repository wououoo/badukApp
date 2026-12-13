import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'recorder_api.dart';

/// 기록기 앱 로그: 폰에서 일어난 일을 모아 서버(logs/app/날짜/사용자.jsonl)로 보낸다.
/// 운영에서도 그대로 보낸다 — 우리가 폰을 못 만져도 무슨 일이 있었는지 서버에서 본다.
/// 보내지 못하면 들고 있다가 다음에 같이 보낸다(최대 2000줄).
class RecLog {
  RecLog._();
  static final instance = RecLog._();
  static const _sys = MethodChannel('recorder/sys');

  final List<Map<String, dynamic>> _q = [];
  Timer? _timer;
  bool _sending = false;

  /// 한 줄 남긴다. ev = 무슨 일(짧은 영어 꼬리표), 나머지는 자유롭게.
  void add(String ev, [Map<String, dynamic>? data]) {
    final line = <String, dynamic>{'t': DateTime.now().toIso8601String(), 'ev': ev, ...?data};
    _q.add(line);
    if (_q.length > 2000) _q.removeRange(0, _q.length - 2000);
    if (kDebugMode) debugPrint('[rec] $ev ${data ?? ''}');
    _timer ??= Timer(const Duration(seconds: 15), flush);
  }

  /// 오류 한 줄(스택 앞부분 포함)
  void error(String where, Object e, [StackTrace? st]) =>
      add('error', {'where': where, 'error': e.toString(), if (st != null) 'stack': st.toString().split('\n').take(8).join('\n')});

  /// 배터리·온도·저장공간·메모리를 읽어 한 줄로 남긴다.
  Future<Map<String, dynamic>> snapshot(String why) async {
    Map<String, dynamic> m = {};
    try {
      final r = await _sys.invokeMethod<Map>('snapshot');
      m = Map<String, dynamic>.from(r ?? {});
    } catch (e) {
      m = {'sysError': e.toString()};
    }
    add('sys', {'why': why, ...m});
    return m;
  }

  Future<void> flush() async {
    _timer?.cancel();
    _timer = null;
    if (_sending || _q.isEmpty) return;
    _sending = true;
    final batch = List<Map<String, dynamic>>.from(_q);
    try {
      await RecorderApi.instance.sendLog(jsonEncode(batch));
      _q.removeRange(0, batch.length);
    } catch (_) {
      // 인터넷이 없으면 들고 있다가 다음에 보낸다
      _timer ??= Timer(const Duration(seconds: 60), flush);
    } finally {
      _sending = false;
    }
  }
}
