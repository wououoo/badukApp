/// 사진으로 계가(12-14) 계산부. 플러터 없이 도는 순수 Dart(데스크톱 검증에서 그대로 부른다).
///
/// - 판: 361 칸, 0 빈칸 1 흑 2 백. 칸 번호 = 줄*19 + 칸(위에서부터).
/// - ownership: 361 칸, 흑 +1 ~ 백 -1(KataGo reportAnalysisWinratesAs BLACK).
/// - 죽은 돌을 들어낸 판에서 빈 영역을 채워 본다. 한 색 돌에만 닿은 영역은 그 색 집,
///   두 색이 다 닿은(공배가 남은) 영역은 칸마다 ownership 이 [ownThr] 이상인 쪽 집.
/// - 따낸 돌을 알면(기록기 판) 한국식: 집 + 사석(죽은 돌) + 따낸 돌, 덤 [komi].
///   모르면(사진만) 면적식: 판 위 산 돌 + 집, 덤 [komi](서버 area_komi).
library;

const int _n = 19;

List<int> _nbs(int p) {
  final x = p % _n, y = p ~/ _n;
  return [if (x > 0) p - 1, if (x < _n - 1) p + 1, if (y > 0) p - _n, if (y < _n - 1) p + _n];
}

/// p 에 있는 돌과 이어진 같은 색 돌 전부
Set<int> stoneGroup(List<int> board, int p) {
  final c = board[p];
  final seen = <int>{p};
  if (c == 0) return seen;
  final st = [p];
  while (st.isNotEmpty) {
    final q = st.removeLast();
    for (final r in _nbs(q)) {
      if (board[r] == c && seen.add(r)) st.add(r);
    }
  }
  return seen;
}

/// ownership 으로 죽은 돌을 고른다. 흑 돌은 ownership <= -thr, 백 돌은 >= thr 이면 죽음.
/// 이어진 돌은 함께 판단한다(무리 평균).
Set<int> deadFromOwnership(List<int> board, List<double> own, double thr) {
  final dead = <int>{};
  final done = <int>{};
  for (var i = 0; i < _n * _n; i++) {
    if (board[i] == 0 || done.contains(i)) continue;
    final g = stoneGroup(board, i);
    done.addAll(g);
    final avg = g.fold<double>(0, (s, p) => s + own[p]) / g.length;
    if (board[i] == 1 ? avg <= -thr : avg >= thr) dead.addAll(g);
  }
  return dead;
}

class ScoreResult {
  ScoreResult({
    required this.terr,
    required this.blackTerr,
    required this.whiteTerr,
    required this.blackAlive,
    required this.whiteAlive,
    required this.deadBlack,
    required this.deadWhite,
    required this.capB,
    required this.capW,
    required this.korean,
    required this.komi,
    required this.black,
    required this.white,
  });

  /// 칸마다 집 주인(0 없음, 1 흑, 2 백). 죽은 돌 자리도 집으로 들어간다
  final List<int> terr;
  final int blackTerr, whiteTerr, blackAlive, whiteAlive, deadBlack, deadWhite;

  /// 대국 중 따낸 돌(흑이 따낸 백 돌 수 / 백이 따낸 흑 돌 수). 사진만이면 0
  final int capB, capW;
  final bool korean;
  final double komi;

  /// 덤 빼기 전 흑·백 점수
  final double black, white;

  /// 흑 - 백 - 덤(+ 흑 승)
  double get diff => black - white - komi;

  /// "흑 3.5집 승" / "백 0.5집 승" / "빅"
  String get text {
    final d = diff;
    if (d.abs() < 1e-9) return '빅';
    final v = d.abs();
    final s = v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
    return '${d > 0 ? '흑' : '백'} $s집 승';
  }

  Map<String, dynamic> toJson() => {
        'korean': korean, 'komi': komi, 'black': black, 'white': white, 'diff': diff, 'text': text,
        'bTerr': blackTerr, 'wTerr': whiteTerr, 'bAlive': blackAlive, 'wAlive': whiteAlive,
        'deadB': deadBlack, 'deadW': deadWhite, 'capB': capB, 'capW': capW,
      };
}

/// 계가. [capB]·[capW] 를 주면 한국식(따낸 돌 앎), 없으면 면적식.
ScoreResult scoreBoard(List<int> board, Set<int> dead,
    {List<double>? own, double ownThr = 0.6, int? capB, int? capW, double komi = 6.5}) {
  final korean = capB != null && capW != null;
  // 죽은 돌을 들어낸 판
  final live = [for (var i = 0; i < _n * _n; i++) dead.contains(i) ? 0 : board[i]];
  final terr = List<int>.filled(_n * _n, 0);
  final seen = List<bool>.filled(_n * _n, false);
  for (var i = 0; i < _n * _n; i++) {
    if (live[i] != 0 || seen[i]) continue;
    final region = <int>[i];
    seen[i] = true;
    var touchB = false, touchW = false;
    for (var k = 0; k < region.length; k++) {
      for (final q in _nbs(region[k])) {
        final v = live[q];
        if (v == 0) {
          if (!seen[q]) {
            seen[q] = true;
            region.add(q);
          }
        } else if (v == 1) {
          touchB = true;
        } else {
          touchW = true;
        }
      }
    }
    if (touchB != touchW) {
      final c = touchB ? 1 : 2;
      for (final p in region) {
        terr[p] = c;
      }
    } else if (touchB && touchW && own != null) {
      for (final p in region) {
        if (own[p] >= ownThr) {
          terr[p] = 1;
        } else if (own[p] <= -ownThr) {
          terr[p] = 2;
        }
      }
    }
  }
  var bt = 0, wt = 0, ba = 0, wa = 0, db = 0, dw = 0;
  for (var i = 0; i < _n * _n; i++) {
    if (terr[i] == 1) bt++;
    if (terr[i] == 2) wt++;
    if (live[i] == 1) ba++;
    if (live[i] == 2) wa++;
    if (dead.contains(i) && board[i] == 1) db++;
    if (dead.contains(i) && board[i] == 2) dw++;
  }
  final double black, white;
  if (korean) {
    black = (bt + dw + capB).toDouble();
    white = (wt + db + capW).toDouble();
  } else {
    black = (bt + ba).toDouble();
    white = (wt + wa).toDouble();
  }
  return ScoreResult(
      terr: terr, blackTerr: bt, whiteTerr: wt, blackAlive: ba, whiteAlive: wa, deadBlack: db, deadWhite: dw,
      capB: capB ?? 0, capW: capW ?? 0, korean: korean, komi: komi, black: black, white: white);
}
