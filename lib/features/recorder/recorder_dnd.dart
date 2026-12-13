import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'rec_app_config.dart';
import 'recorder_log.dart';

/// 촬영 중 방해금지(12-13, 안드로이드만). 촬영 시작 때 켜고, 끝·화면 나감 때 원래대로 돌린다.
/// 앱이 죽어도 원래 값을 파일에 적어 두었다가 다음 실행 때 되돌린다([restoreIfLeft]).
/// 서버 설정 recorder.dnd(1/0), recorder.dnd_mode(priority|none), texts.dnd_ask(안내 문구).
/// 원래부터 방해금지였으면 건드리지 않는다. 권한은 촬영 화면을 열 때 확인해 없으면 설정으로 보낸다(recorder.dnd_ask_mode).
/// iOS 는 앱이 집중 모드를 켤 수 없어 아무것도 하지 않는다.
class RecDnd {
  RecDnd._();
  static const _sys = MethodChannel('recorder/sys');
  static const _all = 1; // INTERRUPTION_FILTER_ALL(방해금지 꺼짐)
  static const _priority = 2, _none = 3;

  static Future<File> _f(String name) async => File('${(await getApplicationSupportDirectory()).path}/$name');

  /// 촬영 시작 때
  static Future<void> on(BuildContext context) async {
    if (!Platform.isAndroid || !RecAppConfig.instance.recorderOn('dnd', true)) return;
    try {
      // 권한은 촬영 화면을 열 때 [askOnOpen] 이 맡는다. 여기선 없으면 그냥 촬영
      if (await _sys.invokeMethod<bool>('dndGranted') != true) {
        RecLog.instance.add('dnd', {'skip': 'no_permission'});
        return;
      }
      final cur = await _sys.invokeMethod<int>('dndGet') ?? _all;
      if (cur != _all) {
        RecLog.instance.add('dnd', {'skip': 'already', 'filter': cur});
        return; // 원래부터 방해금지 — 그대로 둔다
      }
      final mode = RecAppConfig.instance.recorder('dnd_mode', 'priority') == 'none' ? _none : _priority;
      final f = await _f('dnd_restore.json');
      await f.writeAsString(jsonEncode({'filter': cur}), flush: true); // 먼저 적고 켠다(죽어도 되돌릴 수 있게)
      final ok = await _sys.invokeMethod<bool>('dndSet', mode) == true;
      if (!ok) await f.delete();
      RecLog.instance.add('dnd', {'on': ok, 'mode': mode});
    } catch (e) {
      RecLog.instance.add('dnd_fail', {'error': '$e'});
    }
  }

  /// 촬영(카메라) 화면을 열자마자: 권한이 없으면 안내 창 없이 바로 방해금지 권한 설정으로 보낸다(스낵바 한 줄).
  /// 서버 recorder.dnd_ask_mode: every(열 때마다, 기본) / once(처음 한 번) / never(안 보냄).
  static Future<void> askOnOpen(BuildContext context) async {
    if (Platform.isIOS) return _askIos(context);
    if (!Platform.isAndroid || !RecAppConfig.instance.recorderOn('dnd', true)) return;
    try {
      if (await _sys.invokeMethod<bool>('dndGranted') == true) return;
      final mode = RecAppConfig.instance.recorder('dnd_ask_mode', 'every');
      if (mode == 'never') return;
      final asked = await _f('dnd_asked');
      if (mode == 'once' && await asked.exists()) return;
      await asked.writeAsString('1', flush: true);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(RecAppConfig.instance.text('dnd_ask', '촬영 중 알림·전화를 막으려면 허용해 주세요')),
            duration: const Duration(seconds: 3)));
      }
      RecLog.instance.add('dnd_ask', {'mode': mode});
      await _sys.invokeMethod('dndOpenSettings');
    } catch (e) {
      RecLog.instance.add('dnd_fail', {'error': '$e', 'at': 'ask'});
    }
  }

  /// iOS: 앱이 집중 모드를 켤 수 없다 → 안내 한 줄 + "설정 열기"(앱 설정 화면. 집중 모드 화면으로 바로 가는 공개 방법은 없음).
  /// 서버 texts.dnd_ask_ios 로 문구를 바꾼다. dnd_ask_mode(every/once/never)는 안드로이드와 같이 따른다.
  static Future<void> _askIos(BuildContext context) async {
    if (!RecAppConfig.instance.recorderOn('dnd', true)) return;
    try {
      final mode = RecAppConfig.instance.recorder('dnd_ask_mode', 'every');
      if (mode == 'never') return;
      final asked = await _f('dnd_asked');
      if (mode == 'once' && await asked.exists()) return;
      await asked.writeAsString('1', flush: true);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(RecAppConfig.instance.text('dnd_ask_ios', '촬영 중 알림·전화를 막으려면 제어 센터에서 집중 모드(방해금지)를 켜 주세요')),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: '설정 열기',
          onPressed: () => _sys.invokeMethod('openSettings').catchError((_) => null),
        ),
      ));
      RecLog.instance.add('dnd_ask', {'mode': mode, 'os': 'ios'});
    } catch (e) {
      RecLog.instance.add('dnd_fail', {'error': '$e', 'at': 'ask_ios'});
    }
  }

  /// 설정에서 돌아왔을 때(resume) 다시 확인해 로그만 남긴다(다시 보내지는 않음 — 왔다갔다 막기)
  static Future<void> recheck() async {
    if (!Platform.isAndroid) return;
    try {
      RecLog.instance.add('dnd_granted', {'ok': await _sys.invokeMethod<bool>('dndGranted') == true});
    } catch (_) {}
  }

  /// 촬영 끝·화면 나감 때. 앱 시작 때도 불러 지난번에 못 되돌린 것을 되돌린다.
  static Future<void> off() async {
    if (!Platform.isAndroid) return;
    try {
      final f = await _f('dnd_restore.json');
      if (!await f.exists()) return;
      final orig = (jsonDecode(await f.readAsString()) as Map)['filter'] as int? ?? _all;
      await _sys.invokeMethod('dndSet', orig);
      await f.delete();
      RecLog.instance.add('dnd', {'on': false, 'restore': orig});
    } catch (e) {
      RecLog.instance.add('dnd_fail', {'error': '$e', 'at': 'off'});
    }
  }

  /// 앱 시작 때(지난번 촬영 중 앱이 죽었으면 원래대로)
  static Future<void> restoreIfLeft() => off();
}
