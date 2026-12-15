import 'dart:math' as math;
import 'dart:ui' show Offset;

import 'package:camera/camera.dart';

import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_log.dart';

/// 판 기준 노출 자동 조절(12-15).
/// 대회장처럼 밝은 조명에서 판이 과노출되면(빈 칸 사이 나무 170~180) 흑돌이 갈색으로 떠 인식이 무너진다.
/// 판을 찾을 때마다 판 나무 밝기를 재서 노출 보정을 한 단계씩 옮기고, 목표 안에 들면(또는 한계) 노출을 고정한다.
/// 기기가 못 하면 조용히 건너뛴다(로그만). 서버 묶음 exposure 로 켜고 끈다.
class RecExposure {
  RecExposure(this.cam);
  final CameraController cam;

  bool _pointSet = false, _rangeRead = false;
  double _min = 0, _max = 0, _offset = 0;
  int _steps = 0, _calm = 0;
  bool locked = false, unsupported = false, glare = false, _busy = false;
  double? luma; // 마지막 판 나무 밝기

  static Map<String, dynamic> get _cfg => RecAppConfig.instance.group('exposure');
  static double _n(String k, double d) => double.tryParse('${_cfg[k] ?? ''}') ?? d;
  static bool _on(String k, bool d) => '${_cfg[k] ?? (d ? '1' : '0')}' == '1';
  static bool get enabled => _on('enabled', true);

  double get offset => _offset;
  Map<String, dynamic> get stats =>
      {'expo_offset': _offset, 'expo_luma': luma?.round(), 'expo_locked': locked, 'expo_steps': _steps, 'expo_glare': glare};

  /// 판을 찾은(ok) 한 장마다. [f] 는 그 판 찾기에 쓴 미리보기 장면
  Future<void> onBoard(CameraImage f, BoardCheck b) async {
    if (!enabled || unsupported || locked || _busy || b.corners.length != 4) return;
    _busy = true;
    try {
      final m = measure(f, b);
      if (m == null) return;
      luma = m;
      if (!_pointSet) {
        _pointSet = true;
        var cx = 0.0, cy = 0.0;
        for (final c in b.corners) {
          cx += c[0];
          cy += c[1];
        }
        final pt = Offset((cx / 4 / b.width).clamp(0.0, 1.0), (cy / 4 / b.height).clamp(0.0, 1.0));
        try {
          await cam.setExposureMode(ExposureMode.auto);
          await cam.setFocusPoint(pt);
          await cam.setExposurePoint(pt);
        } catch (e) {
          RecLog.instance.add('exposure_point_fail', {'error': '$e'.split('\n').first});
        }
        return; // 다음 장면부터 잰다(점을 옮기면 자동 노출이 다시 맞춘다)
      }
      if (!_rangeRead) {
        _min = await cam.getMinExposureOffset();
        _max = await cam.getMaxExposureOffset();
        _rangeRead = true;
        if (_min == 0 && _max == 0) throw StateError('no exposure range');
      }
      final lo = _n('target_lo', 140), hi = _n('target_hi', 160);
      final step = _n('step', 0.5).abs().clamp(0.1, 3.0);
      final maxSteps = _n('max_steps', 6).round();
      double next = _offset;
      if (m > hi) {
        next = math.max(_min, _offset - step);
        if (next == _offset) glare = true; // 더 못 낮춤: 조명이 비친다
      } else if (m < lo) {
        next = math.min(_max, _offset + step);
        glare = false;
      } else {
        glare = false;
      }
      if (next != _offset) {
        _calm = 0;
        _steps++;
        _offset = await cam.setExposureOffset(next);
        RecLog.instance.add('exposure_adjust', {'luma': m.round(), 'offset': _offset, 'step': _steps, 'lo': lo, 'hi': hi});
        if (_steps >= maxSteps) await _lock('max_steps', m);
      } else {
        _calm++;
        if (_calm >= 2) await _lock(glare ? 'limit' : 'in_range', m);
      }
    } catch (e) {
      unsupported = true;
      RecLog.instance.add('exposure_unsupported', {'error': '$e'.split('\n').first});
    } finally {
      _busy = false;
    }
  }

  Future<void> _lock(String why, double m) async {
    if (!_on('lock', true)) return;
    await cam.setExposureMode(ExposureMode.locked);
    locked = true;
    RecLog.instance.add('exposure_locked', {'why': why, 'luma': m.round(), 'offset': _offset, 'steps': _steps});
  }

  /// 판 나무 밝기: 18×18 칸 가운데(줄 사이 나무)의 밝기 중앙값. 장면 좌표로 네 귀를 겹선형으로 옮겨 찍는다
  static double? measure(CameraImage f, BoardCheck b) {
    if (f.planes.isEmpty) return null;
    final p = f.planes.first;
    final px = p.bytesPerPixel ?? 1;
    final ch = px >= 4 ? 1 : 0; // BGRA(아이폰)면 초록을 밝기로
    final sx = f.width / b.width, sy = f.height / b.height;
    final c = b.corners; // 시계 방향 네 귀: 0 왼위, 1 오른위, 2 오른아래, 3 왼아래
    final vals = <int>[];
    for (var j = 0; j < 18; j++) {
      for (var i = 0; i < 18; i++) {
        final u = (i + 0.5) / 18, v = (j + 0.5) / 18;
        final x = (1 - u) * (1 - v) * c[0][0] + u * (1 - v) * c[1][0] + u * v * c[2][0] + (1 - u) * v * c[3][0];
        final y = (1 - u) * (1 - v) * c[0][1] + u * (1 - v) * c[1][1] + u * v * c[2][1] + (1 - u) * v * c[3][1];
        final xi = (x * sx).round(), yi = (y * sy).round();
        if (xi < 0 || yi < 0 || xi >= f.width || yi >= f.height) continue;
        final k = yi * p.bytesPerRow + xi * px + ch;
        if (k < p.bytes.length) vals.add(p.bytes[k]);
      }
    }
    if (vals.length < 50) return null;
    vals.sort();
    return vals[vals.length ~/ 2].toDouble();
  }
}
