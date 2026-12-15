// 사진 한 장 읽기(12-14, 사진으로 계가): 판 찾기(grid.locate) → 펴기(warp) → 돌 판별 모델(stone_v4f) 한 번.
// 기존 엔진 출력에는 손대지 않는 덧붙임. Reader3._net 과 같은 잘라 넣기를 여기서 따로 한다(기준선·움직임 없이 한 장만).
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

import 'grid.dart' as grid;
import 'nn.dart';
import 'np.dart';
import 'py.dart';
import 'vision.dart';

const int _P = 20, _CROP = 34;

/// 끝난 판 사진 한 장을 읽는다.
/// 돌려주는 값: found, conf(판 찾기), corners(영상 좌표 네 귀), board(361, 0 빈칸 1 흑 2 백 — 가린 칸도 가장 그럴듯한 값),
/// unsure(확률이 [minConf] 보다 낮거나 손·가림(3)으로 본 칸 번호), prob(칸마다 가장 큰 확률, 소수 3자리)
Map<String, dynamic> readPhoto(cv.Mat frame, {String stoneModel = 'stone_v4f', double minConf = 0.7, int maxSide = 1920}) {
  var f = frame;
  final big = math.max(f.rows, f.cols);
  if (big > maxSide) {
    final k = maxSide / big;
    f = cv.resize(f, ((f.cols * k).round(), (f.rows * k).round()), interpolation: cv.INTER_AREA);
  }
  final (H, conf) = grid.locate(f);
  if (H == null) return {'found': false, 'width': f.cols, 'height': f.rows};
  final Hi = inv3(H);
  final corners = <List<double>>[];
  for (final pt in [
    [M, M],
    [M + 18 * S, M],
    [M + 18 * S, M + 18 * S],
    [M, M + 18 * S]
  ]) {
    final (u, v, ww) = apply3(Hi, pt[0].toDouble(), pt[1].toDouble());
    corners.add([double.parse((u / ww).toStringAsFixed(1)), double.parse((v / ww).toStringAsFixed(1))]);
  }
  final warped = warp(f, H);
  const o = _P - _CROP ~/ 2;
  final pad = readU8(cv.copyMakeBorder(warped, _P, _P, _P, _P, cv.BORDER_REPLICATE));
  const pw = SIZE + 2 * _P;
  final x = Float32List(361 * 3 * _CROP * _CROP);
  var q = 0;
  for (var i = 0; i < 361; i++) {
    final x0 = XS[i] + o, y0 = YS[i] + o;
    for (var ch = 0; ch < 3; ch++) {
      for (var yy = 0; yy < _CROP; yy++) {
        final row = (y0 + yy) * pw;
        for (var xx = 0; xx < _CROP; xx++) {
          x[q++] = f32(pad[(row + x0 + xx) * 3 + ch] / 255.0);
        }
      }
    }
  }
  final pr = softmax4(Nn.run(stoneModel, x, [361, 3, _CROP, _CROP]));
  final board = List<int>.filled(361, 0);
  final unsure = <int>[];
  final prob = <double>[];
  for (var i = 0; i < 361; i++) {
    var kk = 0;
    for (var j = 1; j < 4; j++) {
      if (pr[i * 4 + j] > pr[i * 4 + kk]) kk = j;
    }
    final p = pr[i * 4 + kk];
    prob.add(double.parse(p.toStringAsFixed(3)));
    if (kk == 3 || p < minConf) unsure.add(i);
    if (kk == 3) {
      // 가린 칸: 빈칸·흑·백 중 큰 것
      var b = 0;
      for (var j = 1; j < 3; j++) {
        if (pr[i * 4 + j] > pr[i * 4 + b]) b = j;
      }
      kk = b;
    }
    board[i] = kk;
  }
  return {'found': true, 'conf': double.parse(conf.toStringAsFixed(3)), 'corners': corners, 'width': f.cols, 'height': f.rows,
    'board': board, 'unsure': unsure, 'prob': prob};
}
