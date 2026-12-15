// numpy 와 같은 값을 내는 수치 부품 (numpy 2.3 / x86 에서 실험으로 확인한 규칙)
// - float32 1차원 합: numpy pairwise 합(8묶음, 128 단위 둘로 나눔). 처음부터 이 방식.
// - (n,4) 행 합: 앞에서부터 차례로.
// - float32 exp: numpy SIMD 근사식(Cody-Waite + 유리식). 정확 반올림 exp 와 40% 가 1ulp 다르다. 30만 개 비트 일치 확인.
// - 파이썬 실수 상수와 float32 배열의 비교: 상수를 float32 로 바꿔 비교한다(NEP 50).
// - 선형대수(lstsq·inv·solve)는 LAPACK 과 마지막 자리(1e-16)까지 같지는 않다. 일치 검사에서 차이 크기를 잰다.
import 'dart:math' as math;
import 'dart:typed_data';

import 'py.dart';

/// numpy float32 pairwise 합 (값은 이미 float32 이어야 함)
double pwSum32(List<double> a, [int off = 0, int? len]) {
  final n = len ?? a.length - off;
  if (n < 8) {
    var r = -0.0;
    for (var i = 0; i < n; i++) {
      r = f32(r + a[off + i]);
    }
    return r;
  }
  if (n <= 128) {
    final r = List<double>.generate(8, (j) => a[off + j]);
    var i = 8;
    final lim = n - (n % 8);
    for (; i < lim; i += 8) {
      for (var j = 0; j < 8; j++) {
        r[j] = f32(r[j] + a[off + i + j]);
      }
    }
    var res = f32(f32(f32(r[0] + r[1]) + f32(r[2] + r[3])) + f32(f32(r[4] + r[5]) + f32(r[6] + r[7])));
    for (; i < n; i++) {
      res = f32(res + a[off + i]);
    }
    return res;
  }
  var n2 = n ~/ 2;
  n2 -= n2 % 8;
  return f32(pwSum32(a, off, n2) + pwSum32(a, off + n2, n - n2));
}

/// numpy float32 1차원 mean
double mean32(List<double> a) => f32(pwSum32(a) / a.length);

/// numpy float64 pairwise 합 (반올림 없이 같은 순서)
double pwSum64(List<double> a, [int off = 0, int? len]) {
  final n = len ?? a.length - off;
  if (n < 8) {
    var r = -0.0;
    for (var i = 0; i < n; i++) {
      r = r + a[off + i];
    }
    return r;
  }
  if (n <= 128) {
    final r = List<double>.generate(8, (j) => a[off + j]);
    var i = 8;
    final lim = n - (n % 8);
    for (; i < lim; i += 8) {
      for (var j = 0; j < 8; j++) {
        r[j] = r[j] + a[off + i + j];
      }
    }
    var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]));
    for (; i < n; i++) {
      res = res + a[off + i];
    }
    return res;
  }
  var n2 = n ~/ 2;
  n2 -= n2 % 8;
  return pwSum64(a, off, n2) + pwSum64(a, off + n2, n - n2);
}

/// np.median (float32 배열)
double median32(List<double> a) {
  final s = List<double>.of(a)..sort();
  final n = s.length;
  if (n.isOdd) return s[n ~/ 2];
  return f32(f32(s[n ~/ 2 - 1] + s[n ~/ 2]) / 2);
}

/// np.median (float64)
double median64(List<double> a) {
  final s = List<double>.of(a)..sort();
  final n = s.length;
  if (n.isOdd) return s[n ~/ 2];
  return (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// 반올림(짝수 쪽) — np.rint / _mm_round_ps(NEAREST)
double rint(double x) {
  final f = x.floorToDouble();
  final d = x - f;
  if (d > 0.5) return f + 1;
  if (d < 0.5) return f;
  return (f % 2 == 0) ? f : f + 1;
}

double _fma32(double a, double b, double c) => f32(a * b + c);

final double _c1 = f32(-6.93145752e-1), _c2 = f32(-1.42860677e-6), _l2e = f32(1.442695040888963407359924681001892137);
final List<double> _p = [
  9.999999999980870924916e-01,
  7.257664613233124478488e-01,
  2.473615434895520810817e-01,
  5.114512081637298353406e-02,
  6.757896990527504603057e-03,
  5.082762527590693718096e-04
].map(f32).toList();
final double _q1 = f32(-2.742335390411667452936e-01), _q2 = f32(2.159509375685829852307e-02);

/// numpy float32 exp (SIMD 근사식 그대로)
double exp32(double x0) {
  if (x0 < -103.97208404541015625) return 0.0;
  var x = f32(x0);
  final q = rint(f32(x * _l2e));
  x = _fma32(q, _c1, x);
  x = _fma32(q, _c2, x);
  var n = _fma32(_p[5], x, _p[4]);
  n = _fma32(n, x, _p[3]);
  n = _fma32(n, x, _p[2]);
  n = _fma32(n, x, _p[1]);
  n = _fma32(n, x, _p[0]);
  var d = _fma32(_q2, x, _q1);
  d = _fma32(d, x, 1.0);
  final p = f32(n / d);
  return f32(p * math.pow(2.0, q.toInt()));
}

/// nn.softmax: (n,4) float32 logits → 확률 (numpy 와 같은 순서)
Float32List softmax4(Float32List a) {
  final n = a.length ~/ 4;
  final out = Float32List(a.length);
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    var mx = a[o];
    for (var j = 1; j < 4; j++) {
      if (a[o + j] > mx) mx = a[o + j];
    }
    final e = [for (var j = 0; j < 4; j++) exp32(f32(a[o + j] - mx))];
    final s = f32(f32(f32(e[0] + e[1]) + e[2]) + e[3]);
    for (var j = 0; j < 4; j++) {
      out[o + j] = f32(e[j] / s);
    }
  }
  return out;
}

// ---- float64 선형대수 ----

/// 최소제곱 (Householder QR). A 는 행 우선 m×n.
List<double> lstsq(List<List<double>> A, List<double> b) {
  final m = A.length, n = A[0].length;
  final a = [for (final r in A) List<double>.of(r)];
  final y = List<double>.of(b);
  for (var k = 0; k < n; k++) {
    var nrm = 0.0;
    for (var i = k; i < m; i++) {
      nrm += a[i][k] * a[i][k];
    }
    nrm = math.sqrt(nrm);
    if (nrm == 0) continue;
    final alpha = a[k][k] > 0 ? -nrm : nrm;
    final v = List<double>.filled(m, 0.0);
    v[k] = a[k][k] - alpha;
    for (var i = k + 1; i < m; i++) {
      v[i] = a[i][k];
    }
    var vv = 0.0;
    for (var i = k; i < m; i++) {
      vv += v[i] * v[i];
    }
    if (vv == 0) continue;
    for (var j = k; j < n; j++) {
      var s = 0.0;
      for (var i = k; i < m; i++) {
        s += v[i] * a[i][j];
      }
      final f = 2 * s / vv;
      for (var i = k; i < m; i++) {
        a[i][j] -= f * v[i];
      }
    }
    var s = 0.0;
    for (var i = k; i < m; i++) {
      s += v[i] * y[i];
    }
    final f = 2 * s / vv;
    for (var i = k; i < m; i++) {
      y[i] -= f * v[i];
    }
  }
  final x = List<double>.filled(n, 0.0);
  for (var i = n - 1; i >= 0; i--) {
    var s = y[i];
    for (var j = i + 1; j < n; j++) {
      s -= a[i][j] * x[j];
    }
    x[i] = a[i][i] == 0 ? 0.0 : s / a[i][i];
  }
  return x;
}

/// 3×3 역행렬(부분 피벗 가우스). 특이하면 예외(np.linalg.LinAlgError 에 해당)
class LinAlgError implements Exception {}

List<double> inv3(List<double> m) {
  final a = [
    [m[0], m[1], m[2], 1.0, 0.0, 0.0],
    [m[3], m[4], m[5], 0.0, 1.0, 0.0],
    [m[6], m[7], m[8], 0.0, 0.0, 1.0],
  ];
  for (var c = 0; c < 3; c++) {
    var p = c;
    for (var r = c + 1; r < 3; r++) {
      if (a[r][c].abs() > a[p][c].abs()) p = r;
    }
    if (a[p][c] == 0) throw LinAlgError();
    if (p != c) {
      final t = a[p];
      a[p] = a[c];
      a[c] = t;
    }
    for (var r = c + 1; r < 3; r++) {
      final l = a[r][c] / a[c][c];
      for (var j = c; j < 6; j++) {
        a[r][j] -= l * a[c][j];
      }
    }
  }
  for (var c = 2; c >= 0; c--) {
    final d = a[c][c];
    for (var j = 0; j < 6; j++) {
      a[c][j] /= d;
    }
    for (var r = 0; r < c; r++) {
      final l = a[r][c];
      for (var j = 0; j < 6; j++) {
        a[r][j] -= l * a[c][j];
      }
    }
  }
  return [for (var r = 0; r < 3; r++) for (var j = 3; j < 6; j++) a[r][j]];
}

List<double> mm3(List<double> a, List<double> b) => [
      for (var i = 0; i < 3; i++)
        for (var j = 0; j < 3; j++) a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j]
    ];

/// H 로 점 옮기기 (동차)
(double, double, double) apply3(List<double> h, double x, double y) {
  final u = h[0] * x + h[1] * y + h[2];
  final v = h[3] * x + h[4] * y + h[5];
  final w = h[6] * x + h[7] * y + h[8];
  return (u, v, w);
}

/// 2×2 풀기 (부분 피벗). 특이하면 LinAlgError
(double, double) solve2(double a00, double a01, double a10, double a11, double b0, double b1) {
  if (a10.abs() > a00.abs()) {
    var t = a00;
    a00 = a10;
    a10 = t;
    t = a01;
    a01 = a11;
    a11 = t;
    t = b0;
    b0 = b1;
    b1 = t;
  }
  if (a00 == 0) throw LinAlgError();
  final l = a10 * (1.0 / a00);
  final u11 = a11 - l * a01;
  if (u11 == 0) throw LinAlgError();
  final y1 = b1 - l * b0;
  final x1 = y1 / u11;
  final x0 = (b0 - a01 * x1) / a00;
  return (x0, x1);
}

double det2(double a00, double a01, double a10, double a11) {
  if (a10.abs() > a00.abs()) {
    final l = a00 * (1.0 / a10);
    return -(a10 * (a01 - l * a11));
  }
  if (a00 == 0) return 0.0;
  final l = a10 * (1.0 / a00);
  return a00 * (a11 - l * a01);
}

/// np.linspace(start, stop, num, endpoint)
List<double> linspace(double start, double stop, int num, {bool endpoint = true}) {
  final div = endpoint ? num - 1 : num;
  final step = (stop - start) / div;
  final y = [for (var i = 0; i < num; i++) i * step + start];
  if (endpoint && num > 1) y[num - 1] = stop;
  return y;
}
