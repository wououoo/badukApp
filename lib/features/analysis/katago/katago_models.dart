import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import '../../recorder/rec_app_config.dart';
import '../../recorder/recorder_api.dart';
import '../../recorder/recorder_uploader.dart' show onWifi;
import '../../recorder/recorder_log.dart';

/// KataGo 모델 받기(12-13). 기록기 모델과 같은 manifest(/api/rec/models/manifest)를 쓰되
/// 기록기 버전(models)은 건드리지 않고 따로 붙은 `extra` 항목(이름 katago-*)만 본다.
/// 서버 등록: record-server tool/rec_config.py model-extra-add katago-b10c128=파일 ...
/// 파일은 S3 models/<이름>/<파일> 에 있다. 받은 뒤 크기·sha256 이 맞을 때만 쓴다.
class KataGoModels {
  KataGoModels._();
  static final instance = KataGoModels._();

  Future<Directory> _root() async => Directory('${(await getApplicationSupportDirectory()).path}/katago_models');

  /// 서버가 알려 준 katago-* 모델을 받아 두고 이름 → 경로를 돌려준다. 못 받은 것은 빠진다.
  /// download=false 면 받아 둔 것만 돌려준다(새로 받지 않음)
  Future<Map<String, String>> ensure({Iterable<String>? only, bool download = true}) async {
    final out = <String, String>{};
    Map<String, dynamic> extra;
    try {
      final man = await RecorderApi.instance.modelManifest();
      extra = Map<String, dynamic>.from((man['extra'] as Map?) ?? const {});
    } catch (e) {
      RecLog.instance.add('katago_model_fail', {'error': 'manifest: $e'});
      return out;
    }
    final root = await _root();
    await root.create(recursive: true);
    for (final e in extra.entries) {
      if (!e.key.startsWith('katago-')) continue;
      if (only != null && !only.contains(e.key)) continue;
      final info = Map<String, dynamic>.from(e.value as Map);
      final file = '${info['file']}';
      if (file.contains('/') || file.contains('\\') || file.startsWith('.')) continue;
      final dst = File('${root.path}/$file');
      try {
        if (await dst.exists() && await dst.length() == info['size']) {
          out[e.key] = dst.path;
          continue;
        }
        if (!download) continue;
        // 서버 설정: 와이파이에서만 받기면 지금은 건너뜀(받아 둔 것만 씀)
        if (RecAppConfig.instance.recorderOn('wifi_only_download', false) && !await onWifi()) {
          RecLog.instance.add('katago_model_skip', {'name': e.key, 'why': 'not_wifi'});
          continue;
        }
        final part = File('${dst.path}.part');
        if (await part.exists()) await part.delete();
        final sw = Stopwatch()..start();
        await RecorderApi.instance.download('${info['url']}', part.path);
        final len = await part.length();
        final sha = (await sha256.bind(part.openRead()).first).toString();
        if (len != info['size'] || sha != info['sha256']) {
          await part.delete();
          throw StateError('$file 확인 실패(크기 $len/${info['size']})');
        }
        await part.rename(dst.path);
        out[e.key] = dst.path;
        RecLog.instance.add('katago_model_get', {'name': e.key, 'file': file, 'bytes': len, 'ms': sw.elapsedMilliseconds});
      } catch (err) {
        RecLog.instance.add('katago_model_fail', {'name': e.key, 'error': '$err'});
      }
    }
    // 서버 목록에서 빠진 옛 파일은 지운다
    final keep = {for (final v in extra.values) '${(v as Map)['file']}'};
    await for (final f in root.list()) {
      if (f is File && !keep.contains(f.uri.pathSegments.last)) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    return out;
  }
}
