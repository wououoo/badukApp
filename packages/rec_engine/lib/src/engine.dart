// 수 판정기 (recorder/engine.py 를 그대로 옮김). 환경변수로 켜고 끄는 시험 갈래는 기본값(꺼짐/켜짐) 그대로만 옮겼다.
// 파이썬을 고치면 여기도 같이 고친다. 일치 검사(tool/cmp_live.py)가 장마다 견준다.
import 'dart:math' as math;

import 'latecfg.dart';
import 'py.dart';
import 'rules.dart';

class Move {
  int color;
  int at;
  double t;
  bool estimated;
  bool amended = false;
  double lo, hi;
  double p = 1.0;
  bool guess = false;
  List<List<int>>? edit; // (없앤 칸, 흑이 된 칸, 백이 된 칸)
  double? wk; // 이 칸에 이 색 돌이 처음 "약하게라도" 보인 때(마지막 빈칸 뒤, 확정 전). 없으면 hi (12-14)
  double? hd; // 마지막 빈칸 뒤 이 칸 둘레에 손이 처음 온 때
  bool check = false; // 늦게 확정된 돌인데 시간·규칙으로 자리를 못 정함 → 사람이 확인할 수
  Move(this.color, this.at, this.t, {this.estimated = false})
      : lo = t,
        hi = t;
}

class Hist {
  final List<int> board;
  final int turn;
  final int? ko;
  final Map<int, int> linger;
  Hist(this.board, this.turn, this.ko, this.linger);
}

class Found {
  final List<int> seq;
  final List<int> board;
  final int turn;
  final int? ko;
  final Set<int> caps;
  Found(this.seq, this.board, this.turn, this.ko, this.caps);
}

class Ex {
  final String kind;
  final Found? f;
  final bool amb;
  Ex(this.kind, [this.f, this.amb = false]);
}

class Recorder {
  final int K, maxGap, maxJump, patience, maxBack;
  List<int> board = List<int>.filled(361, EMPTY);
  int turn = BLACK;
  int? ko;
  List<Move> moves = [];
  Map<int, int> linger = {};
  final List<int> _filt = List<int>.filled(361, EMPTY);
  final List<int> _cand = List<int>.filled(361, EMPTY);
  List<int> _cnt = List<int>.filled(361, 0);
  final List<double> _seenT = List<double>.filled(361, 0.0);
  final List<double> _lastT = List<double>.filled(361, -1e9);
  final List<double> _otherT = List<double>.filled(361, -1e9);
  final List<double> _emptyT = List<double>.filled(361, 0.0);
  int resorts = 0;
  double _now = 0.0;
  List<Hist> _hist = [];
  int chooseFailed = 0;
  double Function(int cell, int color)? strength;
  int phantoms = 0;
  List<int> Function(int color, List<int> board)? locate;
  int bulks = 0, skips = 0;
  List<int> setup = [];
  bool turnUnknown = false;
  List<int>? setupBoard;
  int _shakeRun = 0;
  List<int>? _shakeObs;
  String state = 'same';
  int stuck = 0;
  int disturbedFrames = 0, shakenFrames = 0, rewinds = 0, edits = 0;
  int _editIdx = -1;
  List<int>? _editBoard;
  double changedT = 0.0;
  List<int>? _raw;
  double _occT = 0.0;
  List<double>? _nearT;
  Map<int, double>? _wk; // (색*361+칸) → 처음 약하게 보인 때 (12-14 늦은 돌)
  Map<int, double>? _hd; // 칸 → 손이 처음 온 때
  Map<int, double> _kocells = {};
  int retracts = 0, located = 0, filled = 0, hidcaps = 0;
  int tfills = 0;
  final Set<(int, double)> _tfTried = {};

  Recorder({int stable = 3, int maxGap = 6, int maxJump = 12, int patience = 25, int maxBack = 5})
      : K = stable,
        maxGap = maxGap,
        maxJump = maxJump,
        patience = patience,
        maxBack = maxBack;

  // ---- 관찰 정리 ----
  bool _settle(List<int> obs) {
    var far = 0;
    for (var i = 0; i < 361; i++) {
      if (obs[i] != OCCLUDED && obs[i] != _filt[i]) far++;
    }
    if (far > maxJump && (moves.isNotEmpty || setup.isNotEmpty)) {
      _shakeRun = (_shakeObs != null && listEq(obs, _shakeObs!)) ? _shakeRun + 1 : 1;
      _shakeObs = obs;
      if (_shakeRun < 4 * K) {
        _cnt = List<int>.filled(361, 0);
        shakenFrames++;
        return false;
      }
    } else {
      _shakeRun = 0;
      _shakeObs = null;
    }
    var changed = false;
    for (var i = 0; i < 361; i++) {
      final v = obs[i];
      if (v == EMPTY) _emptyT[i] = _now;
      // 가림(모름)은 증거가 아니다: 세던 후보를 지우지 않는다(engine.py _settle 과 같음, docs/RECORDER_ORDER.md)
      if (v == OCCLUDED) continue;
      if (v == _filt[i]) {
        if (v != OCCLUDED) _otherT[i] = _now;
        _cnt[i] = 0;
        continue;
      }
      if (v == _cand[i]) {
        final keep = _otherT[i] <= _lastT[i];
        if (_cnt[i] == 0 && _now - _lastT[i] > 5.0 && !keep) _seenT[i] = _now;
        _cnt[i] += 1;
      } else {
        _cand[i] = v;
        _cnt[i] = 1;
        _seenT[i] = _now;
      }
      _lastT[i] = _now;
      if (_cnt[i] >= K) {
        _filt[i] = v;
        _cnt[i] = 0;
        changed = true;
      }
    }
    return changed;
  }

  List<int> _clean([Map<int, int>? lg, bool forget = true]) {
    final l = lg ?? linger;
    final o = List<int>.of(_filt);
    for (final cell in List<int>.of(l.keys)) {
      if (o[cell] == EMPTY) {
        if (forget) l.remove(cell);
      } else if (o[cell] == l[cell]) {
        o[cell] = EMPTY;
      }
    }
    return o;
  }

  // ---- 차이를 수로 설명 ----
  static (List<int>, bool) _diff(List<int> board, List<int> obs) {
    final added = <int>[];
    var otherDiff = false;
    for (var i = 0; i < 361; i++) {
      final b = board[i], o = obs[i];
      if (o == OCCLUDED || o == b) continue;
      if (b == EMPTY) {
        added.add(i);
      } else {
        otherDiff = true;
      }
    }
    return (added, otherDiff);
  }

  static bool _fits(List<int> board, List<int> obs, Set<int> captured) {
    for (var i = 0; i < 361; i++) {
      final b = board[i], o = obs[i];
      if (o == OCCLUDED || o == b) continue;
      if (b == EMPTY && captured.contains(i)) continue;
      return false;
    }
    return true;
  }

  List<Found> _search(List<int> board, int turn, int? ko, List<int> obs, List<int> added) {
    final found = <Found>[];
    void rec(List<int> b, int t, int? k, List<int> rest, List<int> seq, Set<int> caps) {
      if (found.length > 8) return;
      if (rest.isEmpty) {
        if (_fits(b, obs, caps)) found.add(Found(List<int>.of(seq), b, t, k, Set<int>.of(caps)));
        return;
      }
      for (final i in rest) {
        if (obs[i] != t) continue;
        final r = play(b, i, t, k);
        if (r == null) continue;
        if (r.captured.any(seq.contains)) continue;
        rec(r.board, other(t), r.ko, [for (final x in rest) if (x != i) x], [...seq, i], {...caps, ...r.captured});
      }
    }

    final ad = stableSorted(added, (a, b) => _seenT[a].compareTo(_seenT[b]));
    rec(board, turn, ko, ad, [], <int>{});
    return found;
  }

  int _inversions(List<int> seq, [double eps = 0.3]) {
    var n = 0;
    for (var a = 0; a < seq.length; a++) {
      for (var b = a + 1; b < seq.length; b++) {
        if (_seenT[seq[a]] > _seenT[seq[b]] + eps) n++;
      }
    }
    return n;
  }

  int _definite(List<int> seq) {
    var n = 0;
    for (var a = 0; a < seq.length; a++) {
      for (var b = a + 1; b < seq.length; b++) {
        if (_seenT[seq[b]] <= _emptyT[seq[a]] - 0.4) n++;
      }
    }
    return n;
  }

  int _unseenAt(List<int> board, int color, List<int> seq, List<int> obs) {
    final cands = <int>[];
    for (var p = 0; p < 361; p++) {
      if (board[p] != EMPTY || !(obs[p] == EMPTY || obs[p] == OCCLUDED)) continue;
      final r = play(board, p, color, null);
      if (r == null || r.captured.isNotEmpty) continue;
      var b = r.board;
      var c = other(color);
      int? k = r.ko;
      var ok = true, caught = false;
      for (final at in seq) {
        final r2 = play(b, at, c, k);
        if (r2 == null) {
          ok = false;
          break;
        }
        b = r2.board;
        k = r2.ko;
        caught = caught || r2.captured.contains(p);
        c = other(c);
      }
      if (ok && caught && _fits(b, obs, <int>{})) cands.add(p);
    }
    if (cands.length == 1) return cands[0];
    return -1; // 카타고 첫눈 확률(prior)은 폰에서 쓰지 않는다(파이썬 Live 도 없음)
  }

  Found _pick(List<Found> found, List<Move> mv, int turn) {
    if (found.length > 1) {
      final inv = [for (final f in found) _inversions(f.seq)];
      final mn = inv.reduce((a, b) => a < b ? a : b);
      found = [for (var q = 0; q < found.length; q++) if (inv[q] == mn) found[q]];
    }
    return found[0]; // choose(카타고) 없음
  }

  int _minOf(Iterable<int> xs) => xs.reduce((a, b) => a < b ? a : b);

  Ex _explain(List<int> obs) {
    var (added, otherDiff) = _diff(board, obs);
    if (added.isEmpty && !otherDiff) return Ex('same');
    if (turnUnknown && added.length == 1 && (obs[added[0]] == BLACK || obs[added[0]] == WHITE)) {
      turn = obs[added[0]];
      turnUnknown = false;
    }
    if (added.isNotEmpty && added.length <= maxGap) {
      final f = _search(board, turn, ko, obs, added);
      if (f.isNotEmpty && added.length >= 2 && moves.isNotEmpty && !turnUnknown &&
          _minOf(f.map((x) => _definite(x.seq))) > 0) {
        final f2 = [for (final x in _search(board, other(turn), null, obs, added)) if (_definite(x.seq) == 0) x];
        if (f2.isNotEmpty) return Ex('unseen', _pick(f2, moves, other(turn)), f2.length > 1);
      }
      if (f.isNotEmpty && added.length >= 2 && moves.isNotEmpty && !turnUnknown &&
          _minOf(f.map((x) => _inversions(x.seq, 1.0))) > 0) {
        final f2 = [for (final x in _search(board, other(turn), null, obs, added)) if (_inversions(x.seq, 1.0) == 0) x];
        if (f2.isNotEmpty) {
          final pick = _pick(f2, moves, other(turn));
          if (_unseenAt(board, turn, pick.seq, obs) >= 0) return Ex('unseen', pick, f2.length > 1);
        }
      }
      if (f.isNotEmpty) return Ex('move', _pick(f, moves, turn), f.length > 1);
    }
    if (_hist.isNotEmpty) {
      final h = _hist.last;
      final (a2, _) = _diff(h.board, obs);
      if (a2.length == 1) {
        final f = _search(h.board, h.turn, h.ko, obs, a2);
        if (f.isNotEmpty && moves.last.at >= 0 && f[0].seq[0] != moves.last.at) {
          bool hot(int i) => _now - (_kocells[i] ?? -1e9) <= 120.0;
          if (!(hot(moves.last.at) || hot(f[0].seq[0]))) return Ex('amend', f[0]);
        }
      }
    }
    return Ex('disturbed');
  }

  // ---- 한 장 받기 ----
  void feed(double t, List<int> obs) {
    _now = t;
    _raw = obs;
    // 칸마다 흑/백으로 보인 시각(빈 칸일 때만, 최근 6장): 따낸 돌·늦게 확정된 먼 칸 돌을 알아보려고(engine.py 와 같음)
    for (var i = 0; i < 361; i++) {
      final v = obs[i];
      if ((v == BLACK || v == WHITE) && board[i] == EMPTY) {
        final q = _sight.putIfAbsent(v * 1000 + i, () => <double>[]);
        q.add(t);
        if (q.length > 6) q.removeAt(0);
      }
    }
    var nocc = 0;
    for (final v in obs) {
      if (v == OCCLUDED) nocc++;
    }
    if (nocc > 8) _occT = t;
    _nearT ??= List<double>.filled(361, -1e9);
    final occ = [for (var i = 0; i < 361; i++) if (obs[i] == OCCLUDED) i];
    if (occ.length >= 3) {
      final cnt = List<int>.filled(361, 0);
      for (final j in occ) {
        final jx = j % 19, jy = j ~/ 19;
        for (var yy = (jy - 2 < 0 ? 0 : jy - 2); yy < (jy + 3 > 19 ? 19 : jy + 3); yy++) {
          for (var xx = (jx - 2 < 0 ? 0 : jx - 2); xx < (jx + 3 > 19 ? 19 : jx + 3); xx++) {
            cnt[yy * 19 + xx] += 1;
          }
        }
      }
      for (var i = 0; i < 361; i++) {
        if (cnt[i] >= 3) _nearT![i] = t;
      }
    }
    if (lateOn('late_enabled')) _noteWeak(t, obs);
    final changed = _settle(obs);
    if (changed) changedT = t;
    if (!changed) {
      if (state == 'disturbed') {
        disturbedFrames++;
        stuck++;
        if (stuck % patience == 0) {
          final deep = stuck >= 4 * patience;
          final _ = _hiddenCapture(t) ||
              _placeUnseen(t) ||
              _retract(t) ||
              _rewind(t, deep ? 40 : maxBack) ||
              _handicap() ||
              _skip(t) ||
              _bulkTimed(t) ||
              (stuck >= 3 * patience && _bulk(t)) ||
              (stuck >= 2 * patience && _resync(t, stuck >= 4 * patience));
        }
      }
      return;
    }
    final ex = _explain(_clean());
    state = ex.kind;
    if (ex.kind != 'disturbed') stuck = 0;
    if (ex.kind == 'same' || ex.kind == 'disturbed') return;
    var ex2 = ex;
    if ((ex.kind == 'unseen' || ex.kind == 'move') && ex.f!.seq.isNotEmpty) {
      // 새로 확정된 돌이 실은 앞서 자리를 모른 채 적은 못 본 수였다(먼 칸이라 늦게 확정): 그 자리로 옮기고 다시 설명한다
      final c_ = _clean(null, false);
      int? k;
      var x = -1;
      for (final y in ex.f!.seq) {
        x = y;
        k = (c_[y] == BLACK || c_[y] == WHITE) ? _unseenFor(y, c_[y]) : null;
        if (k != null) break;
      }
      if (k != null) {
        _relocate(k, x);
        ex2 = _explain(_clean());
        state = ex2.kind;
        if (ex2.kind == 'same' || ex2.kind == 'disturbed') return;
      }
    }
    final f = ex2.f!;
    final when = t - K * 0.2;
    if (ex2.kind == 'unseen') {
      final nb = _addUnseen(f.seq, when, _clean(null, false), f.board);
      _commit(f.seq, nb ?? f.board, f.turn, f.ko, f.caps, when, ex2.amb);
      return;
    }
    if (ex2.kind == 'amend') {
      _back(1);
      _commit(f.seq, f.board, f.turn, f.ko, f.caps, when, false, amended: true);
    } else {
      _commit(f.seq, f.board, f.turn, f.ko, f.caps, when, ex2.amb);
    }
  }

  void _back(int d) {
    final h = _hist[_hist.length - d];
    board = h.board;
    turn = h.turn;
    ko = h.ko;
    linger = Map<int, int>.of(h.linger);
    moves.removeRange(moves.length - d, moves.length);
    _hist.removeRange(_hist.length - d, _hist.length);
  }

  final Map<int, List<double>> _sight = {};
  int placed = 0;

  /// 판 위 돌 i 가 사라졌을 때 무리 옆 빈 자리에 다른 색 돌이 확정됐거나 최근 15초 안에 세 장 이상 보였다 → 따내졌을 수 있다
  bool _capturerNear(int i, List<int> obs, double t, [double within = 15.0]) {
    final c = board[i];
    if (c != BLACK && c != WHITE) return false;
    final opp = other(c);
    final (g, _) = group(board, i);
    for (final q in g) {
      for (final j in NB[q]) {
        if (board[j] != EMPTY) continue;
        if (obs[j] == opp) return true;
        final ss = _sight[opp * 1000 + j];
        if (ss != null && ss.where((s_) => t - s_ < within).length >= 3) return true;
      }
    }
    return false;
  }

  /// 칸 x 의 c 색 돌을 앞서 자리 모른 채 적은 c 색 못 본 수 k 로 볼 수 있으면 k(시간: 그 수 시각까지 두 장 이상 보임, 규칙: 다시 둬도 맞음)
  int? _unseenFor(int x, int c) {
    final sight = _sight[c * 1000 + x] ?? const <double>[];
    for (var k = moves.length - 1; k > _editIdx; k--) {
      final m = moves[k];
      if (m.at >= 0 || m.color != c) continue;
      if (sight.where((s_) => s_ <= m.t + 0.6).length < 2) {
        // 12-15(unseen_occ): 그 칸이 못 본 수 시각 뒤로 한 번도 빈칸으로 보이지 않았다면(화면 밖·모름) 그때 이미 놓였을 수 있다
        if (!(lateOn('unseen_occ_enabled') && _emptyT[x] <= m.t)) return null;
      }
      for (var q = k; q < moves.length; q++) {
        if (moves[q].at == x) return null;
      }
      if (_hist[k].board[x] != EMPTY) return null;
      var r = play(_hist[k].board, x, c, _hist[k].ko);
      if (r == null) return null;
      var b = r.board;
      for (final mm in moves.sublist(k + 1)) {
        if (mm.at >= 0) {
          r = play(b, mm.at, mm.color, null);
          if (r == null) return null;
          b = r.board;
        }
      }
      return k;
    }
    return null;
  }

  void _relocate(int k, int x) {
    final c = moves[k].color;
    moves[k].at = x;
    var b = play(_hist[k].board, x, c, _hist[k].ko)!.board;
    for (var q = k + 1; q < moves.length; q++) {
      final h = _hist[q];
      _hist[q] = Hist(b, h.turn, h.ko, h.linger);
      final mm = moves[q];
      if (mm.at >= 0) b = play(b, mm.at, mm.color, null)!.board;
    }
    board = b;
    placed++;
  }

  /// 따내진 것으로 보이는 돌이 활로 하나 때문에 설명이 안 될 때, 그 활로 칸에 앞선 못 본 수를 놓아 본다(engine.py _place_unseen)
  bool _placeUnseen(double t) {
    final obs = _clean(null, false);
    final gone = [for (var i = 0; i < 361; i++) if ((board[i] == BLACK || board[i] == WHITE) && obs[i] == EMPTY && _capturerNear(i, obs, t)) i];
    if (gone.isEmpty) return false;
    for (final i in gone) {
      final (g, _) = group(board, i);
      final opp = other(board[i]);
      final holes = <int>{
        for (final q in g)
          for (final j in NB[q])
            if (board[j] == EMPTY && (obs[j] == OCCLUDED || obs[j] == EMPTY)) j
      }.toList()
        ..sort();
      for (final h in holes) {
        final k = _unseenFor(h, opp);
        if (k == null) continue;
        final savedBoard = board;
        final savedAt = [for (final m in moves) m.at];
        final savedHist = List<Hist>.of(_hist);
        _relocate(k, h);
        final o2 = List<int>.of(obs);
        o2[h] = opp;
        final (added, _) = _diff(board, o2);
        final f = (added.isNotEmpty && added.length <= maxGap) ? _search(board, turn, ko, o2, added) : <Found>[];
        if (f.isEmpty) {
          board = savedBoard;
          _hist
            ..clear()
            ..addAll(savedHist);
          for (var q = 0; q < moves.length; q++) {
            moves[q].at = savedAt[q];
          }
          placed--;
          continue;
        }
        final p = _pick(f, moves, turn);
        _commit(p.seq, p.board, p.turn, p.ko, p.caps, t, f.length > 1);
        placed++;
        state = 'same';
        stuck = 0;
        return true;
      }
    }
    return false;
  }

  bool _rewind(double t, [int? mb]) {
    final cur = _clean(null, false);
    for (var i = 0; i < 361; i++) {
      if ((board[i] == BLACK || board[i] == WHITE) && cur[i] == EMPTY && _capturerNear(i, cur, t)) return false; // 따낸 돌 확정 전: 기다린다
    }
    final lim = [mb ?? maxBack, _hist.length, moves.length - 1 - _editIdx].reduce((a, b) => a < b ? a : b);
    for (var d = 1; d <= lim; d++) {
      final h = _hist[_hist.length - d];
      final obs = _clean(Map<int, int>.of(h.linger), false);
      final (added, _) = _diff(h.board, obs);
      if (added.length > maxGap) continue;
      final f = _search(h.board, h.turn, h.ko, obs, added);
      if (f.isEmpty) continue;
      final p = _pick(f, moves.sublist(0, moves.length - d), h.turn);
      _back(d);
      _commit(p.seq, p.board, p.turn, p.ko, p.caps, t, f.length > 1, amended: true);
      rewinds++;
      state = 'same';
      stuck = 0;
      return true;
    }
    return false;
  }

  bool _retract(double t) {
    final obs = _clean(null, false);
    final van = [
      for (var i = 0; i < 361; i++)
        if ((board[i] == BLACK || board[i] == WHITE) && obs[i] == EMPTY && !linger.containsKey(i)) i
    ];
    if (van.isEmpty) return false;
    final dead = <int>{};
    for (final i in van) {
      final (g, libs) = group(board, i);
      if (!libs && g.every((q) => obs[q] == EMPTY || obs[q] == OCCLUDED)) dead.addAll(g);
    }
    if (dead.isNotEmpty) {
      board = List<int>.unmodifiable([for (var i = 0; i < 361; i++) dead.contains(i) ? EMPTY : board[i]]);
      retracts++;
      state = 'same';
      stuck = 0;
      return true;
    }
    if (van.length > 2) return false;
    final nt = _nearT;
    if (nt != null && van.any((i) => t - nt[i] < 5.0)) return false;
    if (van.any((i) => t - _seenT[i] < 10.0)) return false;
    final idx = <int>[];
    for (final i in van) {
      final js = [for (var j = 0; j < moves.length; j++) if (moves[j].at == i) j];
      if (js.isEmpty || js.last <= _editIdx || moves[js.last].color != board[i]) return false;
      idx.add(js.last);
    }
    final nb = List<int>.unmodifiable([for (var i = 0; i < 361; i++) van.contains(i) ? EMPTY : board[i]]);
    final (added, otherDiff) = _diff(nb, obs);
    if (added.isNotEmpty) {
      if (added.length > maxGap || _search(nb, turn, ko, obs, added).isEmpty) return false;
    } else if (otherDiff) {
      return false;
    }
    for (var q = 0; q < van.length; q++) {
      final i = van[q], j = idx[q];
      moves[j].at = -1;
      moves[j].estimated = true;
      for (var k = j + 1; k < _hist.length; k++) {
        final h = _hist[k];
        if (h.board[i] == moves[j].color) {
          _hist[k] = Hist(List<int>.unmodifiable([for (var x = 0; x < 361; x++) x == i ? EMPTY : h.board[x]]), h.turn, h.ko, h.linger);
        }
      }
    }
    board = nb;
    retracts++;
    state = 'same';
    stuck = 0;
    return true;
  }

  bool _skip(double t) {
    if (moves.isEmpty || turnUnknown) return false;
    final obs = _clean(null, false);
    final (added, _) = _diff(board, obs);
    if (added.isEmpty || added.length > maxGap || added.any((i) => obs[i] != BLACK && obs[i] != WHITE)) return false;
    if (_search(board, turn, ko, obs, added).isNotEmpty) return false;
    final f = _search(board, other(turn), null, obs, added);
    if (f.isEmpty) return _skipCaptured(t, obs, added);
    final p = _pick(f, moves, other(turn));
    final nb = _addUnseen(p.seq, t, obs, p.board);
    _commit(p.seq, nb ?? p.board, p.turn, p.ko, p.caps, t, f.length > 1);
    state = 'same';
    stuck = 0;
    return true;
  }

  (int, List<int>)? _findOnBoard(int color, List<int> seq, List<int> boardAfter) {
    if (locate == null) return null;
    List<int> cands;
    try {
      cands = locate!(color, board);
    } catch (_) {
      return null;
    }
    for (final at in cands.take(3)) {
      if (board[at] != EMPTY || seq.contains(at)) continue;
      final r = play(board, at, color, ko);
      if (r == null || r.captured.isNotEmpty) continue;
      var b = r.board;
      var c = other(color);
      int? k = r.ko;
      var ok = true;
      for (final m in seq) {
        final r2 = play(b, m, c, k);
        if (r2 == null) {
          ok = false;
          break;
        }
        b = r2.board;
        k = r2.ko;
        c = other(c);
      }
      final want = List<int>.of(boardAfter);
      want[at] = color;
      if (ok && listEq(b, want)) return (at, b);
    }
    return null;
  }

  bool _phantom(double t) {
    if (strength == null) return false;
    final c = turn, n = moves.length;
    final stop = _editIdx > n - 30 ? _editIdx : n - 30;
    for (var i = n - 2; i > stop; i--) {
      final x = moves[i], u = moves[i + 1];
      if (x.edit != null) break;
      if (!(x.at >= 0 && x.color == c && u.edit == null && u.at < 0 && u.color != c)) continue;
      double now;
      try {
        now = strength!(x.at, c);
      } catch (_) {
        return false;
      }
      if (!(now >= 0.95 && x.p <= 0.92)) continue;
      final h0 = _hist[i];
      var b = h0.board;
      var cc = h0.turn;
      int? k = h0.ko;
      final l0 = h0.linger;
      if (cc != c) continue;
      final tail = moves.sublist(i + 2);
      final hist = <Hist>[];
      var ok = true;
      for (final m in tail) {
        if (m.edit != null || m.color != cc) {
          ok = false;
          break;
        }
        hist.add(Hist(b, cc, k, Map<int, int>.of(l0)));
        if (m.at >= 0) {
          final r = play(b, m.at, cc, k);
          if (r == null) {
            ok = false;
            break;
          }
          b = r.board;
          k = r.ko;
        } else {
          k = null;
        }
        cc = other(cc);
      }
      if (!ok || cc != c) continue;
      final r = play(b, x.at, c, k);
      if (r == null || !listEq(r.board, board)) continue;
      hist.add(Hist(b, c, k, Map<int, int>.of(l0)));
      moves.removeRange(i, moves.length);
      _hist.removeRange(i, _hist.length);
      x.t = t;
      x.estimated = true;
      x.p = now;
      moves.addAll([...tail, x]);
      _hist.addAll(hist);
      turn = other(c);
      ko = r.ko;
      skips--;
      phantoms++;
      return true;
    }
    return false;
  }

  bool _hiddenCapture(double t) {
    final obs = _clean();
    final (added, _) = _diff(board, obs);
    if (added.length > maxGap) return false;
    final now = _now;
    final near = _nearT ?? List<double>.filled(361, -1e9);
    final seen = <int>{};
    final groups = <(PySet, PySet, int)>[];
    for (var i = 0; i < 361; i++) {
      if (board[i] == EMPTY || obs[i] != EMPTY || seen.contains(i)) continue;
      final (g, _) = group(board, i);
      final libs = PySet();
      for (final x in g) {
        for (final y in NB[x]) {
          if (board[y] == EMPTY) libs.add(y);
        }
      }
      seen.addAll(g);
      if (g.every((j) => obs[j] == EMPTY || obs[j] == OCCLUDED) && g.any((j) => obs[j] == EMPTY)) {
        groups.add((g, libs, other(board[i])));
      }
    }
    if (groups.isEmpty) return false;
    for (final (_, libs, c) in groups) {
      final need = [for (final j in libs) if (!added.contains(j) || obs[j] != c) j];
      final hid = [for (final j in need) if (obs[j] == OCCLUDED && now - near[j] <= 30.0) j];
      if (hid.isEmpty || hid.length != need.length || hid.length > 2) continue;
      final o2 = [for (var j = 0; j < 361; j++) hid.contains(j) ? c : obs[j]];
      final f = _search(board, turn, ko, o2, [...added, ...hid]);
      if (f.isEmpty) continue;
      final p = _pick(f, moves, turn);
      final n0 = moves.length;
      _commit(List<int>.of(p.seq), p.board, p.turn, p.ko, p.caps, t, f.length > 1);
      for (final m in moves.sublist(n0)) {
        if (hid.contains(m.at)) m.estimated = true;
      }
      state = 'same';
      stuck = 0;
      hidcaps++;
      return true;
    }
    return false;
  }

  bool _skipCaptured(double t, List<int> obs, List<int> added) {
    if (added.length > 3) return false;
    for (final seq in _permutations(added)) {
      var bad = false;
      for (var k = 0; k < seq.length; k++) {
        if (obs[seq[k]] != (k % 2 == 0 ? other(turn) : turn)) {
          bad = true;
          break;
        }
      }
      if (bad) continue;
      final at = _unseenAt(board, turn, seq, obs);
      if (at < 0) continue;
      final r = play(board, at, turn, ko)!;
      var b = r.board;
      var c = other(turn);
      int? k = r.ko;
      final caps = <int>{};
      for (final m in seq) {
        final r2 = play(b, m, c, k)!;
        b = r2.board;
        k = r2.ko;
        caps.addAll(r2.captured);
        c = other(c);
      }
      _hist.add(Hist(board, turn, ko, Map<int, int>.of(linger)));
      final mv = Move(turn, at, t, estimated: true);
      mv.guess = true;
      moves.add(mv);
      board = r.board;
      turn = other(turn);
      ko = r.ko;
      _commit(List<int>.of(seq), b, c, k, caps, t, true);
      state = 'same';
      stuck = 0;
      skips++;
      return true;
    }
    return false;
  }

  List<int>? _addUnseen(List<int> seq, double t, List<int> obs, [List<int>? boardAfter]) {
    if (_phantom(t)) return null;
    var at = _unseenAt(board, turn, seq, obs);
    (int, List<int>)? found;
    if (at < 0 && boardAfter != null) {
      found = _findOnBoard(turn, seq, boardAfter);
      if (found != null) at = found.$1;
    }
    _hist.add(Hist(board, turn, ko, Map<int, int>.of(linger)));
    moves.add(Move(turn, at, t, estimated: true));
    moves.last.guess = at >= 0;
    if (found != null) {
      board = play(board, at, turn, ko)!.board;
      located++;
    }
    turn = other(turn);
    ko = null;
    skips++;
    return found?.$2;
  }

  List<int>? get baseBoard => _editBoard ?? setupBoard;

  bool _resync(double t, [bool addedToo = false]) {
    final obs = _clean(null, false);
    bool old(int i) => t - _seenT[i] >= 15.0;
    final diff = [
      for (var i = 0; i < 361; i++)
        if ((obs[i] == EMPTY || obs[i] == BLACK || obs[i] == WHITE) && obs[i] != board[i]) i
    ];
    final gone = [for (final i in diff) if (board[i] != EMPTY && old(i)) i];
    var cells = gone.isNotEmpty ? gone : (addedToo ? [for (final i in diff) if (old(i)) i] : <int>[]);
    if (cells.isEmpty) return false;
    if (cells.length > (gone.isNotEmpty ? 4 : 10)) {
      final last = moves.isNotEmpty ? moves.last.t : 0.0;
      final raw = _raw ?? const <int>[];
      if (!(addedToo && t - last >= 60.0)) return false;
      final occ = [for (var j = 0; j < raw.length; j++) if (raw[j] == OCCLUDED) j];
      bool near(int i) => occ.any((j) => (j % 19 - i % 19).abs() <= 2 && (j ~/ 19 - i ~/ 19).abs() <= 2);
      cells = [for (final i in diff) if (old(i) && !near(i)) i];
      if (cells.isEmpty) return false;
    }
    {
      final raw = _raw ?? const <int>[];
      for (final i in cells) {
        final x = i % 19, y = i ~/ 19;
        var n = 0;
        for (var j = 0; j < 361; j++) {
          if (raw[j] == OCCLUDED && (j % 19 - x).abs() <= 2 && (j ~/ 19 - y).abs() <= 2) n++;
        }
        if (n >= 3) return false;
      }
    }
    final b = List<int>.of(board);
    for (final i in cells) {
      b[i] = obs[i];
    }
    _hist.add(Hist(board, turn, ko, Map<int, int>.of(linger)));
    final m = Move(0, -1, t, estimated: true);
    m.edit = [
      [for (final i in cells) if (obs[i] == EMPTY) i],
      [for (final i in cells) if (obs[i] == BLACK) i],
      [for (final i in cells) if (obs[i] == WHITE) i],
    ];
    moves.add(m);
    board = List<int>.unmodifiable(b);
    ko = null;
    for (final i in cells) {
      linger.remove(i);
    }
    if (gone.isEmpty) turnUnknown = true;
    _editIdx = moves.length - 1;
    _editBoard = board;
    edits++;
    state = 'same';
    stuck = 0;
    return true;
  }

  bool _handicap() {
    if (moves.isNotEmpty || setup.isNotEmpty || board.any((v) => v != 0)) return false;
    final obs = _clean(null, false);
    final (added, otherDiff) = _diff(board, obs);
    if (otherDiff || added.length < 2 || added.any((i) => obs[i] != BLACK && obs[i] != WHITE)) return false;
    final b = List<int>.of(board);
    for (final i in added) {
      b[i] = obs[i];
    }
    if (added.length <= 9 && added.every((i) => obs[i] == BLACK)) {
      turn = WHITE;
    } else {
      turnUnknown = true;
    }
    board = List<int>.unmodifiable(b);
    setup = List<int>.of(added);
    setupBoard = board;
    state = 'same';
    stuck = 0;
    return true;
  }

  bool _bulk(double t) {
    final obs = _clean(null, false);
    final (added, _) = _diff(board, obs);
    if (added.length <= maxGap || added.length > 40) return false;
    if (turnUnknown) {
      final nb = added.where((i) => obs[i] == BLACK).length;
      final nw = added.length - nb;
      if (nb != nw) {
        turn = nb > nw ? BLACK : WHITE;
      } else {
        turn = board.where((v) => v == BLACK).length > board.where((v) => v == WHITE).length ? WHITE : BLACK;
      }
    }
    final nTurn = added.where((i) => obs[i] == turn).length;
    if (nTurn != (added.length + 1) ~/ 2 || added.any((i) => obs[i] != BLACK && obs[i] != WHITE)) {
      if (added.every((i) => obs[i] == BLACK || obs[i] == WHITE)) return _bulkTimed(t, obs, added);
      return false; // 흑백 수가 번갈아 둔 것과 안 맞는다
    }
    var nodes = 0;
    Found? rec(List<int> b, int c, int? k, List<int> rest, List<int> seq, Set<int> caps) {
      nodes++;
      if (nodes > 4000) return null;
      if (rest.isEmpty) return _fits(b, obs, caps) ? Found(List<int>.of(seq), b, c, k, Set<int>.of(caps)) : null;
      final cand = [for (final i in rest) if (obs[i] == c) i];
      // 처음 보인 시각 순으로 잇는다(시간 조건). 예전엔 칸 번호 순이었다
      cand.sort((a, b) => _seenT[a] != _seenT[b] ? _seenT[a].compareTo(_seenT[b]) : a.compareTo(b));
      for (final i in cand) {
        final r = play(b, i, c, k);
        if (r == null) continue;
        if (r.captured.any(seq.contains)) continue;
        final out = rec(r.board, other(c), r.ko, [for (final x in rest) if (x != i) x], [...seq, i], {...caps, ...r.captured});
        if (out != null) return out;
      }
      return null;
    }

    final f = rec(board, turn, ko, added, [], <int>{}); // prior(카타고) 없음 → beam 안 씀
    if (f == null) return false;
    _commit(f.seq, f.board, f.turn, f.ko, f.caps, t, true);
    bulks++;
    state = 'same';
    stuck = 0;
    return true;
  }

  int timed = 0;

  /// 막힌 채 여러 돌이 확정돼 쌓였는데 바둑 규칙만으로는 순서를 못 정하거나 흑백 수가 안 맞는다(engine.py _bulk_timed 와 같음).
  /// 돌마다 [마지막 빈칸, 처음 돌로 보임] 구간을 지키며 흑백 번갈아, 안 맞는 곳에만 못 본 수(최대 budget)를 끼운다.
  bool _bulkTimed(double t, [List<int>? obs0, List<int>? added0, int budget = 2]) {
    var obs = obs0 ?? _clean(null, false);
    final added = added0 ?? _diff(board, obs).$1;
    if (added.isEmpty || added.length > 16 || added.any((i) => obs[i] != BLACK && obs[i] != WHITE)) return false;
    final gone = [for (var i = 0; i < 361; i++) if (board[i] != EMPTY && obs[i] == EMPTY) i];
    for (var i = 0; i < 361; i++) {
      if (board[i] != EMPTY && (obs[i] == BLACK || obs[i] == WHITE) && obs[i] != board[i]) return false;
    }
    if (gone.length > 2) return false;
    if (gone.isNotEmpty) {
      // 따내졌을 수 있으면 빈칸 그대로(따내는 순서만 맞음), 아니고 손이 2초 안에 그 둘레에 있었으면 그림자로 보고 모름
      final nr = _nearT ?? List<double>.filled(361, -1e9);
      obs = List<int>.of(obs);
      for (final i in gone) {
        final capt = _capturerNear(i, obs, t);
        if (!capt && t - nr[i] < 2.0) obs[i] = OCCLUDED;
      }
    }
    final hi = {for (final i in added) i: _seenT[i]};
    final lo = {for (final i in added) i: _emptyT[i] < hi[i]! ? _emptyT[i] : hi[i]!};
    var nodes = 0;
    final o = obs;
    List<int?>? rec(List<int> b, int c, int? k, List<int> rest, List<int?> plan, Set<int> caps, int left) {
      nodes++;
      if (nodes > 20000) return null;
      if (rest.isEmpty) return _fits(b, o, caps) ? List<int?>.of(plan) : null;
      var firstHi = double.infinity;
      for (final r in rest) {
        if (hi[r]! < firstHi) firstHi = hi[r]!;
      }
      final cand = [for (final x in rest) if (o[x] == c && lo[x]! <= firstHi + 1e-6) x];
      cand.sort((a, b) => hi[a] != hi[b] ? hi[a]!.compareTo(hi[b]!) : a.compareTo(b));
      final placed = {for (final x in plan) if (x != null) x};
      for (final x in cand) {
        final r = play(b, x, c, k);
        if (r == null || r.captured.any(placed.contains)) continue;
        final out = rec(r.board, other(c), r.ko, [for (final y in rest) if (y != x) y], [...plan, x], {...caps, ...r.captured}, left);
        if (out != null) return out;
      }
      if (left > 0 && rest.any((x) => o[x] == other(c))) {
        return rec(b, other(c), null, rest, [...plan, null], caps, left - 1);
      }
      return null;
    }

    List<int?>? plan;
    for (var bud = 0; bud <= budget; bud++) {
      nodes = 0;
      plan = rec(board, turn, ko, List<int>.of(added), <int?>[], <int>{}, bud);
      if (plan != null) break;
    }
    if (plan == null) return false;
    final run = <int>[];
    void flush() {
      if (run.isEmpty) return;
      var bb = board, cc = turn;
      int? kk = ko;
      final cps = <int>{};
      for (final at in run) {
        final r = play(bb, at, cc, kk)!;
        bb = r.board;
        cps.addAll(r.captured);
        kk = r.ko;
        cc = other(cc);
      }
      _commit(List<int>.of(run), bb, cc, kk, cps, t, true);
      run.clear();
    }

    for (final x in plan) {
      if (x == null) {
        flush();
        _hist.add(Hist(board, turn, ko, Map<int, int>.of(linger)));
        moves.add(Move(turn, -1, t, estimated: true));
        turn = other(turn);
        ko = null;
        skips++;
      } else {
        run.add(x);
      }
    }
    flush();
    timed++;
    state = 'same';
    stuck = 0;
    return true;
  }

  bool _fillUnseen() {
    final x = moves.last;
    if (x.at < 0 || x.edit != null) return false;
    if (x.hi - x.lo < 3.0) return false;
    final n = moves.length;
    final stop = _editIdx > n - 60 ? _editIdx : n - 60;
    for (var i = n - 2; i > stop; i--) {
      final u = moves[i];
      if (u.edit != null) break;
      if (u.at >= 0 || u.color != x.color || !(x.lo - 2.0 <= u.t && u.t <= x.hi)) continue;
      var tail = moves.sublist(i + 1, n - 1);
      if (tail.isNotEmpty && tail.last.at < 0 && tail.last.edit == null && tail.last.color != x.color && tail.last.t >= x.t - 1.0) {
        tail = tail.sublist(0, tail.length - 1);
      }
      final h0 = _hist[i];
      var b = h0.board;
      var c = h0.turn;
      int? k = h0.ko;
      final l0 = h0.linger;
      if (c != x.color) continue;
      final r = play(b, x.at, c, k);
      if (r == null) continue;
      final hist = <Hist>[Hist(b, c, k, Map<int, int>.of(l0))];
      final seq = <Move>[x];
      b = r.board;
      k = r.ko;
      c = other(c);
      var ok = true;
      for (final m in tail) {
        if (m.color != c) {
          ok = false;
          break;
        }
        hist.add(Hist(b, c, k, Map<int, int>.of(l0)));
        if (m.at < 0) {
          k = null;
        } else {
          final r2 = play(b, m.at, c, k);
          if (r2 == null) {
            ok = false;
            break;
          }
          b = r2.board;
          k = r2.ko;
        }
        seq.add(m);
        c = other(c);
      }
      if (!ok || !listEq(b, board)) continue;
      moves.removeRange(i, moves.length);
      _hist.removeRange(i, _hist.length);
      x.t = u.t;
      x.estimated = true;
      moves.addAll(seq);
      _hist.addAll(hist);
      turn = c;
      ko = k;
      skips--;
      filled++;
      return true;
    }
    return false;
  }

  void _resort(int k, {int back = 12, int limit = 12}) {
    if (k <= 0) return;
    final n = moves.length;
    final nw = moves.sublist(n - k);
    if (nw.any((m) => m.at < 0)) return;
    final loNew = nw.map((m) => m.lo).reduce((a, b) => a < b ? a : b);
    int? hole;
    Move? pair;
    var late = <Move>[];
    {
      late = [for (final m in nw) if (m.hi - m.lo >= 3.0) m];
      final others = <Move>[];
      final stop = _editIdx > n - k - 10 ? _editIdx : n - k - 10;
      for (var i = n - k - 1; i > stop; i--) {
        final u = moves[i];
        if (u.edit != null) break;
        if (u.at < 0) {
          if (late.any((m) => u.color == m.color && m.lo - 2.0 <= u.t && u.t <= m.hi + 8.0)) {
            if (others.length <= 1 && moves.sublist(i + 1).where((m) => !others.any((o) => identical(o, m))).every((m) => m.at >= 0)) {
              hole = i;
              pair = others.isNotEmpty ? others[0] : null;
            }
            break;
          }
          if (late.any((m) => m.color == u.color) || others.isNotEmpty) break;
          others.add(u);
        }
      }
    }
    var j = n - k;
    final first = (_editIdx + 1) > (n - k - back) ? (_editIdx + 1) : (n - k - back);
    List<Move> grp;
    if (hole != null) {
      j = hole;
      final loLate = late.map((m) => m.lo).reduce((a, b) => a < b ? a : b);
      final lim = first > hole - 4 ? first : hole - 4;
      while (j > lim && moves[j - 1].at >= 0 && moves[j - 1].hi > loLate) {
        j--;
      }
      grp = [
        for (final m in [...moves.sublist(j, hole), ...moves.sublist(hole + 1)])
          if (!identical(m, pair)) m
      ];
    } else {
      while (j > first && moves[j - 1].at >= 0 && moves[j - 1].hi > loNew) {
        j--;
      }
      if (j == n - k) return;
      grp = moves.sublist(j);
    }
    final h0 = _hist[j];
    final target = board;
    final found = <List<Move>>[];
    void rec(List<int> b, int c, int? kk, List<Move> rest, List<Move> seq) {
      if (found.length >= limit) return;
      if (rest.isEmpty) {
        if (listEq(b, target)) found.add(seq);
        return;
      }
      for (final m in rest) {
        if (m.color != c || rest.any((o) => !identical(o, m) && o.hi <= m.lo)) continue;
        final r = play(b, m.at, c, kk);
        if (r == null) continue;
        rec(r.board, other(c), r.ko, [for (final o in rest) if (!identical(o, m)) o], [...seq, m]);
      }
    }

    rec(h0.board, h0.turn, h0.ko, List<Move>.of(grp), []);
    final cur = [for (final m in grp) m.at];
    final cands = [for (final f in found) [for (final m in f) m.at]];
    if (found.isEmpty || (hole == null && cands.length == 1 && listEq(cands[0], cur))) return;
    if (hole != null) {
      skips--;
      if (pair != null) skips--;
      filled++;
    }
    var pick = 0;
    if (found.length > 1) {
      if (cands.any((c) => listEq(c, cur))) return;
      int score(int q) {
        var s = 0;
        final f = found[q];
        for (var a = 0; a < f.length; a++) {
          for (var b = a + 1; b < f.length; b++) {
            if (f[a].hi > f[b].hi) s++;
          }
        }
        return s;
      }

      var best = score(0);
      for (var q = 1; q < found.length; q++) {
        final s = score(q);
        if (s < best) {
          best = s;
          pick = q;
        }
      }
    }
    if (hole == null && listEq(cands[pick], cur)) return;
    moves.removeRange(j, moves.length);
    _hist.removeRange(j, _hist.length);
    var b = h0.board;
    var c = h0.turn;
    int? kk = h0.ko;
    for (var q = 0; q < cur.length; q++) {
      final was = cur[q], m = found[pick][q];
      _hist.add(Hist(b, c, kk, Map<int, int>.of(h0.linger)));
      if (m.at != was) m.estimated = true;
      moves.add(m);
      final r = play(b, m.at, c, kk)!;
      b = r.board;
      kk = r.ko;
      c = other(c);
    }
    turn = c;
    ko = kk;
    resorts++;
  }

  /// 빈 칸마다 "마지막으로 빈칸으로 보인 뒤" 처음으로 (1) 그 색 돌이 한 장이라도 / 판독 확률 late_weak_prob 이상으로 보인 때,
  /// (2) 손이 둘레에 온 때를 적어 둔다. 늦게 확정된 돌이 실제로 놓인 때를 거꾸로 찾는 근거(12-14, engine.py _note_weak)
  void _noteWeak(double t, List<int> obs) {
    final wkm = _wk ??= <int, double>{};
    final hdm = _hd ??= <int, double>{};
    final st = strength;
    final prob = lateNum('late_weak_prob');
    final near = _nearT!;
    for (var i = 0; i < obs.length; i++) {
      final v = obs[i];
      if (board[i] != EMPTY) continue;
      if (v == EMPTY) {
        wkm.remove(BLACK * 361 + i);
        wkm.remove(WHITE * 361 + i);
        hdm.remove(i);
        continue;
      }
      if (near[i] == t && !hdm.containsKey(i)) hdm[i] = t;
      for (final c in const [BLACK, WHITE]) {
        if (wkm.containsKey(c * 361 + i)) continue;
        var hit = v == c;
        if (!hit && st != null) {
          try {
            hit = st(i, c) >= prob;
          } catch (_) {
            hit = false;
          }
        }
        if (hit) wkm[c * 361 + i] = t;
      }
    }
  }

  void _commit(List<int> seq, List<int> nboard, int nturn, int? nko, Set<int> caps, double t, bool ambiguous,
      {bool amended = false}) {
    var b = board;
    var c = turn;
    int? k = ko;
    for (final at in seq) {
      _hist.add(Hist(b, c, k, Map<int, int>.of(linger)));
      final m = Move(c, at, t, estimated: ambiguous);
      m.amended = amended;
      m.hi = _seenT[at];
      m.lo = _emptyT[at] < m.hi ? _emptyT[at] : m.hi;
      final wk = _wk?[c * 361 + at];
      if (wk == null) {
        m.wk = m.hi;
      } else {
        final x = wk < m.hi ? wk : m.hi; // 파이썬 max(m.lo, min(m.hi, wk))
        m.wk = x > m.lo ? x : m.lo;
      }
      m.hd = _hd?[at];
      if (strength != null) {
        try {
          m.p = strength!(at, c);
        } catch (_) {
          m.p = 1.0;
        }
      }
      moves.add(m);
      final r = play(b, at, c, k)!;
      b = r.board;
      k = r.ko;
      if (k != null) {
        _kocells[at] = t;
        _kocells[k] = t;
      }
      c = other(c);
    }
    board = nboard;
    turn = nturn;
    ko = nko;
    if (!(seq.length == 1 && _fillUnseen())) _resort(seq.length);
    for (final cell in caps) {
      if (_filt[cell] != EMPTY) linger[cell] = _filt[cell];
    }
    if (lateOn('tfill_enabled')) _tfill();
  }

  /// 잠깐 놓였다 따먹힌 돌로 못 본 수 채우기(12-15 tf12, engine.py _tfill 을 그대로 옮김).
  /// 최근 '못 본 수'가 있으면 그 구간에 (1) 빈칸이던 자리에 두 장 이상 보였다 사라진 돌, (2) 판에 있던 돌인데 그 구간에
  /// 빈칸으로 보였다 다시 선 돌을 넣어 시간 조건(처음 보인 순서) + 바둑 규칙으로 못 본 수 없이 설명되는 순서를 찾는다. 답이 하나일 때만 바꾼다.
  bool _tfill() {
    final n = moves.length;
    final lo = math.max(0, math.max(_editIdx, n - 4)); // 파이썬은 -1 이 끝 수를 다시 볼 뿐이라 0 에서 멈춰도 같다
    int? k;
    for (var i = n - 1; i >= lo; i--) {
      if (moves[i].at < 0 && moves[i].edit == null) {
        k = i;
        break;
      }
    }
    if (k == null || k < 2) return false;
    if (!_tfTried.add((k, moves[k].t))) return false;
    final s = k - 1; // 못 본 수 바로 앞 수부터 다시 짠다
    for (var i = s; i < k; i++) {
      if (moves[i].at < 0 || moves[i].edit != null) return false;
    }
    final h0 = _hist[s];
    final b0 = h0.board, c0 = h0.turn, ko0 = h0.ko, l0 = h0.linger;
    final tA = s >= 1 ? moves[s - 1].t : 0.0;
    final tB = _now;
    final keep = [for (final m in moves.sublist(s)) if (m.at >= 0) m];
    if (keep.length > 3 || moves.sublist(s).any((m) => m.edit != null)) return false;
    bool kept(int x) => keep.any((m) => m.at == x);
    final cand = <int, double>{}; // 색*1000+칸 → 때 (파이썬 dict 순서 그대로)
    _sight.forEach((key, q) {
      final col = key ~/ 1000, x = key % 1000;
      if (b0[x] != EMPTY || board[x] != EMPTY || kept(x)) return;
      final w = [for (final s_ in q) if (tA <= s_ && s_ <= tB) s_];
      if (w.length >= 2) cand[col * 1000 + x] = w[0];
    });
    for (var x = 0; x < 361; x++) {
      final col = b0[x];
      if (col != EMPTY && board[x] == col && tA < _emptyT[x] && _emptyT[x] <= tB && !kept(x)) cand[col * 1000 + x] = _emptyT[x];
    }
    if (cand.length < 2 || cand.length > 12) return false;
    final items = cand.entries.toList();
    final sols = <(List<(double, int, int, int, Move?)>, int?)>[];
    for (final r in [2, 3, 4]) {
      if (r > items.length) break;
      final used = List<bool>.filled(items.length, false);
      final sub = <int>[];
      void tryOne() {
        for (var a = 0; a < r - 1; a++) {
          if (items[sub[a]].value > items[sub[a + 1]].value + 1.0) return; // 처음 보인 순서와 어긋나는 차례는 안 본다
        }
        // (때, 종류, 색, 칸, 남길 수) — 남길 수(0)와 넣을 돌(1)을 시각 순으로(같은 때·종류면 넣은 순서 그대로)
        final evs = <(double, int, int, int, Move?)>[
          for (final m in keep) (math.min(m.t, m.hi), 0, m.color, m.at, m),
        ];
        var tp = -1e9;
        for (final j in sub) {
          final e = items[j];
          if (e.value > tp) tp = e.value;
          evs.add((tp, 1, e.key ~/ 1000, e.key % 1000, null));
        }
        final idx = List<int>.generate(evs.length, (q) => q)
          ..sort((p, q) {
            final c = evs[p].$1.compareTo(evs[q].$1);
            if (c != 0) return c;
            final c2 = evs[p].$2.compareTo(evs[q].$2);
            return c2 != 0 ? c2 : p.compareTo(q);
          });
        final sorted = [for (final q in idx) evs[q]];
        var b = b0;
        var c = c0;
        int? kk = ko0;
        for (final e in sorted) {
          if (e.$3 != c) return;
          final rr = play(b, e.$4, c, kk);
          if (rr == null) return;
          b = rr.board;
          kk = rr.ko;
          c = other(c);
        }
        if (listEq(b, board) && c == turn) sols.add((sorted, kk));
      }

      void perm() {
        if (sub.length == r) {
          tryOne();
          return;
        }
        for (var j = 0; j < items.length; j++) {
          if (used[j]) continue;
          used[j] = true;
          sub.add(j);
          perm();
          sub.removeLast();
          used[j] = false;
        }
      }

      perm();
      if (sols.isNotEmpty) break;
    }
    if (sols.length != 1) return false;
    final (evs, kk) = sols[0];
    moves.removeRange(s, moves.length);
    _hist.removeRange(s, _hist.length);
    var b = b0;
    var c = c0;
    int? ko_ = ko0;
    for (final e in evs) {
      _hist.add(Hist(b, c, ko_, Map<int, int>.of(l0)));
      moves.add(e.$5 ?? Move(e.$3, e.$4, e.$1, estimated: true));
      final rr = play(b, e.$4, c, ko_)!;
      b = rr.board;
      ko_ = rr.ko;
      c = other(c);
    }
    ko = kk;
    skips--;
    tfills++;
    return true;
  }

  /// 일치 검사용 상태 요약
  String debugState() {
    final b = board.join();
    final mv = moves.map((m) => '${m.color}:${m.at}${m.estimated ? "e" : ""}${m.edit != null ? "E" : ""}').join(',');
    return '$state|$stuck|$turn|${ko ?? -1}|$b|$mv';
  }
}

/// itertools.permutations 와 같은 순서
Iterable<List<int>> _permutations(List<int> xs) sync* {
  final n = xs.length;
  if (n == 0) {
    yield [];
    return;
  }
  for (var i = 0; i < n; i++) {
    final rest = [...xs.sublist(0, i), ...xs.sublist(i + 1)];
    for (final p in _permutations(rest)) {
      yield [xs[i], ...p];
    }
  }
}
