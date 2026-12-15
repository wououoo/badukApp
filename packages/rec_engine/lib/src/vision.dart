// 판 펴기 + OpenCV Mat 주고받기 부품 (recorder/vision.py 의 쓰이는 부분)
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

const int S = 32; // 편 그림에서 한 칸의 크기(px)
const int M = 32; // 바깥 여백
const int SIZE = 18 * S + 2 * M;

final List<int> XS = List.generate(361, (i) => M + S * (i % 19), growable: false);
final List<int> YS = List.generate(361, (i) => M + S * (i ~/ 19), growable: false);

/// 3×3 float64 Mat
cv.Mat mat64(List<double> v, int rows, int cols) => cv.Mat.fromList(rows, cols, cv.MatType.CV_64FC1, v);

List<double> read64(cv.Mat m) {
  final c = m.isContinuous ? m : m.clone();
  final d = c.data;
  return d.buffer.asFloat64List(d.offsetInBytes, c.total * c.channels).toList();
}

Float32List read32(cv.Mat m) {
  final c = m.isContinuous ? m : m.clone();
  final d = c.data;
  return Float32List.fromList(d.buffer.asFloat32List(d.offsetInBytes, c.total * c.channels));
}

cv.Mat matF32(int rows, int cols, Float32List v) {
  final m = cv.Mat.zeros(rows, cols, cv.MatType.CV_32FC1);
  final d = m.data;
  d.buffer.asFloat32List(d.offsetInBytes, rows * cols).setAll(0, v);
  return m;
}

cv.Mat matU8(int rows, int cols, int ch, Uint8List v) {
  final m = cv.Mat.zeros(rows, cols, ch == 1 ? cv.MatType.CV_8UC1 : cv.MatType.CV_8UC3);
  m.data.setAll(0, v);
  return m;
}

Uint8List readU8(cv.Mat m) {
  final c = m.isContinuous ? m : m.clone();
  return Uint8List.fromList(c.data);
}

/// corners: 영상에서 찍은 네 귀 교차점 (왼쪽 위, 오른쪽 위, 오른쪽 아래, 왼쪽 아래) → H (행 우선 9개)
List<double> homography(List<List<double>> corners) {
  final f = Float32List(1);
  double r32(double x) {
    f[0] = x;
    return f[0];
  }

  final src = cv.VecPoint2f.fromList([for (final c in corners) cv.Point2f(r32(c[0]), r32(c[1]))]);
  final dst = cv.VecPoint2f.fromList([
    cv.Point2f(M.toDouble(), M.toDouble()),
    cv.Point2f((M + 18 * S).toDouble(), M.toDouble()),
    cv.Point2f((M + 18 * S).toDouble(), (M + 18 * S).toDouble()),
    cv.Point2f(M.toDouble(), (M + 18 * S).toDouble()),
  ]);
  final h = cv.getPerspectiveTransform2f(src, dst);
  return read64(h);
}

cv.Mat warp(cv.Mat frame, List<double> H) =>
    cv.warpPerspective(frame, mat64(H, 3, 3), (SIZE, SIZE), flags: cv.INTER_AREA);

/// cv2 의 형태 연산 기본 테두리값(morphologyDefaultBorderValue = 모두 DBL_MAX).
/// dartcv 는 따로 주지 않으면 0 을 넘겨, 판 가장자리에서 파이썬과 결과가 달라진다.
cv.Scalar morphBorder() => cv.Scalar(double.maxFinite, double.maxFinite, double.maxFinite, double.maxFinite);
