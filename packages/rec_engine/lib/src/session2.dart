// 한 대국의 기록 흐름 (recorder/session2.py 를 그대로 옮김, 기본으로 꺼진 시험 갈래는 뺐다)
import 'dart:math' as math;

import 'package:dartcv4/dartcv.dart' as cv;

import 'prof.dart';

import 'engine.dart';
import 'grid.dart' as grid;
import 'np.dart';
import 'py.dart';
import 'reader.dart';
import 'rules.dart';
import 'vision.dart';
import 'viscfg.dart';

final double _f02 = f32(0.2), _f03 = f32(0.3), _f15 = f32(1.5);

class Session2 {
  List<double>? H;
  Reader3 reader;
  Recorder rec = Recorder();
  int n = 0, miss = 0, realigns = 0, featRelocs = 0, shifts = 0;
  double drift = 0.0;
  bool blind = false, lost = false, partial = false;
  int _sinceCheck = 0, _settle = 0;
  // 마지막으로 판이 잘 보인 장: (줄인 회색, 비율, 그때의 H, 특징점)
  cv.Mat? _refG;
  double _refSc = 1.0;
  List<double>? _refH;
  (cv.VecKeyPoint, cv.Mat)? _refF;
  static cv.SIFT? _sift;

  Session2(this.reader) {
    rec.locate = _locate;
    rec.strength = _strength;
  }

  double _strength(int cell, int color) {
    final pr = reader.last?.prob;
    return pr == null ? 1.0 : pr[cell * 4 + color];
  }

  List<int> _locate(int color, List<int> board) {
    final pr = reader.last?.prob;
    if (pr == null) return [];
    final idx = <int>[];
    for (var i = 0; i < 361; i++) {
      final p = pr[i * 4 + color], q = pr[i * 4 + 3 - color];
      // numpy float32 과 파이썬 실수 비교: 상수를 float32 로(NEP 50)
      if (board[i] == EMPTY && p >= _f02 && pr[i * 4] <= _f03 && p >= f32(3 * q)) idx.add(i);
    }
    // 파이썬 list.sort(key=-p) 는 안정 정렬
    final s = <int>[...idx];
    s.sort((a, b) {
      final c = (-pr[a * 4 + color]).compareTo(-pr[b * 4 + color]);
      return c != 0 ? c : idx.indexOf(a).compareTo(idx.indexOf(b));
    });
    if (s.length >= 2 && pr[s[0] * 4 + color] < f32(_f15 * pr[s[1] * 4 + color])) return [];
    return s.take(1).toList();
  }

  // ── 기준 잡기 ──
  bool setBase(List<cv.Mat> frames) {
    final f = frames.last;
    if (H == null) {
      final (h, _) = grid.locate(f);
      if (h == null) return false;
      H = h;
    } else {
      _track(f, null);
    }
    reader.setView(H!, f.rows, f.cols);
    reader.setBase([for (final x in frames) warp(x, H!)]);
    return true;
  }

  // ── 위치 ──
  bool _track(cv.Mat frame, List<int>? board) {
    var h = H!;
    var movedTotal = 0.0;
    for (var it = 0; it < 3; it++) {
      final g = cv.cvtColor(warp(frame, h), cv.COLOR_BGR2GRAY);
      final ft = grid.fit(g, board);
      if (ft.W == null || ft.conf < 0.4) return false;
      if (ft.moved < 0.8) break;
      h = mm3(inv3(ft.W!), h);
      movedTotal += ft.moved;
    }
    if (!grid.inFrame(h, frame.rows, frame.cols) && _agrees(frame, h) != true) return false;
    if (movedTotal > 0) {
      if (movedTotal > 4 && !grid.good(grid.wideGray(frame, h), board)) return false;
      H = h;
      drift += movedTotal;
      reader.setView(H!, frame.rows, frame.cols);
    }
    return true;
  }

  // ── 기록에 견줘 보기 ──
  static List<bool> vis(List<double> H, int h, int w) {
    final Hi = inv3(H);
    final ok = List<bool>.filled(361, true);
    // 12-15 vis_loc_partial: 가운데 둘레 (1-partial)×반 칸만 화면 안이면 받는다(session2.py _vis)
    final lp = visNum('vis_loc_partial');
    final d = lp > 0 ? S * 0.5 * (1.0 - lp) : S * 0.5;
    for (final (dx, dy) in [(-d, -d), (d, -d), (d, d), (-d, d)]) {
      final (_, _, w180) = apply3(Hi, XS[180] + dx, YS[180] + dy);
      for (var i = 0; i < 361; i++) {
        final (u, v, ww) = apply3(Hi, XS[i] + dx, YS[i] + dy);
        final x = u / ww, y = v / ww;
        ok[i] = ok[i] && ((ww > 0) == (w180 > 0)) && x > 2 && x < w - 3 && y > 2 && y < h - 3;
      }
    }
    return ok;
  }

  bool? _agrees(cv.Mat frame, List<double> h) {
    final board = rec.board;
    final stones = [for (var i = 0; i < 361; i++) if (board[i] != EMPTY) i];
    if (stones.length < 20) return null;
    final vv = vis(h, frame.rows, frame.cols);
    if (vv.where((x) => x).length < 0.5 * 361) return false;
    final obs = reader.peek(warp(frame, h));
    final vs = [for (final i in stones) if (vv[i]) i];
    final seen = [for (final i in vs) if (obs[i] != OCCLUDED) i];
    final same = seen.where((i) => obs[i] == board[i]).length;
    return vs.length >= 15 && seen.length >= 0.6 * vs.length && same >= 0.92 * seen.length;
  }

  int _score(cv.Mat frame, List<double> h) {
    final board = rec.board;
    final vv = vis(h, frame.rows, frame.cols);
    final obs = reader.peek(warp(frame, h));
    var sc = 0;
    for (var i = 0; i < 361; i++) {
      if (!vv[i] || obs[i] == OCCLUDED) continue;
      if (board[i] != EMPTY) sc += obs[i] == board[i] ? 1 : -1;
    }
    return sc;
  }

  List<double> _bestShift(cv.Mat frame, List<double> h) {
    if (rec.board.where((v) => v != 0).length < 20) return h;
    var best = h;
    var bestS = _score(frame, h);
    for (final (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final T = [1.0, 0.0, (dx * S).toDouble(), 0.0, 1.0, (dy * S).toDouble(), 0.0, 0.0, 1.0];
      final hh = mm3(T, h);
      final sc = _score(frame, hh);
      if (sc > bestS + 5) {
        best = hh;
        bestS = sc;
      }
    }
    if (!identical(best, h)) shifts++;
    return best;
  }

  (cv.VecKeyPoint, cv.Mat) _feat(cv.Mat gray) {
    _sift ??= cv.SIFT.create(nfeatures: 3000);
    return _sift!.detectAndCompute(gray, cv.Mat.empty());
  }

  void _remember(cv.Mat frame) {
    var g = cv.cvtColor(frame, cv.COLOR_BGR2GRAY);
    var sc = 960.0 / math.max(g.rows, g.cols);
    if (sc < 1) {
      g = cv.resize(g, (0, 0), fx: sc, fy: sc, interpolation: cv.INTER_AREA);
    } else {
      sc = 1.0;
    }
    _refG = g;
    _refSc = sc;
    _refH = List<double>.of(H!);
    _refF = null;
  }

  bool _relocFeat(cv.Mat frame) => Prof.time('feat', () => _relocFeat0(frame));

  bool _relocFeat0(cv.Mat frame) {
    if (_refG == null) return false;
    final sc = _refSc, H0 = _refH!;
    _refF ??= _feat(_refG!);
    var g = cv.cvtColor(frame, cv.COLOR_BGR2GRAY);
    if (sc < 1) g = cv.resize(g, (0, 0), fx: sc, fy: sc, interpolation: cv.INTER_AREA);
    final (k1, d1) = _feat(g);
    final (k0, d0) = _refF!;
    if (d0.isEmpty || d1.isEmpty || k0.length < 30 || k1.length < 30) return false;
    final pairs = cv.BFMatcher.create(type: cv.NORM_L2).knnMatch(d0, d1, 2);
    final src = <cv.Point2f>[], dst = <cv.Point2f>[];
    for (final p in pairs) {
      if (p.length != 2) continue;
      final a = p[0], b = p[1];
      if (a.distance < 0.75 * b.distance) {
        final q = k0[a.queryIdx], t = k1[a.trainIdx];
        // np.float32(...) / sc : sc 를 float32 로 바꿔 float32 나눗셈(NEP 50)
        final s32 = f32(sc);
        src.add(cv.Point2f(f32(q.x / s32), f32(q.y / s32)));
        dst.add(cv.Point2f(f32(t.x / s32), f32(t.y / s32)));
      }
    }
    if (src.length < 25) return false;
    final mask = cv.Mat.empty();
    final F = cv.findHomography(cv.Mat.fromVec(cv.VecPoint2f.fromList(src)), cv.Mat.fromVec(cv.VecPoint2f.fromList(dst)),
        method: cv.RANSAC, ransacReprojThreshold: 4.0, mask: mask);
    if (F.isEmpty) return false;
    final inl = readU8(mask).fold<int>(0, (a, b) => a + b);
    if (inl < 20) return false;
    List<double> h;
    try {
      h = mm3(H0, inv3(read64(F)));
      if (h[8].abs() < 1e-9 || _det3(h).abs() < 1e-12) return false;
      h = [for (final x in h) x / h[8]];
      inv3(h);
    } on LinAlgError {
      return false;
    }
    if (_agrees(frame, h) != true) {
      final ft = grid.fit(cv.cvtColor(warp(frame, h), cv.COLOR_BGR2GRAY), rec.board);
      if (ft.W == null || ft.conf < 0.4) {
        // 파이썬은 여기서 디버그 글의 인자로 _agrees 를 한 번 더 부른다(결과는 버림). 모델 호출 순서를 똑같이 맞춘다
        _agrees(frame, h);
        return false;
      }
      h = mm3(inv3(ft.W!), h);
      if (_agrees(frame, h) != true) return false;
    }
    H = _bestShift(frame, h);
    reader.setView(H!, frame.rows, frame.cols);
    reader.rebase(warp(frame, H!), rec.board);
    realigns++;
    featRelocs++;
    _settle = 2;
    return true;
  }

  static double _det3(List<double> m) =>
      m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);

  int _agree(cv.Mat frame, List<double> h) {
    final r = Reader2();
    r.bL = reader.bL;
    r.bC = reader.bC;
    r.bK = reader.bK;
    r.setView(h, frame.rows, frame.cols);
    final obs = r.classify(warp(frame, h), null);
    var good = 0, bad = 0;
    for (var i = 0; i < 361; i++) {
      final o = obs[i], b = rec.board[i];
      if (o == OCCLUDED) continue;
      if (b != EMPTY) {
        if (o == b) {
          good++;
        } else {
          bad++;
        }
      } else if (o != EMPTY) {
        bad++;
      }
    }
    return good - bad;
  }

  bool _relocate(cv.Mat frame) {
    final (h, _) = grid.locate(frame);
    if (h == null) return false;
    final stones = rec.board.where((v) => v != 0).length;
    final cands = grid.rotations(h);
    int k;
    if (stones >= 3) {
      final scores = [for (final c in cands) _agree(frame, c)];
      k = 0;
      for (var i = 1; i < 4; i++) {
        if (scores[i] > scores[k]) k = i;
      }
      if (scores[k] < 0.5 * stones) return false;
    } else {
      final (u0, v0, w0) = apply3(inv3(H!), M.toDouble(), M.toDouble());
      final ox = u0 / w0, oy = v0 / w0;
      final d = <double>[];
      for (final c in cands) {
        final (u, v, w) = apply3(inv3(c), M.toDouble(), M.toDouble());
        final dx = u / w - ox, dy = v / w - oy;
        d.add(math.sqrt(dx * dx + dy * dy));
      }
      k = 0;
      for (var i = 1; i < 4; i++) {
        if (d[i] < d[k]) k = i;
      }
    }
    H = _bestShift(frame, cands[k]);
    reader.setView(H!, frame.rows, frame.cols);
    reader.rebase(warp(frame, H!), rec.board);
    realigns++;
    _settle = 2;
    return true;
  }

  // ── 한 장 ──
  List<int> lastObs = List<int>.filled(361, OCCLUDED);

  List<int> process(double t, cv.Mat frame) {
    try {
      return _process(t, frame);
    } on LinAlgError {
      blind = true;
      miss++;
      return lastObs = List<int>.filled(361, OCCLUDED);
    }
  }

  List<int> _process(double t, cv.Mat frame) {
    n++;
    final board = rec.board;
    var ok = _track(frame, board);
    _sinceCheck++;
    if (ok && _sinceCheck >= 15) {
      _sinceCheck = 0;
      ok = grid.good(grid.wideGray(frame, H!), board) || _agrees(frame, H!) == true;
    } else if (!ok && _agrees(frame, H!) == true) {
      ok = true;
    }
    if (ok) {
      miss = 0;
    } else {
      miss++;
      if (miss >= 2 && (_relocate(frame) || (miss % 2 == 0 && _relocFeat(frame)))) {
        miss = 0;
        ok = true;
      }
    }
    final w = warp(frame, H!);
    var obs = reader.classify(w, board);
    final vv = vis(H!, frame.rows, frame.cols);
    partial = !vv.every((x) => x);
    if (partial) obs = [for (var i = 0; i < 361; i++) vv[i] ? obs[i] : OCCLUDED];
    if (ok && _settle == 0 && n % 4 == 0 && obs.where((o) => o == OCCLUDED).length < 60) _remember(frame);
    if (ok && _settle != 0) {
      _settle--;
      ok = false;
    }
    blind = !ok;
    lost = miss >= 10;
    lastObs = obs;
    if (blind) return obs;
    rec.feed(t, obs);
    reader.adapt(obs, rec.board);
    return obs;
  }
}
