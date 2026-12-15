import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/widgets/confirm_sheet.dart' show appPrimaryButton;
import '../../analysis/katago/game_analysis.dart' show GameAnalysis, PhoneAnalyzer;
import '../../analysis/katago/katago_engine.dart';
import '../../analysis/katago/katago_models.dart';
import '../rec_app_config.dart';
import '../recorder_busy.dart';
import '../recorder_game_screen.dart' show Kifu;
import '../recorder_live.dart';
import '../recorder_log.dart';
import '../recorder_ui.dart';
import 'score_calc.dart';

/// 사진으로 계가(12-14, 무료). 끝난 판 사진 한 장 → 폰 안 엔진으로 판 찾기·돌 읽기 → 폰 카타고 ownership 으로 죽은 돌·집 → 계가.
/// [kifu] 가 있으면(기록기 판) 기보의 따낸 돌로 한국식(집+사석, 덤 komi), 없으면 판 위 돌+집(덤 area_komi).
/// 결과 판의 돌을 누르면 죽음/삶이 바뀌고 바로 다시 센다. 값·문구는 서버 settings 'score' 묶음과 texts.
class ScoreScreen extends StatefulWidget {
  const ScoreScreen({super.key, this.kifu, this.gameId});
  final Kifu? kifu;
  final String? gameId;

  /// 서버가 버튼을 끄지 않았나(기본 켜짐)
  static bool get enabled => '${RecAppConfig.instance.group('score')['enabled'] ?? '1'}' == '1';

  static String get buttonText => RecAppConfig.instance.text('score_button', '사진으로 계가');

  @override
  State<ScoreScreen> createState() => _ScoreScreenState();
}

class _ScoreScreenState extends State<ScoreScreen> {
  String _phase = 'pick'; // pick | reading | ai | result | fail
  String? _msg; // 안내(다시 찍기 등)
  List<int>? _board;
  Set<int> _unsure = {};
  List<double>? _own;
  Set<int> _dead = {};
  ScoreResult? _res;
  double? _lead; // 카타고 형세(흑 기준 집). 결과 글자는 이것으로 보여 준다(12-14 사용자 결정)
  bool _edited = false; // 사람이 죽은 돌을 고치면 직접 센 결과로 바꾼다
  bool _retakeAdvised = false;
  int? _capB, _capW;

  Map<String, dynamic> get _cfg => RecAppConfig.instance.group('score');
  double _d(String k, double v) => double.tryParse('${_cfg[k] ?? ''}') ?? v;
  String _t(String k, String v) => RecAppConfig.instance.text(k, v);

  @override
  void initState() {
    super.initState();
    final k = widget.kifu;
    if (k != null && k.moves.isNotEmpty) {
      final p = k.position(k.moves.length);
      _capB = p.capturedByBlack;
      _capW = p.capturedByWhite;
    }
    RecLog.instance.add('score_open', {'game': widget.gameId, 'from': widget.kifu == null ? 'home' : 'game'});
  }

  Future<void> _pick(ImageSource src) async {
    if (RecorderBusy.busy) {
      _fail('녹화 중에는 계가할 수 없어요');
      return;
    }
    XFile? x;
    try {
      x = await ImagePicker().pickImage(source: src, maxWidth: 2400, maxHeight: 2400, imageQuality: 95);
    } catch (e, st) {
      RecLog.instance.error('score_pick', e, st);
    }
    if (x == null || !mounted) return;
    final bytes = await x.readAsBytes();
    RecLog.instance.add('score_photo', {'game': widget.gameId, 'src': src.name, 'bytes': bytes.length});
    await _read(bytes);
  }

  void _fail(String m, [Map<String, dynamic>? data]) {
    RecLog.instance.add('score_fail', {'game': widget.gameId, 'why': m, ...?data});
    if (!mounted) return;
    setState(() {
      _phase = 'fail';
      _msg = m;
    });
  }

  Future<void> _read(Uint8List bytes) async {
    setState(() {
      _phase = 'reading';
      _msg = null;
      _res = null;
      _lead = null;
      _edited = false;
      _own = null;
      _dead = {};
      _retakeAdvised = false;
    });
    Map<String, dynamic> r;
    try {
      r = await RecorderLive.instance
          .readPhotoBytes(bytes, minConf: _d('min_conf', 0.7), maxSide: _d('max_side', 1920).round());
    } catch (e, st) {
      RecLog.instance.error('score_read', e, st);
      _fail(_t('score_retake', '판을 잘 못 읽었어요. 손·사석통을 치우고 판 네 귀가 다 보이게 다시 찍어 주세요.'), {'error': '$e'});
      return;
    }
    if (r['found'] != true) {
      _fail(_t('score_noboard', '바둑판을 찾지 못했어요. 판 네 귀가 모두 들어오게 다시 찍어 주세요.'), {'ms': r['ms']});
      return;
    }
    final board = [for (final v in r['board'] as List) (v as num).toInt()];
    final unsure = {for (final v in r['unsure'] as List) (v as num).toInt()};
    final conf = (r['conf'] as num?)?.toDouble() ?? 0;
    final stones = board.where((v) => v != 0).length;
    // 불확실한 칸이 많거나 판 찾기가 약하면 다시 찍기 안내(그래도 결과는 보여 준다)
    final bad = unsure.length > _d('max_unsure', 12) || conf < _d('min_board_conf', 0.4) || stones == 0;
    if (!mounted) return;
    setState(() {
      _board = board;
      _unsure = unsure;
      _retakeAdvised = bad;
      _phase = 'ai';
    });
    RecLog.instance.add('score_read', {'game': widget.gameId, 'ms': r['ms'], 'conf': conf, 'unsure': unsure.length, 'stones': stones, 'retake': bad});
    final own = await _ownership(board);
    if (!mounted) return;
    setState(() {
      _own = own;
      _dead = own == null ? {} : deadFromOwnership(board, own, _d('dead_threshold', 0.5));
      if (own == null) _msg = _t('score_noai', 'AI 없이 계산했어요. 죽은 돌을 눌러 표시해 주세요.');
      _phase = 'result';
      _recalc();
    });
    RecLog.instance.add('score_result', {'game': widget.gameId, 'ai': own != null, 'lead': _lead, ..._res!.toJson()});
  }

  /// 폰 카타고로 판 위 돌만 놓은 장면을 한 번 읽어 ownership 을 받는다. 못 하면 null(사람이 죽은 돌 표시)
  Future<List<double>?> _ownership(List<int> board) async {
    if (PhoneAnalyzer.instance.running) return null; // 다른 AI 작업 중
    KataGoEngine? e;
    try {
      final want = GameAnalysis.models;
      final paths = await KataGoModels.instance.ensure(only: want, download: '${_cfg['download_model'] ?? '1'}' == '1');
      final name = want.where(paths.containsKey).firstOrNull;
      if (name == null) return null;
      e = await KataGoEngine.start(
          backend: 'eigen', modelPath: paths[name]!, workDir: '${(await getApplicationSupportDirectory()).path}/katago_work',
          searchThreads: Platform.numberOfProcessors >= 8 ? 4 : 2);
      final init = <List<String>>[
        for (var i = 0; i < 361; i++)
          if (board[i] != 0) [board[i] == 1 ? 'B' : 'W', PhoneAnalyzer.gtp(i % 19, i ~/ 19)]
      ];
      final k = widget.kifu;
      final next = (k != null && k.moves.isNotEmpty && k.moves.last.color == 1) ? 'W' : 'B';
      // 12-14 프로 계가판 40판 실측: 판 위 돌만 + 한국 규칙은 따낸 돌을 몰라 승자 22/40.
      // 기보 끝 판이 사진과 같으면 전체 수순 + 한국 규칙(39/40), 아니면 판 위 돌만 + 면적 규칙(36/40, 전부 2집 안)
      final seq = k != null && k.moves.isNotEmpty && _sameAsKifu(board, k);
      final r = await e.analyze({
        'id': 'photo_score',
        if (!seq) 'initialStones': init,
        if (!seq) 'initialPlayer': next,
        'moves': seq ? [for (final m in k.moves) [m.color == 1 ? 'B' : 'W', m.x < 0 ? 'pass' : PhoneAnalyzer.gtp(m.x, m.y)]] : const [],
        'rules': seq ? 'korean' : 'chinese',
        'komi': _komi,
        'boardXSize': 19,
        'boardYSize': 19,
        'maxVisits': _d('visits', 300).round(),
        'includeOwnership': true,
        'includePolicy': false,
      });
      _lead = r.scoreLead;
      final o = r.json['ownership'] as List?;
      if (o == null || o.length != 361) return null;
      return [for (final v in o) (v as num).toDouble()];
    } catch (err, st) {
      RecLog.instance.error('score_ai', err, st);
      return null;
    } finally {
      if (e != null) await e.stop(timeout: const Duration(seconds: 15));
    }
  }

  /// 결과 글자: AI 형세를 0.5 단위로(덤 6.5면 무승부 없음). AI 없거나 사람이 고쳤으면 직접 센 결과
  String _mainText(ScoreResult? res) {
    final l = _lead;
    if (l == null || _edited || '${_cfg['use_lead'] ?? '1'}' != '1') return res?.text ?? '';
    final v = (l * 2).round() / 2;
    if (v == 0) return '빅';
    final n = v.abs();
    return '${v > 0 ? '흑' : '백'} ${n == n.roundToDouble() ? n.toInt() : n}집 승';
  }

  /// 사진 판과 기보 끝 판이 거의 같은가(다른 칸 max_kifu_diff 이하)
  bool _sameAsKifu(List<int> board, Kifu k) {
    final p = k.position(k.moves.length);
    var diff = 0;
    for (var i = 0; i < 361; i++) {
      if (p.board[i] != board[i]) diff++;
    }
    return diff <= _d('max_kifu_diff', 3);
  }

  bool get _korean => _capB != null && _capW != null;
  double get _komi => _korean ? _d('komi', 6.5) : _d('area_komi', 6.5);

  void _recalc() {
    final b = _board;
    if (b == null) return;
    _res = scoreBoard(b, _dead, own: _own, ownThr: _d('own_threshold', 0.6), capB: _capB, capW: _capW, komi: _komi);
  }

  void _tap(Offset p, double size) {
    final b = _board;
    if (b == null || _phase != 'result') return;
    final k = size / (18 * 20 + 2 * blMargin);
    final x = ((p.dx - blMargin * k) / (20 * k)).round(), y = ((p.dy - blMargin * k) / (20 * k)).round();
    if (x < 0 || y < 0 || x > 18 || y > 18) return;
    final at = y * 19 + x;
    if (b[at] == 0) return;
    final g = stoneGroup(b, at);
    final toDead = !_dead.contains(at);
    setState(() {
      if (toDead) {
        _dead.addAll(g);
      } else {
        _dead.removeAll(g);
      }
      _recalc();
    });
    _edited = true;
    RecLog.instance.add('score_toggle', {'game': widget.gameId, 'at': at, 'n': g.length, 'dead': toDead, 'text': _res?.text});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(title: Text(ScoreScreen.buttonText)),
      body: SafeArea(child: _body()),
    );
  }

  Widget _pickButtons() => Padding(
        padding: const EdgeInsets.all(12),
        // 위아래로 쌓는다(12-15: 가로 두 칸이면 '앨범에서 고르기'의 '기'만 줄이 넘어감)
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SizedBox(
            height: 52,
            child: FilledButton.icon(
                style: appPrimaryButton(),
                onPressed: () => _pick(ImageSource.camera),
                icon: const Icon(Icons.photo_camera_outlined),
                label: Text(_t('score_take', '사진 찍기'))),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 52,
            child: OutlinedButton.icon(
                onPressed: () => _pick(ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(_t('score_pick', '앨범에서 고르기'))),
          ),
        ]),
      );

  Widget _body() {
    switch (_phase) {
      case 'pick':
        return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(_t('score_intro', '사진을 찍으면 계가해 드려요'),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, color: Bl.ink)),
          ),
          _pickButtons(),
        ]);
      case 'fail':
        return Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Text(_msg ?? '', textAlign: TextAlign.center, style: const TextStyle(fontSize: 15, color: Bl.bad)),
          ),
          _pickButtons(),
        ]);
    }
    final busy = _phase == 'reading' || _phase == 'ai';
    final res = _res;
    return Column(children: [
      // 결과 줄(높이 고정: 읽는 중·결과가 바뀌어도 판이 안 밀린다)
      SizedBox(
        height: 64,
        child: Center(
          child: busy
              ? Row(mainAxisSize: MainAxisSize.min, children: [
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Text(_phase == 'reading' ? _t('score_reading', '판을 읽는 중…') : _t('score_ai', 'AI 가 죽은 돌과 집을 보는 중…'),
                      style: const TextStyle(color: Bl.mute)),
                ])
              : Text(_mainText(res),
                  style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: Bl.ink, fontFeatures: Bl.tnum)),
        ),
      ),
      if (res != null && !busy && _mainText(res) == res.text)
        Text('흑 ${_fmt(res.black)} · 백 ${_fmt(res.white)} · 덤 ${_fmt(res.komi)}',
            style: const TextStyle(fontSize: 12, color: Bl.mute, fontFeatures: Bl.tnum)),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Center(
            child: AspectRatio(
              aspectRatio: 1,
              child: LayoutBuilder(builder: (_, c) {
                final s = c.biggest.shortestSide;
                return GestureDetector(
                  onTapUp: (d) => _tap(d.localPosition, s),
                  child: CustomPaint(
                    size: Size(s, s),
                    painter: BlBoardPainter(_board ?? List<int>.filled(361, 0)),
                    foregroundPainter: _ScorePainter(res?.terr, _dead, _unsure, _board),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
      if (_retakeAdvised || _msg != null)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
          child: Text(
              _retakeAdvised ? _t('score_retake', '판을 잘 못 읽었어요. 손·사석통을 치우고 판 네 귀가 다 보이게 다시 찍어 주세요.') : _msg!,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: _retakeAdvised ? Bl.bad : Bl.mute)),
        ),
      IgnorePointer(ignoring: busy, child: Opacity(opacity: busy ? 0.4 : 1, child: _pickButtons())),
    ]);
  }

  static String _fmt(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1);
}

/// 집 색칠(작은 네모), 죽은 돌 표시(반투명 덮개 + X), 불확실 칸(주황 고리)
class _ScorePainter extends CustomPainter {
  _ScorePainter(this.terr, this.dead, this.unsure, this.board);
  final List<int>? terr;
  final Set<int> dead, unsure;
  final List<int>? board;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    final k = s / (18 * 20 + 2 * blMargin), o = blMargin * k;
    Offset at(int i) => Offset(o + (i % 19) * 20 * k, o + (i ~/ 19) * 20 * k);
    final t = terr;
    if (t != null) {
      for (var i = 0; i < 361; i++) {
        if (t[i] == 0) continue;
        canvas.drawRect(Rect.fromCenter(center: at(i), width: 8 * k, height: 8 * k),
            Paint()..color = t[i] == 1 ? const Color(0xE0151515) : const Color(0xF0FAFAFA));
        if (t[i] == 2) {
          canvas.drawRect(
              Rect.fromCenter(center: at(i), width: 8 * k, height: 8 * k),
              Paint()
                ..color = const Color(0xFF555555)
                ..style = PaintingStyle.stroke
                ..strokeWidth = 0.6 * k);
        }
      }
    }
    final b = board;
    for (final i in dead) {
      if (b == null || b[i] == 0) continue;
      canvas.drawCircle(at(i), 9.4 * k, Paint()..color = const Color(0x99E9C37E));
      final x = Paint()
        ..color = Bl.bad
        ..strokeWidth = 1.8 * k;
      final c = at(i), r = 4.5 * k;
      canvas.drawLine(c - Offset(r, r), c + Offset(r, r), x);
      canvas.drawLine(c + Offset(-r, r), c + Offset(r, -r), x);
    }
    for (final i in unsure) {
      canvas.drawCircle(
          at(i),
          10.4 * k,
          Paint()
            ..color = Bl.warn
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.6 * k);
    }
  }

  @override
  bool shouldRepaint(covariant _ScorePainter old) => true;
}
