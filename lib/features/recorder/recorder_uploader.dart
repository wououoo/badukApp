import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_log.dart';

/// 영상 조각 올리기 대기열.
///
/// 조각은 앱 문서 폴더 recorder/<대국ID>/c00000.mp4 로 저장되고,
/// S3 에 올라가 서버가 '받음'을 확인해 준 뒤에만 지운다(앱이 꺼져도 다음에 이어서 올림).
/// 대국 폴더에 'finish' 표시가 있고 조각이 다 올라가면 서버에 끝났다고 알린다.
class RecorderUploader extends ChangeNotifier {
  RecorderUploader._();
  static final RecorderUploader instance = RecorderUploader._();

  bool _running = false;
  int pending = 0;
  /// 대국별 아직 안 올라간 조각 수(끝 표시만 남았으면 0)
  Map<String, int> pendingByGame = {};
  String? lastError;

  static Future<Directory> root() async {
    final d = Directory('${(await getApplicationDocumentsDirectory()).path}/recorder');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static Future<Directory> gameDir(String gameId) async {
    final d = Directory('${(await root()).path}/$gameId');
    if (!await d.exists()) await d.create(recursive: true);
    return d;
  }

  static String chunkName(int seq) => 'c${seq.toString().padLeft(5, '0')}.mp4';

  /// 이 판의 올리기 설정을 대기열 폴더에 적는다(12-15, 앱이 꺼졌다 켜져도 같은 모드로 처리).
  /// 파일이 없는 옛 대기열은 full(지금까지 동작).
  static Future<void> setPlan(String gameId, UploadPlan plan) async {
    final dir = await gameDir(gameId);
    await File('${dir.path}/upload.json').writeAsString(jsonEncode(plan.toJson()), flush: true);
  }

  static UploadPlan planOf(Directory d) {
    try {
      final f = File('${d.path}/upload.json');
      if (f.existsSync()) return UploadPlan.fromJson(Map<String, dynamic>.from(jsonDecode(f.readAsStringSync()) as Map));
    } catch (_) {}
    return UploadPlan.full;
  }

  StreamSubscription? _net;

  /// 조각 하나를 대기열 폴더로 옮긴다.
  Future<void> addChunk(String gameId, int seq, String recordedPath) async {
    final dir = await gameDir(gameId);
    final dst = '${dir.path}/${chunkName(seq)}';
    try {
      await File(recordedPath).rename(dst);
    } catch (_) {
      await File(recordedPath).copy(dst);
      await File(recordedPath).delete();
    }
    kick();
  }

  Future<void> markFinished(String gameId) async {
    final dir = await gameDir(gameId);
    await File('${dir.path}/finish').writeAsString('1');
    kick();
  }

  /// 대기열을 돌린다(이미 돌고 있으면 아무것도 안 함).
  void kick() {
    // 와이파이만 기다리는 영상이 있으면 연결이 바뀔 때 다시 돌린다(12-15 upload.wifi_only)
    _net ??= Connectivity().onConnectivityChanged.listen((_) => kick());
    if (_running) return;
    _running = true;
    unawaited(_loop().whenComplete(() => _running = false));
  }

  Future<void> _loop() async {
    var backoff = 5;
    while (true) {
      final work = await _scan();
      pending = work.chunks;
      notifyListeners();
      if (work.next == null) return;
      final ok = await _do(work.next!);
      if (ok) {
        backoff = 5;
        lastError = null;
      } else {
        notifyListeners();
        await Future.delayed(Duration(seconds: backoff));
        backoff = (backoff * 2).clamp(5, 300);
      }
    }
  }

  Future<_Scan> _scan() async {
    final r = await root();
    var count = 0;
    _Job? next;
    bool? wifi;
    final dirs = r.listSync().whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
    final by = <String, int>{};
    for (final d in dirs) {
      final gid = d.uri.pathSegments.where((s) => s.isNotEmpty).last;
      // c*.mp4 영상 조각, f*.rfb 장 묶음, s*.jpg light 모드 애매한 장면 사진(12-15)
      final files = d.listSync().whereType<File>().where((f) {
        final n = f.uri.pathSegments.last;
        return n.endsWith('.mp4') || n.endsWith('.rfb') || (n.startsWith('s') && n.endsWith('.jpg'));
      }).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      count += files.length;
      by[gid] = files.length;
      if (next != null) continue;
      final plan = planOf(d);
      for (final f in files) {
        // full + wifi_only: 와이파이가 아니면 영상은 건너뛰고(폰에 보관) 다른 것부터
        if (plan.mode == 'full' && plan.wifiOnly && f.path.endsWith('.mp4')) {
          wifi ??= await onWifi();
          if (!wifi) {
            lastError = '영상은 와이파이를 기다리는 중';
            continue;
          }
        }
        final name = f.uri.pathSegments.last;
        next = _Job(gid, int.parse(name.substring(1, 6)), f, plan);
        break;
      }
      if (next == null && files.isEmpty && File('${d.path}/finish').existsSync()) {
        next = _Job(gid, -1, null, plan);
      }
    }
    pendingByGame = by;
    return _Scan(next, count);
  }

  Future<bool> _do(_Job j) async {
    try {
      if (j.seq < 0) {
        await RecorderApi.instance.finish(j.gameId);
        RecLog.instance.add('finish_sent', {'game': j.gameId});
        unawaited(RecLog.instance.flush());
        await Directory('${(await root()).path}/${j.gameId}').delete(recursive: true);
        return true;
      }
      final name = j.file!.uri.pathSegments.last;
      // 12-15 light·none 판: 영상 조각·장 묶음은 올리지 않고 지운다(폰 저장공간)
      if (j.plan.mode != 'full' && (name.endsWith('.mp4') || name.endsWith('.rfb'))) {
        final size = await j.file!.length();
        await j.file!.delete();
        RecLog.instance.add('upload_skip', {'game': j.gameId, 'seq': j.seq, 'why': 'mode_${j.plan.mode}', 'bytes': size});
        return true;
      }
      // light 모드 애매한 장면 사진
      if (name.endsWith('.jpg')) {
        if (j.plan.mode == 'none') {
          await j.file!.delete();
          return true;
        }
        final meta = _shotMeta(j.file!.parent, j.seq);
        final size = await j.file!.length();
        final ok = await RecorderApi.instance.uploadShot(j.gameId, j.seq, j.file!,
            t: (meta['t'] as num?)?.toDouble(), why: meta['why'] as String?);
        RecLog.instance.add('upload', {'game': j.gameId, 'seq': j.seq, 'kind': 'shot', 'ok': ok, 'bytes': size});
        if (ok) await j.file!.delete();
        return ok;
      }
      // 서버 설정(recorder 묶음, 12-13): 영상 보내기 끔이면 영상 조각은 올리지 않고 지운다
      final isFrames = j.file!.path.endsWith('.rfb');
      if (!isFrames && !RecAppConfig.instance.recorderOn('video', true)) {
        await j.file!.delete();
        RecLog.instance.add('upload_skip', {'game': j.gameId, 'seq': j.seq, 'why': 'video_off'});
        return true;
      }
      // 와이파이에서만 올리기: 와이파이가 아니면 다음에(파일은 그대로)
      if (RecAppConfig.instance.recorderOn('wifi_only_upload', false) && !await onWifi()) {
        lastError = '와이파이를 기다리는 중';
        return false;
      }
      final sw = Stopwatch()..start();
      final size = await j.file!.length();
      // .rfb = 엔진에 넣은 장 묶음(개발 단계 저장, recorder_live.dart _Frames)
      final frames = j.file!.path.endsWith('.rfb');
      final ok = frames
          ? await RecorderApi.instance.uploadFrames(j.gameId, j.seq, j.file!)
          : await RecorderApi.instance.uploadChunk(j.gameId, j.seq, j.file!);
      RecLog.instance.add('upload', {'game': j.gameId, 'seq': j.seq, 'kind': frames ? 'frames' : 'video', 'ok': ok, 'bytes': size, 'ms': sw.elapsedMilliseconds});
      if (ok) await j.file!.delete();
      return ok;
    } catch (e) {
      lastError = '$e';
      RecLog.instance.add('upload_fail', {'game': j.gameId, 'seq': j.seq, 'error': '$e'});
      if (kDebugMode) debugPrint('[recorder] 올리기 실패: $e');
      return false;
    }
  }
}

/// 지금 와이파이(또는 유선)로 연결돼 있는지
Future<bool> onWifi() async {
  final r = await Connectivity().checkConnectivity();
  return r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet);
}

/// shots.json 에서 사진 하나의 장면 시각·까닭
Map<String, dynamic> _shotMeta(Directory d, int seq) {
  try {
    final m = jsonDecode(File('${d.path}/shots.json').readAsStringSync()) as Map;
    return Map<String, dynamic>.from((m['$seq'] as Map?) ?? const {});
  } catch (_) {
    return const {};
  }
}

/// 판 하나의 영상·사진 올리기 설정(12-15, 서버 upload 묶음 + 대회 덮어쓰기).
/// full = 영상 조각+장 묶음 전부(학습용, 지금까지 동작), light = 기보·로그 + 애매한 장면 jpg 몇 장, none = 기보·로그만
class UploadPlan {
  const UploadPlan(this.mode, {this.why = 'default', this.maxShots = 30, this.quality = 70, this.side = 1280, this.everySec = 10,
      this.unknown = 20, this.wifiOnly = false});
  final String mode, why;
  final int maxShots, quality, side, everySec, unknown;
  final bool wifiOnly;

  static const full = UploadPlan('full');

  /// 서버 값(newGame 응답 upload 또는 앱 설정 upload 묶음)에서. 모르는 값이면 full
  factory UploadPlan.from(Map<String, dynamic> m, String why) {
    int n(String k, int d) => int.tryParse('${m[k] ?? ''}') ?? d;
    var mode = '${m['mode'] ?? 'full'}';
    if (!const ['full', 'light', 'none'].contains(mode)) mode = 'full';
    return UploadPlan(mode,
        why: '${m['why'] ?? why}',
        maxShots: n('light_max_shots', 30).clamp(0, 200),
        quality: n('light_quality', 70).clamp(30, 95),
        side: n('light_side', 1280).clamp(320, 3840),
        everySec: n('light_every_sec', 10).clamp(2, 120),
        unknown: n('light_unknown', 20).clamp(1, 361),
        wifiOnly: '${m['wifi_only'] ?? '0'}' == '1');
  }

  factory UploadPlan.fromJson(Map<String, dynamic> m) => UploadPlan.from(m, 'saved');

  Map<String, dynamic> toJson() => {
        'mode': mode, 'why': why, 'light_max_shots': '$maxShots', 'light_quality': '$quality', 'light_side': '$side',
        'light_every_sec': '$everySec', 'light_unknown': '$unknown', 'wifi_only': wifiOnly ? '1' : '0',
      };
}

class _Job {
  final String gameId;
  final int seq;
  final File? file;
  final UploadPlan plan;
  _Job(this.gameId, this.seq, this.file, this.plan);
}

class _Scan {
  final _Job? next;
  final int chunks;
  _Scan(this.next, this.chunks);
}
