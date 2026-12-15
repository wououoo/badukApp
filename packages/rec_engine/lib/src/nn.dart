// 모델 실행 (recorder/nn.py 에 해당). 모델 파일은 앱에 박지 않고 경로(또는 메모리 바이트)로 받는다.
// 검증용으로, 파이썬이 같은 장면에서 낸 모델 출력을 차례대로 넣어 둘 수 있다(feedRef):
//  - inject=true : 그 출력을 그대로 쓴다(엔진 논리만 견주는 시험)
//  - inject=false: 자기 dnn 출력을 쓰고, 파이썬 출력과의 차이를 센다(모델 실행 차이 시험)
import 'dart:io';
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

import 'prof.dart';
import 'py.dart';

class NnStats {
  int calls = 0, cells = 0, argmaxDiff = 0, nearConf = 0, refMissing = 0, nameMismatch = 0;
  double maxProbDiff = 0, maxLogitDiff = 0;
  Map<String, Object> toJson() => {
        'calls': calls,
        'cells': cells,
        'argmax_diff': argmaxDiff,
        'near_conf': nearConf,
        'max_prob_diff': maxProbDiff,
        'max_logit_diff': maxLogitDiff,
        'ref_missing': refMissing,
        'name_mismatch': nameMismatch,
      };
}

class Nn {
  static final Map<String, cv.Net> _nets = {};
  static final Map<String, String> paths = {};
  static final Map<String, Uint8List> bytes = {};
  static bool inject = false;
  static final List<(String, Float32List)> _ref = [];
  static final NnStats stats = NnStats();
  static Float32List Function(Float32List probs)? softmax; // 확률 차이 세기용(reader3 가 꽂는다)

  /// 모델 등록: 경로 또는 (복호화된) 바이트
  static void register(String name, {String? path, Uint8List? data}) {
    if (path != null) paths[name] = path;
    if (data != null) bytes[name] = data;
    _nets.remove(name);
  }

  /// 이 이름의 모델이 등록돼 있는가(보조 모델처럼 없을 수 있는 것)
  static bool has(String name) => bytes.containsKey(name) || paths.containsKey(name);

  static cv.Net _net(String name) => _nets.putIfAbsent(name, () {
        final b = bytes[name];
        if (b != null) return cv.Net.fromOnnxBytes(b);
        final p = paths[name] ?? (throw StateError('모델 없음: $name'));
        if (!File(p).existsSync()) throw StateError('모델 파일 없음: $p');
        return cv.Net.fromOnnx(p);
      });

  static void feedRef(String name, Float32List out) => _ref.add((name, out));
  static bool trace = false;      // 검증용: 호출한 곳을 stderr 에 적는다
  static int get pendingRef => _ref.length;
  static void clearRef() => _ref.clear();

  /// float32 NCHW → 날 출력(float32)
  static Float32List run(String name, Float32List x, List<int> shape) => Prof.time('nn_$name', () => _run(name, x, shape));

  static Float32List _run(String name, Float32List x, List<int> shape) {
    stats.calls++;
    if (trace) {
      final fr = StackTrace.current.toString().split('\n').skip(1).take(7).map((l) => l.replaceAll(RegExp(r'^#\d+\s+'), '').split(' (').first);
      stderr.writeln('NN $name <- ${fr.join(' / ')}');
    }
    (String, Float32List)? ref;
    if (_ref.isNotEmpty) {
      ref = _ref.removeAt(0);
      if (ref.$1 != name) stats.nameMismatch++;
    } else {
      stats.refMissing++;
    }
    if (inject && ref != null) return ref.$2;
    final net = _net(name);
    final n = shape.reduce((a, b) => a * b);
    final m = cv.Mat.zeros(1, n, cv.MatType.CV_32FC1);
    final d = m.data;
    d.buffer.asFloat32List(d.offsetInBytes, n).setAll(0, x);
    net.setInput(m.reshapeTo(1, shape));
    final o = net.forward();
    final od = o.data;
    final out = Float32List.fromList(od.buffer.asFloat32List(od.offsetInBytes, o.total));
    if (ref != null && ref.$2.length == out.length) _compare(name, out, ref.$2);
    return out;
  }

  static void _compare(String name, Float32List mine, Float32List ref) {
    for (var i = 0; i < mine.length; i++) {
      final d = (mine[i] - ref[i]).abs();
      if (d > stats.maxLogitDiff) stats.maxLogitDiff = d;
    }
    if (name.startsWith('stone') && softmax != null) {
      final a = softmax!(mine), b = softmax!(ref);
      final c07 = f32(0.7);
      for (var i = 0; i < a.length ~/ 4; i++) {
        stats.cells++;
        var ka = 0, kb = 0;
        for (var j = 1; j < 4; j++) {
          if (a[i * 4 + j] > a[i * 4 + ka]) ka = j;
          if (b[i * 4 + j] > b[i * 4 + kb]) kb = j;
        }
        if (ka != kb) stats.argmaxDiff++;
        for (var j = 0; j < 4; j++) {
          final d = (a[i * 4 + j] - b[i * 4 + j]).abs();
          if (d > stats.maxProbDiff) stats.maxProbDiff = d;
        }
        if ((b[i * 4 + kb] - c07).abs() <= 0.01) stats.nearConf++;
      }
    }
  }
}
