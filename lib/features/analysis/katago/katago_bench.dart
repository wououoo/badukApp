import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../recorder/recorder_busy.dart';
import '../../recorder/recorder_log.dart';
import 'game_analysis.dart';
import 'katago_engine.dart';
import 'katago_models.dart';

/// KataGo 폰 속도 자가 측정(12-13, 1단계). 앱 켜고 30초 뒤 뒤에서, 앱 버전마다 한 번만.
/// 결과는 기록기 서버 로그(logs/app/날짜/사용자.jsonl)에 ev=katago_bench 로 남는다.
///
/// 모델(b6c96·b10c128·b18c384) × 백엔드(eigen=CPU, opencl=GPU) 마다:
///   엔진을 띄우고(ready_ms) → 국면 3개(빈 판·30수·100수)를 정해진 visits 로 읽고
///   visits/초, 첫 결과까지 시간, 메모리(pss·native), 발열(thermal·배터리 온도)을 적는다.
/// 측정 중 앱이 죽으면 다음 실행 때 다시 돌리지 않고 한 줄 남긴다(12-15 구분):
///   katago_bench_crash  = 엔진이 도는 중, 앱이 앞에 있을 때 꺼짐(진짜 충돌 의심)
///   katago_bench_killed = 쉬는 시간에 꺼졌거나 앱이 뒤로 간 뒤 꺼짐(사용자 종료·시스템 정리)
class KataGoBench {
  KataGoBench._();
  static final instance = KataGoBench._();
  bool _started = false;

  /// 측정판 번호. 2 = OpenCL 장치 열거 고침·순서(eigen 먼저, opencl 맨 끝)·실패 백엔드 건너뛰기(12-13)
  static const _rev = 4;

  /// 녹화 화면이 열리면 true. 돌던 엔진은 바로 멈추고 이번 측정은 버린다(crash 아님).
  bool _abort = false;

  /// 모델이 없어 못 쟀다: 이번 실행은 끝, 다음 앱 실행 때 다시(done 안 남김·재예약 안 함, 12-13 test31 반복 abort)
  bool _noModel = false;
  KataGoEngine? _cur;

  /// 지금 표시(모델/백엔드[/rest]) — 앱이 뒤로 가면 '|bg' 를 붙여 다시 쓴다
  File? _running;
  String _mark = 'start';
  bool _bg = false;
  AppLifecycleListener? _life;

  Future<void> _write(String m) async {
    _mark = m;
    final f = _running;
    if (f == null) return;
    try {
      await f.writeAsString(_bg ? '$m|bg' : m, flush: true);
    } catch (_) {}
  }

  void _onLife(AppLifecycleState st) {
    final bg = st != AppLifecycleState.resumed;
    if (bg == _bg) return;
    _bg = bg;
    unawaited(_write(_mark));
  }

  /// 메모리 조건(MB, ActivityManager availMem). b18 은 모델만 98MB 에 엔진이 수백 MB 를 더 쓴다.
  static const _minFreeMb = 700;
  static const _minFreeMbBig = 1500;

  /// 모델 이름 → 국면마다 읽을 visits(작은 모델은 많이, 큰 모델은 적게 — 한 판에 30초 안쪽이 되게)
  static const models = {'katago-b6c96': 400, 'katago-b10c128': 200, 'katago-b18c384': 100};

  /// 고정 국면: 조훈현 1990-01-04 기보 앞부분(덤 6.5 한국 규칙으로 읽는다)
  static const _game = [
    'Q16', 'D16', 'D4', 'Q3', 'R5', 'Q9', 'O4', 'Q5', 'Q4', 'P4', 'R4', 'P3', 'P5', 'Q6', 'R3', 'P2', 'R2', 'O5', 'P6', 'Q7', //
    'P8', 'P7', 'O6', 'O7', 'N6', 'M3', 'N7', 'S6', 'S5', 'K3', 'O8', 'Q8', 'N10', 'R12', 'H3', 'C6', 'B5', 'D10', 'C14', 'C15',
    'D14', 'F16', 'B6', 'F10', 'F12', 'H10', 'D12', 'F3', 'G4', 'D3', 'C3', 'C2', 'E3', 'D2', 'E4', 'B3', 'E2', 'C4', 'C5', 'B4',
    'E9', 'E10', 'H12', 'C7', 'D6', 'D7', 'E6', 'E7', 'F7', 'F8', 'G8', 'G7', 'F6', 'H7', 'L4', 'L3', 'O3', 'O2', 'J2', 'K2',
    'H17', 'F17', 'K5', 'J6', 'J5', 'J3', 'H2', 'P1', 'R14', 'R13', 'Q14', 'P18', 'P17', 'O17', 'Q18', 'P16', 'Q17', 'L17', 'J15', 'N18',
  ];
  static const positions = {'empty': 0, 'm30': 30, 'm100': 100};

  /// main.dart 가 부른다. 30초 기다렸다가 뒤에서 한 번.
  void scheduleOnce() {
    if (_started || !Platform.isAndroid) return;
    _started = true;
    RecorderBusy.screens.addListener(_onBusy);
    Timer(const Duration(seconds: 30), () => unawaited(_runWhenIdle()));
  }

  void _onBusy() {
    if (!RecorderBusy.busy) return;
    _abort = true;
    final e = _cur;
    if (e != null) unawaited(e.stop(timeout: const Duration(seconds: 10)));
  }

  /// 녹화 화면이 닫히고 1분 지난 뒤에만 시작한다. 측정 중 녹화가 시작되면 멈추고, 끝나면 다시 처음부터.
  Future<void> _runWhenIdle() async {
    while (true) {
      while (RecorderBusy.busy) {
        final c = Completer<void>();
        void l() {
          if (!RecorderBusy.busy && !c.isCompleted) c.complete();
        }
        RecorderBusy.screens.addListener(l);
        if (!RecorderBusy.busy) c.complete();
        await c.future;
        RecorderBusy.screens.removeListener(l);
        await Future.delayed(const Duration(seconds: 60));
      }
      _abort = false;
      final aborted = await _runGuarded();
      if (!aborted) return;
    }
  }

  /// 녹화 때문에 중간에 멈췄으면 true
  Future<bool> _runGuarded() async {
    var aborted = false;
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/katago_bench');
      await dir.create(recursive: true);
      final app = (await PackageInfo.fromPlatform()).version;
      // 측정판(_rev)이 바뀌면 같은 앱 버전이라도 다시 잰다(지난번 crash 로 막힌 것 포함)
      final done = File('${dir.path}/done_${app}_r$_rev');
      final running = File('${dir.path}/running_${app}_r$_rev');
      if (await done.exists()) return false;
      if (await running.exists()) {
        // 지난번 측정 중에 앱이 죽었다(네이티브 충돌 등) — 다시 돌리지 않는다
        final raw = await running.readAsString();
        final bg = raw.endsWith('|bg');
        final last = bg ? raw.substring(0, raw.length - 3) : raw;
        final rest = last.endsWith('/rest') || last == 'start';
        // 엔진이 돌던 중 + 앱이 앞에 있었을 때만 충돌로 본다
        RecLog.instance.add(!bg && !rest ? 'katago_bench_crash' : 'katago_bench_killed',
            {'app': app, 'last': last, 'phase': rest ? 'rest' : 'engine', 'bg': bg});
        await running.rename(done.path);
        unawaited(RecLog.instance.flush());
        return false;
      }
      _running = running;
      _bg = false;
      _life ??= AppLifecycleListener(onStateChange: _onLife);
      await _write('start');
      _noModel = false;
      try {
        await _run(dir, running, app);
      } finally {
        _running = null;
      }
      if (_noModel) {
        await running.delete();
        RecLog.instance.add('katago_bench_skip', {'why': 'no_model', 'retry': 'next_launch'});
      } else if (_abort) {
        // 녹화가 시작돼 멈춤 — 충돌이 아니니 표시를 지우고 나중에 다시
        aborted = true;
        await running.delete();
        RecLog.instance.add('katago_bench_abort', {'why': 'recording'});
      } else {
        await running.rename(done.path);
      }
    } catch (e, st) {
      RecLog.instance.error('katago_bench', e, st);
    }
    unawaited(RecLog.instance.flush());
    return aborted;
  }

  Future<String?> _memBlock(String model) async {
    final s = await RecLog.instance.snapshot('katago_bench_mem');
    final free = (s['memFreeMB'] as num?)?.toInt();
    final need = model.contains('b18') ? _minFreeMbBig : _minFreeMb;
    if (s['memLow'] == true) return 'memLow';
    if (free == null) return model.contains('b18') ? 'memFree 모름' : null;
    if (free < need) return 'memFree $free < $need';
    return null;
  }

  Future<void> _run(Directory dir, File running, String app) async {
    final backends = <String>[];
    final probes = <String, String?>{};
    for (final b in ['eigen', 'opencl']) {
      probes[b] = KataGoEngine.probe(b);
      if (probes[b] != null) backends.add(b);
    }
    final sys0 = await RecLog.instance.snapshot('katago_bench_start');
    RecLog.instance.add('katago_bench_begin', {'app': app, 'rev': _rev, 'probe': probes, 'cpus': Platform.numberOfProcessors, 'mem_free_mb': sys0['memFreeMB']});
    final paths = await KataGoModels.instance.ensure(only: models.keys);
    if (paths.isEmpty) {
      RecLog.instance.add('katago_bench', {'ok': false, 'error': '모델 없음(서버 manifest extra 확인)'});
      // 모델이 없어서 못 잰 건 다 잰 게 아니다 — 하지만 녹화 abort 처럼 곧바로 다시 돌지 않고 다음 앱 실행 때(12-13 test31)
      _noModel = true;
      return;
    }
    final total = Stopwatch()..start();
    // 가벼운 것부터: eigen b6→b10→b18 을 다 잰 뒤 opencl 을 맨 끝에.
    // 한 백엔드가 한 번 실패하면 이번 실행에서는 그 백엔드를 더 부르지 않는다
    // (실패한 OpenCL 엔진을 다시 띄우다 앱이 죽은 일, S23 12-13).
    outer:
    for (final b in backends) {
      for (final m in models.entries) {
        if (_abort || RecorderBusy.busy) break outer;
        // 사용자가 AI 분석을 돌리는 중이면 끝날 때까지 기다린다(엔진은 하나만)
        while (PhoneAnalyzer.instance.running && !_abort) {
          await Future.delayed(const Duration(seconds: 20));
        }
        final path = paths[m.key];
        if (path == null) continue;
        final why = await _memBlock(m.key);
        if (why != null) {
          RecLog.instance.add('katago_bench_skip', {'backend': b, 'model': m.key, 'reason': why});
          continue;
        }
        await _write('${m.key}/$b');
        final ok = await _one(dir, m.key, path, b, m.value);
        await _write('${m.key}/$b/rest');
        // 다음 측정 전에 잠깐 식힌다(발열이 다음 숫자에 덜 섞이게)
        await Future.delayed(const Duration(seconds: 10));
        if (_abort) break outer;
        if (!ok) {
          RecLog.instance.add('katago_bench_skip', {'backend': b, 'after': m.key});
          break;
        }
      }
    }
    final sys1 = await RecLog.instance.snapshot('katago_bench_end');
    RecLog.instance.add('katago_bench_end', {
      'total_ms': total.elapsedMilliseconds,
      'thermal0': sys0['thermal'],
      'thermal1': sys1['thermal'],
      'batt_c0': sys0['batteryTempC'],
      'batt_c1': sys1['batteryTempC'],
    });
  }

  Future<bool> _one(Directory dir, String model, String path, String backend, int visits) async {
    final s0 = await RecLog.instance.snapshot('katago_bench_${model}_$backend');
    final threads = backend == 'opencl' ? 8 : 4;
    KataGoEngine? e;
    final row = <String, dynamic>{'model': model, 'backend': backend, 'threads': threads, 'visits': visits, 'model_bytes': await File(path).length()};
    try {
      final sw = Stopwatch()..start();
      e = await KataGoEngine.start(backend: backend, modelPath: path, workDir: '${dir.path}/work', searchThreads: threads);
      _cur = e;
      if (_abort) throw StateError('녹화 시작으로 멈춤');
      row['ready_ms'] = e.readyMs ?? sw.elapsedMilliseconds;
      // 데우기: 1 visit(OpenCL 커널·캐시가 처음 도는 시간은 여기서 뺀다)
      final warm = await e.analyze(_query('warm', 10, 1));
      row['warm_ms'] = warm.ms;
      final per = <String, dynamic>{};
      var sumV = 0, sumMs = 0;
      for (final p in positions.entries) {
        if (_abort) throw StateError('녹화 시작으로 멈춤');
        final r = await e.analyze(_query(p.key, p.value, visits));
        final vps = r.ms > 0 ? r.visits * 1000 / r.ms : 0;
        per[p.key] = {'v': r.visits, 'ms': r.ms, 'first_ms': r.firstMs, 'vps': double.parse(vps.toStringAsFixed(1)), 'wr': r.winrate, 'lead': r.scoreLead, 'best': r.bestMove};
        sumV += r.visits;
        sumMs += r.ms;
      }
      row['pos'] = per;
      row['vps'] = sumMs > 0 ? double.parse((sumV * 1000 / sumMs).toStringAsFixed(1)) : 0;
      row['ok'] = true;
    } catch (err) {
      row['ok'] = false;
      row['error'] = '$err';
    }
    final s1 = await RecLog.instance.snapshot('katago_bench_${model}_${backend}_end');
    row['pss_mb'] = s1['pssMB'];
    row['native_mb'] = s1['nativeMB'];
    row['mem_free_mb'] = s1['memFreeMB'];
    row['thermal0'] = s0['thermal'];
    row['thermal1'] = s1['thermal'];
    row['batt_c0'] = s0['batteryTempC'];
    row['batt_c1'] = s1['batteryTempC'];
    row['charging'] = s1['charging'];
    _cur = null;
    if (e != null) {
      row['exit'] = await e.stop();
      if (row['ok'] != true || e.errors.isNotEmpty) {
        row['errors'] = e.errors.take(5).toList();
        row['log_tail'] = e.log.reversed.take(12).toList().reversed.toList();
      }
      // OpenCL 은 어떤 장치를 골랐는지 로그에 남는다
      row['device'] = e.log.where((l) => l.contains('Found OpenCL Device') || l.contains('Using OpenCL Device') || l.contains('Eigen')).take(4).toList();
    }
    row['rev'] = _rev;
    RecLog.instance.add('katago_bench', row);
    unawaited(RecLog.instance.flush());
    return row['ok'] == true;
  }

  Map<String, dynamic> _query(String id, int nMoves, int visits) {
    var black = true;
    final moves = <List<String>>[];
    for (final m in _game.take(nMoves)) {
      moves.add([black ? 'B' : 'W', m]);
      black = !black;
    }
    return {
      'id': id,
      'moves': moves,
      'rules': 'korean',
      'komi': 6.5,
      'boardXSize': 19,
      'boardYSize': 19,
      'maxVisits': visits,
      'reportDuringSearchEvery': 0.2,
      'overrideSettings': {'maxTime': 60},
    };
  }
}
