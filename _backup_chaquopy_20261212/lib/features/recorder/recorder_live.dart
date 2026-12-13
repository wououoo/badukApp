import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

import 'recorder_log.dart';

/// 폰 안 기록기 엔진(안드로이드: Chaquopy 로 record-lab 엔진을 그대로 돌린다, 12-12).
/// 촬영 중 0.5초마다 한 장을 넣으면 그때까지의 기보를 만든다. 아이폰은 아직 없다(available=false).
class RecorderLive {
  RecorderLive._();
  static final instance = RecorderLive._();
  static const _ch = MethodChannel('recorder/live');

  bool available = true;
  int moves = 0;
  int dropped = 0;
  int fed = 0;
  DateTime? _last;
  DateTime? _t0;
  bool _sending = false;

  Future<void> start() async {
    moves = 0;
    dropped = 0;
    fed = 0;
    _last = null;
    _t0 = DateTime.now();
    try {
      await _ch.invokeMethod('start', {'rate': 2.0});
    } on MissingPluginException {
      available = false;
    } catch (e, st) {
      available = false;
      RecLog.instance.error('live_start', e, st);
    }
  }

  /// 카메라 한 장. 0.5초가 안 지났거나 엔진이 앞 장을 읽는 중이면 넘긴다.
  void offer(CameraImage img) {
    if (!available || _sending) return;
    final now = DateTime.now();
    final l = _last;
    if (l != null && now.difference(l) < const Duration(milliseconds: 500)) return;
    if (img.planes.length < 3) return;
    _last = now;
    _sending = true;
    final t = now.difference(_t0 ?? now).inMilliseconds / 1000.0;
    final p = img.planes;
    _ch.invokeMethod<int>('feed', {
      't': t,
      'y': p[0].bytes,
      'u': p[1].bytes,
      'v': p[2].bytes,
      'w': img.width,
      'h': img.height,
      'ys': p[0].bytesPerRow,
      'uvs': p[1].bytesPerRow,
      'ups': p[1].bytesPerPixel ?? 1,
    }).then((n) {
      if (n == null || n < 0) {
        dropped++;
      } else {
        fed++;
        if (n != moves) RecLog.instance.add('live_moves', {'moves': n, 't': t});
        moves = n;
      }
    }).catchError((e) {
      available = false; // 엔진이 깨지면 이 촬영에서는 끈다(영상은 그대로 올라간다)
      RecLog.instance.add('live_error', {'error': '$e'});
    }).whenComplete(() => _sending = false);
  }

  Future<String> sgf({bool finalize = false}) async {
    if (!available) return '';
    try {
      return await _ch.invokeMethod<String>('sgf', {'final': finalize}) ?? '';
    } catch (e) {
      RecLog.instance.add('live_error', {'where': 'sgf', 'error': '$e'});
      return '';
    }
  }

  Future<String> stats() async {
    try {
      return await _ch.invokeMethod<String>('stats') ?? '';
    } catch (_) {
      return '';
    }
  }
}
