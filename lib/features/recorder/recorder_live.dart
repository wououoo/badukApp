import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:dartcv4/dartcv.dart' as cv;
import 'package:flutter/services.dart';
import 'package:rec_engine/rec_engine.dart';

import 'rec_models.dart';
import 'rec_app_config.dart';
import 'recorder_log.dart';
import 'recorder_uploader.dart';

/// 폰 안 기록기 엔진(12-12 Dart 이식판, rec_engine + dartcv4). 안드로이드·아이폰 같은 코드.
/// 촬영 중 0.5초마다 한 장을 별도 isolate 의 엔진에 넣는다. 앞 장을 읽는 중이면 새 장은 버린다(dropped).
/// 30초마다 단계별 시간(판 찾기·줄 맞추기·모델·SIFT)과 폰 상태를 로그로 남긴다.
class RecorderLive {
  RecorderLive._();
  static final instance = RecorderLive._();

  static const models = ['corner_v1_h8', 'stone_v4f'];
  static const threads = 2;

  /// 개발 단계(12-12 사용자 확정): 엔진에 넣은 장을 원본 그대로 전부 저장해 올린다(학습·재현용).
  /// 'jpg' = 품질 95 로 저장하고 **해독한 그림을 엔진에 넣는다** → PC 가 같은 파일을 해독하면 엔진 입력이 화소까지 같다.
  /// 'png' = 무손실(엔진엔 원본을 넣는다, 파일이 4~6배 크다). 장마다 넣은 그림의 화소 합(sum)을 같이 적어 PC 에서 확인한다.
  /// 아래는 서버 설정(/api/rec/config)을 못 받았을 때의 앱 기본값. 개발 중이라 기본은 보냄.
  static const frameFormat = 'jpg';
  static const jpegQuality = 95;
  /// 엔진이 앞 장을 읽는 동안(판 처음 찾기 ~1.2초) 기다리게 둘 수 있는 장 수. 넘으면 버린다(dropped)
  static const maxQueue = 8;

  bool available = true;
  int moves = 0;
  int dropped = 0;
  int fed = 0;
  DateTime? _last;
  DateTime? _t0;
  int _inflight = 0;
  bool _camLogged = false;

  _Worker? _w;

  /// 마지막으로 받은 서버 설정(촬영 화면이 조각 길이 chunk_sec 를 여기서 읽는다)
  Map<String, dynamic> config = {};

  // 30초 묶음 통계
  int _winFrames = 0;
  double _winMs = 0, _winMax = 0;
  DateTime _winAt = DateTime.now();

  /// 엔진에 줄 모델: 받아 둔 모델(앱 지원 폴더, [RecModels])이 있으면 그 경로, 없으면 앱에 묶인 기본 모델(assets) 바이트.
  /// (12-13) assets 는 받기 전·못 받았을 때의 대체용으로 남겨 둔다. 앱 크기를 줄일 때 뺀다.
  Future<_Models> _models() async {
    final p = await RecModels.instance.paths();
    if (p != null && models.every(p.containsKey)) {
      // 12-15: 필수 둘 밖에 manifest 에 실려 온 모델(보조 모델 aux_v5br 등, 서버 settings vis_aux_model 이 이름으로 고른다)도 엔진에 등록
      return _Models(RecModels.instance.version.value ?? '?', paths: Map<String, String>.of(p));
    }
    final m = <String, Uint8List>{};
    for (final n in models) {
      final b = await rootBundle.load('assets/recorder/$n.onnx');
      m[n] = b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes);
    }
    return _Models('asset', bytes: m);
  }

  String? _wModel;

  /// 지금 쓸 모델로 엔진을 띄운다. 모델 버전이 바뀌었으면 엔진을 새로 띄운다.
  Future<_Worker> _worker() async {
    final m = await _models();
    if (_w != null && _wModel != m.version) {
      _w!.close();
      _w = null;
    }
    _wModel = m.version;
    return _w ??= await _Worker.spawn(m);
  }

  /// 이 판의 영상·사진 올리기 설정(12-15). full 이 아니면 장 묶음(.rfb)을 남기지 않는다
  UploadPlan plan = UploadPlan.full;

  Future<void> start({String? gameId, UploadPlan? upload}) async {
    plan = upload ?? UploadPlan.full;
    moves = 0;
    dropped = 0;
    fed = 0;
    _last = null;
    _t0 = DateTime.now();
    _winFrames = 0;
    _winMs = 0;
    _winMax = 0;
    _winAt = DateTime.now();
    _inflight = 0;
    _camLogged = false;
    available = true;
    try {
      await _worker();
      // 장 사진 저장 설정: 서버 DB 에서 켜고 끈다(앱 업데이트 없이). 못 받으면 앱 기본값
      var cfg = <String, dynamic>{'photos': '1', 'fmt': frameFormat, 'quality': '$jpegQuality', 'max_frames': '0', 'every': '1', 'chunk_sec': '300'};
      var cfgFrom = 'app';
      // 12-13: 서버 앱 설정(/api/me/features, 기본 < 요금제 < 사용자)의 recorder 묶음. 못 받으면 마지막으로 받은 값
      await RecAppConfig.instance.refresh();
      final rc = RecAppConfig.instance.group('recorder');
      if (rc.isNotEmpty) {
        cfg = {...cfg, ...rc};
        cfgFrom = 'server';
        config = cfg;
      } else {
        RecLog.instance.add('config_fail', {'error': '서버 설정을 받은 적 없음'});
      }
      int n(String k, int d) => int.tryParse('${cfg[k]}') ?? d;
      final on = '${cfg['photos']}' == '1';
      final fmt = '${cfg['fmt']}' == 'png' ? 'png' : 'jpg';
      final gdir = gameId == null ? null : (await RecorderUploader.gameDir(gameId)).path;
      // 장 묶음은 full 모드에서만(light·none 은 영상·장면을 안 보냄, 12-15)
      final dir = (gdir == null || !on || plan.mode != 'full') ? null : gdir;
      // light: 후보 장면을 폰에 잠시 남겼다가 판 끝에 애매한 장면만 골라 s*.jpg 로 대기열에 넣는다
      final light = (gdir == null || plan.mode != 'light')
          ? null
          : {'tmp': '$gdir/light_tmp', 'out': gdir, 'every': plan.everySec, 'side': plan.side, 'q': plan.quality,
              'unknown': plan.unknown, 'max': plan.maxShots};
      // 12-14: 늦게 확정된 돌 바로잡기 설정(서버 settings 'late' 묶음). 못 받았으면 빈 값 → 엔진 기본값
      // 12-15 tf12: 판독 앞단 보정('vis' 묶음)도 같은 번들로 넘긴다(엔진 Live 가 late·vis 키를 각각 받는다)
      final late = _engineSettings();
      final r = await _w!.call({'op': 'start', 'rate': 2.0, 'dir': dir, 'fmt': fmt, 'q': n('quality', jpegQuality).clamp(50, 100),
          'max': n('max_frames', 0), 'every': n('every', 1).clamp(1, 1000), 'late': late, 'light': light});
      RecLog.instance.add('live_engine', {'engine': 'dart', 'opencv': r['opencv'], 'model': _wModel, 'threads': threads, 'game': gameId,
          'config': cfg, 'config_from': cfgFrom, 'save': dir != null, 'maxQueue': maxQueue, 'late': r['late'], 'upload': plan.mode});
    } catch (e, st) {
      available = false;
      RecLog.instance.error('live_start', e, st);
    }
  }

  /// 카메라 한 장. 0.5초가 안 지났으면 넘긴다. 엔진이 앞 장을 읽는 중이면 줄 세워 두고(최대 [maxQueue]) 넘치면 버린다.
  void offer(CameraImage img) {
    if (!available || _w == null) return;
    final now = DateTime.now();
    final l = _last;
    if (l != null && now.difference(l) < const Duration(milliseconds: 500)) return;
    _last = now;
    if (!_camLogged) {
      _camLogged = true;
      RecLog.instance.add('live_engine', {
        'camera': {
          'w': img.width, 'h': img.height, 'format': img.format.group.name, 'raw': '${img.format.raw}',
          'planes': [for (final p in img.planes) {'rowStride': p.bytesPerRow, 'pixelStride': p.bytesPerPixel, 'len': p.bytes.length,
            'w': p.width, 'h': p.height}],
        },
      });
    }
    if (_inflight >= maxQueue) {
      dropped++;
      return;
    }
    if (img.planes.length < 2) return;
    _inflight++;
    final t = now.difference(_t0 ?? now).inMilliseconds / 1000.0;
    final p = img.planes;
    // iOS 는 yuv420 을 NV12(Y 면 + UV 섞인 면 2개)로 준다 → U 는 UV 면 그대로, V 는 한 칸 밀어서, 간격 2
    final nv12 = p.length == 2;
    _w!.call({
      'op': 'feed',
      't': t,
      'w': img.width,
      'h': img.height,
      'ys': p[0].bytesPerRow,
      'uvs': p[1].bytesPerRow,
      'ups': nv12 ? 2 : (p[1].bytesPerPixel ?? 1),
      'y': TransferableTypedData.fromList([p[0].bytes]),
      'u': TransferableTypedData.fromList([p[1].bytes]),
      'v': TransferableTypedData.fromList([nv12 ? Uint8List.sublistView(p[1].bytes, 1) : p[2].bytes]),
    }).then((r) {
      fed++;
      if (r['bundle'] == true) RecorderUploader.instance.kick(); // 장 묶음 하나가 다 찼다 → 올리기
      final n = r['moves'] as int;
      if (n != moves) RecLog.instance.add('live_moves', {'moves': n, 't': t});
      moves = n;
      final ms = (r['ms'] as num).toDouble();
      _winFrames++;
      _winMs += ms;
      if (ms > _winMax) _winMax = ms;
      if (DateTime.now().difference(_winAt) >= const Duration(seconds: 30)) unawaited(_flushWindow());
    }).catchError((e) {
      available = false; // 엔진이 깨지면 이 촬영에서는 끈다(영상은 그대로 올라간다)
      RecLog.instance.add('live_error', {'error': '$e'});
    }).whenComplete(() => _inflight--);
  }

  /// 촬영 전 판 찾기를 폰 안에서(12-14, 서버 /api/rec/detect 와 같은 계산: rec_engine detectBoard = recorder.grid.locate 이식).
  /// 미리보기의 밝기(Y) 면만 쓴다. 서버로 보내던 사진과 같게 긴 변 1280 넘으면 두 칸마다 한 화소.
  /// 결과 지도(found/state/reason/corners/width/height/angle/cell/conf) + ms. 엔진을 못 띄우면 예외 → 부른 쪽이 서버로.
  Future<Map<String, dynamic>> detectLocal(CameraImage f, Map<String, dynamic> opts) async {
    if (f.planes.isEmpty) throw StateError('no plane');
    final w = await _worker();
    final p = f.planes.first;
    final sw = Stopwatch()..start();
    final r = await w.call({
      'op': 'detect',
      'w': f.width,
      'h': f.height,
      'ys': p.bytesPerRow,
      'y': TransferableTypedData.fromList([p.bytes]),
      'opts': opts,
    });
    return {...Map<String, dynamic>.from(r)..remove('id'), 'ms': sw.elapsedMilliseconds};
  }

  /// 사진으로 계가(12-14): 사진 파일(jpg/png 바이트) 한 장을 판 찾기 + 돌 판별 모델로 읽는다(rec_engine readPhoto).
  /// 결과: found, conf, corners, board(361), unsure(칸 번호), prob, ms. 엔진을 못 띄우면 예외.
  Future<Map<String, dynamic>> readPhotoBytes(Uint8List bytes, {double minConf = 0.7, int maxSide = 1920}) async {
    final w = await _worker();
    final sw = Stopwatch()..start();
    final r = await w.call({'op': 'photo', 'img': TransferableTypedData.fromList([bytes]), 'min_conf': minConf, 'max_side': maxSide});
    return {...Map<String, dynamic>.from(r)..remove('id'), 'ms': sw.elapsedMilliseconds};
  }

  /// 대국 끝: 남은 장을 다 읽힌 뒤 마지막 장 묶음을 닫는다(올리기 대기열에 들어간다). markFinished 전에 부른다.
  Future<void> endGame() async {
    if (_w == null) return;
    try {
      final r = await _w!.call({'op': 'end'});
      RecLog.instance.add('frames_saved', {'frames': r['frames'], 'bundles': r['bundles'], 'bytes': r['bytes']});
      if (r['light'] is Map) RecLog.instance.add('light_shots', Map<String, dynamic>.from(r['light'] as Map));
      RecorderUploader.instance.kick();
    } catch (e, st) {
      RecLog.instance.error('frames_end', e, st);
    }
  }

  Future<void> _flushWindow() async {
    final n = _winFrames;
    final avg = n == 0 ? 0 : _winMs / n;
    final mx = _winMax;
    _winFrames = 0;
    _winMs = 0;
    _winMax = 0;
    _winAt = DateTime.now();
    Map prof = {};
    try {
      prof = await _w!.call({'op': 'prof'});
    } catch (_) {}
    RecLog.instance.add('live_perf', {
      'frames': n, 'avg_ms': avg.round(), 'max_ms': mx.round(), 'fed': fed, 'dropped': dropped, 'queue': _inflight, 'moves': moves,
      'prof': prof['prof'], 'based': prof['based'],
    });
    unawaited(RecLog.instance.snapshot('live'));
  }

  Future<String> sgf({bool finalize = false}) async {
    if (!available || _w == null) return '';
    try {
      final r = await _w!.call({'op': 'sgf', 'final': finalize});
      return r['sgf'] as String;
    } catch (e) {
      RecLog.instance.add('live_error', {'where': 'sgf', 'error': '$e'});
      return '';
    }
  }

  Future<String> stats() async {
    if (_w == null) return '';
    try {
      await _flushWindow();
      final r = await _w!.call({'op': 'stats'});
      return '${r['stats']}';
    } catch (_) {
      return '';
    }
  }

  /// 앱을 켤 때 한 번: 자산의 장면 60장(st 앞부분 960×540)을 따로 띄운 엔진에 넣고 기보·속도를 로그로 보낸다.
  /// 설치만 해도 이 폰의 속도와 PC 결과의 일치를 서버 로그(ev=selftest)에서 본다.
  /// PC 기준: D:\git\record-lab\dart_engine\results\selftest_pc.json
  static bool _selfDone = false;
  Future<void> selfTest() async {
    if (_selfDone) return;
    _selfDone = true;
    try {
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      final names = manifest.listAssets().where((a) => a.startsWith('assets/recorder/selftest/') && a.endsWith('.jpg')).toList()..sort();
      final imgs = <TransferableTypedData>[];
      final ts = <double>[];
      for (final a in names) {
        final b = await rootBundle.load(a);
        imgs.add(TransferableTypedData.fromList([b.buffer.asUint8List(b.offsetInBytes, b.lengthInBytes)]));
        final base = a.split('/').last;
        ts.add(int.parse(base.substring(1, base.length - 4)) / 1000.0);
      }
      unawaited(RecLog.instance.snapshot('selftest_start'));
      final mo = await _models();
      final w = await _Worker.spawn(mo);
      final sw = Stopwatch()..start();
      final r = await w.call({'op': 'selftest', 'imgs': imgs, 'ts': ts, 'rate': 2.0, 'late': _engineSettings()});
      w.close();
      RecLog.instance.add('selftest', {...Map<String, dynamic>.from(r)..remove('id'), 'model': mo.version, 'wall_ms': sw.elapsedMilliseconds, 'n': names.length});
      unawaited(RecLog.instance.snapshot('selftest_end'));
      unawaited(RecLog.instance.flush());
    } catch (e, st) {
      RecLog.instance.error('selftest', e, st);
      unawaited(RecLog.instance.flush());
    }
  }
}

/// 엔진 설정 번들: 서버 settings 'late'(늦은 돌·tfill) + 'vis'(판독 앞단 보정) 묶음. 키가 겹치지 않는다
Map<String, dynamic> _engineSettings() =>
    {...RecAppConfig.instance.group('late'), ...RecAppConfig.instance.group('vis')};

/// 엔진을 돌리는 isolate 하나. 요청은 차례로 처리한다.
class _Worker {
  _Worker(this._iso, this._send, this._recv, this._wait);
  final Isolate _iso;
  final SendPort _send;
  final ReceivePort _recv;
  final Map<int, Completer<Map>> _wait;
  int _id = 0;

  static Future<_Worker> spawn(_Models models) async {
    final recv = ReceivePort();
    final wait = <int, Completer<Map>>{};
    final c = Completer<SendPort>();
    recv.listen((m) {
      if (m is SendPort) {
        c.complete(m);
      } else if (m is Map) {
        final k = wait.remove(m['id']);
        if (k == null) return;
        if (m['error'] != null) {
          k.completeError(_EngineError('${m['error']}\n${m['stack'] ?? ''}'));
        } else {
          k.complete(m);
        }
      }
    });
    final iso = await Isolate.spawn(_main, recv.sendPort, debugName: 'rec_engine');
    final w = _Worker(iso, await c.future, recv, wait);
    await w.call({
      'op': 'init',
      if (models.bytes != null) 'models': {for (final e in models.bytes!.entries) e.key: TransferableTypedData.fromList([e.value])},
      if (models.paths != null) 'paths': models.paths,
      'threads': RecorderLive.threads,
    });
    return w;
  }

  Future<Map> call(Map<String, dynamic> m) {
    final id = ++_id;
    final c = Completer<Map>();
    _wait[id] = c;
    _send.send({...m, 'id': id});
    return c.future;
  }

  void close() {
    _iso.kill(priority: Isolate.immediate);
    _recv.close();
  }
}

/// 엔진에 줄 모델: 받은 파일 경로(paths) 또는 앱 안 기본 모델 바이트(bytes)
class _Models {
  _Models(this.version, {this.paths, this.bytes});
  final String version; // 받은 버전 이름 또는 'asset'
  final Map<String, String>? paths;
  final Map<String, Uint8List>? bytes;
}

class _EngineError implements Exception {
  _EngineError(this.msg);
  final String msg;
  @override
  String toString() => msg;
}

// ── 아래는 isolate 안 ──

void _main(SendPort out) {
  final inbox = ReceivePort();
  out.send(inbox.sendPort);
  Live? lv;
  var frames = 0;
  var msSum = 0.0;
  _Frames? save;
  _Light? light;
  inbox.listen((dynamic raw) {
    final m = raw as Map;
    final id = m['id'];
    try {
      switch (m['op']) {
        case 'init':
          cv.setNumThreads(m['threads'] as int);
          ((m['models'] as Map?) ?? {}).forEach((k, v) => Nn.register(k as String, data: (v as TransferableTypedData).materialize().asUint8List()));
          // 받은 모델은 여기서 한 번에 읽어 메모리에 올린다(촬영 중 파일이 지워져도 엔진은 계속 돈다. 나중에 복호화도 이 자리)
          ((m['paths'] as Map?) ?? {}).forEach((k, v) => Nn.register(k as String, data: File(v as String).readAsBytesSync()));
          out.send({'id': id});
        case 'start':
          lv = Live(rate: (m['rate'] as num).toDouble(), settings: (m['late'] as Map?) ?? const {});
          frames = 0;
          msSum = 0;
          Prof.take();
          save?.close();
          save = m['dir'] == null ? null : _Frames(m['dir'] as String, m['fmt'] as String, m['q'] as int, m['max'] as int, m['every'] as int);
          light?.discard();
          light = m['light'] == null ? null : _Light(Map<String, dynamic>.from(m['light'] as Map));
          out.send({'id': id, 'opencv': cv.openCvVersion(), 'late': {...lateCfg, ...visCfg}});
        case 'feed':
          final sw = Stopwatch()..start();
          var f = _bgr(m);
          final cw = m['w'] as int, ch = m['h'] as int;
          Uint8List? enc;
          final sv = (save != null && save!.want(frames)) ? save : null;
          if (sv != null) {
            final (ok, bytes) = cv.imencode(sv.fmt == 'png' ? '.png' : '.jpg', f,
                params: sv.fmt == 'png' ? null : cv.VecI32.fromList([cv.IMWRITE_JPEG_QUALITY, sv.q]));
            if (ok) {
              enc = bytes;
              if (sv.fmt != 'png') {
                // 해독한 그림을 엔진에 넣는다: PC 에서 이 파일을 해독해 넣으면 입력이 같다
                final d = cv.imdecode(bytes, cv.IMREAD_COLOR);
                f.dispose();
                f = d;
              }
            }
          }
          final encMs = sw.elapsedMicroseconds / 1000.0;
          final t = (m['t'] as num).toDouble();
          final l = lv ??= Live(rate: 2.0);
          l.feed(t, f);
          final ms = sw.elapsedMicroseconds / 1000.0;
          try {
            light?.feed(t, f, l);
          } catch (_) {}
          var closed = false;
          if (sv != null && enc != null) {
            var sum = 0;
            for (final b in f.data) {
              sum += b;
            }
            closed = sv.add({
              'i': frames, 't': t, 'w': f.cols, 'h': f.rows, 'cam_w': cw, 'cam_h': ch, 'fmt': sv.fmt, 'q': sv.q, 'sum': sum,
              'moves': l.movesCount, 'obs': l.sess.lastObs.join(), 'based': l.based, 'ms': double.parse(ms.toStringAsFixed(1)),
              'enc_ms': double.parse(encMs.toStringAsFixed(1)),
            }, enc);
          }
          f.dispose();
          frames++;
          msSum += ms;
          out.send({'id': id, 'moves': l.movesCount, 'ms': ms, 'bundle': closed});
        case 'detect':
          final w = m['w'] as int, h = m['h'] as int, ys = m['ys'] as int;
          final y = (m['y'] as TransferableTypedData).materialize().asUint8List();
          final k = (w > 1280 || h > 1280) ? 2 : 1;
          final ow = w ~/ k, oh = h ~/ k;
          final g = Uint8List(ow * oh);
          for (var r = 0; r < oh; r++) {
            final row = r * k * ys;
            for (var c = 0; c < ow; c++) {
              final i = row + c * k;
              g[r * ow + c] = i < y.length ? y[i] : 0;
            }
          }
          final gm = matU8(oh, ow, 1, g);
          final bgr = cv.cvtColor(gm, cv.COLOR_GRAY2BGR);
          gm.dispose();
          final o = (m['opts'] as Map?) ?? const {};
          double d(String key, double v) => double.tryParse('${o[key] ?? ''}') ?? v;
          final res = detectBoard(bgr,
              minAngle: d('min_angle', 45), minCell: d('min_cell', 28), warnAngle: d('warn_angle', 40),
              warnCell: d('warn_cell', 22), darkMean: d('dark_mean', 45));
          bgr.dispose();
          out.send({'id': id, ...res});
        case 'photo':
          final img = cv.imdecode((m['img'] as TransferableTypedData).materialize().asUint8List(), cv.IMREAD_COLOR);
          if (img.isEmpty) {
            out.send({'id': id, 'found': false, 'bad_image': true});
          } else {
            final res = readPhoto(img, minConf: (m['min_conf'] as num).toDouble(), maxSide: m['max_side'] as int);
            img.dispose();
            out.send({'id': id, ...res});
          }
        case 'end':
          final sv = save;
          save = null;
          sv?.close();
          final lt = light;
          light = null;
          Map<String, Object?>? shots;
          if (lt != null) {
            try {
              shots = lt.finish(lv);
            } catch (e) {
              shots = {'n': 0, 'bytes': 0, 'error': '$e'};
              lt.discard();
            }
          }
          out.send({'id': id, 'frames': sv?.total ?? 0, 'bundles': sv?.bundles ?? 0, 'bytes': sv?.bytes ?? 0, 'light': shots});
        case 'prof':
          out.send({'id': id, 'prof': Prof.take(), 'based': lv?.based});
        case 'sgf':
          out.send({'id': id, 'sgf': lv == null ? '' : lv!.sgf(final_: m['final'] == true)});
        case 'stats':
          out.send({'id': id, 'stats': 'frames=$frames avg_ms=${frames == 0 ? 0 : (msSum / frames).round()} based=${lv?.based}'});
        case 'selftest':
          final imgs = m['imgs'] as List;
          final ts = (m['ts'] as List).cast<double>();
          final live = Live(rate: (m['rate'] as num).toDouble(), settings: (m['late'] as Map?) ?? const {});
          Prof.take();
          final per = <int>[];
          int? sum0;
          final sw = Stopwatch()..start();
          for (var i = 0; i < imgs.length; i++) {
            final bytes = (imgs[i] as TransferableTypedData).materialize().asUint8List();
            final a = Stopwatch()..start();
            final f = cv.imdecode(bytes, cv.IMREAD_COLOR);
            if (i == 0) {
              var s = 0;
              for (final b in f.data) {
                s += b;
              }
              sum0 = s; // 첫 장 해독 결과 화소 합: PC(cv2)와 같으면 JPEG 해독이 같다
            }
            live.feed(ts[i], f);
            f.dispose();
            per.add(a.elapsedMilliseconds);
          }
          final total = sw.elapsedMilliseconds;
          final sorted = [...per]..sort();
          out.send({
            'id': id,
            'sgf': live.sgf(final_: true),
            'moves': live.movesCount,
            'frames': imgs.length,
            'total_ms': total,
            'avg_ms': per.isEmpty ? 0 : (per.reduce((a, b) => a + b) / per.length).round(),
            'p50_ms': sorted.isEmpty ? 0 : sorted[sorted.length ~/ 2],
            'max_ms': sorted.isEmpty ? 0 : sorted.last,
            'first_pixel_sum': sum0,
            'prof': Prof.take(),
            'opencv': cv.openCvVersion(),
            'threads': cv.getNumThreads(),
          });
        default:
          out.send({'id': id, 'error': 'unknown op ${m['op']}'});
      }
    } catch (e, st) {
      out.send({'id': id, 'error': e.toString(), 'stack': st.toString()});
    }
  });
}

/// 엔진에 넣은 장 묶음 파일(개발 단계 저장). 대국 폴더에 fNNNNN.rfb 로 120장(1분)씩.
/// 형식: 'RFB1' + [u32 메타 길이, 메타 JSON(utf8), u32 그림 길이, 그림(jpg/png)]… (리틀 엔디언)
/// 쓰는 동안은 .part, 다 차면 .rfb 로 이름을 바꾼다 → 올리기 대기열(RecorderUploader)이 가져간다.
class _Frames {
  _Frames(this.dir, this.fmt, this.q, this.max, this.every);
  final String dir, fmt;
  final int q, max, every;

  /// 엔진에 넣은 i 번째 장을 저장할까(every 장마다 1장, 대국당 max 장까지, 0 = 제한 없음)
  bool want(int i) => i % every == 0 && (max <= 0 || total < max);
  static const per = 120;
  RandomAccessFile? _f;
  String? _part;
  int _n = 0, seq = 0, total = 0, bundles = 0, bytes = 0;

  /// 한 장 쓴다. 묶음이 다 차서 닫았으면 true
  bool add(Map<String, Object?> meta, Uint8List img) {
    if (_f == null) {
      _part = '$dir/f${seq.toString().padLeft(5, '0')}.part';
      _f = File(_part!).openSync(mode: FileMode.write);
      _f!.writeFromSync(ascii.encode('RFB1'));
    }
    final mb = utf8.encode(jsonEncode(meta));
    final hd = ByteData(4);
    hd.setUint32(0, mb.length, Endian.little);
    _f!.writeFromSync(hd.buffer.asUint8List());
    _f!.writeFromSync(mb);
    hd.setUint32(0, img.length, Endian.little);
    _f!.writeFromSync(hd.buffer.asUint8List());
    _f!.writeFromSync(img);
    bytes += img.length + mb.length + 8;
    total++;
    if (++_n >= per) {
      close();
      return true;
    }
    return false;
  }

  void close() {
    final f = _f;
    if (f == null) return;
    f.closeSync();
    File(_part!).renameSync(_part!.replaceAll('.part', '.rfb'));
    _f = null;
    _n = 0;
    seq++;
    bundles++;
  }
}

/// light 모드(12-15): 애매한 장면만 저화질 jpg 로 골라 남긴다.
/// 촬영 중엔 every 초마다 한 장, 그리고 손에 가린 칸(모름)이 unknown 이상으로 늘 때·줄 때 한 장씩 tmp 에 잠시 남긴다.
/// 판 끝에 고른다: ① 확인 필요·추정 수(check/guess)의 앞뒤 장면 ② 모름 칸이 많던 순간의 앞(직전 정기 장면)·뒤(줄어든 직후).
/// 고른 것은 대국 폴더에 s00000.jpg… + shots.json(시각·까닭)으로 두고 나머지는 지운다(상한 max 장).
class _Light {
  _Light(Map<String, dynamic> c)
      : tmp = c['tmp'] as String,
        out = c['out'] as String,
        every = (c['every'] as num).toDouble(),
        side = c['side'] as int,
        q = c['q'] as int,
        unknown = c['unknown'] as int,
        max = c['max'] as int {
    final d = Directory(tmp);
    if (d.existsSync()) d.deleteSync(recursive: true);
    d.createSync(recursive: true);
  }
  final String tmp, out;
  final double every;
  final int side, q, unknown, max;
  final shots = <({double t, String path, String kind, int occl})>[];
  final spikes = <({double t0, double t1, int peak})>[];
  double _last = -1e9;
  bool _high = false;
  double _spikeT0 = 0;
  int _peak = 0;

  void _save(double t, cv.Mat f, String kind, int occl) {
    final big = f.cols > f.rows ? f.cols : f.rows;
    final small = big > side ? cv.resize(f, (f.cols * side ~/ big, f.rows * side ~/ big), interpolation: cv.INTER_AREA) : f;
    final (ok, bytes) = cv.imencode('.jpg', small, params: cv.VecI32.fromList([cv.IMWRITE_JPEG_QUALITY, q]));
    if (!identical(small, f)) small.dispose();
    if (!ok) return;
    final p = '$tmp/${(t * 1000).round()}_$kind.jpg';
    File(p).writeAsBytesSync(bytes);
    shots.add((t: t, path: p, kind: kind, occl: occl));
    _last = t;
  }

  void feed(double t, cv.Mat f, Live l) {
    var occl = 0;
    for (final v in l.sess.lastObs) {
      if (v == 3) occl++; // OCCLUDED
    }
    if (!_high && occl >= unknown) {
      _high = true;
      _spikeT0 = t;
      _peak = occl;
      if (t - _last >= 2) _save(t, f, 'during', occl);
    } else if (_high) {
      if (occl > _peak) _peak = occl;
      if (occl < unknown) {
        _high = false;
        spikes.add((t0: _spikeT0, t1: t, peak: _peak));
        _save(t, f, 'after', occl);
        return;
      }
    }
    if (t - _last >= every) _save(t, f, 'every', occl);
  }

  /// 고르고 정리한다. 돌려주는 것: n 장, bytes, 까닭별 수
  Map<String, Object?> finish(Live? lv) {
    final pick = <String, String>{}; // path → why
    void add(({double t, String path, String kind, int occl})? s, String why) {
      if (s == null || pick.length >= max || pick.containsKey(s.path)) return;
      pick[s.path] = why;
    }

    ({double t, String path, String kind, int occl})? before(double t) {
      ({double t, String path, String kind, int occl})? b;
      for (final s in shots) {
        if (s.t <= t) b = s;
      }
      return b;
    }

    ({double t, String path, String kind, int occl})? after(double t) {
      for (final s in shots) {
        if (s.t >= t) return s;
      }
      return null;
    }

    // ① 확인 필요·추정 수
    if (lv != null) {
      for (final m in lv.best().moves) {
        if (!(m.check || m.guess)) continue;
        add(before(m.lo), m.check ? 'check' : 'guess');
        add(after(m.hi), m.check ? 'check' : 'guess');
      }
    }
    // ② 모름 칸이 많던 순간(많던 순서대로): 직전 장면 + 줄어든 직후
    final sp = [...spikes]..sort((a, b) => b.peak.compareTo(a.peak));
    for (final k in sp) {
      add(before(k.t0 - 0.001), 'unknown');
      add(after(k.t1), 'unknown');
    }
    final chosen = shots.where((s) => pick.containsKey(s.path)).toList()..sort((a, b) => a.t.compareTo(b.t));
    final meta = <String, Object?>{};
    var bytes = 0;
    final why = <String, int>{};
    for (var i = 0; i < chosen.length; i++) {
      final s = chosen[i];
      final w = pick[s.path]!;
      why[w] = (why[w] ?? 0) + 1;
      meta['$i'] = {'t': s.t, 'why': w, 'occl': s.occl};
    }
    // 대기열이 사진을 집기 전에 시각·까닭부터 적는다
    if (chosen.isNotEmpty) File('$out/shots.json').writeAsStringSync(jsonEncode(meta));
    for (var i = 0; i < chosen.length; i++) {
      final dst = '$out/s${i.toString().padLeft(5, '0')}.jpg';
      File(chosen[i].path).renameSync(dst);
      bytes += File(dst).lengthSync();
    }
    final kept = shots.length;
    discard();
    return {'n': chosen.length, 'bytes': bytes, 'candidates': kept, 'spikes': spikes.length, 'why': why};
  }

  void discard() {
    try {
      final d = Directory(tmp);
      if (d.existsSync()) d.deleteSync(recursive: true);
    } catch (_) {}
  }
}

/// YUV_420_888(면마다 줄 간격·화소 간격이 다를 수 있다) → BGR. 세로면 시계 방향으로 돌려 가로로(영상과 같은 방향).
cv.Mat _bgr(Map m) {
  final w = m['w'] as int, h = m['h'] as int;
  final ys = m['ys'] as int, uvs = m['uvs'] as int, ups = m['ups'] as int;
  final y = (m['y'] as TransferableTypedData).materialize().asUint8List();
  final u = (m['u'] as TransferableTypedData).materialize().asUint8List();
  final v = (m['v'] as TransferableTypedData).materialize().asUint8List();
  final hw = w ~/ 2, hh = h ~/ 2;
  final out = Uint8List(w * h + 2 * hw * hh);
  for (var r = 0; r < h; r++) {
    final s = r * ys;
    final e = s + w <= y.length ? s + w : y.length;
    if (s < e) out.setRange(r * w, r * w + (e - s), y, s);
  }
  var o = w * h;
  for (final p in [u, v]) {
    for (var r = 0; r < hh; r++) {
      final base = r * uvs;
      for (var c = 0; c < hw; c++) {
        final i = base + c * ups;
        out[o++] = i < p.length ? p[i] : 0;
      }
    }
  }
  final yuv = matU8(h * 3 ~/ 2, w, 1, out);
  var bgr = cv.cvtColor(yuv, cv.COLOR_YUV2BGR_I420);
  yuv.dispose();
  if (bgr.rows > bgr.cols) {
    final r = cv.rotate(bgr, cv.ROTATE_90_CLOCKWISE);
    bgr.dispose();
    bgr = r;
  }
  return bgr;
}
