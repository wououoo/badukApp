import 'dart:async';

import 'package:flutter/material.dart';
import '../../core/widgets/confirm_sheet.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import '../analysis/katago/game_analysis.dart' show PhoneAnalyzer;
import '../analysis/katago/game_analysis_screen.dart';
import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_log.dart';
import 'recorder_busy.dart';
import 'recorder_tour.dart';
import 'recorder_ui.dart';
import 'score/score_screen.dart';

/// 기록한 대국을 바둑판으로 다시 보기 — 바둑랩 한 판 보기(areas/game/OnePage) 구성을 따른다.
/// 세로 한 줄 고정: 선수 줄 / 판 / 상태 줄 / 수순 띠 / 수순 넘기기. 판은 무엇으로도 덮지 않는다.
class RecorderGameScreen extends StatefulWidget {
  const RecorderGameScreen({super.key, required this.game, this.autoAnalysis = true});
  final RecorderGame game;

  /// 분석이 저장된 기보면 기보 화면 대신 바로 분석 화면(12-13). '기보 편집'으로 열 때는 false
  final bool autoAnalysis;

  @override
  State<RecorderGameScreen> createState() => _RecorderGameScreenState();
}

class _RecorderGameScreenState extends State<RecorderGameScreen> {
  String? _sgf;
  String? _error;
  Kifu? _kifu;
  int _at = 0; // 지금 보는 수(0 = 처음 놓인 돌만)
  bool _numbers = false;
  final _strip = ScrollController();
  late RecorderGame _g = widget.game; // 이름을 고치면 바뀐다
  bool? _hasAn; // 저장된 분석이 있나(null = 아직 확인 중 → 로딩 표시, 깜빡임 방지)

  // 수순 고치기(12-13 원본·수정 분리): 고친 판은 서버 이력으로 남고 원본은 그대로
  Kifu? _work; // 고치는 중인 사본(null = 보기)
  String _mode = 'move'; // move 자리 옮기기 / insert 끼워넣기
  // 되돌리기: 판 누름·빼기 한 번 = 편집 한 번. 편집 전 수순과 보던 위치를 쌓아 둔다
  final List<(List<KMove>, int)> _undo = [];

  // '확인 필요' 수 고치기(12-14): 주황 점 수를 누르면 둘 수 있는 가까운 자리 몇 개를 보여 주고, 고르면 그 수만 고쳐 저장한다
  int? _fixIdx; // 고르는 중인 수(0부터), null = 아님
  List<int> _fixCands = const [];
  bool _fixSaving = false;

  @override
  void initState() {
    super.initState();
    // 유료 기능 스위치(서버 features)를 다시 받는다 — 로그인 뒤 처음 여는 경우도 여기서 맞춰진다
    RecAppConfig.instance.addListener(_onConfig);
    unawaited(RecAppConfig.instance.refresh());
    RecorderApi.instance.sgf(widget.game.id).then((s) {
      if (!mounted) return;
      final k = Kifu.parse(s);
      setState(() {
        _sgf = s;
        _kifu = k;
        _at = k.moves.length;
      });
      unawaited(_checkAnalysis());
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollStrip());
      _startLivePoll();
    }).catchError((_) {
      if (mounted) setState(() => _error = '기보를 불러오지 못했습니다');
    });
  }

  Timer? _livePoll;

  /// 끝난 판에 수 개수가 맞는 분석(폰·서버 결과 모두 기기에 저장됨)이 있으면 분석 화면으로 보인다
  Future<void> _checkAnalysis() async {
    final k = _kifu;
    var has = false;
    if (widget.autoAnalysis && _g.status == 'done' && k != null && k.moves.isNotEmpty) {
      final a = await PhoneAnalyzer.load(_g.id);
      has = a != null && a.n == k.moves.length;
    }
    if (mounted) setState(() => _hasAn = has);
  }

  /// 분석 화면 '기보 편집': 기존 기보 화면을 따로 열고(자동 전환 없음), 돌아오면 고친 것을 다시 받는다
  Future<void> _openEditor() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecorderGameScreen(game: _g, autoAnalysis: false)));
    if (!mounted) return;
    try {
      final g = await RecorderApi.instance.game(_g.id);
      final s = await RecorderApi.instance.sgf(_g.id);
      if (!mounted) return;
      final k = Kifu.parse(s);
      final before = _kifu?.moves.length;
      setState(() {
        _g = g;
        _sgf = s;
        _kifu = k;
        _at = k.moves.length;
      });
      // 수 개수가 바뀌면(12-13): 폰 분석이 켜진 사람은 바로 다시 분석(분석 화면엔 진행 표시), 아니면 기보 화면
      if (before != null && before != k.moves.length && k.moves.isNotEmpty) {
        if (RecAppConfig.instance.feature('analysis_phone') && !RecorderBusy.busy) {
          await PhoneAnalyzer.forget(_g.id);
          if (!mounted) return;
          setState(() => _hasAn = true);
          unawaited(PhoneAnalyzer.instance.run(_g.id, k));
          return;
        }
      }
      await _checkAnalysis();
    } catch (_) {}
  }

  /// 아직 촬영 중인 판(관리자가 연 실시간 보기): 10초마다 새 수순을 받는다. 고치는 중엔 안 건드림
  void _startLivePoll() {
    if (_g.status != 'recording') return;
    _livePoll = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (_work != null || !mounted) return;
      try {
        final g = await RecorderApi.instance.game(_g.id);
        final s = await RecorderApi.instance.sgf(_g.id);
        if (!mounted || _work != null) return;
        final k = Kifu.parse(s);
        final follow = _at == (_kifu?.moves.length ?? 0); // 끝을 보고 있었으면 계속 끝을 따라간다
        setState(() {
          _g = g;
          _sgf = s;
          _kifu = k;
          if (follow) _at = k.moves.length;
        });
        if (g.status != 'recording') _livePoll?.cancel();
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    _livePoll?.cancel();
    RecAppConfig.instance.removeListener(_onConfig);
    _strip.dispose();
    super.dispose();
  }

  bool get _anyAnalysis =>
      RecAppConfig.instance.feature('analysis_phone') || RecAppConfig.instance.feature('analysis_server');

  void _onConfig() {
    if (mounted) setState(() {});
  }

  /// 잠긴 기능 안내(문구는 서버 texts). 결제 화면이 생기면 여기서 연다
  void _locked() {
    final t = RecAppConfig.instance.text('locked_analysis');
    if (t.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));
  }

  void _go(int n) {
    setState(() {
      _at = n.clamp(0, (_work ?? _kifu)?.moves.length ?? 0);
      _fixIdx = null; // 다른 수로 넘기면 고르기는 그만
      _fixCands = const [];
    });
    _scrollStrip();
  }

  void _scrollStrip() {
    if (!_strip.hasClients) return;
    const w = 42.0; // 원 38 + 간격 4
    final target = (_at - 1) * w - _strip.position.viewportDimension / 2 + w / 2;
    _strip.animateTo(target.clamp(0, _strip.position.maxScrollExtent),
        duration: const Duration(milliseconds: 150), curve: Curves.easeOut);
  }

  /// 판 위에 남아 있는 '확인 필요' 돌(기록기가 늦게 확정돼 자리를 못 정한 수) 칸
  Set<int> _checks(Kifu k, Position pos) => {
        for (var i = 0; i < _at && i < k.moves.length; i++)
          if (k.moves[i].check && k.moves[i].x >= 0 && pos.numbers[k.moves[i].y * Kifu.n + k.moves[i].x] == i + 1)
            k.moves[i].y * Kifu.n + k.moves[i].x
      };

  // 바둑랩 상태 줄 "227수 B3"(좌표는 I 빼고 A~T, 아래에서 1)
  String _where(Kifu k) {
    if (_at == 0) return '0수';
    final m = k.moves[_at - 1];
    if (m.x < 0) return '$_at수 쉼';
    const cols = 'ABCDEFGHJKLMNOPQRST';
    return '$_at수 ${cols[m.x]}${19 - m.y}';
  }

  /// 결과 꼬리표: 확정 / AI 계산·확인 필요 / 수정됨
  String _resultTag(RecorderGame g) {
    if (g.resultState == 'confirmed' || g.locked) return '확정';
    final parts = [
      if (g.resultSrc == 'ai') 'AI 계산',
      if (g.edited.isNotEmpty && g.resultSrc != 'ai') '수정됨',
      if (g.resultState == 'need_check') '확인 필요',
    ];
    return parts.join(' · ');
  }

  /// 결과 고치기: 흑승/백승 + 집(0.5 단위) 또는 불계. 원본(AI)은 남고 수정 이력으로 쌓인다
  Future<void> _resultTap() async {
    final g = _g;
    if (g.status == 'recording') return;
    if (g.locked) {
      await showNotice(context, title: '관리자가 확정한 결과예요', message: '고치려면 대회 관리자에게 말해 주세요.');
      return;
    }
    final r = await askResult(context, current: g.result, title: '대국 결과 고치기');
    if (r == null || !mounted) return;
    try {
      final ng = await RecorderApi.instance.updateInfo(g.id, {'result': r == '미확정' ? '' : r});
      if (mounted) setState(() => _g = ng);
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('결과를 저장하지 못했습니다')));
    }
  }

  String _name(String? n, String dflt) => (n ?? '').trim().isEmpty ? dflt : n!.trim();

  // 선수 줄(바둑랩 .owr): ● 흑 이름 …… 백 이름 ○ — 승률은 지금 안 씀
  Widget _players(Position p) {
    final g = _g;
    const st = TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Bl.ink);
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 6),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      height: 40,
      decoration: Bl.cardBox(),
      child: Row(children: [
        Bl.dot(true),
        const SizedBox(width: 6),
        Expanded(child: Text(_name(g.black, '흑'), style: st, overflow: TextOverflow.ellipsis)),
        // 가운데: 결과·수정됨(눌러 이력). 자리 고정
        SizedBox(
          width: 110,
          // 결과 칸: 누르면 고치기, 길게 누르면 수정 이력
          child: InkWell(
            onTap: _resultTap,
            onLongPress: g.edited.isEmpty ? null : _history,
            child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
              Text((g.result ?? '').isEmpty ? (g.status == 'recording' ? '' : '결과 미입력') : g.result!,
                  style: TextStyle(fontSize: 12, color: (g.result ?? '').isEmpty ? Bl.mute : Bl.ink),
                  overflow: TextOverflow.ellipsis),
              if (_resultTag(g).isNotEmpty)
                Text(_resultTag(g), style: const TextStyle(fontSize: 10, color: Bl.ours), overflow: TextOverflow.ellipsis),
            ]),
          ),
        ),
        Expanded(
            child: Text(_name(g.white, '백'), style: st, textAlign: TextAlign.right, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 6),
        Bl.dot(false),
      ]),
    );
  }

  // 수순 띠(.rvstrip): 38px 원, 흑 #1f2937, 백 흰 바탕 #cbd5e1 테두리, 지금 수는 빨간 외곽선
  Widget _moveStrip(Kifu k) {
    return SizedBox(
      height: 50,
      child: ListView.builder(
        controller: _strip,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        itemCount: k.moves.length,
        itemBuilder: (_, i) {
          final m = k.moves[i];
          final cur = i + 1 == _at;
          final black = m.color == 1;
          return GestureDetector(
            onTap: () {
              _go(i + 1);
              if (m.check && _canFix) _openFix(i);
            },
            child: Container(
              width: 38,
              height: 38,
              margin: const EdgeInsets.only(right: 4),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: black ? const Color(0xFF1F2937) : Colors.white,
                border: Border.all(
                  color: cur ? Bl.bad : (black ? const Color(0xFF1F2937) : const Color(0xFFCBD5E1)),
                  width: cur ? 3 : 1,
                ),
              ),
              child: Stack(fit: StackFit.expand, children: [
                Center(
                  child: Text('${i + 1}',
                      style: TextStyle(
                        fontSize: i + 1 >= 100 ? 11 : 13,
                        fontWeight: FontWeight.w700,
                        color: black ? Colors.white : Bl.ink,
                        fontFeatures: Bl.tnum,
                      )),
                ),
                // 확인 필요(늦게 확정된 돌): 원 안 오른쪽 위 작은 점. 크기·자리는 그대로
                if (m.check)
                  Positioned(
                    top: 1,
                    right: 1,
                    child: Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                            color: Bl.warn, shape: BoxShape.circle, border: Border.all(color: Colors.white, width: 1))),
                  ),
              ]),
            ),
          );
        },
      ),
    );
  }

  Widget _navBtn(IconData icon, VoidCallback? onTap) => SizedBox(
        width: 46,
        height: 44,
        child: Material(
          color: Bl.soft,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Bl.rs),
            side: const BorderSide(color: Bl.line),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(Bl.rs),
            onTap: onTap,
            child: Icon(icon, color: onTap == null ? Bl.line : Bl.ink),
          ),
        ),
      );

  // 수순 넘기기(.onav): ⏮ ◀ [지금 수 / 전체] ▶ ⏭ + 수순 번호 켜기
  Widget _nav(Kifu k) {
    final total = k.moves.length;
    return Container(
      height: 56,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      color: Bl.card,
      child: Row(children: [
        _navBtn(Icons.skip_previous, _at > 0 ? () => _go(0) : null),
        const SizedBox(width: 6),
        _navBtn(Icons.chevron_left, _at > 0 ? () => _go(_at - 1) : null),
        Expanded(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text('$_at',
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Bl.ink, fontFeatures: Bl.tnum)),
            Text('/ $total', style: const TextStyle(fontSize: 12, color: Bl.mute, fontFeatures: Bl.tnum)),
          ]),
        ),
        _navBtn(Icons.chevron_right, _at < total ? () => _go(_at + 1) : null),
        const SizedBox(width: 6),
        _navBtn(Icons.skip_next, _at < total ? () => _go(total) : null),
        const SizedBox(width: 10),
        SizedBox(
          height: 44,
          child: FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Bl.ours,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs)),
              padding: const EdgeInsets.symmetric(horizontal: 12),
            ),
            onPressed: () => setState(() => _numbers = !_numbers),
            child:
                Text(_numbers ? '번호 끄기' : '수순 번호', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          ),
        ),
      ]),
    );
  }

  Future<void> _rename() async {
    final b = TextEditingController(text: _g.black ?? ''), w = TextEditingController(text: _g.white ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '이름 고치기',
        okText: '저장',
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: b, decoration: const InputDecoration(labelText: '흑 ●'), maxLength: 40),
          TextField(controller: w, decoration: const InputDecoration(labelText: '백 ○'), maxLength: 40),
        ]),
      ),
    );
    if (ok != true) return;
    try {
      final g = await RecorderApi.instance.rename(_g.id, black: b.text.trim(), white: w.text.trim());
      if (mounted) setState(() => _g = g);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('이름을 저장하지 못했습니다')));
      }
    }
  }

  static const _fieldName = {'black': '흑 이름', 'white': '백 이름', 'result': '결과', 'moves': '수순', 'swap_colors': '흑백 바꾸기'};

  Future<void> _reloadSgf() async {
    final s = await RecorderApi.instance.sgf(_g.id);
    final k = Kifu.parse(s);
    if (mounted)
      setState(() {
        _sgf = s;
        _kifu = k;
        _at = _at.clamp(0, k.moves.length);
      });
  }

  /// 수정 이력 보기 + 칸별 원본으로 되돌리기
  Future<void> _history() async {
    List<Map<String, dynamic>> es;
    try {
      es = await RecorderApi.instance.edits(_g.id);
    } catch (_) {
      return;
    }
    if (!mounted) return;
    final field = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text('수정 이력', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text('원본(촬영·엔진이 만든 것)은 그대로 남아 있어요.', style: TextStyle(color: Bl.mute, fontSize: 12))),
            if (!_g.shared)
              for (final f in _g.edited)
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: Text('${_fieldName[f] ?? f} 원본으로 되돌리기'),
                  onTap: () => Navigator.pop(ctx, f),
                ),
            const Divider(),
            for (final e in es)
              ListTile(
                dense: true,
                title: Text('${_fieldName[e['field']] ?? e['field']}'
                    '${e['field'] == 'moves' ? '' : ': ${e['before'] ?? '(없음)'} → ${e['after'] ?? '(원본)'}'}'),
                subtitle: Text('${{'owner': '찍은 사람', 'joined': '상대 선수', 'organizer': '운영자'}[e['role']] ?? ''} · '
                    '${DateTime.fromMillisecondsSinceEpoch(((e['created_at'] as num) * 1000).round()).toString().substring(5, 16)}'),
              ),
          ]),
        ),
      ),
    );
    if (field == null) return;
    try {
      final g = await RecorderApi.instance.revert(_g.id, field);
      setState(() => _g = g);
      await _reloadSgf();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('되돌리지 못했습니다')));
    }
  }

  void _editStart() {
    final k = _kifu!;
    setState(() {
      _work = Kifu(List<int>.from(k.setup), List<KMove>.from(k.moves));
      _mode = 'move';
      _undo.clear();
    });
  }

  void _push() => _undo.add((List<KMove>.from(_work!.moves), _at));

  void _undoOne() {
    if (_undo.isEmpty || _work == null) return;
    final (ms, at) = _undo.removeLast();
    setState(() {
      _work!.moves
        ..clear()
        ..addAll(ms);
      _at = at.clamp(0, ms.length);
    });
  }

  /// 고치기를 버리고 고치기 전 수순으로. 서버엔 아무것도 안 갔다
  void _editDiscard() {
    setState(() {
      _work = null;
      _undo.clear();
      _at = _at.clamp(0, _kifu?.moves.length ?? 0);
    });
  }

  /// 고치는 중 뒤로(화면 ← · 시스템 뒤로): 고친 게 있으면 묻는다
  Future<void> _editBack() async {
    if (_undo.isEmpty) return _editDiscard();
    final ok = await showConfirm(context,
        title: '고친 것을 버릴까요?',
        message: '저장하지 않은 고침은 사라지고, 고치기 전 수순 그대로 남아요.',
        cancelText: '계속 고치기',
        okText: '버리기',
        danger: true);
    if (ok && mounted) _editDiscard();
  }

  /// 고친 뒤 흑백이 번갈아 가게 다시 칠한다(첫 수 색 기준)
  void _recolor(List<KMove> ms) {
    if (ms.isEmpty) return;
    final first = ms.first.color;
    for (var i = 0; i < ms.length; i++) {
      final c = i.isEven ? first : 3 - first;
      if (ms[i].color != c) ms[i] = KMove(c, ms[i].x, ms[i].y, check: ms[i].check);
    }
  }

  void _boardTap(Offset p, double size) {
    final w = _work;
    if (w == null) return;
    final k = size / (18 * 20 + 2 * blMargin), o = blMargin * k;
    final x = ((p.dx - o) / (20 * k)).round(), y = ((p.dy - o) / (20 * k)).round();
    if (x < 0 || x > 18 || y < 0 || y > 18) return;
    if (_mode == 'move' && _at == 0) return;
    _push();
    setState(() {
      if (_mode == 'move') {
        w.moves[_at - 1] = KMove(w.moves[_at - 1].color, x, y);
      } else {
        final c = _at == 0 ? (w.moves.isEmpty ? 1 : w.moves.first.color) : 3 - w.moves[_at - 1].color;
        w.moves.insert(_at, KMove(c, x, y));
        _at++;
        _recolor(w.moves);
      }
    });
  }

  void _deleteMove() {
    final w = _work;
    if (w == null || _at == 0) return;
    _push();
    setState(() {
      w.moves.removeAt(_at - 1);
      _at--;
      _recolor(w.moves);
    });
  }

  String _toSgf(Kifu k) {
    String c(int x, int y) => String.fromCharCodes([97 + x, 97 + y]);
    final b = StringBuffer('(;GM[1]FF[4]SZ[19]');
    for (final col in [1, 2]) {
      final pts = [
        for (var i = 0; i < 361; i++)
          if (k.setup[i] == col) '[${c(i % 19, i ~/ 19)}]'
      ];
      if (pts.isNotEmpty) b.write('A${col == 1 ? 'B' : 'W'}${pts.join()}');
    }
    for (final m in k.moves) {
      // 아직 안 고친 '확인 필요' 표시는 그대로 남긴다(고친 수·옮긴 수는 표시가 빠진다)
      b.write(';${m.color == 1 ? 'B' : 'W'}[${m.x < 0 ? '' : c(m.x, m.y)}]${m.check && m.x >= 0 ? 'C[check needed]' : ''}');
    }
    b.write(')');
    return b.toString();
  }

  Future<void> _editSave() async {
    final w = _work!;
    try {
      final g = await RecorderApi.instance.putMoves(_g.id, _toSgf(w));
      setState(() {
        _g = g;
        _work = null;
        _undo.clear();
      });
      await _reloadSgf();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('고친 수순을 저장했어요(원본은 그대로)')));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('저장하지 못했습니다')));
    }
  }

  // ---------------------------------------------------------------- '확인 필요' 수 고치기

  static String _t(String key, String dflt) => RecAppConfig.instance.text(key, dflt);
  int _fixNum(String key, int dflt) => int.tryParse('${RecAppConfig.instance.group('recorder')[key] ?? ''}') ?? dflt;

  /// 고칠 수 있나: 서버 스위치 check_fix(기본 켬) + 찍은 사람의 끝난 판(받은 기보·확정 판·촬영 중 판은 못 고침)
  bool get _canFix =>
      RecAppConfig.instance.recorder('check_fix', '1') == '1' &&
      _work == null &&
      !_g.shared &&
      !_g.locked &&
      _g.status != 'recording';

  /// 후보 자리: 그 수 바로 앞 판에서 빈칸이고, 그 색이 둘 수 있고(자충 아님), 뒤에 다른 수가 놓인 자리가 아닌 곳 가운데
  /// 원래 자리에서 가까운 순으로 [check_fix_choices]개(반경 [check_fix_radius]칸). 엔진은 후보를 따로 내지 않는다(SGF 엔 표시만)
  List<int> _candidates(Kifu k, int i) {
    final m = k.moves[i];
    if (m.x < 0) return const [];
    final before = k.position(i).board;
    final later = {for (var j = i + 1; j < k.moves.length; j++) if (k.moves[j].x >= 0) k.moves[j].y * Kifu.n + k.moves[j].x};
    final r = _fixNum('check_fix_radius', 2).clamp(1, 6);
    final want = _fixNum('check_fix_choices', 3).clamp(1, 6);
    final out = <(double, int)>[];
    for (var y = m.y - r; y <= m.y + r; y++) {
      for (var x = m.x - r; x <= m.x + r; x++) {
        if (x < 0 || y < 0 || x >= Kifu.n || y >= Kifu.n || (x == m.x && y == m.y)) continue;
        final p = y * Kifu.n + x;
        if (before[p] != 0 || later.contains(p) || !Kifu.legal(before, p, m.color)) continue;
        final dx = (x - m.x).toDouble(), dy = (y - m.y).toDouble();
        out.add((dx * dx + dy * dy, p));
      }
    }
    out.sort((a, b) => a.$1 != b.$1 ? a.$1.compareTo(b.$1) : a.$2.compareTo(b.$2));
    return [for (final e in out.take(want)) e.$2];
  }

  void _openFix(int i) {
    final k = _kifu;
    if (k == null || i < 0 || i >= k.moves.length || !k.moves[i].check) return;
    final c = _candidates(k, i);
    RecLog.instance.add('check_fix_open', {'game': _g.id, 'move': i + 1, 'cands': c.length});
    setState(() {
      _fixIdx = i;
      _fixCands = c;
      _at = i + 1;
    });
    _scrollStrip();
  }

  void _closeFix() => setState(() {
        _fixIdx = null;
        _fixCands = const [];
      });

  /// 고른 자리로(p = null 이면 지금 자리가 맞다 → 표시만 지움). 기존 수순 고치기 길(PUT moves → f_sgf·game_edits)로 저장
  Future<void> _applyFix(int? p) async {
    final i = _fixIdx, k = _kifu;
    if (i == null || k == null || _fixSaving) return;
    final m = k.moves[i];
    final ms = List<KMove>.from(k.moves);
    ms[i] = p == null ? KMove(m.color, m.x, m.y) : KMove(m.color, p % Kifu.n, p ~/ Kifu.n);
    setState(() => _fixSaving = true);
    try {
      final g = await RecorderApi.instance.putMoves(_g.id, _toSgf(Kifu(List<int>.from(k.setup), ms)));
      RecLog.instance.add('check_fix', {
        'game': _g.id, 'move': i + 1, 'from': m.y * Kifu.n + m.x, 'to': p, 'keep': p == null,
        'choice': p == null ? -1 : _fixCands.indexOf(p), 'cands': _fixCands.length,
      });
      setState(() {
        _g = g;
        _fixIdx = null;
        _fixCands = const [];
      });
      await _reloadSgf();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_t('check_fix_saved', '고친 수를 저장했어요(원본은 그대로)'))));
      }
    } catch (e) {
      RecLog.instance.add('check_fix_fail', {'game': _g.id, 'move': i + 1, 'error': '$e'});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('저장하지 못했습니다')));
    } finally {
      if (mounted) setState(() => _fixSaving = false);
    }
  }

  /// 보기 화면에서 판 누름: 고르는 중이면 후보 고르기, 아니면 주황 점 돌을 누를 때 고르기 시작
  void _viewTap(Offset p, double size, Kifu k, Position pos) {
    final kk = size / (18 * 20 + 2 * blMargin), o = blMargin * kk;
    final x = ((p.dx - o) / (20 * kk)).round(), y = ((p.dy - o) / (20 * kk)).round();
    if (x < 0 || x > 18 || y < 0 || y > 18) return;
    final at = y * Kifu.n + x;
    if (_fixIdx != null) {
      if (_fixCands.contains(at)) unawaited(_applyFix(at));
      return;
    }
    if (!_canFix || !_checks(k, pos).contains(at)) return;
    final no = pos.numbers[at];
    if (no > 0) _openFix(no - 1);
  }

  // 고르는 중 아래 줄(_nav 와 같은 높이 56)
  Widget _fixBar() {
    final i = _fixIdx!;
    return Container(
      height: 56,
      color: Bl.card,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        Expanded(
          child: Text(
              _fixCands.isEmpty
                  ? _t('check_fix_none', '${i + 1}수: 둘 수 있는 가까운 빈 자리가 없어요')
                  : _t('check_fix_hint', '${i + 1}수가 놓인 자리를 판에서 골라 주세요(파란 번호)'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, color: Bl.ink)),
        ),
        TextButton(onPressed: _fixSaving ? null : _closeFix, child: const Text('취소')),
        FilledButton(
            style: appPrimaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 40))),
            onPressed: _fixSaving ? null : () => _applyFix(null),
            child: Text(_t('check_fix_keep', '지금 자리 맞아요'))),
      ]),
    );
  }

  Future<void> _swap() async {
    final ok = await showConfirm(context,
        title: '흑백을 바꿀까요?', message: '모든 수의 색을 뒤집어요. 다시 누르면 되돌아가요.', cancelText: '취소', okText: '바꾸기');
    if (ok != true) return;
    try {
      final g = await RecorderApi.instance.swapColors(_g.id);
      setState(() => _g = g);
      await _reloadSgf();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('바꾸지 못했습니다')));
    }
  }

  // 고치는 중 아래 줄(_nav 와 같은 높이 56): 옮기기·끼워넣기·빼기 · 취소·저장
  Widget _editBar() {
    Widget mode(String v, String label) => Padding(
          padding: const EdgeInsets.only(right: 4),
          child: ChoiceChip(
              visualDensity: VisualDensity.compact,
              label: Text(label),
              selected: _mode == v,
              onSelected: (_) => setState(() => _mode = v)),
        );
    return Container(
      height: 56,
      color: Bl.card,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(children: [
        IconButton(
            tooltip: '되돌리기(마지막 고침 취소)',
            visualDensity: VisualDensity.compact,
            onPressed: _undo.isNotEmpty ? _undoOne : null,
            icon: const Icon(Icons.undo)),
        mode('move', '옮기기'),
        mode('insert', '끼워넣기'),
        IconButton(
            tooltip: '이 수 빼기',
            visualDensity: VisualDensity.compact,
            onPressed: _at > 0 ? _deleteMove : null,
            icon: const Icon(Icons.backspace_outlined)),
        const Spacer(),
        FilledButton(
            style: appPrimaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size(0, 40))),
            onPressed: _undo.isEmpty ? null : _editSave,
            child: const Text('저장')),
      ]),
    );
  }

  /// 휴지통으로(내 기보만, 대회·확정 판은 못 지움). 옮기면 목록으로 돌아간다
  Future<void> _toTrash() async {
    if ((_g.tour != null || _g.locked) && !_g.tourAdmin) {
      await showNotice(context, title: '지울 수 없어요', message: '대회 기록은 대회 결과로 남아야 해서 지울 수 없어요.');
      return;
    }
    final ok = await showConfirm(context,
        title: '휴지통으로 옮길까요?',
        message: _g.tour != null ? '대회 판 목록·라운드별 기보·공개 웹에서 빠져요. 휴지통에서 되살릴 수 있어요.' : '휴지통에서 되살릴 수 있어요.', okText: '휴지통으로', danger: true);
    if (!ok || !mounted) return;
    try {
      await RecorderApi.instance.trash([_g.id]);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('옮기지 못했습니다')));
    }
  }

  void _menu(String v) {
    if (v == 'trash') {
      unawaited(_toTrash());
      return;
    }
    if (v == 'edit') return _editStart();
    if (v == 'swap') {
      unawaited(_swap());
      return;
    }
    if (v == 'score') {
      // 사진으로 계가(12-14): 이 판의 기보에서 따낸 돌을 가져가 한국식으로 센다
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => ScoreScreen(kifu: _kifu, gameId: _g.id)));
      return;
    }
    if (v == 'history') {
      unawaited(_history());
      return;
    }
    if (v == 'copy') {
      Clipboard.setData(ClipboardData(text: _sgf!));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('기보(SGF)를 복사했습니다')));
    } else if (v == 'sharecode') {
      unawaited(showShareGame(context, gameId: _g.id, code: _g.shared ? null : _g.joinCode, liveUrl: _g.liveUrl));
    } else {
      Share.share(_sgf!, subject: '기보 ${widget.game.id}');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.autoAnalysis && _error == null && (_kifu == null || _hasAn == null)) {
      return Scaffold(
        backgroundColor: Bl.bg,
        appBar: AppBar(backgroundColor: Bl.card, foregroundColor: Bl.ink, elevation: 0),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    if (widget.autoAnalysis && _hasAn == true && _kifu != null && _sgf != null && _work == null) {
      final r = _g.result ?? '';
      return GameAnalysisScreen(
        key: ValueKey(_sgf),
        gameId: _g.id,
        kifu: _kifu!,
        sgf: _sgf!,
        title: _g.players ?? '대국 기록',
        onEdit: _g.shared ? null : _openEditor, // 남의 판은 읽기 전용
        resultText: r.isEmpty ? '결과 미입력' : r,
        resultTag: _resultTag(_g),
        onResult: _resultTap,
        onTrash: (_g.shared && !_g.tourAdmin) ? null : _toTrash, // 내 기보·내가 만든 대회 판일 때만
      );
    }
    final g = _g;
    final k = _work ?? _kifu;
    final pos = k?.position(_at);
    return PopScope(
      canPop: _work == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_editBack());
      },
      child: Scaffold(
        backgroundColor: Bl.bg,
        appBar: AppBar(
          backgroundColor: Bl.card,
          foregroundColor: Bl.ink,
          elevation: 0,
          titleSpacing: 0,
          title: Text(_work != null ? '수순 고치는 중' : (g.players ?? '대국 기록'),
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
          actions: [
            // AI 분석(폰 카타고): 완료된 기보만, 수동 실행. 녹화 중엔 못 누름
            if (!_anyAnalysis && _g.status == 'done' && RecAppConfig.instance.text('locked_analysis').isNotEmpty)
              TextButton.icon(
                icon: const Icon(Icons.lock_outline, size: 18),
                label: const Text('AI 분석'),
                style: TextButton.styleFrom(foregroundColor: Bl.mute),
                onPressed: _locked,
              ),
            if (_anyAnalysis && _g.status == 'done' && k != null && k.moves.isNotEmpty && _sgf != null)
              ValueListenableBuilder<int>(
                valueListenable: RecorderBusy.screens,
                builder: (_, busy, __) => TextButton.icon(
                  icon: const Icon(Icons.insights_outlined, size: 20),
                  label: const Text('AI 분석'),
                  onPressed: busy > 0
                      ? null
                      : () => Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => GameAnalysisScreen(
                              gameId: _g.id, kifu: k, sgf: _sgf!, title: g.players ?? '대국 기록', startAt: _at))),
                ),
              ),
            if (ScoreScreen.enabled && k != null)
              IconButton(
                  tooltip: ScoreScreen.buttonText,
                  icon: const Icon(Icons.calculate_outlined),
                  onPressed: () => _menu('score')),
            IconButton(
                tooltip: '이름 고치기',
                icon: const Icon(Icons.edit_outlined),
                onPressed: _g.shared ? null : _rename), // 받은 기보는 찍은 사람 것
            if (_sgf != null)
              PopupMenuButton<String>(
                onSelected: _menu,
                itemBuilder: (_) => [
                  // 수순 고치기·흑백 바꾸기는 찍은 사람(대회면 운영자도, 서버가 막음)만
                  if (!_g.shared && !_g.locked) const PopupMenuItem(value: 'edit', child: Text('수순 고치기')),
                  if (!_g.shared && !_g.locked) const PopupMenuItem(value: 'swap', child: Text('흑백 바꾸기')),
                  if (_g.edited.isNotEmpty) const PopupMenuItem(value: 'history', child: Text('수정 이력·원본으로')),
                  if (ScoreScreen.enabled) PopupMenuItem(value: 'score', child: Text(ScoreScreen.buttonText)),
                  PopupMenuItem(value: 'copy', child: Text('기보(SGF) 복사')),
                  // 기보 공유하기: 공유 번호 + 링크(서버 share_link 스위치)
                  if (!_g.shared) const PopupMenuItem(value: 'sharecode', child: Text('기보 공유하기')),
                  const PopupMenuItem(value: 'share', child: Text('기보 파일(SGF) 보내기')),
                  if (!_g.shared || _g.tourAdmin) const PopupMenuItem(value: 'trash', child: Text('휴지통으로')),
                ],
              ),
          ],
        ),
        body: _error != null
            ? Center(child: Text(_error!, style: const TextStyle(color: Bl.mute)))
            : (k == null || pos == null)
                ? const Center(child: CircularProgressIndicator())
                : SafeArea(
                    top: false,
                    child: Column(children: [
                      _players(pos),
                      // 판: 화면 폭 그대로(폰은 모서리 0), 좌우로 밀면 한 수씩
                      Expanded(
                        child: GestureDetector(
                          onHorizontalDragEnd: (d) {
                            final v = d.primaryVelocity ?? 0;
                            if (v < -200) _go(_at + 1);
                            if (v > 200) _go(_at - 1);
                          },
                          child: Center(
                            child: AspectRatio(
                              aspectRatio: 1,
                              child: LayoutBuilder(
                                builder: (_, c) => GestureDetector(
                                  onTapUp: _work == null
                                      ? (d) => _viewTap(d.localPosition, c.biggest.shortestSide, k, pos)
                                      : (d) => _boardTap(d.localPosition, c.biggest.shortestSide),
                                  child: CustomPaint(
                                    painter: BlBoardPainter(pos.board,
                                        numbers: _numbers ? pos.numbers : null, lastAt: pos.lastAt, lastNo: _at,
                                        checks: _checks(k, pos)),
                                    foregroundPainter: _fixIdx == null ? null : _CandPainter(_fixCands),
                                    size: Size.infinite,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        height: 30,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Row(children: [
                            if (_work != null) ...[
                              // 보는 위치만 옮긴다(고침 아님)
                              InkWell(
                                  onTap: _at > 0 ? () => _go(_at - 1) : null,
                                  child: const Icon(Icons.chevron_left, size: 22)),
                              InkWell(
                                  onTap: _at < (_work?.moves.length ?? 0) ? () => _go(_at + 1) : null,
                                  child: const Icon(Icons.chevron_right, size: 22)),
                              const SizedBox(width: 4),
                            ],
                            Text(
                                _work != null
                                    ? (_mode == 'move' ? '판을 누르면 $_at수 자리를 옮겨요' : '판을 누르면 $_at수 뒤에 끼워 넣어요')
                                    : _numbers
                                        ? '수순 번호 보는 중'
                                        : '',
                                style: const TextStyle(fontSize: 12, color: Bl.mute)),
                            const Spacer(),
                            Text(_where(k),
                                style: const TextStyle(fontSize: 13, color: Bl.mute, fontFeatures: Bl.tnum)),
                          ]),
                        ),
                      ),
                      // 고치는 중엔 같은 높이 자리에 고치기 줄(판 크기 안 바뀜). 수 넘기기는 판을 좌우로 밀어서
                      _work != null ? _editBar() : (_fixIdx != null ? _fixBar() : _nav(k)),
                    ]),
                  ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 기보 읽기와 규칙

class KMove {
  final int color; // 1 흑, 2 백
  final int x, y; // -1 = 한 수 쉼
  final bool check; // 기록기가 늦게 확정된 돌이라 자리를 사람이 확인해야 함(SGF C[check needed], 12-14)
  KMove(this.color, this.x, this.y, {this.check = false});
}

class Position {
  final List<int> board;
  final List<int> numbers; // 그 자리 돌의 수 번호(0 = 처음 놓여 있던 돌)
  final int? lastAt;
  final int capturedByBlack, capturedByWhite;
  Position(this.board, this.numbers, this.lastAt, this.capturedByBlack, this.capturedByWhite);
}

class Kifu {
  static const n = 19;
  final List<int> setup;
  final List<KMove> moves;
  Kifu(this.setup, this.moves);

  static int _c(String s) => s.codeUnitAt(0) - 97;

  factory Kifu.parse(String sgf) {
    final setup = List<int>.filled(n * n, 0);
    for (final m in RegExp(r'A([BW])((?:\[[a-s]{2}\])+)').allMatches(sgf)) {
      final col = m.group(1) == 'B' ? 1 : 2;
      for (final p in RegExp(r'\[([a-s])([a-s])\]').allMatches(m.group(2)!)) {
        setup[_c(p.group(2)!) * n + _c(p.group(1)!)] = col;
      }
    }
    final moves = <KMove>[];
    for (final m in RegExp(r';([BW])\[([a-s]{2})?\](C\[check needed\])?').allMatches(sgf)) {
      final col = m.group(1) == 'B' ? 1 : 2;
      final p = m.group(2);
      moves.add(p == null ? KMove(col, -1, -1) : KMove(col, _c(p[0]), _c(p[1]), check: m.group(3) != null));
    }
    return Kifu(setup, moves);
  }

  Position position(int upto) {
    final b = List<int>.from(setup);
    final num = List<int>.filled(n * n, 0);
    var capB = 0, capW = 0;
    int? lastAt;
    for (var i = 0; i < upto && i < moves.length; i++) {
      final m = moves[i];
      if (m.x < 0) {
        lastAt = null;
        continue;
      }
      final at = m.y * n + m.x;
      b[at] = m.color;
      num[at] = i + 1;
      lastAt = at;
      final opp = 3 - m.color;
      for (final nb in _nbs(at)) {
        if (b[nb] != opp) continue;
        final g = _group(b, nb);
        if (_hasLiberty(b, g)) continue;
        for (final s in g) {
          b[s] = 0;
          num[s] = 0;
        }
        if (m.color == 1) {
          capB += g.length;
        } else {
          capW += g.length;
        }
      }
    }
    return Position(b, num, lastAt, capB, capW);
  }

  /// 빈칸 p 에 color 가 둘 수 있나(따낼 수 있거나, 두고 나서 활로가 있으면). 패는 보지 않는다
  static bool legal(List<int> board, int p, int color) {
    if (board[p] != 0) return false;
    final b = List<int>.from(board)..[p] = color;
    for (final nb in _nbs(p)) {
      if (b[nb] == 3 - color && !_hasLiberty(b, _group(b, nb))) return true;
    }
    return _hasLiberty(b, _group(b, p));
  }

  static List<int> _nbs(int p) {
    final x = p % n, y = p ~/ n;
    return [if (x > 0) p - 1, if (x < n - 1) p + 1, if (y > 0) p - n, if (y < n - 1) p + n];
  }

  static List<int> _group(List<int> b, int start) {
    final col = b[start];
    final seen = <int>{start};
    final stack = [start];
    while (stack.isNotEmpty) {
      final p = stack.removeLast();
      for (final q in _nbs(p)) {
        if (b[q] == col && seen.add(q)) stack.add(q);
      }
    }
    return seen.toList();
  }

  static bool _hasLiberty(List<int> b, List<int> g) => g.any((p) => _nbs(p).any((q) => b[q] == 0));
}

/// 고르는 중 후보 자리: 파란 테두리 원 + 번호(판 그리기와 같은 자리 계산)
class _CandPainter extends CustomPainter {
  _CandPainter(this.cands);
  final List<int> cands;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final k = s / (18 * 20 + 2 * blMargin), o = blMargin * k;
    const blue = Color(0xFF2563EB);
    for (var n = 0; n < cands.length; n++) {
      final p = cands[n];
      final c = Offset(o + (p % 19) * 20 * k, o + (p ~/ 19) * 20 * k);
      canvas.drawCircle(c, 8.6 * k, Paint()..color = Colors.white.withValues(alpha: 0.85));
      canvas.drawCircle(
          c,
          8.6 * k,
          Paint()
            ..color = blue
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2 * k);
      final tp = TextPainter(
          text: TextSpan(text: '${n + 1}', style: TextStyle(color: blue, fontSize: 10 * k, fontWeight: FontWeight.w800)),
          textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _CandPainter old) => old.cands != cands;
}
