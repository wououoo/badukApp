import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../recorder/rec_app_config.dart';
import '../../recorder/recorder_busy.dart';
import '../../recorder/recorder_game_screen.dart' show Kifu;
import '../../recorder/recorder_api.dart';
import '../../recorder/recorder_log.dart';
import 'katago_engine.dart';
import 'katago_models.dart';

/// 끝난 기보 전체 분석(12-13, 폰 카타고). 바둑랩 방식:
///   1차 = 모든 장면을 100 visits 로 읽어 승률·집 차이 그래프
///   2차 = 1차에서 승률이 7%p 이상 떨어진 수만 600 visits 로 다시 읽어 실수 확정 + 추천 수·수순
/// 실수 판정은 승률 %p 만 쓴다(위험 판단 같은 다른 규칙 없음). 한국 규칙, 덤 6.5.
/// 결과는 기기에 저장하고(장면 하나 읽을 때마다), 끊기면 남은 장면부터 이어 읽는다.
class GameAnalysis {
  GameAnalysis(this.gameId, this.n);
  final String gameId;
  final int n; // 수 개수

  String model = '';
  /// 장면 i(= i 수 둔 뒤, 0..n) 의 1차 결과
  final Map<int, Scene> quick = {};
  /// 장면 i 의 2차(600 visits) 결과
  final Map<int, Scene> deep = {};
  bool pass2Planned = false;
  List<int> pass2 = []; // 2차로 읽을 장면 번호
  bool done = false;

  // 파라미터는 서버 설정(conf analysis)에서 받는다. 아래 숫자는 못 받았을 때의 기본값뿐.
  static double _p(String k, double d) => RecAppConfig.instance.analysisNum(k, d);
  static int get visits1 => _p('phone_visits1', 100).round();
  static int get visits2 => _p('phone_visits2', 600).round();
  static double get suspectPp => _p('suspect_pp', 7); // 2차 후보·실수 기준(%p)
  static double get mistakePp => _p('mistake_pp', 15); // 실수 표시 기준(%p, 바둑랩과 같게)
  static double get blunderPp => _p('blunder_pp', 30); // 블런더 표시 기준(%p, 바둑랩과 같게)
  static List<String> get models => '${RecAppConfig.instance.analysis['phone_models'] ?? 'katago-b10c128,katago-b6c96'}'
      .split(',')
      .map((x) => x.trim())
      .where((x) => x.startsWith('katago-'))
      .toList();

  Scene? scene(int i) => deep[i] ?? quick[i];

  /// 흑 승률(0~1), 장면 i
  double? wr(int i) => scene(i)?.wr;

  /// 수 m(1..n)으로 둔 쪽이 잃은 승률(%p). 흑 기준 값으로 계산.
  double? loss(int m, int color) {
    final a = wr(m - 1), b = wr(m);
    if (a == null || b == null) return null;
    return (color == 1 ? a - b : b - a) * 100;
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'game': gameId,
        'n': n,
        'model': model,
        'quick': {for (final e in quick.entries) '${e.key}': e.value.toJson()},
        'deep': {for (final e in deep.entries) '${e.key}': e.value.toJson()},
        'pass2Planned': pass2Planned,
        'pass2': pass2,
        'done': done,
      };

  static GameAnalysis fromJson(Map<String, dynamic> j) {
    final a = GameAnalysis('${j['game']}', j['n'] as int)
      ..model = '${j['model'] ?? ''}'
      ..pass2Planned = j['pass2Planned'] == true
      ..pass2 = [for (final x in (j['pass2'] as List? ?? const [])) x as int]
      ..done = j['done'] == true;
    for (final e in (j['quick'] as Map? ?? const {}).entries) {
      a.quick[int.parse('${e.key}')] = Scene.fromJson(Map<String, dynamic>.from(e.value as Map));
    }
    for (final e in (j['deep'] as Map? ?? const {}).entries) {
      a.deep[int.parse('${e.key}')] = Scene.fromJson(Map<String, dynamic>.from(e.value as Map));
    }
    return a;
  }
}

/// 장면 하나의 읽기 결과(흑 기준 승률·집 차이, 최선 수와 수순)
class Scene {
  Scene(this.wr, this.lead, this.best, this.pv, this.visits, [List<Cand>? cands]) : _cands = cands;
  final double wr;
  final double lead;
  final String? best; // GTP 좌표(예: Q16, pass)
  final List<String> pv;
  final int visits;
  final List<Cand>? _cands;

  /// 추천 수 후보(최대 5개, 좋은 순). 옛 저장본·서버 결과에 없으면 최선 수 하나만
  List<Cand> get cands =>
      (_cands != null && _cands.isNotEmpty) ? _cands : (best == null ? const [] : [Cand(best!, wr, pv)]);

  Map<String, dynamic> toJson() => {
        'wr': wr,
        'lead': lead,
        'best': best,
        'pv': pv,
        'v': visits,
        if (_cands != null) 'c': [for (final c in _cands) c.toJson()],
      };
  static Scene fromJson(Map<String, dynamic> j) => Scene(
      (j['wr'] as num).toDouble(),
      (j['lead'] as num).toDouble(),
      j['best'] as String?,
      [for (final x in (j['pv'] as List? ?? const [])) '$x'],
      (j['v'] as num?)?.toInt() ?? 0,
      j['c'] is List ? [for (final x in j['c'] as List) Cand.fromJson(Map<String, dynamic>.from(x as Map))] : null);

  static Scene fromResult(KataGoResult r) {
    final infos = (r.json['moveInfos'] as List?) ?? const [];
    final top = infos.isEmpty ? null : Map<String, dynamic>.from(infos.first as Map);
    final cands = <Cand>[];
    for (final x in infos.take(5)) {
      final m = Map<String, dynamic>.from(x as Map);
      final w = (m['winrate'] as num?)?.toDouble();
      if (m['move'] == null || w == null) continue;
      cands.add(Cand('${m['move']}', w, [for (final p in ((m['pv'] as List?) ?? const []).take(10)) '$p'],
          (m['scoreLead'] as num?)?.toDouble()));
    }
    return Scene(r.winrate ?? 0.5, r.scoreLead ?? 0, top?['move'] as String?,
        [for (final x in ((top?['pv'] as List?) ?? const []).take(10)) '$x'], r.visits, cands);
  }
}

/// 추천 수 후보 하나(흑 기준 승률, 이어지는 수순)
class Cand {
  Cand(this.m, this.wr, this.pv, [this.lead]);
  final String m;
  final double wr;
  final List<String> pv;
  final double? lead; // 흑 기준 집 차이(옛 저장본엔 없음)
  Map<String, dynamic> toJson() => {'m': m, 'wr': wr, 'pv': pv, if (lead != null) 'l': lead};
  static Cand fromJson(Map<String, dynamic> j) => Cand('${j['m']}', (j['wr'] as num).toDouble(),
      [for (final x in (j['pv'] as List? ?? const [])) '$x'], (j['l'] as num?)?.toDouble());
}

/// 대국 리포트(바둑랩 lab/analysis/grade.py 와 같은 공식).
///   잃은 승률 drop = max(0, 둔 쪽 승률(두기 전) − 둔 쪽 승률(둔 뒤))
///   등급: AI 1순위 = 최선, 그 밖은 3%p · 7%p · 15%p · 30%p 로 나눔(15~30 실수, 30 이상 블런더)
///   정확도 = 100 × 0.9^(평균 잃은 승률 %p)
class GameReport {
  static const thresholds = [0.03, 0.07, 0.15, 0.30];

  /// 0 최선 1 아주 좋음 2 좋음 3 아쉬움 4 실수 5 블런더
  static int cls(double drop, bool top1) {
    if (top1) return 0;
    for (var i = 0; i < thresholds.length; i++) {
      if (drop < thresholds[i]) return 1 + i;
    }
    return 1 + thresholds.length;
  }

  static double? accuracy(List<double> drops) {
    if (drops.isEmpty) return null;
    final mean = 100 * drops.reduce((a, b) => a + b) / drops.length;
    return (1000 * math.pow(0.9, mean)).round() / 10;
  }

  /// 색(1 흑, 2 백)별: 수 개수·정확도·등급 개수(6칸). 그리고 가장 큰 실수 3개(수 번호, 색, drop)
  static ({Map<int, ({int n, double? acc, List<int> hist})> side, List<({int move, int color, double drop})> worst}) of(
      GameAnalysis a, Kifu k) {
    final drops = {1: <double>[], 2: <double>[]};
    final hist = {1: List.filled(6, 0), 2: List.filled(6, 0)};
    final all = <({int move, int color, double drop})>[];
    for (var m = 1; m <= a.n && m <= k.moves.length; m++) {
      final s0 = a.scene(m - 1), s1 = a.scene(m);
      if (s0 == null || s1 == null) continue;
      final c = k.moves[m - 1].color;
      final w0 = c == 1 ? s0.wr : 1 - s0.wr, w1 = c == 1 ? s1.wr : 1 - s1.wr;
      final drop = math.max(0.0, w0 - w1);
      final mv = k.moves[m - 1];
      final top1 = s0.best != null && s0.best == PhoneAnalyzer.gtp(mv.x, mv.y);
      drops[c]!.add(drop);
      hist[c]![cls(drop, top1)]++;
      all.add((move: m, color: c, drop: drop));
    }
    all.sort((x, y) => y.drop.compareTo(x.drop));
    return (
      side: {for (final c in [1, 2]) c: (n: drops[c]!.length, acc: accuracy(drops[c]!), hist: hist[c]!)},
      worst: all.where((x) => x.drop >= thresholds[0]).take(3).toList(),
    );
  }
}

/// 실수 한 개(2차로 확정된 것)
class Mistake {
  Mistake(this.move, this.color, this.lossPp, this.leadLoss);
  final int move; // 1..n
  final int color;
  final double lossPp;
  final double leadLoss;
  bool get blunder => lossPp >= GameAnalysis.blunderPp;
}

/// 분석 실행기(앱에 하나). 화면을 떠나도 계속 돈다. 녹화 화면이 열리면 바로 멈춘다(이어 읽기 가능).
class PhoneAnalyzer extends ChangeNotifier {
  PhoneAnalyzer._() {
    RecorderBusy.screens.addListener(() {
      if (RecorderBusy.busy && running) cancel(why: '녹화 중이라 멈췄습니다');
    });
  }
  static final instance = PhoneAnalyzer._();
  static const _sys = MethodChannel('recorder/sys');

  String? gameId; // 지금 돌거나 마지막으로 돈 기보
  bool running = false;
  String phase = ''; // 사용자에게 보이는 단계 글
  int doneSteps = 0, totalSteps = 0;
  String? message; // 끝/오류 안내
  GameAnalysis? current;
  bool _cancel = false;
  KataGoEngine? _engine;

  double get progress => totalSteps == 0 ? 0 : doneSteps / totalSteps;

  static Future<File> _file(String gid) async {
    final d = Directory('${(await getApplicationSupportDirectory()).path}/katago_analysis');
    await d.create(recursive: true);
    return File('${d.path}/${gid.replaceAll(RegExp(r'[^0-9A-Za-z_-]'), '_')}.json');
  }

  /// 저장된 분석(없으면 null)
  static Future<GameAnalysis?> load(String gid) async {
    try {
      final f = await _file(gid);
      if (!await f.exists()) return null;
      return GameAnalysis.fromJson(Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map));
    } catch (_) {
      return null;
    }
  }

  static Future<void> _save(GameAnalysis a) async {
    final f = await _file(a.gameId);
    final t = File('${f.path}.tmp');
    await t.writeAsString(jsonEncode(a.toJson()), flush: true);
    await t.rename(f.path);
  }

  static Future<void> _sendSummary(GameAnalysis a) async {
    try {
      final keys = a.quick.keys.toList()..sort();
      if (keys.length < 2) return;
      final step = (keys.length / 120).ceil();
      final wr = [for (var i = 0; i < keys.length; i += step) (a.scene(keys[i])!.wr * 100).round()];
      await RecorderApi.instance.analysisSummary(a.gameId, wr);
    } catch (_) {}
  }

  static Future<void> forget(String gid) async {
    final f = await _file(gid);
    if (await f.exists()) await f.delete();
  }

  void cancel({String why = '멈췄습니다. 다시 누르면 이어서 읽습니다'}) {
    if (!running) return;
    _cancel = true;
    message = why;
    final e = _engine;
    if (e != null) unawaited(e.stop(timeout: const Duration(seconds: 10)));
    notifyListeners();
  }

  void _set(String p) {
    phase = p;
    notifyListeners();
  }

  /// 분석 시작(또는 이어서). 끝나면 저장된 결과가 [current] 에 있다.
  Future<void> run(String gid, Kifu kifu) async {
    if (running) return;
    if (RecorderBusy.busy) {
      message = '녹화 중에는 분석할 수 없습니다';
      notifyListeners();
      return;
    }
    running = true;
    _cancel = false;
    gameId = gid;
    message = null;
    doneSteps = 0;
    totalSteps = 0;
    final sw = Stopwatch()..start();
    final n = kifu.moves.length;
    var a = await load(gid);
    if (a == null || a.n != n) a = GameAnalysis(gid, n);
    current = a;
    notifyListeners();
    try {
      _set('AI 모델 준비 중');
      final want = GameAnalysis.models;
      final paths = await KataGoModels.instance.ensure(only: want);
      final name = want.where(paths.containsKey).firstOrNull;
      if (name == null) throw _UserError('AI 모델을 받지 못했습니다. 인터넷 연결을 확인해 주세요');
      if (a.model.isNotEmpty && a.model != name) {
        a = GameAnalysis(gid, n); // 모델이 바뀌면 처음부터
        current = a;
      }
      a.model = name;
      // 새로 시작할 때만 서버에 한 번 쓴다고 알린다(켜짐·하루/월 한도). 인터넷이 없으면 폰 분석은 그냥 한다
      if (a.quick.isEmpty) {
        try {
          await RecorderApi.instance.analysisStart(gid, 'phone');
        } on AnalysisDenied catch (e) {
          throw _UserError(e.text.isEmpty ? '지금은 분석할 수 없습니다' : e.text);
        } catch (_) {}
      }
      if (_cancel) return;

      _set('AI 엔진 켜는 중');
      final cores = Platform.numberOfProcessors;
      _engine = await KataGoEngine.start(
          backend: 'eigen', modelPath: paths[name]!, workDir: '${(await getApplicationSupportDirectory()).path}/katago_work',
          searchThreads: () {
            final t = GameAnalysis._p('threads', 4).round().clamp(1, 16);
            return cores >= 8 ? t : (t ~/ 2).clamp(1, 16);
          }());
      final base = _baseQuery(kifu);

      // 1차: 모든 장면 100 visits
      final todo1 = [for (var i = 0; i <= n; i++) if (!a.quick.containsKey(i)) i];
      totalSteps = (n + 1) + (a.pass2Planned ? a.pass2.length : 0);
      doneSteps = (n + 1) - todo1.length + (a.pass2Planned ? a.deep.length : 0);
      _set('1차 읽기: 모든 수');
      for (final i in todo1) {
        if (_cancel) return;
        await _cool();
        if (_cancel) return;
        final r = await _engine!.analyze({...base, 'id': 'q$i', 'analyzeTurns': [i], 'maxVisits': GameAnalysis.visits1});
        a.quick[i] = Scene.fromResult(r);
        doneSteps++;
        if (doneSteps % 5 == 0 || i == n) await _save(a);
        notifyListeners();
      }
      await _save(a);
      // 목록의 작은 승률선·'분석함' 필터용 요약(흑 승률, 최대 120점)을 서버에 올린다. 실패해도 분석은 계속
      unawaited(_sendSummary(a));

      // 2차 후보: 1차에서 7%p 이상 떨어진 수 → 그 수 앞뒤 장면(m-1, m)을 600 visits 로
      if (!a.pass2Planned) {
        final scenes = <int>{};
        for (var m = 1; m <= n; m++) {
          final l = a.loss(m, kifu.moves[m - 1].color);
          if (l != null && l >= GameAnalysis.suspectPp) scenes..add(m - 1)..add(m);
        }
        a.pass2 = scenes.toList()..sort();
        a.pass2Planned = true;
        totalSteps = (n + 1) + a.pass2.length;
        await _save(a);
      }
      _set('2차 읽기: 실수 후보 ${a.pass2.length ~/ 2}곳');
      for (final i in a.pass2) {
        if (a.deep.containsKey(i)) continue;
        if (_cancel) return;
        await _cool();
        if (_cancel) return;
        final r = await _engine!.analyze({...base, 'id': 'd$i', 'analyzeTurns': [i], 'maxVisits': GameAnalysis.visits2});
        a.deep[i] = Scene.fromResult(r);
        doneSteps++;
        await _save(a);
        notifyListeners();
      }
      a.done = true;
      await _save(a);
      message = '분석을 마쳤습니다';
      RecLog.instance.add('analysis_done', {'game': gid, 'n': n, 'model': name, 'deep': a.pass2.length, 'ms': sw.elapsedMilliseconds});
    } on _UserError catch (e) {
      message = e.text;
    } on StateError catch (e) {
      // 속도 측정 등 다른 AI 작업이 엔진을 쓰는 중
      message = '$e'.contains('이미') ? '다른 AI 작업이 돌고 있습니다. 잠시 뒤 다시 눌러 주세요' : '분석 중 문제가 생겼습니다. 다시 누르면 이어서 읽습니다';
      if (!'$e'.contains('이미')) RecLog.instance.add('analysis_fail', {'game': gid, 'error': '$e'});
    } catch (e, st) {
      if (!_cancel) {
        message = '분석 중 문제가 생겼습니다. 다시 누르면 이어서 읽습니다';
        RecLog.instance.error('analysis', e, st);
      }
    } finally {
      final e = _engine;
      _engine = null;
      if (e != null) await e.stop(timeout: const Duration(seconds: 15));
      if (current != null) await _save(current!);
      running = false;
      phase = '';
      if (_cancel) RecLog.instance.add('analysis_stop', {'game': gid, 'at': doneSteps, 'of': totalSteps, 'ms': sw.elapsedMilliseconds});
      notifyListeners();
      unawaited(RecLog.instance.flush());
    }
  }

  /// 서버(집 GPU)에 맡기는 분석. 결과 형식은 폰 분석과 같다. 멈추기 = 보기만 멈춤(서버 일은 계속, 다시 누르면 이어 봄)
  Future<void> runServer(String gid, Kifu kifu, String sgf) async {
    if (running) return;
    running = true;
    _cancel = false;
    gameId = gid;
    message = null;
    doneSteps = 0;
    totalSteps = 100;
    current = await load(gid);
    _set('서버에 맡기는 중');
    try {
      final id = await RecorderApi.instance.analysisJob(gid, sgf);
      while (!_cancel) {
        final j = await RecorderApi.instance.analysisJobGet(id);
        final res = j['result'];
        if (res is Map) {
          final a = GameAnalysis.fromJson(Map<String, dynamic>.from(res));
          if (a.n == kifu.moves.length) {
            current = a;
            await _save(a);
          }
        }
        doneSteps = (((j['progress'] as num?) ?? 0) * 100).round();
        final st = '${j['status']}';
        if (st == 'done') {
          message = '분석을 마쳤습니다';
          break;
        }
        if (st == 'failed') {
          message = '${j['error'] ?? '서버 분석에 실패했습니다'}';
          break;
        }
        _set(st == 'queued'
            ? '${RecAppConfig.instance.text('server_waiting', '서버 분석 순서를 기다리는 중')}${(j['ahead'] ?? 0) > 0 ? ' (앞에 ${j['ahead']}개)' : ''}'
            : (j['waiting_gpu'] == true ? '서버가 바빠 잠깐 기다리는 중' : '서버에서 읽는 중'));
        await Future.delayed(const Duration(seconds: 3));
      }
    } on AnalysisDenied catch (e) {
      message = e.text.isEmpty ? '지금은 서버 분석을 쓸 수 없습니다' : e.text;
    } catch (e, st) {
      if (!_cancel) {
        message = '서버에 연결하지 못했습니다. 다시 누르면 이어서 봅니다';
        RecLog.instance.error('analysis_server', e, st);
      }
    } finally {
      running = false;
      phase = '';
      notifyListeners();
    }
  }

  int _sinceCheck = 0;

  /// 열 관리: 장면 10개마다 폰 온도 상태를 보고, 높으면(2 이상) 식을 때까지 30초씩 쉰다.
  Future<void> _cool() async {
    if (++_sinceCheck < GameAnalysis._p('check_every', 10).round()) return;
    _sinceCheck = 0;
    for (var k = 0; k < 40 && !_cancel; k++) {
      int? th;
      try {
        final m = await _sys.invokeMethod<Map>('snapshot');
        th = (m?['thermal'] as num?)?.toInt();
      } catch (_) {}
      if (th == null || th < GameAnalysis._p('thermal_max', 2).round()) return;
      _set('폰이 뜨거워 잠깐 쉬는 중');
      await Future.delayed(Duration(seconds: GameAnalysis._p('rest_sec', 30).round()));
    }
    _set('읽는 중');
  }

  /// 이 수 깊게 읽기: 장면 하나(turn = 그 수까지 둔 뒤)를 폰 카타고로 더 많이 읽어 deep 에 넣는다.
  /// visits 는 서버 설정 phone_visits_deep(기본 3000). 분석 결과가 있는 기보에서만.
  Future<void> deepen(String gid, Kifu kifu, int turn) async {
    if (running) return;
    if (RecorderBusy.busy) {
      message = '녹화 중에는 분석할 수 없습니다';
      notifyListeners();
      return;
    }
    final a = (current?.gameId == gid ? current : null) ?? await load(gid);
    if (a == null || a.n != kifu.moves.length) return;
    running = true;
    _cancel = false;
    gameId = gid;
    current = a;
    message = null;
    doneSteps = 0;
    totalSteps = 1;
    _set('$turn수 장면 깊게 읽는 중');
    try {
      final want = a.model.isNotEmpty ? [a.model] : GameAnalysis.models;
      final paths = await KataGoModels.instance.ensure(only: want);
      final name = want.where(paths.containsKey).firstOrNull;
      if (name == null) throw _UserError('AI 모델을 받지 못했습니다. 인터넷 연결을 확인해 주세요');
      final cores = Platform.numberOfProcessors;
      _engine = await KataGoEngine.start(
          backend: 'eigen', modelPath: paths[name]!, workDir: '${(await getApplicationSupportDirectory()).path}/katago_work',
          searchThreads: () {
            final t = GameAnalysis._p('threads', 4).round().clamp(1, 16);
            return cores >= 8 ? t : (t ~/ 2).clamp(1, 16);
          }());
      if (_cancel) return;
      final r = await _engine!.analyze(
          {..._baseQuery(kifu), 'id': 'x$turn', 'analyzeTurns': [turn], 'maxVisits': GameAnalysis._p('phone_visits_deep', 3000).round()});
      if (_cancel) return;
      a.deep[turn] = Scene.fromResult(r);
      doneSteps = 1;
      await _save(a);
      message = '$turn수 장면을 깊게 읽었습니다';
    } on _UserError catch (e) {
      message = e.text;
    } on StateError catch (e) {
      message = '$e'.contains('이미') ? '다른 AI 작업이 돌고 있습니다. 잠시 뒤 다시 눌러 주세요' : '읽는 중 문제가 생겼습니다';
    } catch (e, st) {
      if (!_cancel) {
        message = '읽는 중 문제가 생겼습니다';
        RecLog.instance.error('analysis_deepen', e, st);
      }
    } finally {
      final e = _engine;
      _engine = null;
      if (e != null) await e.stop(timeout: const Duration(seconds: 15));
      running = false;
      phase = '';
      notifyListeners();
    }
  }

  /// 끝난 판 집 계산(12-13): 최종 국면을 한 번 읽어 "흑 3.5집 승". 한국 규칙, 덤은 서버 result.komi(기본 6.5).
  /// 받아 둔 모델이 없거나 다른 AI 작업이 돌면 null(결과 미입력으로 두고 사람이 넣는다). 모델은 새로 받지 않는다
  Future<String?> scoreFinal(Kifu kifu) async {
    if (running || kifu.moves.isEmpty) return null;
    final cfg = RecAppConfig.instance.group('result');
    final komi = double.tryParse('${cfg['komi'] ?? ''}') ?? 6.5;
    final visits = int.tryParse('${cfg['ai_visits'] ?? ''}') ?? 400;
    KataGoEngine? e;
    var mine = false;
    try {
      final want = GameAnalysis.models;
      final paths = await KataGoModels.instance.ensure(only: want, download: false);
      final name = want.where(paths.containsKey).firstOrNull;
      if (name == null) return null;
      running = mine = true;
      e = await KataGoEngine.start(
          backend: 'eigen', modelPath: paths[name]!, workDir: '${(await getApplicationSupportDirectory()).path}/katago_work');
      final q = {..._baseQuery(kifu), 'komi': komi, 'id': 'score', 'analyzeTurns': [kifu.moves.length], 'maxVisits': visits};
      final lead = (await e.analyze(q)).scoreLead; // 흑 기준(reportAnalysisWinratesAs BLACK)
      if (lead == null) return null;
      final half = (lead - 0.5).round() + 0.5; // 덤 x.5 → 결과도 x.5 단위
      final who = half > 0 ? '흑' : '백';
      RecLog.instance.add('score_final', {'lead': lead, 'komi': komi, 'model': name});
      return '$who ${half.abs().toStringAsFixed(1)}집 승';
    } catch (err, st) {
      RecLog.instance.error('score_final', err, st);
      return null;
    } finally {
      if (e != null) await e.stop(timeout: const Duration(seconds: 15));
      if (mine) running = false;
      notifyListeners();
    }
  }

  static const _cols = 'ABCDEFGHJKLMNOPQRST';
  static String gtp(int x, int y) => x < 0 ? 'pass' : '${_cols[x]}${19 - y}';

  /// GTP 좌표 → (x, y). pass 나 이상한 값이면 null
  static (int, int)? fromGtp(String s) {
    if (s.length < 2) return null;
    final x = _cols.indexOf(s[0].toUpperCase());
    final num = int.tryParse(s.substring(1));
    if (x < 0 || num == null || num < 1 || num > 19) return null;
    return (x, 19 - num);
  }

  Map<String, dynamic> _baseQuery(Kifu k) {
    final init = <List<String>>[];
    for (var i = 0; i < k.setup.length; i++) {
      final c = k.setup[i];
      if (c != 0) init.add([c == 1 ? 'B' : 'W', gtp(i % 19, i ~/ 19)]);
    }
    return {
      'moves': [for (final m in k.moves) [m.color == 1 ? 'B' : 'W', gtp(m.x, m.y)]],
      if (init.isNotEmpty) 'initialStones': init,
      'rules': 'korean',
      'komi': 6.5,
      'boardXSize': 19,
      'boardYSize': 19,
      'includePolicy': false,
    };
  }

  /// 확정된 실수(2차 값으로 다시 잰 것만, mistake_pp 이상). 큰 것부터.
  static List<Mistake> mistakes(GameAnalysis a, Kifu k) {
    final out = <Mistake>[];
    for (var m = 1; m <= a.n && m <= k.moves.length; m++) {
      if (!a.deep.containsKey(m - 1) || !a.deep.containsKey(m)) continue;
      final c = k.moves[m - 1].color;
      final l = a.loss(m, c) ?? 0;
      if (l < GameAnalysis.mistakePp) continue;
      final la = a.scene(m - 1)!.lead, lb = a.scene(m)!.lead;
      out.add(Mistake(m, c, l, c == 1 ? la - lb : lb - la));
    }
    out.sort((x, y) => y.lossPp.compareTo(x.lossPp));
    return out;
  }
}

class _UserError implements Exception {
  _UserError(this.text);
  final String text;
}
