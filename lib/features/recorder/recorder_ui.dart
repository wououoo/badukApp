import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';

/// 바둑랩(web/src/styles/base.css) 색·크기를 그대로 옮긴 기록기 화면 공통값.
class Bl {
  Bl._();
  static const bg = Color(0xFFEEF0F3);
  static const card = Color(0xFFFFFFFF);
  static const soft = Color(0xFFF8FAFC);
  static const hover = Color(0xFFE9EDF2);
  static const line = Color(0xFFCFD6E0);
  static const ink = Color(0xFF0F172A);
  static const mute = Color(0xFF475569);
  static const ours = Color(0xFF2563EB);
  static const oursSoft = Color(0xFFEFF6FF);
  static const good = Color(0xFF059669);
  static const goodSoft = Color(0xFFECFDF5);
  static const bad = Color(0xFFDC2626);
  static const badSoft = Color(0xFFFEF2F2);
  static const warn = Color(0xFFD97706);
  static const warnSoft = Color(0xFFFFFBEB);
  static const wood = Color(0xFFE9C37E);
  static const woodLine = Color(0xFF6D4F1C);
  static const r = 14.0; // 카드 모서리
  static const rs = 10.0; // 버튼 모서리
  static const tnum = [FontFeature.tabularFigures()]; // 숫자 고정폭(바뀌어도 옆이 안 밀림)

  static BoxDecoration cardBox() => BoxDecoration(
        color: card,
        borderRadius: BorderRadius.circular(r),
        border: Border.all(color: line),
        boxShadow: const [
          BoxShadow(color: Color(0x0A0F172A), blurRadius: 2, offset: Offset(0, 1)),
          BoxShadow(color: Color(0x0F0F172A), blurRadius: 3, offset: Offset(0, 1)),
        ],
      );

  /// 바둑랩 .pill: 높이 24, 글자 13 600, 둥근 배지
  static Widget pill(String text, Color bg, Color fg) => Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
        child: Text(text, style: TextStyle(color: fg, fontSize: 13, fontWeight: FontWeight.w600)),
      );

  /// 12px 돌 표시(1px #334155 테두리)
  static Widget dot(bool black) => Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: black ? const Color(0xFF151515) : const Color(0xFFFAFAFA),
          border: Border.all(color: const Color(0xFF334155)),
        ),
      );
}

/// 판 둘레(칸 20단위 기준). 좌표 글자(A~T, 1~19)가 들어갈 만큼. 판 위 표시·터치 계산도 이 값을 쓴다
const double blMargin = 22;

/// 바둑랩 판(board/Board.tsx): 칸 20단위, 둘레 12, 나무색, 돌 그림자 없음.
/// numbers 가 있으면 돌 위에 수순 번호, last 는 마지막 수(번호 없을 때 작은 빈 원, 있을 때 빨간 고리).
class BlBoardPainter extends CustomPainter {
  final List<int> board; // 19*19, 0 빈칸 1 흑 2 백
  final List<int>? numbers;
  final int? lastAt;
  final int? lastNo;
  final Set<int>? checks; // 기록기 '확인 필요' 돌(12-14): 돌 오른쪽 위에 작은 주황 점
  BlBoardPainter(this.board, {this.numbers, this.lastAt, this.lastNo, this.checks});

  static const n = 19;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final k = s / (18 * 20 + 2 * blMargin); // 20단위 칸 + 둘레 12*2
    final o = blMargin * k;
    Offset at(int i) => Offset(o + (i % n) * 20 * k, o + (i ~/ n) * 20 * k);

    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & Size(s, s), Radius.circular(6 * k)),
        Paint()..color = const Color(0xFFE9C37E));
    final ln = Paint()
      ..color = const Color(0xFF6D4F1C)
      ..strokeWidth = (0.7 * k).clamp(0.6, 2.0);
    for (var i = 0; i < n; i++) {
      canvas.drawLine(Offset(o, o + i * 20 * k), Offset(o + 18 * 20 * k, o + i * 20 * k), ln);
      canvas.drawLine(Offset(o + i * 20 * k, o), Offset(o + i * 20 * k, o + 18 * 20 * k), ln);
    }
    // 좌표: 위·아래 A~T(I 빼고), 왼쪽·오른쪽 19~1(위가 19)
    const letters = 'ABCDEFGHJKLMNOPQRST';
    final cs = TextStyle(color: const Color(0xFF5A4015), fontSize: 8.5 * k, fontWeight: FontWeight.w700);
    void lab(String t, Offset c) {
      final tp = TextPainter(text: TextSpan(text: t, style: cs), textDirection: TextDirection.ltr)..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }
    final edge = o - 11 * k, far = o + 18 * 20 * k + 11 * k;
    for (var i = 0; i < n; i++) {
      final p = o + i * 20 * k;
      lab(letters[i], Offset(p, edge));
      lab(letters[i], Offset(p, far));
      lab('${n - i}', Offset(edge, p));
      lab('${n - i}', Offset(far, p));
    }
    for (final x in [3, 9, 15]) {
      for (final y in [3, 9, 15]) {
        canvas.drawCircle(at(y * n + x), 2.2 * k, Paint()..color = const Color(0xFF6D4F1C));
      }
    }
    final r = 9.4 * k;
    for (var i = 0; i < n * n; i++) {
      final c = board[i];
      if (c == 0) continue;
      canvas.drawCircle(at(i), r, Paint()..color = c == 1 ? const Color(0xFF151515) : const Color(0xFFFAFAFA));
      if (c == 2) {
        canvas.drawCircle(
            at(i),
            r,
            Paint()
              ..color = const Color(0xFF555555)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.6 * k);
      }
    }
    final nums = numbers;
    if (nums != null) {
      for (var i = 0; i < n * n; i++) {
        if (board[i] == 0 || nums[i] == 0) continue;
        final no = nums[i];
        final tp = TextPainter(
          text: TextSpan(
            text: '$no',
            style: TextStyle(
              color: board[i] == 1 ? Colors.white : const Color(0xFF111111),
              fontSize: (no >= 100 ? 7.0 : 8.5) * k,
              fontWeight: FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        tp.paint(canvas, at(i) - Offset(tp.width / 2, tp.height / 2));
      }
    }
    final la = lastAt;
    if (la != null && board[la] != 0) {
      if (nums != null) {
        canvas.drawCircle(
            at(la),
            10.6 * k,
            Paint()
              ..color = const Color(0xFFEF4444)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6 * k);
      } else {
        canvas.drawCircle(
            at(la),
            4 * k,
            Paint()
              ..color = board[la] == 1 ? Colors.white : Colors.black
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.6 * k);
      }
    }
    for (final i in checks ?? const <int>{}) {
      if (board[i] == 0) continue;
      final c = at(i) + Offset(6.6 * k, -6.6 * k);
      canvas.drawCircle(c, 3.0 * k, Paint()..color = Colors.white);
      canvas.drawCircle(c, 2.2 * k, Paint()..color = Bl.warn);
    }
  }

  @override
  bool shouldRepaint(covariant BlBoardPainter old) =>
      old.board != board || old.numbers != numbers || old.lastAt != lastAt || !setEquals(old.checks, checks);
}
