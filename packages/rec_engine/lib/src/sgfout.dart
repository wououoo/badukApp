// 기보(SGF) 쓰기 (recorder/sgfout.py 를 그대로 옮김)
import 'engine.dart';
import 'rules.dart';

String _c(int i) => String.fromCharCode(97 + i % 19) + String.fromCharCode(97 + i ~/ 19);

String sgf(List<Move> moves, [List<int> setup = const [], List<int>? board]) {
  final s = StringBuffer('(;GM[1]FF[4]SZ[19]KM[6.5]RU[Korean]');
  for (final (tag, col) in [('AB', BLACK), ('AW', WHITE)]) {
    final cells = [for (final i in setup) if ((board != null ? board[i] : BLACK) == col) i];
    if (cells.isNotEmpty) s.write(tag + cells.map((i) => '[${_c(i)}]').join());
  }
  String cc(List<int> cells) => cells.map((i) => '[${_c(i)}]').join();
  for (final m in moves) {
    if (m.edit != null) {
      s.write(';');
      final tags = ['AE', 'AB', 'AW'];
      for (var k = 0; k < 3; k++) {
        if (m.edit![k].isNotEmpty) s.write(tags[k] + cc(m.edit![k]));
      }
      s.write('C[board corrected]');
      continue;
    }
    if (m.at < 0) {
      s.write(';${m.color == BLACK ? "B" : "W"}[]C[unseen move]');
      continue;
    }
    s.write(';${m.color == BLACK ? "B" : "W"}[${_c(m.at)}]');
    if (m.guess) {
      s.write('C[guessed point]');
    } else if (m.check) {
      s.write('C[check needed]'); // 늦게 확정된 돌인데 시간·규칙으로 자리를 못 정했다(12-14)
    }
  }
  s.write(')');
  return s.toString();
}
