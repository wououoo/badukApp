// 바둑 규칙: 돌 놓기, 따내기, 자충수 금지, 단순 패. (recorder/rules.py 를 그대로 옮김)
// 판은 길이 361 의 목록. 0 빈칸, 1 흑, 2 백. 칸 번호 = 줄*19 + 칸.
import 'py.dart';

const int N = 19;
const int EMPTY = 0, BLACK = 1, WHITE = 2;
const int OCCLUDED = 3; // 관찰에서만 쓰는 값: 손·팔에 가려 안 보임

int other(int c) => 3 - c;

final List<List<int>> NB = List.generate(N * N, (i) {
  final r = i ~/ N, c = i % N;
  final a = <int>[];
  if (r > 0) a.add(i - N);
  if (r < N - 1) a.add(i + N);
  if (c > 0) a.add(i - 1);
  if (c < N - 1) a.add(i + 1);
  return a;
}, growable: false);

/// i 가 속한 돌 무리(파이썬 set 순서 그대로)와 활로 유무
(PySet, bool) group(List<int> board, int i) {
  final color = board[i];
  final seen = PySet()..add(i);
  final stack = <int>[i];
  var libs = false;
  while (stack.isNotEmpty) {
    final x = stack.removeLast();
    for (final y in NB[x]) {
      final v = board[y];
      if (v == EMPTY) {
        libs = true;
      } else if (v == color && !seen.contains(y)) {
        seen.add(y);
        stack.add(y);
      }
    }
  }
  return (seen, libs);
}

class PlayR {
  final List<int> board;
  final Set<int> captured;
  final int? ko;
  PlayR(this.board, this.captured, this.ko);
}

/// color 가 i 에 둔 결과. 둘 수 없으면 null.
PlayR? play(List<int> board, int i, int color, int? ko) {
  if (board[i] != EMPTY || i == ko) return null;
  final b = List<int>.of(board);
  b[i] = color;
  final captured = <int>{};
  for (final y in NB[i]) {
    if (b[y] == other(color) && !captured.contains(y)) {
      final (g, libs) = group(b, y);
      if (!libs) captured.addAll(g);
    }
  }
  for (final y in captured) {
    b[y] = EMPTY;
  }
  final (g, libs) = group(b, i);
  if (!libs) return null; // 자충수
  int? newKo;
  if (captured.length == 1 && g.length == 1) newKo = captured.first;
  return PlayR(List<int>.unmodifiable(b), captured, newKo);
}

String name(int? i) {
  if (i == null || i < 0) return 'pass';
  final r = i ~/ N, c = i % N;
  return 'ABCDEFGHJKLMNOPQRST'[c] + (N - r).toString();
}
