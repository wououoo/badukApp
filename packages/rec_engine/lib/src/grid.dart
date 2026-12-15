// 줄(격자)로 판의 위치를 맞춘다 (recorder/grid.py 를 그대로 옮김)
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

import 'nn.dart';
import 'prof.dart';
import 'np.dart';
import 'py.dart';
import 'vision.dart';
import 'viscfg.dart';

final cv.Mat _K7 = cv.getStructuringElement(cv.MORPH_ELLIPSE, (7, 7));
final List<int> POS = List.generate(19, (i) => M + S * i, growable: false);
final List<int> ALONG = [for (var v = M + 4; v < M + 18 * S - 3; v += 8) v];

/// (가로줄 반응, 세로줄 반응) — 각 float32, 너비 w
(Float32List, Float32List) lineMaps(cv.Mat gray) {
  final bh = cv.morphologyEx(gray, cv.MORPH_BLACKHAT, _K7, borderValue: morphBorder());
  final f = bh.convertTo(cv.MatType.CV_32FC1);
  return (read32(cv.blur(f, (9, 1))), read32(cv.blur(f, (1, 9))));
}

class _Samp {
  final List<double> xs, ys, d;
  _Samp(this.xs, this.ys, this.d);
}

_Samp _samples(Float32List resp, int w, bool horizontal, int reach, Uint8List? skip) {
  final R = 2 * reach + 1;
  final xs = <double>[], ys = <double>[], dd = <double>[];
  final P = List<double>.filled(R, 0.0);
  final c07 = f32(0.7);
  for (var l = 0; l < 19; l++) {
    for (var a = 0; a < ALONG.length; a++) {
      for (var r = 0; r < R; r++) {
        final pp = POS[l] + r - reach, qq = ALONG[a];
        P[r] = horizontal ? resp[pp * w + qq] : resp[qq * w + pp];
      }
      var k = 0;
      for (var r = 1; r < R; r++) {
        if (P[r] > P[k]) k = r;
      }
      final v = P[k];
      final x = horizontal ? ALONG[a] : POS[l];
      final y = horizontal ? POS[l] : ALONG[a];
      var ok = v >= 6.0 && k > 0 && k < R - 1;
      if (skip != null) ok = ok && skip[y * SIZE + x] == 0;
      var farMax = 0.0;
      for (var r = 0; r < R; r++) {
        final fv = ((r - k).abs() > 5) ? P[r] : 0.0;
        if (fv > farMax) farMax = fv;
      }
      ok = ok && farMax <= f32(c07 * v);
      if (!ok) continue;
      final kc = k.clamp(1, R - 2);
      final av = P[kc - 1], cv_ = P[kc + 1];
      final den = f32(f32(av - f32(2 * v)) + cv_);
      final frac = den != 0 ? f32(f32(0.5 * f32(av - cv_)) / den) : 0.0;
      xs.add(x.toDouble());
      ys.add(y.toDouble());
      dd.add((k - reach) + frac);
    }
  }
  return _Samp(xs, ys, dd);
}

/// 기록에 돌이 있는 자리 둘레(줄이 안 보이는 곳)
Uint8List stoneMask(List<int> board) {
  final m = cv.Mat.zeros(SIZE, SIZE, cv.MatType.CV_8UC1);
  for (var i = 0; i < 361; i++) {
    if (board[i] != 0) {
      cv.circle(m, cv.Point(M + (i % 19) * S, M + (i ~/ 19) * S), 17, cv.Scalar(1, 0, 0, 0), thickness: -1);
    }
  }
  return readU8(m);
}

class Fit {
  final List<double>? W;
  final double conf, moved;
  Fit(this.W, this.conf, this.moved);
}

Fit fit(cv.Mat gray, [List<int>? board, int reach = 11]) => Prof.time('fit', () => _fit(gray, board, reach));

Fit _fit(cv.Mat gray, List<int>? board, int reach) {
  final (rh, rv) = lineMaps(gray);
  final skip = board != null ? stoneMask(board) : null;
  final hs = _samples(rh, SIZE, true, reach, skip);
  final vs = _samples(rv, SIZE, false, reach, skip);
  var total = 2 * 19 * ALONG.length;
  final nh0 = hs.xs.length, nv0 = vs.xs.length;
  if (nh0 < 60 || nv0 < 60) return Fit(null, 0.0, 0.0);
  const c = SIZE / 2.0, s = SIZE / 2.0;
  final A = <List<double>>[];
  final b = <double>[];
  for (var j = 0; j < nh0; j++) {
    final u = (hs.xs[j] - c) / s, v = (hs.ys[j] - c) / s;
    A.add([0, 0, 0, u, v, 1, -u * v, -v * v]);
    b.add(hs.d[j] / s);
  }
  for (var j = 0; j < nv0; j++) {
    final u = (vs.xs[j] - c) / s, v = (vs.ys[j] - c) / s;
    A.add([u, v, 1, 0, 0, 0, -u * u, -u * v]);
    b.add(vs.d[j] / s);
  }
  var keep = List<bool>.filled(b.length, true);
  var p = List<double>.filled(8, 0.0);
  for (var it = 0; it < 5; it++) {
    final nk = keep.where((x) => x).length;
    if (nk < 80) return Fit(null, 0.0, 0.0);
    p = lstsq([for (var j = 0; j < A.length; j++) if (keep[j]) A[j]], [for (var j = 0; j < b.length; j++) if (keep[j]) b[j]]);
    final r = <double>[];
    for (var j = 0; j < A.length; j++) {
      var sum = 0.0;
      for (var q = 0; q < 8; q++) {
        sum += A[j][q] * p[q];
      }
      r.add((sum - b[j]).abs() * s);
    }
    final med = median64([for (var j = 0; j < r.length; j++) if (keep[j]) r[j]]);
    final cut = math.max(1.5, 2.5 * med);
    keep = [for (final x in r) x <= cut];
  }
  final D = [1 + p[0], p[1], p[2], p[3], 1 + p[4], p[5], p[6], p[7], 1.0];
  final N = [1 / s, 0.0, -c / s, 0.0, 1 / s, -c / s, 0.0, 0.0, 1.0];
  final W = mm3(mm3(inv3(N), D), N);
  final g = [
    [M.toDouble(), M.toDouble()],
    [(M + 18 * S).toDouble(), M.toDouble()],
    [(M + 18 * S).toDouble(), (M + 18 * S).toDouble()],
    [M.toDouble(), (M + 18 * S).toDouble()]
  ];
  var moved = 0.0;
  for (final pt in g) {
    final (u, v, w) = apply3(W, pt[0], pt[1]);
    moved = math.max(moved, (u / w - pt[0]).abs());
    moved = math.max(moved, (v / w - pt[1]).abs());
  }
  var nh = 0, nv = 0;
  for (var j = 0; j < nh0; j++) {
    if (keep[j]) nh++;
  }
  for (var j = nh0; j < keep.length; j++) {
    if (keep[j]) nv++;
  }
  if (skip != null) {
    var free = 0;
    for (final pp in POS) {
      for (final a in ALONG) {
        if (skip[pp * SIZE + a] == 0) free++;
        if (skip[a * SIZE + pp] == 0) free++;
      }
    }
    total = math.max(200, free);
  }
  final conf = math.min(nh, nv) * 2.0 / total;
  return Fit(W, conf, moved);
}

const int PAD = 48;
const int WS = SIZE + 2 * PAD;
final List<double> _T = [1, 0, PAD.toDouble(), 0, 1, PAD.toDouble(), 0, 0, 1];

/// 판 바깥 한 칸 반까지 넓게 편 회색 그림
cv.Mat wideGray(cv.Mat frame, List<double> H) {
  final g = frame.channels == 3 ? cv.cvtColor(frame, cv.COLOR_BGR2GRAY) : frame;
  return cv.warpPerspective(g, mat64(mm3(_T, H), 3, 3), (WS, WS), flags: cv.INTER_AREA);
}

/// 제자리에 맞았는가: (안쪽 줄 세기, 가장 약한 끝줄 / 안쪽, 가장 센 바깥 자리 / 안쪽)
(double, double, double) check(cv.Mat wide, [List<int>? board]) {
  final (rh, rv) = lineMaps(wide);
  final skip = board != null ? stoneMask(board) : Uint8List(SIZE * SIZE);
  const lo = PAD + M, hi = PAD + M + 18 * S;
  List<double> band(int p, bool horizontal) {
    final out = <double>[];
    for (var q = lo; q <= hi; q++) {
      var mx = double.negativeInfinity;
      for (var e = p - 2; e < p + 3; e++) {
        final v = horizontal ? rh[e * WS + q] : rv[q * WS + e];
        if (v > mx) mx = v;
      }
      out.add(mx);
    }
    return out;
  }

  final ins = <double>[], edge = <double>[], out = <double>[];
  for (var k = -1; k < 20; k++) {
    final p = PAD + M + k * S;
    final a = band(p, true), b = band(p, false);
    if (0 <= k && k <= 18) {
      final mh = [for (var q = 0; q <= 18 * S; q++) skip[(M + k * S) * SIZE + M + q] == 0];
      final mv = [for (var q = 0; q <= 18 * S; q++) skip[(M + q) * SIZE + M + k * S] == 0];
      final tgt = (k == 0 || k == 18) ? edge : ins;
      if (mh.where((x) => x).length > 60) tgt.add(mean32([for (var q = 0; q < a.length; q++) if (mh[q]) a[q]]));
      if (mv.where((x) => x).length > 60) tgt.add(mean32([for (var q = 0; q < b.length; q++) if (mv[q]) b[q]]));
    } else {
      out.add(mean32(a));
      out.add(mean32(b));
    }
  }
  if (ins.length < 10 || edge.isEmpty) return (0.0, 0.0, 9.0);
  final inside = median64(ins);
  final mi = math.max(inside, 1e-6);
  return (inside, edge.reduce(math.min) / mi, out.reduce(math.max) / mi);
}

int hoshiVotes(cv.Mat wide) {
  final g = readU8(wide);
  double m5(int x, int y) {
    var s = 0;
    for (var yy = y - 2; yy < y + 3; yy++) {
      for (var xx = x - 2; xx < x + 3; xx++) {
        s += g[yy * WS + xx];
      }
    }
    return f32(s / 25);
  }

  var votes = 0;
  for (final i in [3, 9, 15]) {
    for (final j in [3, 9, 15]) {
      final x = PAD + M + i * S, y = PAD + M + j * S;
      final c = m5(x, y);
      final nb = [for (final (dx, dy) in [(S, 0), (-S, 0), (0, S), (0, -S)]) m5(x + dx, y + dy)];
      final mn = nb.reduce(math.min), mx = nb.reduce(math.max);
      if (mn < 90 || mx - mn > 40) continue;
      if (c < mn - 6.0 && c > 40) votes++;
    }
  }
  return votes;
}

bool good(cv.Mat wide, [List<int>? board]) {
  final (inside, e, o) = check(wide, board);
  return inside >= 5.0 && e >= 0.45 && (o <= 0.55 || hoshiVotes(wide) >= 3);
}

List<List<double>>? _intersect(List<(List<double>, List<double>)> lines, double detMin) {
  final out = <List<double>>[];
  for (var i = 0; i < 4; i++) {
    final (p1, d1) = lines[(i - 1) % 4];
    final (p2, d2) = lines[i];
    // A = [d1, -d2].T
    final a00 = d1[0], a01 = -d2[0], a10 = d1[1], a11 = -d2[1];
    if (det2(a00, a01, a10, a11).abs() < detMin) return null;
    try {
      final (t0, _) = solve2(a00, a01, a10, a11, p2[0] - p1[0], p2[1] - p1[1]);
      out.add([p1[0] + d1[0] * t0, p1[1] + d1[1] * t0]);
    } on LinAlgError {
      return null;
    }
  }
  return out;
}

double _norm2(double x, double y) => math.sqrt(x * x + y * y);

List<List<double>>? _quad(List<List<int>> hull) {
  final n = hull.length;
  if (n < 4) return null;
  final pts = [for (final p in hull) [p[0].toDouble(), p[1].toDouble()]];
  final vp = cv.VecPoint.fromList([for (final p in hull) cv.Point(p[0], p[1])]);
  final peri = cv.arcLength(vp, true);
  List<List<double>>? q;
  for (final eps in linspace(0.01, 0.08, 15)) {
    final ap = cv.approxPolyDP(vp, eps * peri, true);
    if (ap.length == 4) {
      q = [for (final p in ap) [p.x.toDouble(), p.y.toDouble()]];
      break;
    }
  }
  if (q == null) return null;
  final dense = <List<double>>[];
  for (var i = 0; i < n; i++) {
    final a = pts[i], b = pts[(i + 1) % n];
    final k = math.max(2, (_norm2(b[0] - a[0], b[1] - a[1]) / 4).truncate());
    for (final t in linspace(0, 1, k, endpoint: false)) {
      dense.add([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]);
    }
  }
  final lines = <(List<double>, List<double>)>[];
  for (var i = 0; i < 4; i++) {
    final a = q[i], b = q[(i + 1) % 4];
    final L = _norm2(b[0] - a[0], b[1] - a[1]);
    final dn = math.max(L, 1e-9);
    final d = [(b[0] - a[0]) / dn, (b[1] - a[1]) / dn];
    final nrm = [-d[1], d[0]];
    final sel = <cv.Point2f>[];
    for (final p in dense) {
      final dx = p[0] - a[0], dy = p[1] - a[1];
      final t = dx * d[0] + dy * d[1];
      final dist = (dx * nrm[0] + dy * nrm[1]).abs();
      if (dist < 6 && t > 0.1 * L && t < 0.9 * L) sel.add(cv.Point2f(f32(p[0]), f32(p[1])));
    }
    if (sel.length < 5) {
      lines.add((a, d));
      continue;
    }
    final ln = read32(cv.fitLine2f(cv.VecPoint2f.fromList(sel), cv.DIST_HUBER, 0, 0.01, 0.01));
    lines.add(([ln[2], ln[3]], [ln[0], ln[1]]));
  }
  return _intersect(lines, 1e-9);
}

double _atan2(double y, double x) => math.atan2(y, x);

/// 파이썬 float % (양수로 나눌 때): fmod 뒤 음수면 더한다 — Dart double % 와 같다
double _pmod(double a, double b) => a % b;

List<List<double>>? _quadLong(List<List<int>> hull) {
  final pts = [for (final p in hull) [p[0].toDouble(), p[1].toDouble()]];
  final n = pts.length;
  if (n < 4) return null;
  final segs = <List<num>>[]; // [시작 번호, 끝 번호, 길이]
  final r4 = 4 * math.pi / 180;
  for (var i = 0; i < n; i++) {
    final a = pts[i], b = pts[(i + 1) % n];
    final L = _norm2(b[0] - a[0], b[1] - a[1]);
    if (L < 1e-6) continue;
    final ang = _atan2(b[1] - a[1], b[0] - a[0]);
    if (segs.isNotEmpty) {
      final s = segs.last;
      final a0 = pts[s[0] as int], b0 = pts[(s[1] as int) % n];
      final ang0 = _atan2(b0[1] - a0[1], b0[0] - a0[0]);
      final d = _pmod(ang - ang0 + math.pi, 2 * math.pi) - math.pi;
      if (d.abs() < r4) {
        s[1] = i + 1;
        s[2] = (s[2] as double) + L;
        continue;
      }
    }
    segs.add([i, i + 1, L]);
  }
  if (segs.length > 1) {
    final s = segs.first, e = segs.last;
    final a0 = pts[s[0] as int], b0 = pts[(s[1] as int) % n];
    final a1 = pts[(e[0] as int) % n], b1 = pts[(e[1] as int) % n];
    final d = (_pmod(_atan2(b0[1] - a0[1], b0[0] - a0[0]) - _atan2(b1[1] - a1[1], b1[0] - a1[0]) + math.pi, 2 * math.pi) - math.pi).abs();
    if (d < r4) {
      segs[0] = [(e[0] as int) - n, s[1], (s[2] as double) + (e[2] as double)];
      segs.removeLast();
    }
  }
  if (segs.length < 4) return null;
  final byLen = stableSorted(segs, (x, y) => (-(x[2] as double)).compareTo(-(y[2] as double)));
  final top = stableSorted(byLen.sublist(0, 4), (x, y) => (x[0] as int).compareTo(y[0] as int));
  final lines = <(List<double>, List<double>)>[];
  for (final s in top) {
    final a = pts[(s[0] as int) % n], b = pts[(s[1] as int) % n];
    final L = _norm2(b[0] - a[0], b[1] - a[1]);
    lines.add((a, [(b[0] - a[0]) / L, (b[1] - a[1]) / L]));
  }
  return _intersect(lines, 0.2);
}

List<List<int>> _hullPts(cv.Mat hull) {
  final d = hull.isContinuous ? hull.data : hull.clone().data;
  final v = d.buffer.asInt32List(d.offsetInBytes, hull.rows * 2);
  return [for (var i = 0; i < hull.rows; i++) [v[2 * i], v[2 * i + 1]]];
}

double _area2f(List<List<double>> q) => cv.contourArea2f(cv.VecPoint2f.fromList([for (final p in q) cv.Point2f(f32(p[0]), f32(p[1]))]));

/// 영상에서 판의 네 귀 후보들(영상 좌표)
List<List<List<double>>> find(cv.Mat frame) {
  final gray = cv.cvtColor(frame, cv.COLOR_BGR2GRAY);
  final h = gray.rows, w = gray.cols;
  var sc = 720.0 / math.max(h, w);
  final g = sc < 1 ? cv.resize(gray, (0, 0), fx: sc, fy: sc, interpolation: cv.INTER_AREA) : gray;
  if (sc >= 1) sc = 1.0;
  final gsize = g.rows * g.cols;
  final bh = cv.morphologyEx(g, cv.MORPH_BLACKHAT, cv.getStructuringElement(cv.MORPH_ELLIPSE, (5, 5)), borderValue: morphBorder());
  final bhd = readU8(bh);
  final out = <List<List<double>>>[];
  final ones3 = cv.Mat.ones(3, 3, cv.MatType.CV_8UC1);
  for (final thr in [10, 16, 24]) {
    final mm = Uint8List(bhd.length);
    for (var i = 0; i < bhd.length; i++) {
      mm[i] = bhd[i] > thr ? 1 : 0;
    }
    final m = cv.dilate(matU8(g.rows, g.cols, 1, mm), ones3, borderValue: morphBorder());
    final lab = cv.Mat.empty(), st = cv.Mat.empty(), cen = cv.Mat.empty();
    final n = cv.connectedComponentsWithStats(m, lab, st, cen, 8, cv.MatType.CV_32S, -1);
    if (n < 2) continue;
    final std = st.data.buffer.asInt32List(st.data.offsetInBytes, n * 5);
    final area = [for (var k = 1; k < n; k++) std[k * 5 + cv.CC_STAT_AREA]];
    final idx = stableSorted(List.generate(n - 1, (i) => i), (a, b) => (-area[a]).compareTo(-area[b]));
    final order = [for (final i in idx.take(3)) i + 1].where((k) => std[k * 5 + cv.CC_STAT_AREA] >= 0.004 * gsize).toList();
    final groups = [for (final k in order) [k], for (var j = 2; j <= order.length; j++) order.sublist(0, j)];
    final labd = lab.data.buffer.asInt32List(lab.data.offsetInBytes, g.rows * g.cols);
    for (final grp in groups) {
      // np.nonzero(np.isin(lab, grp)) 와 같은 행 우선 순서: findNonZero 도 줄마다 왼쪽부터 훑는다
      final gm = Uint8List(labd.length);
      final inG = List<bool>.filled(n, false);
      for (final k in grp) {
        inG[k] = true;
      }
      var cnt = 0;
      for (var i = 0; i < labd.length; i++) {
        if (inG[labd[i]]) {
          gm[i] = 1;
          cnt++;
        }
      }
      if (cnt < 50) continue;
      final nz = cv.findNonZero(matU8(g.rows, g.cols, 1, gm));
      final hullM = cv.convexHull(cv.VecPoint.fromMat(nz));
      final hull = _hullPts(hullM);
      final hv = cv.VecPoint.fromList([for (final p in hull) cv.Point(p[0], p[1])]);
      if (cv.contourArea(hv) < 0.04 * gsize) continue;
      for (final fn in [_quad, _quadLong]) {
        final q = fn(hull);
        if (q != null && _area2f(q) > 0.03 * gsize) out.add([for (final p in q) [p[0] / sc, p[1] / sc]]);
      }
    }
  }
  return out;
}

bool inFrame(List<double> H, int h, int w, [int margin = 4]) {
  final Hi = inv3(H);
  final pts = <List<double>>[];
  for (final pt in [
    [M, M],
    [M + 18 * S, M],
    [M + 18 * S, M + 18 * S],
    [M, M + 18 * S]
  ]) {
    final (u, v, ww) = apply3(Hi, pt[0].toDouble(), pt[1].toDouble());
    pts.add([u / ww, v / ww]);
  }
  final ok = [for (final p in pts) p[0] > margin && p[0] < w - margin && p[1] > margin && p[1] < h - margin];
  if (!ok.contains(false)) return true;
  // 12-15(vis_loc_crop): 귀 하나만 화면 밖으로 조금(판 변 길이의 이 배 이내) 나간 판은 받는다(grid.py in_frame 과 같음)
  final fr = visNum('vis_loc_crop');
  if (fr <= 0 || ok.where((x) => !x).length != 1) return false;
  var side = 0.0;
  for (var k = 0; k < 4; k++) {
    final a = pts[k], b = pts[(k + 1) % 4];
    final dx = a[0] - b[0], dy = a[1] - b[1];
    side += math.sqrt(dx * dx + dy * dy);
  }
  side /= 4;
  final p = pts[ok.indexOf(false)];
  final out = [margin - p[0], p[0] - (w - margin), margin - p[1], p[1] - (h - margin), 0.0].reduce(math.max);
  return out <= fr * side;
}

/// 판 색 덩어리 밖을 판 색으로 덮은 그림(12-15, grid.py board_masked). 밝고(V>120) 노란 색조(H 12~40)인 곳에서 채도가
/// Otsu 문턱보다 높은 가장 큰 덩어리를 판으로 본다. 못 찾으면 null.
cv.Mat? boardMasked(cv.Mat frame) {
  final fh = frame.rows, fw = frame.cols;
  final sc = math.min(1.0, 720.0 / math.max(fh, fw));
  final sm = sc < 1 ? cv.resize(frame, (0, 0), fx: sc, fy: sc, interpolation: cv.INTER_AREA) : frame;
  final hsv = readU8(cv.cvtColor(sm, cv.COLOR_BGR2HSV));
  final n = sm.rows * sm.cols;
  final sch = Uint8List(n);
  for (var q = 0; q < n; q++) {
    sch[q] = hsv[3 * q + 1];
  }
  final sat = readU8(cv.gaussianBlur(matU8(sm.rows, sm.cols, 1, sch), (5, 5), 0));
  final br = List<bool>.generate(n, (q) => hsv[3 * q + 2] > 120 && hsv[3 * q] >= 12 && hsv[3 * q] <= 40);
  final sel = <int>[for (var q = 0; q < n; q++) if (br[q]) sat[q]];
  if (sel.length < 0.04 * n) return null;
  final (th, _) = cv.threshold(matU8(sel.length, 1, 1, Uint8List.fromList(sel)), 0, 255, cv.THRESH_BINARY + cv.THRESH_OTSU);
  final m0 = Uint8List(n);
  for (var q = 0; q < n; q++) {
    m0[q] = (sat[q] > th && br[q]) ? 1 : 0;
  }
  var m = cv.morphologyEx(matU8(sm.rows, sm.cols, 1, m0), cv.MORPH_CLOSE, cv.Mat.ones(15, 15, cv.MatType.CV_8UC1), borderValue: morphBorder());
  m = cv.morphologyEx(m, cv.MORPH_OPEN, cv.Mat.ones(9, 9, cv.MatType.CV_8UC1), borderValue: morphBorder());
  final labels = cv.Mat.empty(), stats = cv.Mat.empty(), cents = cv.Mat.empty();
  final nl = cv.connectedComponentsWithStats(m, labels, stats, cents, 8, cv.MatType.CV_32S, -1);
  if (nl < 2) return null;
  final st = Int32List.fromList((stats.isContinuous ? stats : stats.clone()).data.buffer.asInt32List(stats.data.offsetInBytes, nl * 5));
  var k = 1;
  for (var i = 2; i < nl; i++) {
    if (st[i * 5 + 4] > st[k * 5 + 4]) k = i;
  }
  if (st[k * 5 + 4] < 0.04 * n) return null;
  final lbd = labels.isContinuous ? labels : labels.clone();
  final lb = lbd.data.buffer.asInt32List(lbd.data.offsetInBytes, n);
  final one = Uint8List(n);
  for (var q = 0; q < n; q++) {
    one[q] = lb[q] == k ? 1 : 0;
  }
  var dm = cv.dilate(matU8(sm.rows, sm.cols, 1, one), cv.Mat.ones(7, 7, cv.MatType.CV_8UC1), borderValue: morphBorder());
  dm = cv.resize(dm, (fw, fh), interpolation: cv.INTER_NEAREST);
  final mk = readU8(dm);
  if (!mk.contains(0)) return null;
  final px = readU8(frame);
  // np.median(frame[m > 0], axis=0).astype(uint8): 칸(채널)마다 중앙값(짝수면 가운데 둘의 평균), 소수점 버림
  final hist = List.generate(3, (_) => Int64List(256));
  var cnt = 0;
  for (var q = 0; q < fh * fw; q++) {
    if (mk[q] != 0) {
      cnt++;
      for (var ch = 0; ch < 3; ch++) {
        hist[ch][px[3 * q + ch]]++;
      }
    }
  }
  int nth(Int64List h, int i) {
    var acc = 0;
    for (var v = 0; v < 256; v++) {
      acc += h[v];
      if (acc > i) return v;
    }
    return 255;
  }

  final med = [
    for (var ch = 0; ch < 3; ch++)
      cnt.isOdd ? nth(hist[ch], cnt ~/ 2) : ((nth(hist[ch], cnt ~/ 2 - 1) + nth(hist[ch], cnt ~/ 2)) / 2).floor()
  ];
  final g = Uint8List.fromList(px);
  for (var q = 0; q < fh * fw; q++) {
    if (mk[q] == 0) {
      for (var ch = 0; ch < 3; ch++) {
        g[3 * q + ch] = med[ch];
      }
    }
  }
  return matU8(fh, fw, 3, g);
}

/// 귀 찾기 모델(CornerNet)
List<List<List<double>>> modelQuad(cv.Mat frame) {
  final h = frame.rows, w = frame.cols;
  final small = readU8(cv.resize(frame, (256, 256), interpolation: cv.INTER_AREA));
  final x = Float32List(3 * 256 * 256);
  for (var p = 0; p < 256 * 256; p++) {
    for (var ch = 0; ch < 3; ch++) {
      x[ch * 65536 + p] = f32(small[p * 3 + ch] / 255.0);
    }
  }
  final o = Nn.run('corner_v1_h8', x, [1, 3, 256, 256]);
  final q = [for (var i = 0; i < 4; i++) [o[2 * i] * w, o[2 * i + 1] * h]];
  return [q];
}

List<List<double>> orderCw(List<List<double>> q) {
  final cx = (q[0][0] + q[1][0] + q[2][0] + q[3][0]) / 4, cy = (q[0][1] + q[1][1] + q[2][1] + q[3][1]) / 4;
  final ang = [for (final p in q) math.atan2(p[1] - cy, p[0] - cx)];
  final idx = stableSorted([0, 1, 2, 3], (a, b) => ang[a].compareTo(ang[b]));
  final s = [for (final i in idx) q[i]];
  var k = 0;
  for (var i = 1; i < 4; i++) {
    if (s[i][0] + s[i][1] < s[k][0] + s[k][1]) k = i;
  }
  return [for (var i = 0; i < 4; i++) s[(i + k) % 4]];
}

/// 영상에서 판을 처음부터 찾는다. (H, 믿을 만한 정도) 또는 (null, 0)
(List<double>?, double) locate(cv.Mat frame) => Prof.time('locate', () {
      if (visOn('vis_loc_color')) {
        // 12-15 기보1 e12759: 판 색 덩어리 밖을 판 색으로 덮은 그림에서도 찾아 보고, 믿을 만한 정도가 더 높은 쪽(grid.py locate)
        final g = boardMasked(frame);
        final (h0, c0) = _locate(frame);
        if (g != null) {
          final (h1, c1) = _locate(g);
          if (h1 != null && (h0 == null || c1 > c0)) return (h1, c1);
        }
        return (h0, c0);
      }
      return _locate(frame);
    });

(List<double>?, double) _locate(cv.Mat frame) {
  (List<double>, double, double)? best;
  final seen = <List<List<double>>>[];
  final lines = find(frame);
  final all = [...lines, ...modelQuad(frame)];
  for (var nq = 0; nq < all.length; nq++) {
    final fromModel = nq >= lines.length;
    final q = orderCw(all[nq]);
    var dup = false;
    for (final s in seen) {
      var mx = 0.0;
      for (var i = 0; i < 4; i++) {
        mx = math.max(mx, math.max((q[i][0] - s[i][0]).abs(), (q[i][1] - s[i][1]).abs()));
      }
      if (mx < 6) {
        dup = true;
        break;
      }
    }
    if (dup) continue;
    seen.add(q);
    var H = homography(q);
    var conf = 0.0, total = 0.0;
    Fit? ft;
    for (var it = 0; it < 5; it++) {
      ft = fit(cv.cvtColor(warp(frame, H), cv.COLOR_BGR2GRAY));
      conf = ft.conf;
      if (ft.W == null) break;
      H = mm3(inv3(ft.W!), H);
      total += ft.moved;
      if (ft.moved < 0.5) break;
    }
    if (ft == null || ft.W == null || conf < 0.45) continue;
    if (!inFrame(H, frame.rows, frame.cols)) continue;
    final wide = wideGray(frame, H);
    var (inside, e, o) = check(wide);
    if (inside < 5.0 || e < 0.2) continue;
    if (o > 0.5) {
      if (hoshiVotes(wide) < 3 && !(fromModel && total <= 0.5 * S && e >= 0.45)) continue;
      o = 0.5;
    }
    if (best == null || conf - o > best.$2) best = (H, conf - o, conf);
  }
  if (best == null) return (null, 0.0);
  return (best.$1, best.$3);
}

final List<double> _ROT = [0, -1, SIZE.toDouble(), 1, 0, 0, 0, 0, 1];

List<List<double>> rotations(List<double> H) {
  final out = [H];
  for (var i = 0; i < 3; i++) {
    out.add(mm3(_ROT, out.last));
  }
  return out;
}
