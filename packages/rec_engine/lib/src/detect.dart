// 촬영 전 판 찾기(폰 안): record-server /api/rec/detect 와 같은 계산. 판 찾기 자체는 grid.locate(파이썬 recorder.grid.locate 이식).
// 기존 엔진 출력에는 손대지 않는 덧붙임(12-14). 기준값은 서버 설정으로 받아 넘긴다.
import 'dart:math' as math;

import 'package:dartcv4/dartcv.dart' as cv;

import 'grid.dart' as grid;
import 'np.dart';
import 'vision.dart';

/// 판 네 귀(영상 좌표, 시계 방향)·각도·한 칸 크기·상태. 못 찾으면 found=false.
/// reason: ok | none(판이 안 보임) | dark(어두움) | steep(너무 비스듬함) | far(너무 멂)
Map<String, dynamic> detectBoard(cv.Mat frame,
    {double minAngle = 45, double minCell = 28, double warnAngle = 40, double warnCell = 22, double darkMean = 45}) {
  final h = frame.rows, w = frame.cols;
  final (H, conf) = grid.locate(frame);
  if (H == null) {
    // 판을 못 찾았을 때만 밝기를 본다(어두우면 그 이유로 안내)
    final g = frame.channels == 3 ? cv.cvtColor(frame, cv.COLOR_BGR2GRAY) : frame;
    final mean = cv.mean(g).val1;
    return {'found': false, 'state': 'none', 'reason': mean < darkMean ? 'dark' : 'none', 'width': w, 'height': h,
      'mean': double.parse(mean.toStringAsFixed(1))};
  }
  final Hi = inv3(H);
  final p = <List<double>>[];
  for (final pt in [
    [M, M],
    [M + 18 * S, M],
    [M + 18 * S, M + 18 * S],
    [M, M + 18 * S]
  ]) {
    final (u, v, ww) = apply3(Hi, pt[0].toDouble(), pt[1].toDouble());
    p.add([u / ww, v / ww]);
  }
  double d(List<double> a, List<double> b) => math.sqrt((a[0] - b[0]) * (a[0] - b[0]) + (a[1] - b[1]) * (a[1] - b[1]));
  final sides = [for (var i = 0; i < 4; i++) d(p[i], p[(i + 1) % 4])];
  final cell = sides.reduce((a, b) => a + b) / 4 / 18.0 * (1920.0 / math.max(w, h));
  final a = (sides[0] + sides[2]) / 2, b = (sides[1] + sides[3]) / 2;
  final ratio = math.min(a, b) / math.max(a, b);
  final angle = math.asin(math.min(1.0, ratio)) * 180 / math.pi;
  final xs = [for (final q in p) q[0]];
  final widthFrac = (xs.reduce(math.max) - xs.reduce(math.min)) / w;
  String state, reason;
  if (angle < warnAngle) {
    (state, reason) = ('warn', 'steep');
  } else if (cell < warnCell) {
    (state, reason) = ('warn', 'far');
  } else if (angle < minAngle || cell < minCell) {
    (state, reason) = ('warn', angle < minAngle ? 'steep' : 'far');
  } else {
    (state, reason) = ('ok', 'ok');
  }
  double r(double v, int n) => double.parse(v.toStringAsFixed(n));
  return {
    'found': true, 'state': state, 'reason': reason,
    'corners': [for (final q in p) [r(q[0], 1), r(q[1], 1)]],
    'width': w, 'height': h, 'angle': r(angle, 1), 'cell': r(cell, 1), 'widthFrac': r(widthFrac, 3), 'conf': r(conf, 3),
  };
}
