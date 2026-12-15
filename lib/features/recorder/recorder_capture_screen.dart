import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../core/widgets/confirm_sheet.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../analysis/katago/game_analysis.dart';
import 'recorder_game_screen.dart' show Kifu;
import 'rec_app_config.dart';
import 'rec_models.dart';
import 'recorder_busy.dart';
import 'recorder_dnd.dart';
import 'recorder_exposure.dart';
import 'recorder_api.dart';
import 'recorder_live.dart';
import 'recorder_log.dart';
import 'recorder_tour.dart';
import 'recorder_uploader.dart';

/// 대국 촬영 화면 (가로 고정).
///
/// 촬영 전: 미리보기를 1.5초마다 한 장 폰 안 엔진(rec_engine detectBoard)으로 판 네 귀를 찾고, 화면 위에 틀을 그린다.
///   (12-14) 서버 detect.local=0 이거나 폰 엔진이 예외를 내면 예전처럼 서버(/api/rec/detect)로 보낸다.
///   처음 여는 사람에게는 폰 거치 방법 안내를 먼저 보이고, 찾기 결과는 이유별(안 보임·어두움·비스듬함·멂)로 알린다.
///   안내 봄·찾기 시도/결과·촬영 시작·그냥 나감을 RecLog 로 남겨 어디서 그만두는지 서버 로그에서 본다.
///   초록 = 기준 통과(각도 45° 이상·한 칸 35px 이상), 노랑 = 더 높이/더 가까이, 없음 = 판을 못 찾음.
/// 촬영 중: 1분마다 영상 조각을 끊어 대기열에 넣고, 대기열이 S3 로 올린다.
/// 화면은 꺼지지 않게 하고, 앱이 뒤로 가면 그때까지 찍은 조각을 저장한 뒤 돌아오면 이어서 찍는다.
class RecorderCaptureScreen extends StatefulWidget {
  const RecorderCaptureScreen({super.key, this.black, this.white, this.tour});

  /// 대회 모드(12-13): {tour_id, tour_name, kind club|managed, round, table, device_mode}
  final Map? tour;

  /// 촬영 전에 대국 기록 화면에서 받은 흑·백 이름(선택)
  final String? black;
  final String? white;

  @override
  State<RecorderCaptureScreen> createState() => _RecorderCaptureScreenState();
}

class _RecorderCaptureScreenState extends State<RecorderCaptureScreen> with WidgetsBindingObserver {
  static const chunkLength = Duration(seconds: 60);

  CameraController? _cam;
  String? _error;
  bool _initing = false; // 카메라 여는 중(겹쳐 열면 권한 요청이 겹쳐 실패한다)
  bool _denied = false; // 카메라 권한 거절: 자동으로 다시 묻지 않는다(묻기→멈춤→재개 무한 반복 막기)
  String? _gameId;
  int _seq = 0;
  bool _recording = false; // 대국 기록 중(조각 사이 잠깐 멈춘 때도 true)
  bool _busy = false;
  DateTime? _startedAt;
  int _liveSentMoves = -1; // 서버에 마지막으로 보낸 실시간 기보의 수 수
  DateTime _liveSentAt = DateTime(2000);
  DateTime? _chunkStarted;
  UploadPlan _plan = UploadPlan.full;
  Timer? _tick;
  Timer? _beat; // 대회: 폰 상태(배터리·충전·온도)를 운영자에게

  // 촬영 전 판 찾기
  BoardCheck? _check;
  RecExposure? _expo; // 판 기준 노출 자동 조절(12-15)
  CameraImage? _lastFrame;
  bool _detecting = false;
  bool _streaming = false;
  DateTime _lastDetect = DateTime.fromMillisecondsSinceEpoch(0);
  int _localFails = 0; // 폰 판 찾기 예외 연속 횟수(3번이면 이 화면에선 서버로만)
  int _tries = 0, _oks = 0;
  final Map<String, int> _why = {}; // 찾기 결과 이유별 횟수(이탈 분석용)
  final DateTime _openedAt = DateTime.now();
  bool _started = false; // 이 화면에서 촬영을 한 번이라도 시작했나
  bool _guideSeen = false;

  Map<String, dynamic> get _dcfg => RecAppConfig.instance.group('detect');
  String _dget(String k, String d) => '${_dcfg[k] ?? d}';
  static String _t(String key, String dflt) => RecAppConfig.instance.text(key, dflt);

  @override
  void initState() {
    super.initState();
    // 녹화 화면이 열리면 KataGo 측정은 즉시 멈추고 새로 시작하지 않는다(RecorderBusy)
    RecorderBusy.enter();
    // 방해금지 권한: 화면을 열자마자 확인, 없으면 바로 설정으로(recorder.dnd_ask_mode)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(RecDnd.askOnOpen(context));
    });
    WidgetsBinding.instance.addObserver(this);
    WakelockPlus.enable();
    // 가로 한 방향으로 고정한다(조각마다 방향이 바뀌면 이어 붙인 영상이 깨진다)
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft]);
    _initCamera();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_maybeGuide()));
  }

  // ---------------------------------------------------------------- 처음 쓰는 사람 안내(12-14)

  static Future<File> _guideFlag() async => File('${(await getApplicationSupportDirectory()).path}/rec_mount_guide_seen');

  /// 처음 여는 사람(또는 서버 detect.guide_always=1)에게만 거치 안내. 서버 detect.guide=0 이면 안 띄움
  Future<void> _maybeGuide() async {
    var first = false;
    try {
      first = !await (await _guideFlag()).exists();
    } catch (_) {}
    RecLog.instance.add('capture_open', {'guide_first': first, 'tour': widget.tour != null});
    if (_dget('guide', '1') != '1') return;
    if (!first && _dget('guide_always', '0') != '1') return;
    if (mounted) await _showGuide(first: first);
  }

  Future<void> _showGuide({bool first = false}) async {
    _guideSeen = true;
    final t0 = DateTime.now();
    RecLog.instance.add('guide_shown', {'first': first});
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 40, vertical: 16),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 220, height: 170, child: CustomPaint(painter: _MountGuidePainter())),
            const SizedBox(width: 16),
            Flexible(
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(_t('guide_title', '폰은 이렇게 두세요'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                  const SizedBox(height: 10),
                  for (final (n, key, d) in [
                    (1, 'guide_1', '판 옆에 거치대를 세우고 폰을 가로로 끼워 주세요.'),
                    (2, 'guide_2', '판을 비스듬히 위에서 내려다보게, 네 귀가 모두 화면에 들어오게 맞춰 주세요.'),
                    (3, 'guide_3', '확대(줌)는 쓰지 말고, 대국 중에는 폰을 움직이지 마세요.'),
                    (4, 'guide_4', '틀이 초록색이 되면 [기록 시작]을 누르세요.'),
                  ])
                    if (_t(key, d).isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('$n. ${_t(key, d)}', style: const TextStyle(fontSize: 14, height: 1.4)),
                      ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: Text(_t('guide_ok', '알겠어요')),
                    ),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
    RecLog.instance.add('guide_done', {'first': first, 'secs': DateTime.now().difference(t0).inSeconds});
    try {
      await (await _guideFlag()).writeAsString('1');
    } catch (_) {}
  }

  @override
  void dispose() {
    if (!_started) {
      // 촬영 없이 나감: 어디서 그만뒀는지(찾기 몇 번·이유별·안내 봄)
      RecLog.instance.add('capture_leave', {
        'secs': DateTime.now().difference(_openedAt).inSeconds, 'tries': _tries, 'oks': _oks, 'why': _why,
        'last': _check?.reason ?? _check?.state, 'guide': _guideSeen, 'camera': _cam != null, 'denied': _denied, 'error': _error != null,
      });
      unawaited(RecLog.instance.flush());
    }
    WidgetsBinding.instance.removeObserver(this);
    _tick?.cancel();
    _beat?.cancel();
    WakelockPlus.disable();
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    _cam?.dispose();
    RecorderBusy.leave();
    unawaited(RecDnd.off()); // 어떤 길로 나가도 방해금지는 원래대로
    super.dispose();
  }

  Future<void> _initCamera() async {
    if (_initing || _denied) return;
    _initing = true;
    try {
      await _openCamera();
    } finally {
      _initing = false;
    }
  }

  static String get _camFailText =>
      RecAppConfig.instance.text('camera_fail', '카메라를 열지 못했어요. 앱을 닫았다가 다시 열어 주세요.');

  static bool _isDenied(Object e) =>
      e is CameraException &&
      const {'CameraAccessDenied', 'CameraAccessDeniedWithoutPrompt', 'CameraAccessRestricted'}.contains(e.code);

  Future<void> _openCamera() async {
    try {
      final cams = await availableCameras();
      // 뒷면 카메라 가운데 번호가 가장 작은 것 = 기본 광각(1배) 렌즈(초광각·망원은 뒤 번호)
      final backs = cams.where((c) => c.lensDirection == CameraLensDirection.back).toList()
        ..sort((a, b) => (int.tryParse(a.name) ?? 99).compareTo(int.tryParse(b.name) ?? 99));
      final back = backs.isNotEmpty ? backs.first : cams.first;
      // 기기마다 받아들이는 설정이 달라서 원하는 설정부터 하나씩 빼 가며 연다.
      final tries = <CameraController Function()>[
        () => CameraController(back, ResolutionPreset.veryHigh,
            enableAudio: false, fps: 15, videoBitrate: 4000000, imageFormatGroup: ImageFormatGroup.yuv420),
        () => CameraController(back, ResolutionPreset.veryHigh,
            enableAudio: false, videoBitrate: 4000000, imageFormatGroup: ImageFormatGroup.yuv420),
        () => CameraController(back, ResolutionPreset.veryHigh, enableAudio: false),
        () => CameraController(back, ResolutionPreset.high, enableAudio: false),
      ];
      CameraController? c;
      final errs = <String>[];
      for (final make in tries) {
        final t = make();
        try {
          await t.initialize();
          c = t;
          break;
        } catch (e, st) {
          errs.add('${errs.length + 1}) $e\n${st.toString().split('\n').take(4).join('\n')}');
          await t.dispose().catchError((_) {});
          if (_isDenied(e)) break; // 권한 문제면 다른 설정으로 다시 열어 봐야 소용없다
        }
      }
      if (c == null && errs.isNotEmpty && errs.last.contains('CameraAccess')) {
        RecLog.instance.add('camera_denied', {'error': errs.last.split('\n').first});
        unawaited(RecLog.instance.flush());
        if (mounted) {
          _denied = true;
          final m = ScaffoldMessenger.maybeOf(context);
          Navigator.of(context).maybePop();
          m?.showSnackBar(SnackBar(
            duration: const Duration(seconds: 5),
            content: Text(RecAppConfig.instance.text('camera_denied',
                Platform.isIOS ? '대국을 찍으려면 카메라 권한이 필요해요. 아이폰 설정 → 바둑패스에서 카메라를 켜 주세요.' : '대국을 찍으려면 카메라 권한이 필요해요. 휴대폰 설정 → 애플리케이션 → 바둑패스 → 권한에서 카메라를 허용해 주세요.')),
          ));
        }
        return;
      }
      if (c == null) {
        RecLog.instance.add('camera_fail', {'errors': errs});
        unawaited(RecLog.instance.flush());
        if (mounted) setState(() => _error = _camFailText);
        return;
      }
      if (!mounted) {
        await c.dispose();
        return;
      }
      try {
        await c.lockCaptureOrientation(DeviceOrientation.landscapeLeft);
        await c.setZoomLevel(1.0);
      } catch (_) {}
      setState(() => _cam = c);
      _expo = RecExposure(c);
      final pv = c.value.previewSize;
      RecLog.instance.add('camera_ok', {'preview': pv == null ? null : '${pv.width.round()}x${pv.height.round()}', 'recording': _recording});
      if (_recording) {
        await _startChunk();
      } else {
        await _startDetect();
      }
    } catch (e, st) {
      RecLog.instance.error('initCamera', e, st);
      if (mounted) {
        setState(() => _error = _camFailText);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _cam;
    RecLog.instance.add('lifecycle', {'state': state.name, 'recording': _recording, 'game': _gameId});
    if (state == AppLifecycleState.paused) unawaited(RecLog.instance.snapshot('paused'));
    if (state == AppLifecycleState.resumed) unawaited(RecDnd.recheck());
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (c != null) {
        // 화면에서도 바로 뺀다: 미리보기가 닫힌 카메라를 그리면 배포판에서 회색 화면이 된다
        if (mounted) {
          setState(() => _cam = null);
        } else {
          _cam = null;
        }
        _streaming = false;
        unawaited(() async {
          await _stopChunk(c);
          await c.dispose();
        }());
      }
    } else if (state == AppLifecycleState.resumed && _cam == null && !_denied) {
      _initCamera();
    }
  }

  /// 카메라 권한이 없을 때: 오류 대신 안내 + 다시 묻기(사용자가 누를 때만)
  Widget _deniedView() => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 48),
            const SizedBox(height: 12),
            Text(RecAppConfig.instance.text('camera_denied', Platform.isIOS ? '대국을 찍으려면 카메라 권한이 필요해요.\n아이폰 설정 → 바둑패스에서 카메라를 켜 주세요.' : '대국을 찍으려면 카메라 권한이 필요해요.\n다시 물어보지 않으면 휴대폰 설정 → 애플리케이션 → 바둑패스 → 권한 → 카메라를 허용해 주세요.'),
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 15, height: 1.5)),
            const SizedBox(height: 16),
            Row(mainAxisSize: MainAxisSize.min, children: [
              OutlinedButton(
                style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
                child: const Text('나가기'),
              ),
              const SizedBox(width: 12),
              FilledButton(
                onPressed: () {
                  setState(() => _denied = false);
                  _initCamera();
                },
                child: const Text('카메라 허용하기'),
              ),
            ]),
          ]),
        ),
      );

  // ---------------------------------------------------------------- 판 찾기

  Future<void> _startDetect() async {
    final c = _cam;
    if (c == null || _streaming || _recording) return;
    try {
      await c.startImageStream((f) {
        _lastFrame = f;
        final every = int.tryParse(_dget('every_ms', '1500')) ?? 1500;
        if (!_detecting && DateTime.now().difference(_lastDetect) > Duration(milliseconds: every.clamp(300, 10000))) {
          _detect();
        }
      });
      _streaming = true;
    } catch (e) {
      RecLog.instance.error('startDetect', e);
    }
  }

  Future<void> _stopDetect() async {
    final c = _cam;
    if (c == null || !_streaming) return;
    _streaming = false;
    try {
      await c.stopImageStream();
    } catch (_) {}
  }

  Future<void> _detect() async {
    final f = _lastFrame;
    if (f == null || f.planes.isEmpty) return;
    _detecting = true;
    _lastDetect = DateTime.now();
    try {
      BoardCheck? r;
      int? ms;
      // 1) 폰 안 엔진(서버 detect.local, 기본 켬). 예외면 이번엔 서버로, 3번 연속이면 이 화면에선 서버로만
      if (_dget('local', '1') == '1' && _localFails < 3) {
        try {
          final j = await RecorderLive.instance.detectLocal(f, _dcfg);
          ms = j['ms'] as int?;
          r = BoardCheck.fromJson(j, source: 'phone', message: _reasonText(j['reason'] as String?));
          _localFails = 0;
        } catch (e) {
          _localFails++;
          RecLog.instance.add('detect_local_fail', {'error': '$e'.split('\n').first, 'n': _localFails});
        }
      }
      // 2) 서버(예전 길)
      if (r == null) {
        final sw = Stopwatch()..start();
        final p = f.planes.first; // 밝기(Y) 면만 쓴다: 판 찾기는 흑백으로 충분하다
        final jpeg = await compute(_yToJpeg, _YPlane(Uint8List.fromList(p.bytes), f.width, f.height, p.bytesPerRow));
        final s = await RecorderApi.instance.detect(jpeg);
        ms = sw.elapsedMilliseconds;
        final m = s.reason == null ? null : _reasonText(s.reason);
        r = m == null
            ? s
            : BoardCheck(s.found, s.state, m, s.corners, s.width, s.height, s.angle, s.cell, reason: s.reason, source: 'server');
      }
      _tries++;
      if (r.state == 'ok') _oks++;
      final why = r.reason ?? r.state;
      _why[why] = (_why[why] ?? 0) + 1;
      if (_tries == 1) RecLog.instance.add('detect_try', {'source': r.source, 'ms': ms});
      if (r.state != _check?.state || r.reason != _check?.reason) {
        RecLog.instance.add('detect', {'state': r.state, 'reason': r.reason, 'source': r.source, 'ms': ms, 'angle': r.angle,
          'cell': r.cell, 'tries': _tries});
      }
      if (r.state == 'ok' && !_recording) await _expo?.onBoard(f, r);
      if (mounted && !_recording) setState(() => _check = r);
    } catch (e) {
      RecLog.instance.error('detect', e);
    } finally {
      _detecting = false;
    }
  }

  /// 찾기 이유별 안내(서버 texts). 모르는 이유면 null(서버 문구 그대로)
  static String? _reasonText(String? reason) => switch (reason) {
        'ok' => _t('detect_ok', '판을 찾았어요. 오른쪽 [기록 시작]을 눌러 주세요.'),
        'none' => _t('detect_none', '바둑판이 안 보여요. 판 네 귀가 모두 화면에 들어오게 해 주세요.'),
        'dark' => _t('detect_dark', '너무 어두워요. 불을 켜거나 밝은 곳에서 찍어 주세요.'),
        'steep' => _t('detect_steep', '너무 비스듬해요. 폰을 더 높이 올려 판을 내려다보게 해 주세요.'),
        'far' => _t('detect_far', '판이 너무 작게 보여요. 폰을 판에 조금 더 가까이 두세요.'),
        _ => null,
      };

  // ---------------------------------------------------------------- 녹화

  Future<void> _startChunk() async {
    final c = _cam;
    if (c == null || c.value.isRecordingVideo) return;
    await _stopDetect();
    // 녹화하면서 0.5초마다 한 장을 폰 안 엔진에 넣는다(실시간 기보)
    await c.startVideoRecording(onAvailable: RecorderLive.instance.offer);
    _chunkStarted = DateTime.now();
    if (mounted) setState(() {});
  }

  Future<void> _stopChunk([CameraController? cam]) async {
    final c = cam ?? _cam;
    if (c == null || !c.value.isRecordingVideo || _gameId == null) return;
    final f = await c.stopVideoRecording();
    final seq = _seq++;
    final secs = _chunkStarted == null ? null : DateTime.now().difference(_chunkStarted!).inSeconds;
    int? bytes;
    try {
      bytes = await File(f.path).length();
    } catch (_) {}
    RecLog.instance.add('chunk', {'game': _gameId, 'seq': seq, 'secs': secs, 'bytes': bytes});
    unawaited(RecLog.instance.snapshot('chunk $seq'));
    // 12-15 light·none: 영상은 올리지 않는다 → 폰 임시 파일을 바로 지운다(저장공간)
    if (_plan.mode != 'full') {
      try {
        await File(f.path).delete();
      } catch (_) {}
      return;
    }
    await RecorderUploader.instance.addChunk(_gameId!, seq, f.path);
  }

  /// 실시간 기보를 서버로(10초에 한 번, 수가 바뀌었을 때만)
  Future<void> _sendLive({bool finalize = false}) async {
    final gid = _gameId;
    if (gid == null || !RecorderLive.instance.available) return;
    final n = RecorderLive.instance.moves;
    if (!finalize && (n == _liveSentMoves || DateTime.now().difference(_liveSentAt) < const Duration(seconds: 10))) return;
    _liveSentAt = DateTime.now();
    _liveSentMoves = n;
    final s = await RecorderLive.instance.sgf(finalize: finalize);
    if (s.isEmpty) return;
    try {
      await RecorderApi.instance.sendLive(gid, s, finalize: finalize);
    } catch (e) {
      RecLog.instance.add('live_send_fail', {'error': '$e'});
    }
  }

  void _onTick() {
    if (!mounted) return;
    if (_recording) unawaited(_sendLive());
    setState(() {});
    final s = _chunkStarted;
    // 조각 길이: 서버 설정 chunk_sec(조각을 바꿀 때 카메라 스트림이 1.3초쯤 끊긴다 → 길수록 덜 끊김), 없으면 60초
    final sec = int.tryParse('${RecorderLive.instance.config['chunk_sec'] ?? ''}') ?? chunkLength.inSeconds;
    if (_recording && !_busy && s != null && DateTime.now().difference(s) >= Duration(seconds: sec.clamp(30, 1800))) {
      _busy = true;
      () async {
        try {
          await _stopChunk();
          await _startChunk();
        } finally {
          _busy = false;
        }
      }();
    }
  }

  Future<void> _start({bool force = false}) async {
    if (_cam == null || _busy) return;
    if (!force && _check?.state != 'ok') {
      RecLog.instance.add('start_unready', {'detect': _check?.state, 'reason': _check?.reason, 'tries': _tries});
      final ok = await showConfirm(context, title: '판이 아직 잘 안 잡혔어요', message: '${_check?.message ?? '바둑판을 찾지 못했어요.'}\n이대로 찍으면 기보가 틀릴 수 있어요. 그래도 시작할까요?', cancelText: '다시 맞추기', okText: '그래도 시작');
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      await _ensureModel();
      final tour = widget.tour;
      final id = await RecorderApi.instance.newGame(
        black: widget.black,
        white: widget.white,
        device: '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
        tourId: tour?['tour_id'] as int?,
        round: tour?['round'] as int?,
        table: tour?['table'] as int?,
        byDevice: tour?['device_mode'] == true,
      );
      if (tour != null) _startBeat(id);
      // 12-15 영상·사진 올리기 모드: 서버가 판마다 정해 준 값(대회 덮어쓰기 포함). 옛 서버면 앱 설정 upload 묶음, 그것도 없으면 full
      final up = RecorderApi.instance.lastUpload;
      final cfgUp = RecAppConfig.instance.group('upload');
      _plan = up != null
          ? UploadPlan.from(up, 'server')
          : cfgUp.isNotEmpty
              ? UploadPlan.from(cfgUp, 'app_config')
              : UploadPlan.full;
      await RecorderUploader.setPlan(id, _plan);
      RecLog.instance.add('upload_mode', {'game': id, 'mode': _plan.mode, 'why': _plan.why, 'wifi_only': _plan.wifiOnly});
      _gameId = id;
      _seq = 0;
      _recording = true;
      _startedAt = DateTime.now();
      // 촬영 중 방해금지(서버 recorder.dnd). 권한 안내가 필요하면 첫 촬영 때 한 번만
      if (mounted) unawaited(RecDnd.on(context));
      await RecorderLive.instance.start(gameId: id, upload: _plan);
      _liveSentMoves = -1;
      _started = true;
      RecLog.instance.add('start', {'game': id, 'force': force, 'detect': _check?.state, 'reason': _check?.reason, 'source': _check?.source,
        'angle': _check?.angle, 'cell': _check?.cell, 'tries': _tries, 'oks': _oks, 'why': _why, 'guide': _guideSeen,
        'secs': DateTime.now().difference(_openedAt).inSeconds, ...?_expo?.stats});
      unawaited(RecLog.instance.snapshot('start'));
      await _startChunk();
    } on TableBusy catch (e) {
      // 같은 판을 다른 폰이 이미 찍는 중: 찍지 않고 알린다(동호인이면 그 판 참여자로 들어가 기보를 받는다)
      RecLog.instance.add('tour_busy', {'msg': e.message, 'joined': e.joined});
      if (mounted) {
        await showNotice(context,
            title: e.message,
            message: e.joined ? '그 대국 기보는 내 대국기록의 \'받은 기보\'로 들어와요.' : '판 번호와 라운드를 확인해 주세요.');
        if (mounted && e.conflict) context.pop();
      }
    } catch (e, st) {
      RecLog.instance.error('start', e, st);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('시작하지 못했습니다. 인터넷을 확인해 주세요. ($e)')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 모델 받기는 사용자에게 보이지 않게 한다(12-13 사용자 요청): 받아 둔 게 없으면 뒤에서 받기만 걸고
  /// 이번 기록은 앱 안 기본 모델로 바로 시작한다. 창·안내 없음.
  Future<void> _ensureModel() async {
    if (await RecModels.instance.paths() != null) return;
    unawaited(RecModels.instance.autoUpdate());
  }

  /// 끝내기 창(12-15): 흑 승·백 승은 돌 색 큰 버튼, 계가는 넓은 한 줄, 계속 찍기는 아래 작게. 0 계가, 1 흑 불계, 2 백 불계, null 계속
  Future<int?> _askFinish() {
    Widget big(String label, String sub, Color bg, Color fg, int v, {BorderSide? side}) => Expanded(
          child: SizedBox(
            height: 96,
            child: FilledButton(
              style: FilledButton.styleFrom(
                  backgroundColor: bg, foregroundColor: fg, side: side,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
              onPressed: () => Navigator.of(context).pop(v),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(label, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(sub, style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.75))),
              ]),
            ),
          ),
        );
    return showDialog<int>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 8),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(_t('finish_title', '대국을 끝낼까요?'),
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
            const SizedBox(height: 18),
            Row(children: [
              big(_t('finish_black', '흑 승'), _t('finish_resign', '불계'), const Color(0xFF1B1B1B), Colors.white, 1),
              const SizedBox(width: 10),
              big(_t('finish_white', '백 승'), _t('finish_resign', '불계'), Colors.white, const Color(0xFF1B1B1B), 2,
                  side: const BorderSide(color: Color(0xFF1B1B1B), width: 2)),
            ]),
            const SizedBox(height: 10),
            SizedBox(
              height: 56,
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                onPressed: () => Navigator.of(ctx).pop(0),
                child: Text(_t('finish_count', '계가로 끝남 (집 세기)'),
                    style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 22),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(_t('finish_keep', '계속 찍기'), style: const TextStyle(fontSize: 14)),
            ),
          ]),
        ),
      ),
    );
  }

  Future<void> _finish() async {
    // 어떻게 끝났나(12-13): 계가면 폰 AI 가 집을 세고, 불계면 바로 저장
    final how = await _askFinish();
    if (how == null) return;
    setState(() => _busy = true);
    _recording = false;
    unawaited(RecDnd.off());
    await _stopChunk();
    await _sendLive(finalize: true);
    final finalSgf = await RecorderLive.instance.sgf(finalize: true);
    RecLog.instance.add('live_stats', {'game': _gameId, 'moves': RecorderLive.instance.moves, 'fed': RecorderLive.instance.fed,
        'dropped': RecorderLive.instance.dropped, 'engine': await RecorderLive.instance.stats()});
    await RecorderLive.instance.endGame();
    RecLog.instance.add('stop', {'game': _gameId, 'chunks': _seq, 'mins': _startedAt == null ? null : DateTime.now().difference(_startedAt!).inMinutes});
    unawaited(RecLog.instance.snapshot('stop'));
    await RecorderUploader.instance.markFinished(_gameId!);
    _beat?.cancel();
    final gid = _gameId!;
    if (how > 0) {
      final r = how == 1 ? '흑 불계승' : '백 불계승';
      try {
        await RecorderApi.instance.resultFirst(gid, r, src: 'user');
      } catch (e) {
        RecLog.instance.add('result_first_fail', {'game': gid, 'error': '$e'});
      }
    } else {
      // 계가: 화면은 바로 닫고 뒤에서 집 계산(모델 없으면 결과 미입력으로 둔다)
      unawaited(() async {
        try {
          final k = Kifu.parse(finalSgf);
          final r = await PhoneAnalyzer.instance.scoreFinal(k);
          if (r != null) await RecorderApi.instance.resultFirst(gid, r, src: 'ai');
        } catch (e) {
          RecLog.instance.add('score_final_fail', {'game': gid, 'error': '$e'});
        }
      }());
    }
    if (mounted) context.pop();
  }

  static const _sys = MethodChannel('recorder/sys');

  void _startBeat(String gid) {
    final sec = int.tryParse('${RecAppConfig.instance.group('tour')['beat_sec'] ?? ''}') ?? 30;
    Future<void> send() async {
      try {
        final m = await _sys.invokeMethod<Map>('snapshot');
        await RecorderApi.instance.beat(gid, {
          'battery': m?['battery'],
          'charging': m?['charging'],
          'temp': m?['batteryTempC'],
        });
      } catch (_) {}
    }
    unawaited(send());
    _beat?.cancel();
    _beat = Timer.periodic(Duration(seconds: sec), (_) => unawaited(send()));
  }

  Future<bool> _confirmLeave() async {
    if (!_recording) return true;
    final ok = await showConfirm(context, title: '촬영 중입니다', message: '나가면 대국을 끝낸 것으로 처리합니다. 나갈까요?', cancelText: '계속 찍기', okText: '끝내고 나가기');
    if (ok == true) {
      _recording = false;
      unawaited(RecDnd.off());
      await _stopChunk();
      await RecorderLive.instance.endGame();
      RecLog.instance.add('stop', {'game': _gameId, 'chunks': _seq, 'mins': _startedAt == null ? null : DateTime.now().difference(_startedAt!).inMinutes});
    unawaited(RecLog.instance.snapshot('stop'));
    await RecorderUploader.instance.markFinished(_gameId!);
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------- 화면

  String _elapsed() {
    final s = _startedAt;
    if (s == null) return '00:00';
    final d = DateTime.now().difference(s);
    final h = d.inHours, m = d.inMinutes % 60, sec = d.inSeconds % 60;
    String two(int v) => v.toString().padLeft(2, '0');
    return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
  }

  Color get _stateColor => switch (_check?.state) {
        'ok' => const Color(0xFF34C759),
        'warn' => const Color(0xFFFFCC00),
        _ => Colors.white70,
      };

  Widget _preview(CameraController c) {
    final ratio = c.value.aspectRatio; // 가로/세로
    return Center(
      child: AspectRatio(
        aspectRatio: ratio,
        child: Stack(fit: StackFit.expand, children: [
          CameraPreview(c),
          if (!_recording && _check != null && _check!.found)
            CustomPaint(painter: _BoardFramePainter(_check!, _stateColor)),
        ]),
      ),
    );
  }

  Widget _guidePanel() {
    final chk = _check;
    return Container(
      width: 300,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.6), borderRadius: BorderRadius.circular(12)),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(children: [
              Icon(chk?.state == 'ok' ? Icons.check_circle : Icons.crop_free, color: _stateColor, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  chk == null
                      ? _t('detect_searching', '바둑판을 찾는 중…')
                      : (_expo?.glare == true ? _t('exposure_glare', '조명이 판에 비쳐요. 폰 각도를 조금 바꿔 주세요') : chk.message),
                  style: TextStyle(color: _stateColor, fontSize: chk?.state == 'ok' ? 17 : 15, fontWeight: FontWeight.w700),
                ),
              ),
            ]),
            if (chk != null && chk.state != 'ok' && _tries >= 3 && _dget('guide', '1') == '1')
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  style: TextButton.styleFrom(foregroundColor: Colors.white, padding: EdgeInsets.zero, visualDensity: VisualDensity.compact),
                  onPressed: () => _showGuide(),
                  child: Text(_t('guide_again', '폰 두는 방법 다시 보기')),
                ),
              ),
            const SizedBox(height: 8),
            const Text(
              '판 네 귀가 모두 화면에 들어오게, 비스듬히 위에서 찍어 주세요. 확대(줌)는 쓰지 마세요. '
              '대국 중에는 폰을 움직이지 마세요.',
              style: TextStyle(color: Colors.white, fontSize: 12, height: 1.4),
            ),
            const SizedBox(height: 6),
            const Text(
              '촬영 중에 화면을 끄거나 다른 앱으로 가면 촬영이 멈춥니다. 방해금지 모드를 켜 두세요. '
              '앱으로 돌아오면 이어서 찍습니다.',
              style: TextStyle(color: Color(0xFFFFD54F), fontSize: 12, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _cam;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (await _confirmLeave() && context.mounted) context.pop();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(
                child: _denied
                    ? _deniedView()
                    : _error != null
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(mainAxisSize: MainAxisSize.min, children: [
                            Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 15)),
                            const SizedBox(height: 16),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                              onPressed: () => Navigator.of(context).maybePop(),
                              child: const Text('나가기'),
                            ),
                          ]),
                        ),
                      )
                    : (c == null || !c.value.isInitialized)
                        ? const Center(child: CircularProgressIndicator())
                        : _preview(c),
              ),
              if (!_recording && _error == null && !_denied)
                Positioned(left: 12, top: 12, bottom: 12, child: _guidePanel()),
              // 기보 공유하기: 오른쪽 위 조작 줄(판 위를 덮지 않게, 자리 고정)
              if (_recording && _gameId != null && widget.tour == null)
                Positioned(
                  right: 16,
                  top: 8,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.black54,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 40),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: () => showShareGame(context, gameId: _gameId!, code: RecorderApi.instance.lastJoinCode),
                    icon: const Icon(Icons.share, size: 18),
                    label: const Text('기보 공유하기'),
                  ),
                ),
              Positioned(
                right: 16,
                top: 0,
                bottom: 0,
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_recording && _check?.state == 'ok')
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          margin: const EdgeInsets.only(bottom: 10),
                          decoration: BoxDecoration(color: const Color(0xFF34C759), borderRadius: BorderRadius.circular(20)),
                          child: Text(_t('detect_go', '눌러서 촬영 시작'),
                              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700)),
                        ),
                      if (_recording)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
                          child: AnimatedBuilder(
                            animation: RecorderUploader.instance,
                            builder: (_, __) => Text(
                              '● 기록 중 ${_elapsed()}\n${RecorderLive.instance.available ? '읽은 수 ${RecorderLive.instance.moves}수 · ' : ''}올릴 조각 ${RecorderUploader.instance.pending}개',
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Colors.white),
                            ),
                          ),
                        ),
                      SizedBox(
                        width: 120,
                        height: 120,
                        child: FilledButton(
                          style: FilledButton.styleFrom(
                            shape: const CircleBorder(),
                            backgroundColor: _recording
                                ? Colors.red
                                : (_check?.state == 'ok' ? const Color(0xFF34C759) : Colors.white),
                            foregroundColor: _recording || _check?.state == 'ok' ? Colors.white : Colors.black,
                          ),
                          onPressed: _busy || c == null ? null : (_recording ? _finish : () => _start()),
                          child: Text(_recording ? '대국 끝' : '기록\n시작',
                              textAlign: TextAlign.center, style: const TextStyle(fontSize: 18)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 서버가 찾은 판 네 귀를 미리보기 위에 그린다(보낸 사진 좌표 → 미리보기 크기로 늘림).
class _BoardFramePainter extends CustomPainter {
  final BoardCheck check;
  final Color color;
  _BoardFramePainter(this.check, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (check.corners.length != 4) return;
    final sx = size.width / check.width, sy = size.height / check.height;
    final path = Path();
    for (var i = 0; i < 4; i++) {
      final p = Offset(check.corners[i][0] * sx, check.corners[i][1] * sy);
      i == 0 ? path.moveTo(p.dx, p.dy) : path.lineTo(p.dx, p.dy);
    }
    path.close();
    final ok = check.state == 'ok';
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: ok ? 0.24 : 0.14));
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = ok ? 7 : 3);
    if (ok) {
      // 찾았을 때: 네 귀에 점을 찍어 '여기가 판'임을 분명히
      for (final c in check.corners) {
        final p = Offset(c[0] * sx, c[1] * sy);
        canvas.drawCircle(p, 9, Paint()..color = Colors.white);
        canvas.drawCircle(p, 6, Paint()..color = color);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _BoardFramePainter old) => old.check != check || old.color != color;
}

class _YPlane {
  final Uint8List bytes;
  final int width, height, stride;
  _YPlane(this.bytes, this.width, this.height, this.stride);
}

/// 밝기 면을 흑백 JPEG 로 만든다(백그라운드 isolate 에서 돈다).
/// 판 찾기는 해상도가 높을수록 잘 잡혀서 줄이지 않는다(긴 변 1280 넘을 때만 절반).
/// 3채널로 만든다: 1채널 이미지를 setPixelRgb 로 채우면 빨강에만 들어가 서버가 판을 못 찾았다(12-12).
Uint8List _yToJpeg(_YPlane p) {
  final k = (p.width > 1280 || p.height > 1280) ? 2 : 1;
  final w = p.width ~/ k, h = p.height ~/ k;
  final out = img.Image(width: w, height: h, numChannels: 3);
  for (var y = 0; y < h; y++) {
    final row = (y * k) * p.stride;
    for (var x = 0; x < w; x++) {
      final v = p.bytes[row + x * k];
      out.setPixelRgb(x, y, v, v, v);
    }
  }
  return Uint8List.fromList(img.encodeJpg(out, quality: 85));
}

/// 거치 안내 그림(이모지·사진 없이 선으로): 탁자 위 판(원근), 판 옆 거치대 위 폰이 비스듬히 내려다본다
class _MountGuidePainter extends CustomPainter {
  const _MountGuidePainter();

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final line = Paint()
      ..color = const Color(0xFF374151)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    // 탁자
    canvas.drawLine(Offset(0, h * 0.86), Offset(w, h * 0.86), line);
    // 판(원근 사다리꼴)
    final b = [Offset(w * 0.42, h * 0.62), Offset(w * 0.92, h * 0.62), Offset(w * 1.0, h * 0.84), Offset(w * 0.34, h * 0.84)];
    final board = Path()..addPolygon(b, true);
    canvas.drawPath(board, Paint()..color = const Color(0xFFE8C77E));
    canvas.drawPath(board, line);
    final grid = Paint()
      ..color = const Color(0xFF8A6A2A)
      ..strokeWidth = 1;
    for (var i = 1; i < 6; i++) {
      final t = i / 6;
      canvas.drawLine(Offset.lerp(b[0], b[3], t)!, Offset.lerp(b[1], b[2], t)!, grid);
      canvas.drawLine(Offset.lerp(b[0], b[1], t)!, Offset.lerp(b[3], b[2], t)!, grid);
    }
    // 거치대(기둥 + 받침)
    final stand = Paint()
      ..color = const Color(0xFF6B7280)
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(Offset(w * 0.16, h * 0.86), Offset(w * 0.16, h * 0.22), stand);
    canvas.drawLine(Offset(w * 0.06, h * 0.86), Offset(w * 0.26, h * 0.86), stand);
    // 폰(기울어진 직사각형)
    canvas.save();
    canvas.translate(w * 0.2, h * 0.18);
    canvas.rotate(0.75);
    final phone = RRect.fromRectAndRadius(const Rect.fromLTWH(-6, -22, 12, 44), const Radius.circular(3));
    canvas.drawRRect(phone, Paint()..color = const Color(0xFF111827));
    canvas.restore();
    // 보는 방향(점선 대신 연한 선 두 개): 폰에서 판 먼 귀·가까운 귀로
    final view = Paint()
      ..color = const Color(0xFF34C759)
      ..strokeWidth = 2;
    final eye = Offset(w * 0.24, h * 0.22);
    canvas.drawLine(eye, b[1], view);
    canvas.drawLine(eye, b[3], view);
    // 각도 표시
    final tp = TextPainter(
        text: const TextSpan(text: '45°+', style: TextStyle(color: Color(0xFF15803D), fontSize: 14, fontWeight: FontWeight.w700)),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, Offset(w * 0.34, h * 0.30));
  }

  @override
  bool shouldRepaint(covariant _MountGuidePainter oldDelegate) => false;
}
