import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_uploader.dart' show onWifi;
import 'recorder_log.dart';

/// 폰 AI 모델 관리(12-13). 모델은 앱에 묶지 않고 처음 실행 때 뒤에서 받는다. 나중에 KataGo 폰 모델도 같은 길을 쓴다.
///
/// - 서버(/api/rec/models/manifest)가 지금 쓸 버전을 정한다. 서버에서 예전 버전으로 되돌리면 앱도 그 버전을 받는다.
/// - 받는 것은 모델 파일과 조정 숫자(tune)뿐이다. 코드는 받지 않는다(record-lab/docs/MOBILE_ENGINE.md 3장).
/// - 앱 지원 폴더 rec_models/<버전>/ 에 받는다. 먼저 <버전>.part/ 에 받고 파일마다 sha256·크기가 맞아야
///   폴더 이름을 바꾸고 current.json 을 원자적으로 바꾼다. 그 뒤에만 옛 버전을 지운다.
///   받다가 끊기거나 해시가 틀리면 .part 만 지우고 지금 쓰던 모델을 그대로 쓴다.
class RecModels {
  RecModels._();
  static final instance = RecModels._();

  /// 받는 중이면 0~1(크기를 모르면 0), 아니면 null
  final ValueNotifier<double?> progress = ValueNotifier(null);

  /// 지금 쓰는 버전(없으면 null). 설정 화면이 보여 준다.
  final ValueNotifier<String?> version = ValueNotifier(null);

  Future<bool>? _running;
  Map<String, dynamic>? _cur;

  Future<Directory> _root() async => Directory('${(await getApplicationSupportDirectory()).path}/rec_models');

  /// current.json 을 읽고 파일이 다 있고 크기가 맞는지 본다. 맞으면 {version, models:{이름:{file,sha256,size}}, tune}
  Future<Map<String, dynamic>?> current() async {
    try {
      final root = await _root();
      final f = File('${root.path}/current.json');
      if (!await f.exists()) return _set(null);
      final m = Map<String, dynamic>.from(jsonDecode(await f.readAsString()) as Map);
      final ver = m['version'] as String;
      for (final e in (m['models'] as Map).entries) {
        final info = e.value as Map;
        final p = File('${root.path}/$ver/${info['file']}');
        if (!await p.exists() || await p.length() != info['size']) return _set(null);
      }
      return _set(m);
    } catch (e) {
      RecLog.instance.add('model_local_bad', {'error': '$e'});
      return _set(null);
    }
  }

  Map<String, dynamic>? _set(Map<String, dynamic>? m) {
    _cur = m;
    version.value = m?['version'] as String?;
    return m;
  }

  /// 받아 둔 모델 파일 경로(이름 → 경로). 없으면 null(호출한 쪽이 앱 안 기본 모델을 쓴다).
  Future<Map<String, String>?> paths() async {
    final m = _cur ?? await current();
    if (m == null) return null;
    final root = await _root();
    return {for (final e in (m['models'] as Map).entries) e.key as String: '${root.path}/${m['version']}/${(e.value as Map)['file']}'};
  }

  Map<String, dynamic> get tune => Map<String, dynamic>.from((_cur?['tune'] as Map?) ?? const {});

  /// 서버에 새 버전이 있으면 받는다. 동시에 한 번만 돈다. 받은 모델이 준비돼 있으면 true.
  Future<bool> update({bool force = false}) => _running ??= _update(force).whenComplete(() => _running = null);

  /// 자동으로 받을 때(앱 시작·기록 시작): 서버 설정 auto_models·wifi_only_download 를 따른다(12-13).
  /// 설정 화면의 "다시 받기"는 [update] 를 바로 부른다.
  Future<bool> autoUpdate() async {
    await RecAppConfig.instance.refresh();
    if (!RecAppConfig.instance.recorderOn('auto_models', true)) return (await current()) != null;
    if (RecAppConfig.instance.recorderOn('wifi_only_download', false) && !await onWifi()) {
      RecLog.instance.add('model_skip', {'why': 'not_wifi'});
      return (await current()) != null;
    }
    return update();
  }

  Future<bool> _update(bool force) async {
    final have = await current();
    Directory? tmp;
    try {
      final man = await RecorderApi.instance.modelManifest();
      final ver = man['version'] as String;
      if (!RegExp(r'^[0-9A-Za-z._-]{3,40}$').hasMatch(ver)) throw StateError('버전 이름이 이상함: $ver');
      final minApp = '${man['min_app'] ?? ''}';
      if (minApp.isNotEmpty) {
        final app = (await PackageInfo.fromPlatform()).version;
        if (_cmp(app, minApp) < 0) {
          RecLog.instance.add('model_skip', {'version': ver, 'min_app': minApp, 'app': app});
          return have != null;
        }
      }
      if (!force && have != null && have['version'] == ver) return true;

      final models = Map<String, dynamic>.from(man['models'] as Map);
      final total = models.values.fold<int>(0, (s, v) => s + ((v as Map)['size'] as int));
      final root = await _root();
      tmp = Directory('${root.path}/$ver.part');
      if (await tmp.exists()) await tmp.delete(recursive: true);
      await tmp.create(recursive: true);
      progress.value = 0;
      var done = 0;
      final sw = Stopwatch()..start();
      final keep = <String, dynamic>{};
      for (final e in models.entries) {
        final info = Map<String, dynamic>.from(e.value as Map);
        final file = info['file'] as String;
        if (file.contains('/') || file.contains('\\') || file.startsWith('.')) throw StateError('파일 이름이 이상함: $file');
        final path = '${tmp.path}/$file';
        await RecorderApi.instance.download(info['url'] as String, path,
            onProgress: (got, _) => progress.value = total > 0 ? ((done + got) / total).clamp(0.0, 1.0) : 0);
        final f = File(path);
        final len = await f.length();
        final sha = (await sha256.bind(f.openRead()).first).toString();
        if (len != info['size'] || sha != info['sha256']) {
          throw StateError('$file 확인 실패(크기 $len/${info['size']}, sha256 ${sha.substring(0, 10)}/${'${info['sha256']}'.substring(0, 10)})');
        }
        done += len;
        keep[e.key] = {'file': file, 'sha256': sha, 'size': len};
      }
      // 다 받고 확인했다 → 폴더 이름 바꾸고 current.json 을 원자적으로 바꾼다
      final dst = Directory('${root.path}/$ver');
      if (await dst.exists()) await dst.delete(recursive: true);
      await tmp.rename(dst.path);
      tmp = null;
      final state = {'version': ver, 'models': keep, 'tune': man['tune'] ?? {}, 'at': DateTime.now().toIso8601String()};
      final cj = File('${root.path}/current.json.tmp');
      await cj.writeAsString(jsonEncode(state), flush: true);
      await cj.rename('${root.path}/current.json');
      _set(state);
      // 이제야 옛 버전을 지운다
      await for (final d in root.list()) {
        if (d is Directory && d.path.split(RegExp(r'[/\\]')).last != ver) await d.delete(recursive: true);
      }
      RecLog.instance.add('model_update', {'from': have?['version'], 'to': ver, 'bytes': done, 'ms': sw.elapsedMilliseconds});
      return true;
    } catch (e) {
      RecLog.instance.add('model_update_fail', {'have': have?['version'], 'error': '$e'});
      try {
        if (tmp != null && await tmp.exists()) await tmp.delete(recursive: true);
      } catch (_) {}
      return have != null;
    } finally {
      progress.value = null;
    }
  }

  /// 설정의 "AI 모델 지우기". 다음 기록 시작 때(또는 다음 실행 때) 다시 받는다.
  Future<void> clear() async {
    await _running;
    final root = await _root();
    if (await root.exists()) await root.delete(recursive: true);
    _set(null);
    RecLog.instance.add('model_clear', {});
  }

  /// 받아 둔 모델이 차지하는 바이트
  Future<int> bytes() async {
    final root = await _root();
    if (!await root.exists()) return 0;
    var n = 0;
    await for (final f in root.list(recursive: true)) {
      if (f is File) n += await f.length();
    }
    return n;
  }

  static int _cmp(String a, String b) {
    List<int> p(String s) => s.split('+').first.split('.').map((x) => int.tryParse(x) ?? 0).toList();
    final x = p(a), y = p(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d;
    }
    return 0;
  }
}
