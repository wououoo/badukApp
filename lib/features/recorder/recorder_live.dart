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
      return _Models(RecModels.instance.version.value ?? '?', paths: {for (final n in models) n: p[n]!});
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

  Future<void> start({String? gameId}) async {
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
      final dir = (gameId == null || !on) ? null : (await RecorderUploader.gameDir(gameId)).path;
      // 12-14: 늦게 확정된 돌 바로잡기 설정(서버 settings 'late' 묶음). 못 받았으면 빈 값 → 엔진 기본값
      final late = RecAppConfig.instance.group('late');
      final r = await _w!.call({'op': 'start', 'rate': 2.0, 'dir': dir, 'fmt': fmt, 'q': n('quality', jpegQuality).clamp(50, 100),
          'max': n('max_frames', 0), 'every': n('every', 1).clamp(1, 1000), 'late': late});
      RecLog.instance.add('live_engine', {'engine': 'dart', 'opencv': r['opencv'], 'model': _wModel, 'threads': threads, 'game': gameId,
          'config': cfg, 'config_from': cfgFrom, 'save': dir != null, 'maxQueue': maxQueue, 'late': r['late']});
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
      final r = await w.call({'op': 'selftest', 'imgs': imgs, 'ts': ts, 'rate': 2.0, 'late': RecAppConfig.instance.group('late')});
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
          out.send({'id': id, 'opencv': cv.openCvVersion(), 'late': {...lateCfg}});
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
          out.send({'id': id, 'frames': sv?.total ?? 0, 'bundles': sv?.bundles ?? 0, 'bytes': sv?.bytes ?? 0});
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
