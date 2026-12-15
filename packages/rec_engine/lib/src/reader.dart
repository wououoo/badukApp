// 판독기 (recorder/reader2.py 의 Reader2 + recorder/reader3.py 의 Reader3 를 그대로 옮김)
// float32 연산은 연산마다 f32() 로 반올림해 numpy 와 같은 값을 낸다. 파이썬 상수와의 비교는 상수를 float32 로(NEP 50).
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dartcv4/dartcv.dart' as cv;

import 'nn.dart';
import 'np.dart';
import 'py.dart';
import 'rules.dart';
import 'vision.dart';
import 'viscfg.dart';

final cv.Mat _BH = cv.getStructuringElement(cv.MORPH_ELLIPSE, (7, 7));
const List<double> PITCH = [22.0, 23.7];
const double STONE_H = 4.5;

final double _c055 = f32(0.55), _c013 = f32(0.13), _c035 = f32(0.35), _c04 = f32(0.4), _c05 = f32(0.5), _c065 = f32(0.65);
final double _c06 = f32(0.6), _c08 = f32(0.8), _c115 = f32(1.15), _c005 = f32(0.05), _c025 = f32(0.25), _c01 = f32(0.1);
final double _c03 = f32(0.3), _c07 = f32(0.7);

double? focalFromBoard(List<double> H, int hh, int ww) {
  final Hi = inv3(H);
  final A = [S / PITCH[0], 0.0, M.toDouble(), 0.0, S / PITCH[1], M.toDouble(), 0.0, 0.0, 1.0];
  final T = [1.0, 0.0, -ww / 2.0, 0.0, 1.0, -hh / 2.0, 0.0, 0.0, 1.0];
  final G = mm3(mm3(T, Hi), A);
  final g1 = [G[0], G[3], G[6]], g2 = [G[1], G[4], G[7]];
  final fs = <double>[];
  var d = g1[2] * g2[2];
  if (d.abs() > 1e-12) {
    final v = -(g1[0] * g2[0] + g1[1] * g2[1]) / d;
    if (v > 0) fs.add(math.sqrt(v));
  }
  d = g1[2] * g1[2] - g2[2] * g2[2];
  if (d.abs() > 1e-12) {
    final v = -(g1[0] * g1[0] + g1[1] * g1[1] - g2[0] * g2[0] - g2[1] * g2[1]) / d;
    if (v > 0) fs.add(math.sqrt(v));
  }
  final mx = math.max(hh, ww);
  final ok = fs.where((f) => 0.3 * mx < f && f < 4.0 * mx).toList();
  return ok.isEmpty ? null : median64(ok);
}

/// 칸마다 돌이 교차점에서 얼마나 밀려 보이는가 (361×2 float32, 편 그림 px)
Float32List stoneOffsets(List<double> H, int hh, int ww, [double h = STONE_H]) {
  final zero = Float32List(722);
  final f = focalFromBoard(H, hh, ww);
  if (f == null) return zero;
  final K = mat64([f, 0, ww / 2.0, 0, f, hh / 2.0, 0, 0, 1], 3, 3);
  final Hi = inv3(H);
  final ci = <double>[];
  for (final p in [
    [M, M],
    [M + 18 * S, M],
    [M + 18 * S, M + 18 * S],
    [M, M + 18 * S]
  ]) {
    final (u, v, w) = apply3(Hi, p[0].toDouble(), p[1].toDouble());
    ci.addAll([u / w, v / w]);
  }
  final obj = mat64([0, 0, 0, 18 * PITCH[0], 0, 0, 18 * PITCH[0], 18 * PITCH[1], 0, 0, 18 * PITCH[1], 0], 4, 3);
  final (ok, rvec, tvec) = cv.solvePnP(obj, mat64(ci, 4, 2), K, cv.Mat.empty(), flags: cv.SOLVEPNP_IPPE);
  if (!ok) return zero;
  final R = read64(cv.Rodrigues(rvec));
  final tv = read64(tvec);
  // cam = -R.T @ t
  final camZ = -(R[2] * tv[0] + R[5] * tv[1] + R[8] * tv[2]);
  final z = camZ > 0 ? h : -h;
  final top = <double>[];
  for (var i = 0; i < 361; i++) {
    top.addAll([(i % 19) * PITCH[0], (i ~/ 19) * PITCH[1], z]);
  }
  final (pim, _) = cv.projectPoints(mat64(top, 361, 3), rvec, tvec, K, cv.Mat.empty());
  final pi = read64(pim);
  final out = Float32List(722);
  for (var i = 0; i < 361; i++) {
    final x = pi[2 * i], y = pi[2 * i + 1];
    // pw = [x, y, 1] @ H.T
    final u = x * H[0] + y * H[1] + H[2];
    final v = x * H[3] + y * H[4] + H[5];
    final w = x * H[6] + y * H[7] + H[8];
    var ox = u / w - XS[i], oy = v / w - YS[i];
    final n = math.sqrt(ox * ox + oy * oy);
    final sc = math.min(1.0, 14.0 / math.max(n, 1e-6));
    ox = ox * sc;
    oy = oy * sc;
    out[2 * i] = f32(ox);
    out[2 * i + 1] = f32(oy);
  }
  return out;
}

class Feat {
  final Float32List L; // 편 그림 전체 밝기(움직임 재기)
  final Float32List Lg, Cg, Kg, Ls, Cs;
  Feat(this.L, this.Lg, this.Cg, this.Kg, this.Ls, this.Cs);
}

class Last {
  Float32List Mo, rl, rc, rs, cs, K, gain, gc, Lg, Cg, Kg;
  Float32List? prob;
  Last(this.Mo, this.rl, this.rc, this.rs, this.cs, this.K, this.gain, this.gc, this.Lg, this.Cg, this.Kg);
}

final List<double> _QX = [for (var i = 0; i < 361; i++) (XS[i] - SIZE / 2) / SIZE];
final List<double> _QY = [for (var i = 0; i < 361; i++) (YS[i] - SIZE / 2) / SIZE];
final List<List<double>> _A6 = [for (var i = 0; i < 361; i++) [_QX[i] * _QX[i], _QX[i] * _QY[i], _QY[i] * _QY[i], _QX[i], _QY[i], 1.0]];
final List<List<double>> _A3 = [for (var i = 0; i < 361; i++) [_QX[i], _QY[i], 1.0]];

List<double> _matvec(List<List<double>> A, List<double> p) => [
      for (final r in A)
        () {
          var s = 0.0;
          for (var j = 0; j < p.length; j++) {
            s += r[j] * p[j];
          }
          return s;
        }()
    ];

Float32List _sample(Float32List img, List<int> ys, List<int> xs) =>
    Float32List.fromList([for (var i = 0; i < 361; i++) img[ys[i] * SIZE + xs[i]]]);

class Reader2 {
  final int k;
  final double tMotion;
  Float32List off = Float32List(722);
  Float32List? bL, bC, bK;
  Float32List? prev;
  Last? last;
  Int32List _run = Int32List(361);

  Reader2({this.k = 13, this.tMotion = 10.0});

  void setView(List<double> H, int hh, int ww) {
    off = stoneOffsets(H, hh, ww);
    prev = null;
  }

  Feat feat(cv.Mat warped) {
    final lab = cv.cvtColor(warped, cv.COLOR_BGR2Lab);
    final d = readU8(lab);
    final n = SIZE * SIZE;
    final L = Float32List(n), C = Float32List(n);
    final Lu = Uint8List(n);
    for (var p = 0; p < n; p++) {
      final l = d[3 * p];
      Lu[p] = l;
      L[p] = l.toDouble();
      final a = d[3 * p + 1] - 128.0, b = d[3 * p + 2] - 128.0;
      C[p] = f32(math.sqrt(a * a + b * b));
    }
    final Lb = read32(cv.blur(matF32(SIZE, SIZE, L), (k, k)));
    final Cb = read32(cv.blur(matF32(SIZE, SIZE, C), (k, k)));
    final bh = cv.morphologyEx(matU8(SIZE, SIZE, 1, Lu), cv.MORPH_BLACKHAT, _BH, borderValue: morphBorder());
    final Kb = read32(cv.blur(bh.convertTo(cv.MatType.CV_32FC1), (21, 21)));
    final sx = [for (var i = 0; i < 361; i++) rint(XS[i] + off[2 * i]).toInt().clamp(0, SIZE - 1)];
    final sy = [for (var i = 0; i < 361; i++) rint(YS[i] + off[2 * i + 1]).toInt().clamp(0, SIZE - 1)];
    return Feat(L, _sample(Lb, YS, XS), _sample(Cb, YS, XS), _sample(Kb, YS, XS), _sample(Lb, sy, sx), _sample(Cb, sy, sx));
  }

  void setBase(List<cv.Mat> warpedFrames) {
    final fs = [for (final w in warpedFrames) feat(w)];
    Float32List meanOf(Float32List Function(Feat) g, double floor) {
      final out = Float32List(361);
      for (var i = 0; i < 361; i++) {
        var s = g(fs[0])[i];
        for (var q = 1; q < fs.length; q++) {
          s = f32(s + g(fs[q])[i]);
        }
        final m = f32(s / fs.length);
        out[i] = m > floor ? m : (m.isNaN ? m : floor);
      }
      return out;
    }

    bL = meanOf((f) => f.Lg, 1.0);
    bC = meanOf((f) => f.Cg, 1.0);
    bK = meanOf((f) => f.Kg, 0.5);
    prev = null;
    for (final b in [bL!, bC!]) {
      var keep = List<bool>.filled(361, true);
      var broke = false;
      List<double> pred = [];
      for (var it = 0; it < 3; it++) {
        final p = lstsq([for (var i = 0; i < 361; i++) if (keep[i]) _A6[i]], [for (var i = 0; i < 361; i++) if (keep[i]) b[i]]);
        pred = _matvec(_A6, p);
        keep = [for (var i = 0; i < 361; i++) (b[i] / math.max(pred[i], 1.0) - 1.0).abs() < 0.12];
        if (keep.where((x) => x).length < 60) {
          broke = true;
          break;
        }
      }
      if (!broke) {
        for (var i = 0; i < 361; i++) {
          if (!keep[i]) b[i] = f32(pred[i]);
        }
      }
    }
    final medK = median32(bK!);
    final thr = f32(_c04 * medK);
    final innerVals = <double>[];
    final inner = List<bool>.filled(361, false);
    for (var i = 0; i < 361; i++) {
      inner[i] = XS[i] > M && XS[i] < M + 18 * S && YS[i] > M && YS[i] < M + 18 * S;
      if (inner[i]) innerVals.add(bK![i]);
    }
    final bad = [for (var i = 0; i < 361; i++) bK![i] < thr];
    final medIn = median32(innerVals);
    for (var i = 0; i < 361; i++) {
      if (bad[i] && inner[i]) bK![i] = medIn;
    }
  }

  Float32List _gain(Float32List v, Float32List base, List<bool> cand) {
    final ratio = Float32List.fromList([for (var i = 0; i < 361; i++) f32(v[i] / base[i])]);
    final nc = cand.where((x) => x).length;
    if (nc < 12) return Float32List(361)..fillRange(0, 361, median32(ratio));
    var pred = List<double>.filled(361, median32([for (var i = 0; i < 361; i++) if (cand[i]) ratio[i]]));
    for (final tol in [0.25, 0.12, 0.08]) {
      final keep = [for (var i = 0; i < 361; i++) cand[i] && (ratio[i] / pred[i] - 1.0).abs() < tol];
      if (keep.where((x) => x).length < 12) break;
      final p = lstsq([for (var i = 0; i < 361; i++) if (keep[i]) _A3[i]], [for (var i = 0; i < 361; i++) if (keep[i]) ratio[i]]);
      pred = [for (final x in _matvec(_A3, p)) math.max(x, 0.05)];
    }
    return Float32List.fromList([for (final x in pred) f32(x.clamp(0.3, 3.0))]);
  }

  Float32List _motion(Float32List L) {
    if (prev == null) return Float32List(361);
    final a = matF32(SIZE, SIZE, L), b = matF32(SIZE, SIZE, prev!);
    return _sample(read32(cv.blur(cv.absDiff(a, b), (k, k))), YS, XS);
  }

  List<int> classify(cv.Mat warped, [List<int>? board]) {
    final f = feat(warped);
    final bL = this.bL!, bC = this.bC!, bK = this.bK!;
    final cand = [for (var i = 0; i < 361; i++) f.Kg[i] > f32(_c055 * bK[i]) && (board == null || board[i] == EMPTY)];
    final gain = _gain(f.Lg, bL, cand);
    final gc = _gain(f.Cg, bC, cand);
    final Mo = _motion(f.L);
    prev = f.L;
    final rl = Float32List(361), rc = Float32List(361), rs = Float32List(361), cs = Float32List(361), kr = Float32List(361);
    final obs = List<int>.filled(361, OCCLUDED);
    final tm = f32(tMotion);
    for (var i = 0; i < 361; i++) {
      final expL = f32(gain[i] * bL[i]), expC = f32(gc[i] * bC[i]);
      rl[i] = f32(f.Lg[i] / expL);
      rc[i] = f32(f.Cg[i] / expC);
      rs[i] = f32(f.Ls[i] / expL);
      cs[i] = f32(f.Cs[i] / expC);
      kr[i] = f32(f.Kg[i] / f32(bK[i] * gain[i]));
      final empty = f32(rl[i] - 1.0).abs() < _c013 && f32(rc[i] - 1.0).abs() < _c035 && kr[i] > _c04;
      final lo = math.min(rl[i], rs[i]), hi = math.max(rl[i], rs[i]);
      final black = !empty && (lo < _c05 || hi < _c065);
      final white = !empty && !black && kr[i] < _c05 && ((math.min(rc[i], cs[i]) < _c06 && hi > _c08) || hi > _c115);
      if (empty) obs[i] = EMPTY;
      if (black) obs[i] = BLACK;
      if (white) obs[i] = WHITE;
      if (Mo[i] > tm) obs[i] = OCCLUDED;
    }
    last = Last(Mo, rl, rc, rs, cs, kr, gain, gc, f.Lg, f.Cg, f.Kg);
    return obs;
  }

  void adapt(List<int> o, List<int> bd, [double rate = 0.05]) {
    final l = last;
    if (l == null) return;
    final r = f32(rate);
    final c4 = f32(4.0);
    for (var i = 0; i < 361; i++) {
      final ok = o[i] == EMPTY && bd[i] == EMPTY && l.Mo[i] < c4;
      if (ok) {
        bL![i] = f32(bL![i] + f32(r * f32(l.Lg[i] - bL![i])));
        bC![i] = f32(bC![i] + f32(r * f32(l.Cg[i] - bC![i])));
        bK![i] = f32(bK![i] + f32(r * f32(l.Kg[i] - bK![i])));
      }
    }
    for (var i = 0; i < 361; i++) {
      final stuck = o[i] == OCCLUDED && bd[i] == EMPTY && l.Mo[i] < c4 && l.K[i] > _c06;
      _run[i] = stuck ? _run[i] + 1 : 0;
    }
    for (var i = 0; i < 361; i++) {
      if (_run[i] >= 15) {
        final a = f32(l.Lg[i] / l.gain[i]);
        bL![i] = a > 1.0 ? a : 1.0;
        final g = l.gc[i] > _c005 ? l.gc[i] : _c005;
        final b = f32(l.Cg[i] / g);
        bC![i] = b > 1.0 ? b : 1.0;
        _run[i] = 0;
      }
    }
  }

  void rebase(cv.Mat warped, List<int> board) {
    final f = feat(warped);
    final emp = [for (var i = 0; i < 361; i++) board[i] == EMPTY];
    if (emp.where((x) => x).length < 30) return;
    final mC = median32([for (var i = 0; i < 361; i++) if (emp[i]) f.Cg[i]]);
    final mL = median32([for (var i = 0; i < 361; i++) if (emp[i]) f.Lg[i]]);
    final cand = [
      for (var i = 0; i < 361; i++) emp[i] && f32(f32(f.Cg[i] / mC) - 1).abs() < _c035 && f32(f32(f.Lg[i] / mL) - 1).abs() < _c025
    ];
    final out = <Float32List>[];
    for (final v in [f.Lg, f.Cg]) {
      var pred = List<double>.filled(361, median32([for (var i = 0; i < 361; i++) if (cand[i]) v[i]]));
      for (final tol in [0.2, 0.1]) {
        final keep = [for (var i = 0; i < 361; i++) cand[i] && (v[i] / pred[i] - 1).abs() < tol];
        if (keep.where((x) => x).length < 20) break;
        pred = _matvec(_A6, lstsq([for (var i = 0; i < 361; i++) if (keep[i]) _A6[i]], [for (var i = 0; i < 361; i++) if (keep[i]) v[i]]));
      }
      out.add(Float32List.fromList([for (final x in pred) f32(math.max(x, 1.0))]));
    }
    bL = out[0];
    bC = out[1];
    final mk = median32([for (var i = 0; i < 361; i++) if (cand[i]) f32(f.Kg[i] / bK![i])]);
    bK = Float32List.fromList([for (var i = 0; i < 361; i++) () {
      final x = f32(bK![i] * mk);
      return x > 0.5 ? x : 0.5;
    }()]);
    prev = null;
  }
}

const int P = 20, CROP = 34;

class Reader3 extends Reader2 {
  final String nnName;
  final double minConf;
  Uint8List? _softCol;
  Int32List? _softRun;
  int soft = 0;
  // 12-15 tf12 판독 앞단 보정(reader3.py _vis_*): 판 밝기·감마·'모름' 비율 문턱·기록 판
  double? _visB, _visGm, _visUnk;
  bool _visLatch = false;
  int _visN = 0;
  List<int>? _visBoard;
  int shiftN = 0, auxN = 0, auxMissing = 0, vetoN = 0, vetoMissing = 0, vetoCalls = 0;

  Reader3(this.nnName, {this.minConf = 0.7, super.k, super.tMotion}) {
    Nn.softmax = softmax4;
  }

  (List<int>, Float32List) _net(cv.Mat warped) {
    const o = P - CROP ~/ 2;
    var pad = readU8(cv.copyMakeBorder(warped, P, P, P, P, cv.BORDER_REPLICATE));
    final gm = _visGm;
    if (gm != null) {
      // viscfg.apply_gamma(cv2.LUT): 테두리 복제 전에 거나 뒤에 거나 같다
      final lut = visLut(gm);
      pad = Uint8List.fromList([for (final v in pad) lut[v]]);
    }
    const pw = SIZE + 2 * P;
    Float32List crops(List<int> cx, List<int> cy) {
      final x = Float32List(cx.length * 3 * CROP * CROP);
      var q = 0;
      for (var i = 0; i < cx.length; i++) {
        final x0 = cx[i] + o, y0 = cy[i] + o;
        for (var ch = 0; ch < 3; ch++) {
          for (var yy = 0; yy < CROP; yy++) {
            final row = (y0 + yy) * pw;
            for (var xx = 0; xx < CROP; xx++) {
              x[q++] = f32(pad[(row + x0 + xx) * 3 + ch] / 255.0);
            }
          }
        }
      }
      return x;
    }

    final pr = softmax4(Nn.run(nnName, crops(XS, YS), [361, 3, CROP, CROP]));
    final mc = f32(minConf);
    final obs = List<int>.filled(361, 0);
    for (var i = 0; i < 361; i++) {
      var kk = 0;
      for (var j = 1; j < 4; j++) {
        if (pr[i * 4 + j] > pr[i * 4 + kk]) kk = j;
      }
      obs[i] = pr[i * 4 + kk] < mc ? OCCLUDED : kk;
    }
    if (visNum('vis_loc_crop') > 0) {
      final cut = <int>[];
      // 12-15: 판 귀가 화면 밖으로 잘린 판 — 편 그림(감마 뒤)에서 칸 가운데 5×5 가 모두 0(화면 밖 검은 채움)인 칸은 늘 '모름'
      for (var i = 0; i < 361; i++) {
        var mx = 0;
        for (var yy = math.max(0, YS[i] - 2); yy < math.min(SIZE, YS[i] + 3) && mx == 0; yy++) {
          for (var xx = math.max(0, XS[i] - 2); xx < math.min(SIZE, XS[i] + 3); xx++) {
            final b = ((yy + P) * pw + xx + P) * 3;
            mx = math.max(mx, math.max(pad[b], math.max(pad[b + 1], pad[b + 2])));
          }
        }
        if (mx == 0) obs[i] = OCCLUDED;
        if (mx == 0) cut.add(i);
      }
      final lp = visNum('vis_loc_partial');
      if (lp > 0 && cut.isNotEmpty) _partial(obs, pr, crops, cut, pad, lp);
    }
    final veto = visStr('vis_veto_model');
    final vb = _visBoard;
    if (veto.isNotEmpty && vb != null) {
      if (Nn.inject || Nn.has(veto)) {
        _veto(obs, crops, vb, veto);
      } else {
        vetoMissing++;
      }
    }
    final aux = visStr('vis_aux_model');
    if (visOn('vis_aux_enabled') && aux.isNotEmpty && (Nn.inject || Nn.has(aux))) {
      // 12-15 기본 모델이 '모름'이라 한 칸만 보조 모델(밝은 장면 학습)로 다시 읽는다(reader3.py 와 같음).
      // 보조가 자신 있게 돌·빈칸이라 하면 받는다. 모델이 안 내려왔으면 건너뛴다(auxMissing)
      final ask = <int>[];
      for (var i = 0; i < 361 && ask.length < visInt('vis_aux_max_cells'); i++) {
        if (obs[i] == OCCLUDED) ask.add(i);
      }
      if (ask.isNotEmpty) {
        final q = softmax4(Nn.run(aux, crops([for (final i in ask) XS[i]], [for (final i in ask) YS[i]]), [ask.length, 3, CROP, CROP]));
        final ac = f32(visNum('vis_aux_conf'));
        for (var j = 0; j < ask.length; j++) {
          var kk = 0;
          for (var c = 1; c < 4; c++) {
            if (q[j * 4 + c] > q[j * 4 + kk]) kk = c;
          }
          var take = q[j * 4 + kk] >= ac && kk != OCCLUDED;
          final ms = visNum('vis_aux_min_stone'), ec = visNum('vis_aux_empty_conf');
          if (ms > 0) take = take && (kk == 0 || f32(pr[ask[j] * 4 + 1] + pr[ask[j] * 4 + 2]) >= f32(ms));
          if (ec > 0) take = take && (kk != 0 || q[j * 4 + kk] >= f32(ec));
          if (take) {
            final i = ask[j];
            obs[i] = kk;
            for (var c = 0; c < 4; c++) {
              pr[i * 4 + c] = q[j * 4 + c];
            }
            auxN++;
          }
        }
      }
    } else if (visOn('vis_aux_enabled') && aux.isNotEmpty) {
      auxMissing++;
    }
    if (visOn('vis_shift_enabled')) _shift(obs, pr, crops);
    return (obs, pr);
  }

  /// 12-15 vt80 거부권(reader3.py vis_veto_*): 기록과 다르게 읽힌 칸만 둘째 모델로 다시 읽어 같은 답을 자신 있게 안 내면 모름.
  /// vis_veto_trust > 0 이면 그 장의 기록 돌 표본(np.linspace 로 고름)을 둘째 모델이 그 비율 이상 맞게 읽을 때만
  void _veto(List<int> obs, Float32List Function(List<int>, List<int>) crops, List<int> vb, String veto) {
    final mc = f32(minConf);
    final ask = <int>[];
    for (var i = 0; i < 361 && ask.length < visInt('vis_veto_max_cells'); i++) {
      if (obs[i] != OCCLUDED && obs[i] != vb[i]) ask.add(i);
    }
    int am(Float32List q, int j) {
      var kk = 0;
      for (var c = 1; c < 4; c++) {
        if (q[j * 4 + c] > q[j * 4 + kk]) kk = c;
      }
      return kk;
    }

    if (ask.isEmpty) return;
    final trust = visNum('vis_veto_trust');
    if (trust > 0) {
      final all = <int>[for (var i = 0; i < 361; i++) if (vb[i] != 0 && obs[i] == vb[i]) i];
      final k = math.min(all.length, visInt('vis_veto_sample'));
      if (k >= 8) {
        // np.linspace(0, n-1, k).astype(int): i*step(float64), 끝은 정확히 n-1
        final step = (all.length - 1) / (k - 1);
        final st = [for (var j = 0; j < k; j++) all[j == k - 1 ? all.length - 1 : (j * step).floor()]];
        final qs = softmax4(Nn.run(veto, crops([for (final i in st) XS[i]], [for (final i in st) YS[i]]), [st.length, 3, CROP, CROP]));
        vetoCalls++;
        var ok = 0;
        for (var j = 0; j < st.length; j++) {
          final kk = am(qs, j);
          if (kk == vb[st[j]] && qs[j * 4 + kk] >= mc) ok++;
        }
        if (ok / st.length < trust) return;
      }
    }
    final q = softmax4(Nn.run(veto, crops([for (final i in ask) XS[i]], [for (final i in ask) YS[i]]), [ask.length, 3, CROP, CROP]));
    vetoCalls++;
    for (var j = 0; j < ask.length; j++) {
      final kk = am(q, j);
      if (kk != obs[ask[j]] || q[j * 4 + kk] < mc) {
        obs[ask[j]] = OCCLUDED;
        vetoN++;
      }
    }
  }

  /// 12-15 vis_loc_partial(reader3.py 과제2 a'): 가운데가 화면 밖인 칸이라도 자른 네모의 이 비율 이상이 보이면
  /// 화면 밖(검은 채움, 세 채널 모두 0)을 판 나무 색(편 그림 화면 안 화소의 채널별 중앙값)으로 메워 다시 읽는다.
  void _partial(List<int> obs, Float32List pr, Float32List Function(List<int>, List<int>) crops, List<int> cut, Uint8List pad, double lp) {
    const pw = SIZE + 2 * P, cc = CROP * CROP;
    final x = crops([for (final i in cut) XS[i]], [for (final i in cut) YS[i]]);
    final keep = <int>[], kj = <int>[];
    for (var j = 0; j < cut.length; j++) {
      var n = 0;
      for (var p = 0; p < cc; p++) {
        final b = j * 3 * cc + p;
        if (x[b] > 0 || x[b + cc] > 0 || x[b + 2 * cc] > 0) n++;
      }
      if (n / cc >= lp) {
        keep.add(cut[j]);
        kj.add(j);
      }
    }
    if (keep.isEmpty) return;
    // np.median(warped[화면 안], 0) / 255 → float32 (짝수면 가운데 둘 평균)
    final hist = List.generate(3, (_) => Int64List(256));
    var cnt = 0;
    for (var yy = 0; yy < SIZE; yy++) {
      for (var xx = 0; xx < SIZE; xx++) {
        final b = ((yy + P) * pw + xx + P) * 3;
        if (pad[b] > 0 || pad[b + 1] > 0 || pad[b + 2] > 0) {
          cnt++;
          for (var ch = 0; ch < 3; ch++) {
            hist[ch][pad[b + ch]]++;
          }
        }
      }
    }
    double nth(Int64List h, int i) {
      var acc = 0;
      for (var v = 0; v < 256; v++) {
        acc += h[v];
        if (acc > i) return v.toDouble();
      }
      return 255;
    }

    final wood = [
      for (var ch = 0; ch < 3; ch++)
        cnt == 0 ? 0.0 : f32((cnt.isOdd ? nth(hist[ch], cnt ~/ 2) : (nth(hist[ch], cnt ~/ 2 - 1) + nth(hist[ch], cnt ~/ 2)) / 2) / 255.0)
    ];
    final xx = Float32List(keep.length * 3 * cc);
    for (var r = 0; r < keep.length; r++) {
      final j = kj[r];
      for (var p = 0; p < cc; p++) {
        final b = j * 3 * cc + p, o = r * 3 * cc + p;
        final blk = x[b] == 0 && x[b + cc] == 0 && x[b + 2 * cc] == 0;
        for (var ch = 0; ch < 3; ch++) {
          xx[o + ch * cc] = blk ? wood[ch] : x[b + ch * cc];
        }
      }
    }
    final q = softmax4(Nn.run(nnName, xx, [keep.length, 3, CROP, CROP]));
    final pc = f32(visNum('vis_loc_partial_conf'));
    for (var r = 0; r < keep.length; r++) {
      var kk = 0;
      for (var c = 1; c < 4; c++) {
        if (q[r * 4 + c] > q[r * 4 + kk]) kk = c;
      }
      if (q[r * 4 + kk] >= pc && kk != OCCLUDED) {
        final i = keep[r];
        obs[i] = kk;
        for (var c = 0; c < 4; c++) {
          pr[i * 4 + c] = q[r * 4 + c];
        }
      }
    }
  }

  /// 12-14 새2: 교차점에서 비껴 놓인 돌(1/4칸)을 모델이 '모름'이라 했다. 자리를 조금씩 밀어 다시 본다(reader3.py 와 같음).
  /// 돌일 기미(흑+백)가 있고 빈칸 확률은 낮은 '모름' 칸만.
  void _shift(List<int> obs, Float32List pr, Float32List Function(List<int>, List<int>) crops) {
    const o = P - CROP ~/ 2;
    final minStone = f32(visNum('vis_shift_min_stone')), maxEmpty = f32(visNum('vis_shift_max_empty'));
    final stone = Float32List(361);
    final ask = <int>[];
    for (var i = 0; i < 361; i++) {
      stone[i] = f32(pr[i * 4 + 1] + pr[i * 4 + 2]);
      if (obs[i] == OCCLUDED && stone[i] >= minStone && pr[i * 4] <= maxEmpty) ask.add(i);
    }
    // np.argsort(-stone[ask]): 같은 값은 앞 칸 먼저
    final ord = List<int>.generate(ask.length, (j) => j)
      ..sort((a, b) {
        final c = stone[ask[b]].compareTo(stone[ask[a]]);
        return c != 0 ? c : a.compareTo(b);
      });
    final mx = visInt('vis_shift_max_cells');
    final sel = [for (final j in ord.take(mx < 0 ? 0 : mx)) ask[j]];
    if (sel.isEmpty) return;
    final d = rint(visNum('vis_shift_frac') * (XS[1] - XS[0])).toInt();
    final sh = <(int, int)>[(d, 0), (-d, 0), (0, d), (0, -d)];
    if (visOn('vis_shift_diag')) sh.addAll([(d, d), (d, -d), (-d, d), (-d, -d)]);
    const lim = SIZE - CROP + P - o;
    final xa = <int>[], ya = <int>[];
    for (final (dx, dy) in sh) {
      for (final i in sel) {
        xa.add((XS[i] + dx).clamp(-o, lim));
        ya.add((YS[i] + dy).clamp(-o, lim));
      }
    }
    final noOut = visOn('vis_shift_no_out');
    bool out(int k, int i) {
      if (!noOut) return false;
      final (dx, dy) = sh[k];
      final rr = i ~/ 19, cc = i % 19;
      return (cc == 0 && dx < 0) || (cc == 18 && dx > 0) || (rr == 0 && dy < 0) || (rr == 18 && dy > 0);
    }

    final q = softmax4(Nn.run(nnName, crops(xa, ya), [xa.length, 3, CROP, CROP]));
    final n = sel.length;
    final mc = f32(minConf);
    final minAgree = visInt('vis_shift_min_agree'), newAgree = visInt('vis_shift_new_agree');
    final vb = _visBoard;
    for (var j = 0; j < n; j++) {
      final i = sel[j];
      final ok = <int>[];
      final qc = List<int>.filled(sh.length, 0);
      final qm = List<double>.filled(sh.length, 0);
      for (var k = 0; k < sh.length; k++) {
        final b = (k * n + j) * 4;
        var kk = 0;
        for (var c = 1; c < 4; c++) {
          if (q[b + c] > q[b + kk]) kk = c;
        }
        qc[k] = kk;
        qm[k] = q[b + kk];
        if (!out(k, i) && (kk == 1 || kk == 2) && qm[k] >= mc) ok.add(k);
      }
      final cols = {for (final k in ok) qc[k]};
      var need = minAgree;
      if (newAgree > 0 && (vb == null || vb[i] == 0)) need = math.max(need, newAgree);
      if (ok.length >= need && cols.length == 1) {
        var best = ok.first;
        for (final k in ok) {
          if (qm[k] > qm[best]) best = k;
        }
        obs[i] = qc[best];
        final b = (best * n + j) * 4;
        for (var c = 0; c < 4; c++) {
          pr[i * 4 + c] = q[b + c];
        }
      }
    }
    shiftN++;
  }

  List<int> peek(cv.Mat warped) => _net(warped).$1;

  @override
  List<int> classify(cv.Mat warped, [List<int>? board]) {
    if (visOn('vis_norm_enabled') && board != null) {
      // 판 밝기를 빈 칸에서 주기적으로 다시 잰다(조명이 바뀔 수 있다). 범위 밖일 때만 감마를 건다(reader3.py 와 같음)
      _visN++;
      final every = visInt('vis_norm_every');
      if (_visN % math.max(1, every) == 1 || every <= 1) {
        final b = visMeasure(readU8(cv.cvtColor(warped, cv.COLOR_BGR2GRAY)), SIZE, board, S, XS, YS);
        if (b != null) {
          final a = visNum('vis_norm_ema');
          _visB = _visB == null ? b : (1 - a) * _visB! + a * b;
          final g = visGammaFor(_visB);
          if (g == null) _visLatch = false; // 범위 안으로 돌아오면 풀린다
          // 문턱(gate)이 있으면 밝기만으로는 안 건다: 기록 돌을 '모름'으로 읽는 비율이 높을 때만
          _visGm = (visNum('vis_norm_gate_unk') <= 0 || _visLatch) ? g : null;
        }
      }
    }
    _visBoard = board;
    super.classify(warped, board);
    final (obs, pr) = _net(warped);
    final l = last!;
    final tm = f32(tMotion), half = f32(0.5 * tMotion);
    for (var i = 0; i < 361; i++) {
      if (l.Mo[i] > tm) obs[i] = OCCLUDED;
    }
    _softCol ??= Uint8List(361);
    _softRun ??= Int32List(361);
    final take = <int>[];
    for (var i = 0; i < 361; i++) {
      final p0 = pr[i * 4], p1 = pr[i * 4 + 1], p2 = pr[i * 4 + 2];
      final stone = f32(p1 + p2);
      var col = p1 >= p2 ? 1 : 2;
      final calm = l.Mo[i] <= half;
      final mx = math.max(p1, p2), mn = math.min(p1, p2);
      var cand = obs[i] == OCCLUDED && stone >= _c03 && p0 <= f32(_c01 * stone) && mx >= f32(4 * mn) && calm;
      final empty = obs[i] == OCCLUDED && p0 >= _c03 && stone <= f32(_c01 * p0) && calm;
      if (empty) col = 0;
      cand = cand || empty;
      final same = cand && col == _softCol![i];
      _softRun![i] = same ? _softRun![i] + 1 : (cand ? 1 : 0);
      _softCol![i] = cand ? col : 9;
      if (cand && _softRun![i] >= 4) take.add(i * 10 + col);
    }
    for (final t in take) {
      obs[t ~/ 10] = t % 10;
    }
    soft += take.length;
    l.prob = pr;
    if (visOn('vis_norm_enabled') && visNum('vis_norm_gate_unk') > 0 && board != null && !_visLatch) {
      // 조용한 칸 가운데 기록된 돌을 '모름'으로 읽은 비율(EMA). 문턱을 넘으면 밝기 보정을 붙잡아 둔다
      var n = 0, u = 0;
      for (var i = 0; i < 361; i++) {
        if (board[i] != 0 && l.Mo[i] <= half) {
          n++;
          if (obs[i] == OCCLUDED) u++;
        }
      }
      if (n >= visInt('vis_norm_gate_min_stones')) {
        final r = u / n;
        final a = visNum('vis_norm_ema');
        _visUnk = _visUnk == null ? r : (1 - a) * _visUnk! + a * r;
        if (_visUnk! >= visNum('vis_norm_gate_unk')) {
          _visLatch = true;
          _visGm = visGammaFor(_visB);
        }
      }
    }
    return obs;
  }
}
