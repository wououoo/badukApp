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
import 'package:wakelock_plus/wakelock_plus.dart';

import '../analysis/katago/game_analysis.dart';
import 'recorder_game_screen.dart' show Kifu;
import 'rec_app_config.dart';
import 'rec_models.dart';
import 'recorder_busy.dart';
import 'recorder_dnd.dart';
import 'recorder_api.dart';
import 'recorder_live.dart';
import 'recorder_log.dart';
import 'recorder_tour.dart';
import 'recorder_uploader.dart';

/// 대국 촬영 화면 (가로 고정).
///
/// 촬영 전: 미리보기를 1.5초마다 한 장 서버로 보내 판 네 귀를 찾고, 화면 위에 틀을 그린다.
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
  String? _gameId;
  int _seq = 0;
  bool _recording = false; // 대국 기록 중(조각 사이 잠깐 멈춘 때도 true)
  bool _busy = false;
  DateTime? _startedAt;
  int _liveSentMoves = -1; // 서버에 마지막으로 보낸 실시간 기보의 수 수
  DateTime _liveSentAt = DateTime(2000);
  DateTime? _chunkStarted;
  Timer? _tick;
  Timer? _beat; // 대회: 폰 상태(배터리·충전·온도)를 운영자에게

  // 촬영 전 판 찾기
  BoardCheck? _check;
  CameraImage? _lastFrame;
  bool _detecting = false;
  bool _streaming = false;
  DateTime _lastDetect = DateTime.fromMillisecondsSinceEpoch(0);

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
  }

  @override
  void dispose() {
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
        }
      }
      if (c == null) {
        RecLog.instance.add('camera_fail', {'errors': errs});
        unawaited(RecLog.instance.flush());
        if (mounted) setState(() => _error = '카메라를 열지 못했습니다. 이 화면을 찍어 보내 주세요.\n\n${errs.join('\n\n')}');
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
        setState(() => _error = '카메라를 열지 못했습니다. 이 화면을 찍어 보내 주세요.\n\n$e\n'
            '${st.toString().split('\n').take(6).join('\n')}');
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
        _cam = null;
        _streaming = false;
        unawaited(() async {
          await _stopChunk(c);
          await c.dispose();
        }());
      }
    } else if (state == AppLifecycleState.resumed && _cam == null) {
      _initCamera();
    }
  }

  // ---------------------------------------------------------------- 판 찾기

  Future<void> _startDetect() async {
    final c = _cam;
    if (c == null || _streaming || _recording) return;
    try {
      await c.startImageStream((f) {
        _lastFrame = f;
        if (!_detecting && DateTime.now().difference(_lastDetect) > const Duration(milliseconds: 1500)) {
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
      final p = f.planes.first; // 밝기(Y) 면만 쓴다: 판 찾기는 흑백으로 충분하다
      final jpeg = await compute(_yToJpeg, _YPlane(Uint8List.fromList(p.bytes), f.width, f.height, p.bytesPerRow));
      final r = await RecorderApi.instance.detect(jpeg);
      if (r.state != _check?.state) {
        RecLog.instance.add('detect', {'state': r.state, 'angle': r.angle, 'cell': r.cell});
      }
      if (mounted && !_recording) setState(() => _check = r);
    } catch (e) {
      RecLog.instance.error('detect', e);
    } finally {
      _detecting = false;
    }
  }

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
      _gameId = id;
      _seq = 0;
      _recording = true;
      _startedAt = DateTime.now();
      // 촬영 중 방해금지(서버 recorder.dnd). 권한 안내가 필요하면 첫 촬영 때 한 번만
      if (mounted) unawaited(RecDnd.on(context));
      await RecorderLive.instance.start(gameId: id);
      _liveSentMoves = -1;
      RecLog.instance.add('start', {'game': id, 'force': force, 'detect': _check?.state, 'angle': _check?.angle, 'cell': _check?.cell});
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

  Future<void> _finish() async {
    // 어떻게 끝났나(12-13): 계가면 폰 AI 가 집을 세고, 불계면 바로 저장
    final how = await showChoices(context,
        title: '대국을 끝낼까요?',
        message: '어떻게 끝났는지 골라 주세요. 촬영을 멈추고 기보 만들기를 시작합니다.',
        choices: const ['계가로 끝남', '흑 불계승', '백 불계승'],
        cancelText: '계속 찍기');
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
                  chk == null ? '바둑판을 찾는 중…' : chk.message,
                  style: TextStyle(color: _stateColor, fontSize: 15, fontWeight: FontWeight.w600),
                ),
              ),
            ]),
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
                child: _error != null
                    ? SingleChildScrollView(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(_error!, style: const TextStyle(color: Colors.white, fontSize: 12)),
                      )
                    : (c == null || !c.value.isInitialized)
                        ? const Center(child: CircularProgressIndicator())
                        : _preview(c),
              ),
              if (!_recording && _error == null)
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
    canvas.drawPath(path, Paint()..color = color.withValues(alpha: 0.18));
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4);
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
