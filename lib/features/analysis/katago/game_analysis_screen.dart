import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/widgets/confirm_sheet.dart';
import '../../recorder/rec_app_config.dart';
import '../../recorder/recorder_api.dart';
import '../../recorder/recorder_busy.dart';
import '../../recorder/recorder_game_screen.dart' show Kifu, KMove, Position;
import '../../recorder/recorder_ui.dart';
import 'game_analysis.dart';

/// AI 분석 화면(12-13, 바둑랩 판 화면 방식).
///   판: 가능한 한 크게, 19줄 전체, 무엇으로도 덮지 않음. AI 표시(추천 수 + %p, 실수 테두리, 수순 번호)는 판 위에 그린다.
///   판 아래 한 줄: ⏮ ◀ [수] ▶ ⏭ · ◀실수 / 실수▶
///   그 아래 탭(고정 높이): 그래프 / 추천수 / 실수 목록
///   다시 분석·서버로 분석·리포트·링크·SGF 는 오른쪽 위 ⋮. 분석이 없을 때만 탭 자리에 큰 [분석 시작].
/// 데이터가 늘고 줄어도 줄 위치가 움직이지 않게 모든 줄은 고정 높이.
class GameAnalysisScreen extends StatefulWidget {
  const GameAnalysisScreen(
      {super.key,
      required this.gameId,
      required this.kifu,
      required this.title,
      required this.sgf,
      this.startAt = 0,
      this.onEdit,
      this.resultText,
      this.resultTag,
      this.onResult,
      this.onTrash});
  final String gameId;
  final String sgf;
  final Kifu kifu;
  final String title;
  final int startAt;

  /// 기보 목록에서 바로 열렸을 때(12-13): 더보기 '기보 편집' → 기존 기보 화면
  final VoidCallback? onEdit;

  /// 대국 결과(오른쪽 위 칩, 누르면 고치기). null 이면 안 보임
  final String? resultText;
  final String? resultTag;
  final VoidCallback? onResult;

  /// 더보기 '휴지통으로'(내 기보일 때만)
  final VoidCallback? onTrash;

  @override
  State<GameAnalysisScreen> createState() => _GameAnalysisScreenState();
}

const _navH = 64.0;
const _tabH = 48.0;
const _paneH = 150.0;

class _GameAnalysisScreenState extends State<GameAnalysisScreen> {
  final _an = PhoneAnalyzer.instance;
  GameAnalysis? _a;
  late int _at = widget.startAt.clamp(0, widget.kifu.moves.length);
  int _tab = 2; // 0 실수 목록 1 그래프 2 추천수
  Cand? _line; // 판 위에 번호로 보여 주는 추천 수순(null = 기보 그대로)

  Kifu get _k => widget.kifu;
  int get _n => _k.moves.length;
  bool get _mine => _an.gameId == widget.gameId;
  bool get _phoneOn => RecAppConfig.instance.feature('analysis_phone');
  bool get _serverOn => RecAppConfig.instance.feature('analysis_server');

  /// SGF 의 선수 이름(PB/PW). 없으면 흑/백
  String _name(String tag, String dflt) {
    final m = RegExp('$tag\\[((?:[^\\]\\\\]|\\\\.)*)\\]').firstMatch(widget.sgf);
    final v = m?.group(1)?.trim() ?? '';
    return v.isEmpty ? dflt : v;
  }

  late final _bName = _name('PB', '흑');
  late final _wName = _name('PW', '백');

  @override
  void initState() {
    super.initState();
    _an.addListener(_onAn);
    if (_mine && _an.current != null) _a = _an.current;
    PhoneAnalyzer.load(widget.gameId).then((a) {
      if (mounted && a != null && a.n == _n && _a == null) setState(() => _a = a);
    });
  }

  @override
  void dispose() {
    _an.removeListener(_onAn);
    super.dispose();
  }

  void _onAn() {
    if (!mounted) return;
    setState(() {
      if (_mine && _an.current != null) _a = _an.current;
    });
  }

  void _go(int m) => setState(() {
        _at = m.clamp(0, _n);
        _line = null;
      });

  /// 지금 장면에서 둘 차례(1 흑 2 백)
  /// 실수 장면: 둔 수 직전 국면에 '둔 수'와 '정수'를 함께 보인다
  bool get _rv => _at > 0 && _mistakeAt(_at) != null;
  int get _bt => _rv ? _at - 1 : _at; // 판·추천의 기준 장면

  int get _toPlay {
    if (_bt < _n) return _k.moves[_bt].color;
    return _n == 0 ? 1 : 3 - _k.moves[_n - 1].color;
  }

  List<Mistake> get _mistakes => _a == null ? const [] : PhoneAnalyzer.mistakes(_a!, _k);
  Mistake? _mistakeAt(int m) => _mistakes.where((x) => x.move == m).firstOrNull;

  /// 지금 장면의 추천 수(최대 3개, 둘 차례 기준 승률 0~1)
  List<Cand> get _cands => _a?.scene(_bt)?.cands.take(3).toList() ?? const [];
  double _forMe(double blackWr) => _toPlay == 1 ? blackWr : 1 - blackWr;

  String _pp(double v) => '${v.toStringAsFixed(1)}%p';
  double? _leadMe(Cand c) => c.lead == null ? null : (_toPlay == 1 ? c.lead! : -c.lead!);
  String _signed(double v) => '${v >= 0 ? '+' : '-'}${v.abs().toStringAsFixed(1)}';
  static String _comma(int v) => v.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');
  static const _sky = Color(0xFF38BDF8); // 바둑랩 추천 1순위
  static const _green = Color(0xFF22C55E); // 바둑랩 추천 2·3순위

  // ---------- 동작 ----------

  Future<void> _start({bool server = false, bool again = false}) async {
    if (again) {
      final ok = await showConfirm(context,
          title: server ? '서버로 다시 분석할까요?' : '다시 분석할까요?', message: '지금 결과를 지우고 처음부터 읽습니다', okText: '다시 분석');
      if (!ok || !mounted) return;
      await PhoneAnalyzer.forget(widget.gameId);
      if (!mounted) return;
      setState(() => _a = null);
    }
    if (server) {
      unawaited(_an.runServer(widget.gameId, _k, widget.sgf));
    } else {
      unawaited(_an.run(widget.gameId, _k));
    }
  }

  Future<void> _deepen() async {
    if (_a == null || _an.running) return;
    await _an.deepen(widget.gameId, _k, _at);
  }

  Future<void> _shareLink() async {
    String? url;
    try {
      url = (await RecorderApi.instance.game(widget.gameId)).liveUrl;
    } catch (_) {}
    if (!mounted) return;
    if (url == null) {
      await showNotice(context, title: '링크를 만들 수 없습니다', message: '인터넷 연결을 확인하거나 잠시 뒤 다시 해 주세요');
      return;
    }
    await Share.share('$url?m=$_at', subject: '${widget.title} · $_at수');
  }

  Future<void> _shareSgf() async {
    final d = await getTemporaryDirectory();
    final name = widget.title.replaceAll(RegExp(r'[\\/:*?"<>|\s]+'), '_');
    final f = File('${d.path}/${name.isEmpty ? widget.gameId : name}.sgf');
    await f.writeAsString(widget.sgf, flush: true);
    await Share.shareXFiles([XFile(f.path, mimeType: 'application/x-go-sgf')], subject: widget.title);
  }

  void _menu(String v) {
    switch (v) {
      case 'again':
        _start(again: true);
      case 'server':
        _start(server: true, again: _a != null);
      case 'report':
        _report();
      case 'deep':
        _deepen();
      case 'link':
        _shareLink();
      case 'edit':
        widget.onEdit?.call();
      case 'trash':
        widget.onTrash?.call();
      case 'sgf':
        _shareSgf();
    }
  }

  // ---------- 리포트 ----------

  Future<void> _report() async {
    final a = _a;
    if (a == null) return;
    final r = GameReport.of(a, _k);
    Widget side(int c) {
      final s = r.side[c]!;
      final h = s.hist;
      Widget cnt(String t, int v, Color col) => Expanded(
            child: Column(children: [
              Text('$v', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: col, fontFeatures: Bl.tnum)),
              const SizedBox(height: 2),
              Text(t, style: const TextStyle(fontSize: 12, color: Bl.mute)),
            ]),
          );
      return Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(color: Bl.soft, borderRadius: BorderRadius.circular(Bl.rs), border: Border.all(color: Bl.line)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            _StoneDot(c, size: 14),
            const SizedBox(width: 6),
            Text(c == 1 ? '흑' : '백', style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Bl.ink)),
            const Spacer(),
            Text('정확도 ', style: const TextStyle(fontSize: 13, color: Bl.mute)),
            Text(s.acc == null ? '-' : s.acc!.toStringAsFixed(1),
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Bl.ink, fontFeatures: Bl.tnum)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            cnt('좋은수', h[0] + h[1], Bl.good),
            cnt('보통', h[2] + h[3], Bl.mute),
            cnt('실수', h[4], Bl.warn),
            cnt('대실수', h[5], Bl.bad),
          ]),
        ]),
      );
    }

    final go = await showDialog<int>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '대국 리포트',
        single: true,
        okSecondary: true,
        okText: '닫기',
        onOk: () => Navigator.pop(ctx),
        content: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          side(1),
          const SizedBox(height: 8),
          side(2),
          const SizedBox(height: 14),
          const Text('가장 큰 실수', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Bl.ink)),
          const SizedBox(height: 6),
          if (r.worst.isEmpty) const Text('3%p 넘게 잃은 수가 없습니다', style: TextStyle(fontSize: 13, color: Bl.mute)),
          for (final w in r.worst)
            InkWell(
              onTap: () => Navigator.pop(ctx, w.move),
              child: SizedBox(
                height: 40,
                child: Row(children: [
                  _StoneDot(w.color, size: 14),
                  const SizedBox(width: 8),
                  Text('${w.move}수', style: const TextStyle(fontSize: 14, color: Bl.ink, fontFeatures: Bl.tnum)),
                  const Spacer(),
                  Text('−${_pp(w.drop * 100)}',
                      style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: w.drop >= GameReport.thresholds[3] ? Bl.bad : Bl.warn,
                          fontFeatures: Bl.tnum)),
                  const Icon(Icons.chevron_right, size: 18, color: Bl.mute),
                ]),
              ),
            ),
          const SizedBox(height: 6),
          const Text('정확도 = 100 × 0.9^(평균 잃은 승률 %p). 실수 15~30%p, 대실수 30%p 이상', style: TextStyle(fontSize: 11, color: Bl.mute)),
        ]),
      ),
    );
    if (go != null) _go(go);
  }

  // ---------- 판 ----------

  /// 판에 보일 국면과 번호: 추천 수순을 고르면 지금 장면 + 그 수순
  (Position, Map<int, int>) _position() {
    final line = _line;
    if (line == null) return (_k.position(_bt), const {});
    final base = _k.moves.take(_bt).toList();
    var color = _toPlay;
    final nums = <int, int>{};
    for (var i = 0; i < line.pv.length; i++) {
      final p = PhoneAnalyzer.fromGtp(line.pv[i]);
      base.add(p == null ? KMove(color, -1, -1) : KMove(color, p.$1, p.$2));
      if (p != null) nums[p.$2 * 19 + p.$1] = i + 1;
      color = 3 - color;
    }
    final pos = Kifu(_k.setup, base).position(base.length);
    nums.removeWhere((at, _) => pos.board[at] == 0); // 따낸 돌 자리 번호는 지움
    return (pos, nums);
  }

  Widget _board() {
    final (pos, nums) = _position();
    final marks = <_Mark>[];
    int? played, best;
    if (_rv && _line == null) {
      final mv = _k.moves[_at - 1];
      if (mv.x >= 0) played = mv.y * 19 + mv.x;
      final b = _cands.firstOrNull;
      final p = b == null ? null : PhoneAnalyzer.fromGtp(b.m);
      if (p != null) best = p.$2 * 19 + p.$1;
    } else if (_line == null) {
      final cs = _cands;
      for (var i = 0; i < cs.length; i++) {
        final p = PhoneAnalyzer.fromGtp(cs[i].m);
        if (p == null) continue;
        final l = _leadMe(cs[i]);
        marks.add(_Mark(p.$2 * 19 + p.$1, i == 0, '${(_forMe(cs[i].wr) * 100).round()}', l == null ? null : _signed(l)));
      }
    }
    final playedColor = _at > 0 ? _k.moves[_at - 1].color : 1;
    return GestureDetector(
      onHorizontalDragEnd: (d) {
        final v = d.primaryVelocity ?? 0;
        if (v < -200) _go(_at + 1);
        if (v > 200) _go(_at - 1);
      },
      child: LayoutBuilder(builder: (_, c) {
        final s = c.biggest.shortestSide;
        return Center(
          child: SizedBox(
            width: s,
            height: s,
            child: GestureDetector(
              // 정수·추천 수를 누르면 이어지는 수순을 판 위 번호로(다시 누르면 기보로)
              onTapUp: (d) {
                final k = s / (18 * 20 + 2 * blMargin);
                final x = ((d.localPosition.dx - blMargin * k) / (20 * k)).round(),
                    y = ((d.localPosition.dy - blMargin * k) / (20 * k)).round();
                if (x < 0 || x > 18 || y < 0 || y > 18) return;
                if (_line != null) {
                  setState(() => _line = null);
                  return;
                }
                for (final c in _cands) {
                  final p = PhoneAnalyzer.fromGtp(c.m);
                  if (p != null && p.$1 == x && p.$2 == y) {
                    setState(() => _line = c);
                    return;
                  }
                }
              },
              child: CustomPaint(
                painter: BlBoardPainter(pos.board, lastAt: _line == null && !_rv ? pos.lastAt : null, lastNo: _at),
                foregroundPainter: _MarkPainter(marks, nums, pos.board, played, playedColor, best),
              ),
            ),
          ),
        );
      }),
    );
  }

  // ---------- 줄들(모두 고정 높이) ----------

  /// 맨 위: ● 흑 이름 47% …… 53% 백 이름 ○, 그 아래 굵은 테두리 승률 막대(흑 왼쪽) + 가운데 형세 글(바둑랩 문구)
  Widget _top() {
    final s = _a?.scene(_at);
    final w = s?.wr;
    final lead = s?.lead;
    const pct = TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Bl.ink, fontFeatures: Bl.tnum);
    const nm = TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Bl.ink);
    final mid = lead == null
        ? (_mine && _an.running ? '읽는 중…' : '승률 없음')
        : (lead.abs() < 0.5 ? '비슷' : '${lead > 0 ? '흑' : '백'} +${lead.abs().toStringAsFixed(1)}집');
    return Container(
      height: 64,
      color: Bl.card,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Column(children: [
        SizedBox(
          height: 24,
          child: Row(children: [
            const _StoneDot(1, size: 16),
            const SizedBox(width: 6),
            Flexible(child: Text(_bName, maxLines: 1, overflow: TextOverflow.ellipsis, style: nm.copyWith(color: Bl.ours))),
            const SizedBox(width: 8),
            Text(w == null ? '-' : '${(w * 100).round()}%', maxLines: 1, softWrap: false, style: pct),
            const Spacer(),
            Text(w == null ? '-' : '${((1 - w) * 100).round()}%', maxLines: 1, softWrap: false, style: pct),
            const SizedBox(width: 8),
            Flexible(child: Text(_wName, maxLines: 1, overflow: TextOverflow.ellipsis, style: nm)),
            const SizedBox(width: 6),
            const _StoneDot(2, size: 16),
          ]),
        ),
        const SizedBox(height: 6),
        Container(
          height: 22,
          decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(6), border: Border.all(color: Bl.ink, width: 2)),
          clipBehavior: Clip.antiAlias,
          child: Stack(fit: StackFit.expand, children: [
            if (w != null)
              FractionallySizedBox(
                  alignment: Alignment.centerLeft, widthFactor: w.clamp(0.0, 1.0), child: Container(color: Bl.ink)),
            Center(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                color: Colors.white.withValues(alpha: 0.85),
                child: Text(mid,
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.ink, fontFeatures: Bl.tnum)),
              ),
            ),
          ]),
        ),
      ]),
    );
  }

  /// 판 바로 아래 한 줄: 왼쪽 'AI n회 읽음'(분석 중이면 진행, 실수 장면이면 둔 수·정수 범례), 오른쪽 ◀실수 / 실수▶
  Widget _info() {
    final a = _a;
    Widget left;
    if (_mine && _an.running) {
      final p = _an.progress;
      final t = p >= 0.98 && _an.totalSteps > 1 ? '마무리 중…' : '${_an.phase} ${(p * 100).toStringAsFixed(0)}%';
      left = Row(children: [
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: Bl.ink, fontWeight: FontWeight.w600, fontFeatures: Bl.tnum)),
            const SizedBox(height: 3),
            LinearProgressIndicator(value: _an.totalSteps == 0 ? null : p, minHeight: 3),
          ]),
        ),
        IconButton(tooltip: '멈추기', icon: const Icon(Icons.stop_circle_outlined, size: 22), onPressed: _an.cancel),
      ]);
    } else if (_rv && _line == null) {
      final mk = _mistakeAt(_at)!;
      Widget dot(Color c, {bool ring = false}) => Container(
          width: 11,
          height: 11,
          decoration: BoxDecoration(
              shape: BoxShape.circle, color: ring ? Colors.white : c, border: Border.all(color: c, width: ring ? 2 : 1)));
      const st = TextStyle(fontSize: 12, color: Bl.mute);
      left = Row(children: [
        _StoneDot(mk.color, size: 12),
        const SizedBox(width: 4),
        Text('−${_pp(mk.lossPp)}',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w700, color: mk.blunder ? Bl.bad : Bl.warn, fontFeatures: Bl.tnum)),
        const SizedBox(width: 8),
        dot(Bl.bad, ring: true),
        const SizedBox(width: 3),
        const Text('둔 수', style: st),
        const SizedBox(width: 6),
        dot(_sky),
        const SizedBox(width: 3),
        const Text('정수', style: st),
      ]);
    } else {
      String? msg = _mine ? _an.message : null;
      final s = a?.scene(_bt);
      left = Align(
        alignment: Alignment.centerLeft,
        child: msg != null || s == null
            ? Text(msg ?? (a == null ? RecAppConfig.instance.text('analysis_intro', '폰 안의 AI 로 모든 수를 읽습니다') : '아직 안 읽은 장면'),
                maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, color: Bl.mute))
            : Text.rich(
                TextSpan(children: [
                  const TextSpan(text: 'AI '),
                  TextSpan(text: _comma(s.visits), style: const TextStyle(fontWeight: FontWeight.w700, color: Bl.ink)),
                  const TextSpan(text: '회 읽음'),
                ]),
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(fontSize: 14, color: Bl.mute, fontFeatures: Bl.tnum)),
      );
    }
    final ms = [..._mistakes]..sort((x, y) => x.move.compareTo(y.move));
    final prev = ms.where((m) => m.move < _at).lastOrNull;
    final next = ms.where((m) => m.move > _at).firstOrNull;
    Widget jump(Mistake? m, bool left) => SizedBox(
          height: 36,
          child: OutlinedButton(
            style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 36),
                foregroundColor: Bl.ink,
                side: const BorderSide(color: Bl.line),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs)),
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            onPressed: m == null ? null : () => _go(m.move),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              if (left) const Icon(Icons.arrow_left, size: 18),
              if (m != null) ...[_StoneDot(m.color, size: 11), const SizedBox(width: 3)],
              const Text('실수', maxLines: 1, softWrap: false),
              if (!left) const Icon(Icons.arrow_right, size: 18),
            ]),
          ),
        );
    return Container(
      height: 48,
      color: Bl.bg,
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 0),
      child: Row(children: [
        Expanded(child: left),
        const SizedBox(width: 6),
        jump(prev, true),
        const SizedBox(width: 6),
        jump(next, false),
      ]),
    );
  }

  /// 넘기기 줄: 큰 버튼 ⏮ ◀ [수 / 전체] ▶ ⏭ + 깊게 봄
  Widget _nav() {
    Widget btn(IconData i, VoidCallback? f) => Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: OutlinedButton(
              style: OutlinedButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 52),
                  foregroundColor: Bl.ink,
                  side: const BorderSide(color: Bl.line),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs))),
              onPressed: f,
              child: Icon(i, size: 26),
            ),
          ),
        );
    final deepOk = _a != null && _phoneOn && !_an.running && !RecorderBusy.busy;
    final deepDone = _a?.deep[_bt] != null && (_a!.deep[_bt]!.visits >= GameAnalysis.visits2);
    return Container(
      height: _navH,
      color: Bl.card,
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
      child: Row(children: [
        btn(Icons.skip_previous, _at > 0 ? () => _go(0) : null),
        btn(Icons.arrow_left, _at > 0 ? () => _go(_at - 1) : null),
        // 수 번호는 절대 줄바꿈 안 함(좁으면 글자만 줄임)
        SizedBox(
          width: 60,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('$_at',
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: Bl.ink, fontFeatures: Bl.tnum)),
              Text('/ $_n',
                  maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 12, color: Bl.mute, fontFeatures: Bl.tnum)),
            ]),
          ),
        ),
        btn(Icons.arrow_right, _at < _n ? () => _go(_at + 1) : null),
        btn(Icons.skip_next, _at < _n ? () => _go(_n) : null),
        const SizedBox(width: 3),
        SizedBox(
          width: 92,
          height: 52,
          child: FilledButton(
            style: appPrimaryButton().copyWith(
                padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 6)),
                minimumSize: const WidgetStatePropertyAll(Size(0, 52))),
            onPressed: deepOk ? _deepen : null,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const Text('깊게 봄', maxLines: 1, softWrap: false, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                if (deepDone) ...[const SizedBox(width: 2), const Icon(Icons.check, size: 18)],
              ]),
            ),
          ),
        ),
      ]),
    );
  }

  /// 맨 아래 탭: 실수 N / 그래프 / 추천수 / 더보기
  Widget _tabs() {
    final n = _mistakes.length;
    Widget tab(int i, Widget child) => Expanded(
          child: InkWell(
            onTap: i < 0 ? _more : () => setState(() => _tab = i),
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: _tab == i ? Bl.oursSoft : null,
                border: Border.all(color: _tab == i ? Bl.ours : Colors.transparent),
              ),
              child: child,
            ),
          ),
        );
    TextStyle st(int i) => TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: _tab == i ? Bl.ours : Bl.ink);
    return Container(
      height: _tabH,
      decoration: const BoxDecoration(color: Bl.card, border: Border(top: BorderSide(color: Bl.line))),
      child: Row(children: [
        tab(
            0,
            Text.rich(
                TextSpan(children: [
                  const TextSpan(text: '실수 '),
                  TextSpan(text: '$n', style: const TextStyle(color: Bl.bad)),
                ]),
                maxLines: 1,
                softWrap: false,
                style: st(0).copyWith(fontFeatures: Bl.tnum))),
        tab(1, Text('그래프', style: st(1))),
        tab(2, Text('추천수', style: st(2))),
        tab(-1, Text('더보기', style: st(-1))),
      ]),
    );
  }

  /// 더보기: 리포트·다시 분석·서버로 분석·링크·SGF
  Future<void> _more() async {
    final a = _a;
    final free = !_an.running && !RecorderBusy.busy;
    final items = <(String, String)>[
      if (a != null) ('report', '대국 리포트'),
      if (a != null && _phoneOn && free) ('again', a.done ? '다시 분석' : '이어서 분석'),
      if (_serverOn && free) ('server', '서버로 분석'),
      if (RecAppConfig.instance.feature('share_link')) ('link', '이 수 링크 공유'),
      ('sgf', 'SGF 받기'),
      if (widget.onEdit != null) ('edit', '기보 편집(수순·흑백·이름·결과 고치기)'),
      if (widget.onTrash != null) ('trash', '휴지통으로'),
    ];
    final i = await showChoices(context, title: '더보기', choices: [for (final x in items) x.$2], cancelText: '닫기');
    if (i != null && mounted) _menu(items[i].$1);
  }

  Widget _pane() {
    final a = _a;
    if (a == null) {
      final running = _mine && _an.running;
      final busy = RecorderBusy.busy;
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (_phoneOn)
              FilledButton.icon(
                style: appPrimaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 56))),
                icon: const Icon(Icons.insights_outlined),
                onPressed: (busy || running) ? null : () => _start(),
                label:
                    Text(busy ? '녹화 중에는 분석할 수 없습니다' : '분석 시작', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            if (!_phoneOn && _serverOn)
              FilledButton.icon(
                style: appPrimaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 56))),
                icon: const Icon(Icons.cloud_outlined),
                onPressed: running ? null : () => _start(server: true),
                label: const Text('서버로 분석 시작', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            if (!_phoneOn && !_serverOn)
              const Text('지금은 AI 분석을 쓸 수 없습니다', textAlign: TextAlign.center, style: TextStyle(color: Bl.mute)),
          ]),
        ),
      );
    }
    switch (_tab) {
      case 1:
        return LayoutBuilder(builder: (_, c) {
          void hit(Offset p) => _go(((p.dx / c.maxWidth) * _n).round());
          return GestureDetector(
            onTapDown: (d) => hit(d.localPosition),
            onHorizontalDragUpdate: (d) => hit(d.localPosition),
            child: CustomPaint(size: Size(c.maxWidth, c.maxHeight), painter: _GraphPainter(a, _k, _at, _mistakes)),
          );
        });
      case 2:
        return _candPane();
      default:
        return _mistakePane();
    }
  }

  Widget _candPane() {
    final cs = _a?.scene(_bt)?.cands.take(5).toList() ?? const <Cand>[];
    if (cs.isEmpty) {
      return const Center(child: Text('이 장면은 아직 안 읽었습니다', style: TextStyle(fontSize: 13, color: Bl.mute)));
    }
    return ListView.separated(
      itemCount: cs.length,
      separatorBuilder: (_, __) => const Divider(height: 1, color: Bl.line),
      itemBuilder: (_, i) {
        final c = cs[i];
        final sel = _line?.m == c.m;
        final l = _leadMe(c);
        return InkWell(
          onTap: () => setState(() => _line = sel ? null : c),
          child: Container(
            height: 52,
            color: sel ? Bl.oursSoft : null,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: i == 0 ? Bl.ours : Bl.mute),
                child: Text('${i + 1}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: Colors.white)),
              ),
              const SizedBox(width: 14),
              SizedBox(
                  width: 56,
                  child: Text(c.m,
                      maxLines: 1,
                      softWrap: false,
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Bl.ink))),
              const SizedBox(width: 8),
              Expanded(
                child: Text('승률 ${(_forMe(c.wr) * 100).round()}%',
                    maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 17, color: Bl.ink, fontFeatures: Bl.tnum)),
              ),
              if (l != null)
                Text('${_signed(l)}집',
                    maxLines: 1, softWrap: false, style: const TextStyle(fontSize: 17, color: Bl.ink, fontFeatures: Bl.tnum)),
            ]),
          ),
        );
      },
    );
  }

  Widget _mistakePane() {
    final a = _a!;
    final ms = _mistakes;
    if (!a.pass2Planned || ms.isEmpty) {
      return Center(
          child: Text(a.pass2Planned ? '${GameAnalysis.mistakePp.toStringAsFixed(0)}%p 이상 떨어진 수가 없습니다' : '실수는 분석이 끝나면 나옵니다',
              style: const TextStyle(fontSize: 13, color: Bl.mute)));
    }
    Widget col(int c) {
      final list = ms.where((m) => m.color == c).toList();
      return Expanded(
        child: Column(children: [
          SizedBox(
            height: 30,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              _StoneDot(c, size: 12),
              const SizedBox(width: 6),
              Text('${c == 1 ? '흑' : '백'} ${list.length}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.ink, fontFeatures: Bl.tnum)),
            ]),
          ),
          Expanded(
            child: ListView.builder(
              itemExtent: 34,
              itemCount: list.length,
              itemBuilder: (_, i) {
                final m = list[i];
                final cur = m.move == _at;
                final col = m.blunder ? Bl.bad : Bl.warn;
                return InkWell(
                  onTap: () => _go(m.move),
                  child: Container(
                    margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: m.blunder ? Bl.badSoft : Bl.warnSoft,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: cur ? Bl.ink : col, width: cur ? 2 : 1),
                    ),
                    child: Row(children: [
                      _StoneDot(m.color, size: 12),
                      const SizedBox(width: 6),
                      Text('${m.move}수', style: const TextStyle(fontSize: 13, color: Bl.ink, fontFeatures: Bl.tnum)),
                      const Spacer(),
                      Text('−${_pp(m.lossPp)}',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: col, fontFeatures: Bl.tnum)),
                    ]),
                  ),
                );
              },
            ),
          ),
        ]),
      );
    }

    return Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [col(1), Container(width: 1, color: Bl.line), col(2)]);
  }

  @override
  Widget build(BuildContext context) {
    final a = _a;
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
        backgroundColor: Bl.card,
        foregroundColor: Bl.ink,
        elevation: 0,
        titleSpacing: 0,
        title: Text(widget.title,
            maxLines: 1, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        actions: [
          if (widget.resultText != null)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: widget.onResult,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 140),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(color: Bl.badSoft, borderRadius: BorderRadius.circular(16)),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(widget.resultText!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.bad)),
                    if ((widget.resultTag ?? '').isNotEmpty)
                      Text(widget.resultTag!,
                          maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 10, color: Bl.ours)),
                  ]),
                ),
              ),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(children: [
          _top(),
          Expanded(child: _board()),
          _info(),
          Container(height: _paneH, color: Bl.card, child: _pane()),
          _nav(),
          if (a != null) _tabs() else const SizedBox(height: _tabH),
        ]),
      ),
    );
  }
}

/// 흑/백 작은 돌
class _StoneDot extends StatelessWidget {
  const _StoneDot(this.color, {this.size = 12});
  final int color;
  final double size;
  @override
  Widget build(BuildContext context) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: color == 1 ? Bl.ink : Colors.white,
          border: Border.all(color: Bl.ink, width: 1),
        ),
      );
}

class _Mark {
  const _Mark(this.at, this.best, this.wr, this.lead);
  final int at;
  final bool best;
  final String wr; // 둘 차례 승률(큰 숫자)
  final String? lead; // 둘 차례 집 차이(작은 숫자)
}

/// 판 위 표시(칸 계산은 BlBoardPainter 와 같다): 추천 수 원 + 글(1순위 = 둘 차례 승률 %, 나머지 = 1순위보다 −%p),
/// 실수·블런더는 둔 돌에 색 테두리, 추천 수순은 돌 위 번호
class _MarkPainter extends CustomPainter {
  _MarkPainter(this.marks, this.nums, this.board, this.played, this.playedColor, this.best);
  final List<_Mark> marks;
  final Map<int, int> nums;
  final List<int> board;
  final int? played; // 실수 장면: 실제 둔 수(직전 국면 위에 반투명 돌 + 빨간 테두리·X)
  final int playedColor;
  final int? best; // 실수 장면: 정수(AI 1순위)

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final k = s / (18 * 20 + 2 * blMargin);
    final o = blMargin * k;
    Offset at(int i) => Offset(o + (i % 19) * 20 * k, o + (i ~/ 19) * 20 * k);
    void text(String t, Offset c, Color col, double fs) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: TextStyle(fontSize: fs, fontWeight: FontWeight.w700, color: col, height: 1)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }

    for (final m in marks.reversed) {
      final c = at(m.at);
      canvas.drawCircle(c, 9.6 * k, Paint()..color = m.best ? _GameAnalysisScreenState._sky : _GameAnalysisScreenState._green);
      canvas.drawCircle(
          c,
          9.6 * k,
          Paint()
            ..color = Bl.ink.withValues(alpha: 0.5)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.8 * k);
      if (m.lead == null) {
        text(m.wr, c, Bl.ink, 9 * k);
      } else {
        text(m.wr, c - Offset(0, 2.6 * k), Bl.ink, 8 * k);
        text(m.lead!, c + Offset(0, 4.4 * k), Bl.ink, 4.6 * k);
      }
    }
    void label(String t, Offset c, Color bg) {
      final tp = TextPainter(
          text:
              TextSpan(text: t, style: TextStyle(fontSize: 7.5 * k, fontWeight: FontWeight.w700, color: Colors.white, height: 1)),
          textDirection: TextDirection.ltr)
        ..layout();
      // 돌 아래쪽(판 끝이면 위쪽)에 작은 꼬리표
      var top = c.dy + 10.5 * k;
      if (top + tp.height + 3 * k > size.height) top = c.dy - 10.5 * k - tp.height - 3 * k;
      final r = RRect.fromRectAndRadius(
          Rect.fromLTWH(c.dx - tp.width / 2 - 3 * k, top, tp.width + 6 * k, tp.height + 3 * k), Radius.circular(3 * k));
      canvas.drawRRect(r, Paint()..color = bg);
      tp.paint(canvas, Offset(c.dx - tp.width / 2, top + 1.5 * k));
    }

    final b = best, pl = played;
    if (pl != null) {
      final c = at(pl);
      canvas.drawCircle(c, 9.4 * k, Paint()..color = (playedColor == 1 ? Bl.ink : Colors.white).withValues(alpha: 0.55));
      final red = Paint()
        ..color = Bl.bad
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4 * k;
      canvas.drawCircle(c, 10 * k, red);
      final d = 4.5 * k;
      canvas.drawLine(c + Offset(-d, -d), c + Offset(d, d), red);
      canvas.drawLine(c + Offset(-d, d), c + Offset(d, -d), red);
      label('둔 수', c, Bl.bad);
    }
    if (b != null && b != pl) {
      final c = at(b);
      canvas.drawCircle(c, 9.4 * k, Paint()..color = Bl.ours);
      text('정', c, Colors.white, 9 * k);
      label('정수', c, Bl.ours);
    }
    for (final e in nums.entries) {
      text('${e.value}', at(e.key), board[e.key] == 1 ? Colors.white : Bl.ink, (e.value > 9 ? 8.5 : 10) * k);
    }
  }

  @override
  bool shouldRepaint(covariant _MarkPainter o) => true;
}

/// 승률 그래프: 흑 승률 선, 50% 가운데 줄, 실수 점(블런더 빨강·실수 주황), 지금 수 세로줄
class _GraphPainter extends CustomPainter {
  _GraphPainter(this.a, this.k, this.at, this.ms);
  final GameAnalysis a;
  final Kifu k;
  final int at;
  final List<Mistake> ms;

  @override
  void paint(Canvas canvas, Size size) {
    final n = k.moves.length;
    if (n == 0) return;
    const pad = 10.0;
    double x(int i) => i / n * size.width;
    double y(double w) => pad + (1 - w) * (size.height - 2 * pad);
    canvas.drawLine(Offset(0, y(0.5)), Offset(size.width, y(0.5)), Paint()..color = Bl.line);
    final path = Path();
    var started = false;
    final fill = Path()..moveTo(0, y(0.5));
    for (var i = 0; i <= n; i++) {
      final w = a.wr(i);
      if (w == null) continue;
      if (!started) {
        path.moveTo(x(i), y(w));
        started = true;
      } else {
        path.lineTo(x(i), y(w));
      }
      fill.lineTo(x(i), y(w));
    }
    fill
      ..lineTo(size.width, y(0.5))
      ..close();
    canvas.drawPath(fill, Paint()..color = Bl.ink.withValues(alpha: 0.08));
    canvas.drawPath(
        path,
        Paint()
          ..color = Bl.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6);
    for (final m in ms) {
      final w = a.wr(m.move);
      if (w == null) continue;
      final c = Offset(x(m.move), y(w));
      canvas.drawCircle(c, 4.5, Paint()..color = m.color == 1 ? Bl.ink : Colors.white);
      canvas.drawCircle(
          c,
          4.5,
          Paint()
            ..color = m.blunder ? Bl.bad : Bl.warn
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }
    canvas.drawLine(
        Offset(x(at), 0),
        Offset(x(at), size.height),
        Paint()
          ..color = Bl.ours
          ..strokeWidth = 1.5);
    final tp = TextPainter(
        text: const TextSpan(text: '흑 승률', style: TextStyle(fontSize: 10, color: Bl.mute)), textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, const Offset(4, 2));
  }

  @override
  bool shouldRepaint(covariant _GraphPainter o) => true;
}
