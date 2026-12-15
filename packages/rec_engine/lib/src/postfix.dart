// 기록이 끝난 뒤 "못 본 수"를 바둑 규칙으로 채운다 (recorder/postfix.py 를 그대로 옮김)
import 'engine.dart';
import 'latecfg.dart';
import 'rules.dart';

const int WINDOW = 12;
const int MAXSEG = 5;

bool _unseen(Move m) => m.edit == null && m.at < 0;

bool _legal(List<Move> moves, List<int>? setupBoard) {
  var board = setupBoard != null ? List<int>.of(setupBoard) : List<int>.filled(361, EMPTY);
  int? ko;
  for (final m in moves) {
    if (m.edit != null) {
      final b = List<int>.of(board);
      for (final i in m.edit![0]) {
        b[i] = EMPTY;
      }
      for (final i in m.edit![1]) {
        b[i] = BLACK;
      }
      for (final i in m.edit![2]) {
        b[i] = WHITE;
      }
      board = b;
      ko = null;
      continue;
    }
    if (_unseen(m)) {
      ko = null;
      continue;
    }
    final r = play(board, m.at, m.color, ko);
    if (r == null) return false;
    board = r.board;
    ko = r.ko;
  }
  return true;
}

int _idx(List<Move> xs, Move m) {
  for (var i = 0; i < xs.length; i++) {
    if (identical(xs[i], m)) return i;
  }
  return -1;
}

bool _real(Move x) => x.edit == null && !_unseen(x);

bool _timely(List<Move> cand, List<Move> moved) {
  for (final m in moved) {
    final j = _idx(cand, m);
    Move? p, q;
    for (var i = j - 1; i >= 0; i--) {
      if (_real(cand[i])) {
        p = cand[i];
        break;
      }
    }
    for (var i = j + 1; i < cand.length; i++) {
      if (_real(cand[i])) {
        q = cand[i];
        break;
      }
    }
    if (p != null && m.hi < p.lo - 1.0) return false;
    if (q != null && m.lo > q.hi + 1.0) return false;
  }
  return true;
}

bool _strict(Move m, Move? p, Move? q) {
  if (p != null && (_unseen(p) || p.edit != null || m.lo < p.hi - 0.5)) return false;
  if (q != null && (_unseen(q) || q.edit != null || m.hi >= q.lo)) return false;
  return true;
}

Iterable<List<Move>> _perms(List<Move> xs) sync* {
  if (xs.isEmpty) {
    yield [];
    return;
  }
  for (var i = 0; i < xs.length; i++) {
    final rest = [...xs.sublist(0, i), ...xs.sublist(i + 1)];
    for (final p in _perms(rest)) {
      yield [xs[i], ...p];
    }
  }
}

// ── 늦게 확정된 돌 바로잡기(12-14, postfix.py _late_fix 를 그대로 옮김) ──

/// 이 돌이 판에 있었다는 가장 이른 증거(초). 근거 없이 만든 수는 무한대
double _first(Move m) {
  final hi = m.hi;
  final wk = m.wk, hd = m.hd;
  if (wk == null && hd == null && m.lo == hi && hi == m.t) return double.infinity;
  var out = hi;
  if (wk != null && hd != null && hd <= wk + lateNum('late_hand_slack')) {
    if (wk < out) out = wk;
  }
  final lo = m.lo;
  if (hd != null && 0 <= hd - lo && hd - lo <= lateNum('late_hand_gap')) {
    final h = hd + lateNum('late_hand_after');
    if (h < out) out = h;
  }
  return out;
}

double _lo(Move m) {
  if (m.wk == null && m.hd == null && m.lo == m.hi && m.hi == m.t) return double.negativeInfinity;
  return m.lo;
}

/// moves[a:b] 안에서 시간이 거꾸로인 쌍(앞에 적힌 x 가 빈칸으로 보일 때 뒤에 적힌 y 가 이미 판에 있었다)
Set<int> _badPairs(List<Move> moves, int a, int b, int Function(Move) id) {
  final out = <int>{};
  final seg = [for (var i = a; i < b; i++) if (_real(moves[i])) moves[i]];
  final margin = lateNum('late_margin_sec');
  for (var i = 0; i < seg.length; i++) {
    final x = seg[i];
    for (final y in seg.skip(i + 1)) {
      if (_first(y) < _lo(x) - margin) out.add(id(x) * 100000 + id(y));
    }
  }
  return out;
}

(List<Move>, int) _lateFix(List<Move> moves, List<int>? setupBoard) {
  if (!lateOn('late_enabled')) return (moves, 0);
  final ids = Map<Move, int>.identity();
  int id(Move m) => ids.putIfAbsent(m, () => ids.length);
  final margin = lateNum('late_margin_sec');
  var fixed = 0;
  for (var round = 0; round < lateInt('late_rounds'); round++) {
    var changed = false;
    for (var k = 0; k < moves.length; k++) {
      final y = moves[k];
      if (!_real(y)) continue;
      final fy = _first(y);
      var loK = k - lateInt('late_window') > 0 ? k - lateInt('late_window') : 0;
      for (var e = k - 1; e >= loK; e--) {
        if (moves[e].edit != null) {
          loK = e + 1;
          break;
        }
      }
      final after = [for (var j = loK; j < k; j++) if (_real(moves[j]) && fy < _lo(moves[j]) - margin) j];
      if (after.isEmpty) continue;
      final j0 = after.reduce((a, b) => a < b ? a : b);
      final c = y.color;
      final must = [for (var j = loK; j < k; j++) if (_real(moves[j]) && _first(moves[j]) < _lo(y) - margin) j];
      final loS = must.isNotEmpty ? must.reduce((a, b) => a > b ? a : b) + 1 : loK;
      final slots = [for (var j = loS; j <= j0; j++) if (moves[j].color == c && moves[j].edit == null) j];
      final cslots = [for (var j = loK; j <= k; j++) if (moves[j].color == c && moves[j].edit == null) j];
      final pad = lateInt('late_check_pad');
      final a = loK - pad > 0 ? loK - pad : 0;
      final b = k + pad + 1 < moves.length ? k + pad + 1 : moves.length;
      final bad0 = _badPairs(moves, a, b, id);
      final good = <String, List<Move>>{};
      for (final s_ in slots) {
        final inner = [for (final j in cslots) if (s_ <= j && j <= k) j];
        final occ = [for (final j in inner) moves[j]];
        // R: 돌리기
        final forms = <List<Move>>[
          [occ.last, ...occ.sublist(0, occ.length - 1)]
        ];
        // P: 사이의 못 본 수 하나를 y 가 채움
        for (var pi = 0; pi < inner.length - 1; pi++) {
          if (_unseen(moves[inner[pi]])) {
            final hole = Move(c, -1, y.t);
            hole.lo = hole.hi = y.t;
            forms.add([y, ...occ.sublist(0, pi), ...occ.sublist(pi + 1, occ.length - 1), hole]);
          }
        }
        for (final f in forms) {
          var cand = List<Move>.of(moves);
          for (var q = 0; q < inner.length && q < f.length; q++) {
            cand[inner[q]] = f[q];
          }
          // 비운 자리 옆이 반대 색 못 본 수면 둘 다 지운다
          if (_unseen(cand[k]) && !identical(cand[k], moves[k]) && _idx(moves, cand[k]) < 0) {
            for (final nb in [k + 1, k - 1]) {
              if (0 <= nb && nb < cand.length && _unseen(cand[nb]) && cand[nb].color != c && cand[nb].edit == null) {
                final lo = k < nb ? k : nb, hi = k > nb ? k : nb;
                cand = [...cand.sublist(0, lo), ...cand.sublist(hi + 1)];
                break;
              }
            }
          }
          if (!_legal(cand, setupBoard)) continue;
          final bad1 = _badPairs(cand, a, b < cand.length ? b : cand.length, id);
          if (!(bad1.length < bad0.length && bad0.containsAll(bad1))) continue;
          final yid = id(y);
          if (bad1.any((p) => p ~/ 100000 == yid || p % 100000 == yid)) continue;
          final key = cand.map((m) => _real(m) ? 'r${id(m)}' : 'u${m.color}').join(',');
          good.putIfAbsent(key, () => cand);
        }
      }
      if (good.length == 1) {
        moves = good.values.first;
        y.estimated = true;
        y.check = false;
        fixed++;
        changed = true;
        break;
      }
      y.check = lateOn('late_mark_check');
    }
    if (!changed) break;
  }
  return (moves, fixed);
}

(List<Move>, int) fillUnseen(List<Move> moves0, [List<int>? setupBoard]) {
  var moves = List<Move>.of(moves0);
  final late = _lateFix(moves, setupBoard);
  moves = late.$1;
  var fixed = late.$2;
  var u = 0;
  while (u < moves.length) {
    final mu = moves[u];
    if (!_unseen(mu)) {
      u++;
      continue;
    }
    final c = mu.color;
    var done = false;
    final end = moves.length < u + 1 + WINDOW ? moves.length : u + 1 + WINDOW;
    for (var mi = u + 1; mi < end; mi++) {
      final mm = moves[mi];
      if (mm.edit != null) break;
      if (mm.color != c || _unseen(mm)) continue;
      if (!mm.estimated && !_strict(mm, u > 0 ? moves[u - 1] : null, u + 1 < moves.length ? moves[u + 1] : null)) continue;
      final vend = moves.length < mi + 1 + MAXSEG + 1 ? moves.length : mi + 1 + MAXSEG + 1;
      for (var vi = mi + 1; vi < vend; vi++) {
        final mv = moves[vi];
        if (mv.edit != null) break;
        if (!(_unseen(mv) && mv.color != c)) continue;
        final seg = moves.sublist(mi + 1, vi);
        if (seg.any((s) => s.edit != null || _unseen(s))) break;
        final good = <List<Move>>[];
        for (final perm in _perms(seg)) {
          var bad = false;
          for (var k = 0; k < perm.length; k++) {
            if (perm[k].color != (k % 2 == 0 ? c : (BLACK + WHITE - c))) {
              bad = true;
              break;
            }
          }
          if (bad) continue;
          final cand = [...moves.sublist(0, u), mm, ...moves.sublist(u + 1, mi), ...perm, ...moves.sublist(vi + 1)];
          if (_legal(cand, setupBoard) && _timely(cand, [mm, ...perm])) good.add(cand);
        }
        if (good.length == 1) {
          mm.estimated = true;
          moves = good[0];
          fixed++;
          done = true;
        }
        break;
      }
      if (done) break;
    }
    if (!done) {
      final good = <(List<Move>, Move, Move)>[];
      for (var vi = u + 1; vi < end; vi++) {
        final mv = moves[vi];
        if (mv.edit != null) break;
        if (!(_unseen(mv) && mv.color != c)) continue;
        final mend = (moves.length - 1) < (u + 1 + WINDOW) ? moves.length - 1 : u + 1 + WINDOW;
        for (var mi = vi + 1; mi < mend; mi++) {
          final mm = moves[mi], mn = moves[mi + 1];
          if (mm.edit != null || mn.edit != null) break;
          if (mi != vi + 1) break;
          if ((mm.t - mv.t).abs() > 0.6 || (mn.t - mv.t).abs() > 0.6) break;
          if (mm.color != c || mn.color == c || _unseen(mm) || _unseen(mn)) continue;
          final cand = [...moves.sublist(0, u), mm, ...moves.sublist(u + 1, vi), mn, ...moves.sublist(vi + 1, mi), ...moves.sublist(mi + 2)];
          if (_legal(cand, setupBoard) && _timely(cand, [mm, mn])) good.add((cand, mm, mn));
        }
        break;
      }
      if (good.length == 1) {
        final (cand, mm, mn) = good[0];
        mm.estimated = true;
        mn.estimated = true;
        moves = cand;
        fixed++;
      }
    }
    u++;
  }
  // 넷째: 안 보인 패 되따냄 한 쌍
  var i = 1;
  while (i + 2 < moves.length) {
    final p = moves[i - 1], a = moves[i], b = moves[i + 1], q = moves[i + 2];
    if ([p, a, b, q].every(_real) && a.color != b.color && p.color == b.color && q.color == a.color && b.hi < a.lo - 0.5 && p.hi <= b.lo + 0.5) {
      int? koCell(int color) {
        final seen = <int, int>{};
        final from = i - 40 > 0 ? i - 40 : 0;
        for (final x in moves.sublist(from, i).reversed) {
          if (_real(x) && x.color == color) {
            seen[x.at] = (seen[x.at] ?? 0) + 1;
            if (seen[x.at]! >= 2) return x.at;
          }
        }
        return null;
      }

      final ka = koCell(a.color), kb = koCell(b.color);
      if (ka != null && kb != null) {
        final ma = Move(a.color, ka, p.t), mb = Move(b.color, kb, a.t);
        ma.estimated = mb.estimated = true;
        ma.lo = ma.hi = p.hi;
        mb.lo = mb.hi = a.hi;
        final cand = [...moves.sublist(0, i), ma, b, a, mb, ...moves.sublist(i + 2)];
        if (_legal(cand, setupBoard)) {
          moves = cand;
          fixed++;
          i += 4;
          continue;
        }
      }
    }
    i++;
  }
  // 다섯째
  i = 0;
  while (i + 2 < moves.length) {
    final a = moves[i], b = moves[i + 1], uu = moves[i + 2];
    if (_real(a) && _real(b) && _unseen(uu) && uu.color == a.color && b.color != a.color && b.hi < a.lo - 0.5) {
      final cand = [...moves.sublist(0, i), uu, b, a, ...moves.sublist(i + 3)];
      if (_legal(cand, setupBoard)) {
        moves = cand;
        fixed++;
        i += 3;
        continue;
      }
    }
    i++;
  }
  // 셋째
  i = 0;
  while (i + 1 < moves.length) {
    final a = moves[i], b = moves[i + 1];
    if (_unseen(a) && _unseen(b) && a.color != b.color && (a.t - b.t).abs() <= 0.6) {
      final cand = [...moves.sublist(0, i), ...moves.sublist(i + 2)];
      if (_legal(cand, setupBoard)) {
        moves = cand;
        fixed++;
        continue;
      }
    }
    i++;
  }
  return (moves, fixed);
}
