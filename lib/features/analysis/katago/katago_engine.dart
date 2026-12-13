import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// KataGo analysis engine(JSON) 을 앱 안 네이티브 라이브러리로 부른다(12-13, 1단계: 속도 측정용).
///
/// - 실행 코드는 APK 안 JNI .so 뿐이다(libkatago_eigen.so = CPU, libkatago_opencl.so = GPU).
///   서버에서는 모델 파일(.bin.gz / .txt.gz)만 받는다. 실행 파일을 꺼내 exec 하지 않는다.
/// - 네이티브 쪽은 native/katago_ffi/katago_ffi.h. 엔진은 한 번에 하나만 돈다.
/// - 질의/결과 형식은 KataGo 공식 Analysis Engine 문서 그대로(id, moves, rules, komi, maxVisits ...).
class KataGoEngine {
  KataGoEngine._(this.backend, this._lib);

  static KataGoEngine? _running;

  /// "eigen" 또는 "opencl"
  final String backend;
  final DynamicLibrary _lib;
  late final int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<NativeFunction<_CbN>>) _start =
      _lib.lookupFunction<Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<NativeFunction<_CbN>>),
          int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>, Pointer<NativeFunction<_CbN>>)>('kg_start');
  late final int Function(Pointer<Utf8>) _send =
      _lib.lookupFunction<Int32 Function(Pointer<Utf8>), int Function(Pointer<Utf8>)>('kg_send');
  late final void Function() _closeInput = _lib.lookupFunction<Void Function(), void Function()>('kg_close_input');
  late final void Function(Pointer<Utf8>) _free =
      _lib.lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>('kg_free');

  NativeCallable<_CbN>? _cb;
  final _results = StreamController<Map<String, dynamic>>.broadcast();
  final _waiting = <String, _Pending>{};
  final _ready = Completer<void>();
  final _exit = Completer<int>();

  /// 엔진 로그 마지막 200줄(오류 보고용)
  final List<String> log = [];
  final List<String> errors = [];

  /// 시작부터 "ready" 까지 걸린 밀리초(모델 읽기 + OpenCL 튜닝 포함)
  int? readyMs;
  final Stopwatch _sw = Stopwatch();

  Stream<Map<String, dynamic>> get results => _results.stream;
  Future<int> get exited => _exit.future;

  /// 이 폰에서 해당 백엔드 라이브러리가 올라오는지(OpenCL 은 폰 /vendor 의 libOpenCL.so 가 있어야 한다)
  static String? probe(String backend) {
    try {
      final lib = _open(backend);
      final v = lib.lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>('kg_version');
      return v().toDartString();
    } catch (e) {
      return null;
    }
  }

  /// iOS: 앱 안에 정적으로 링크(ios/katago/build_katago_ios.sh 가 만든 xcframework)되어 있어 process() 에서 찾는다.
  /// 백엔드는 빌드 때 하나로 정해진다(METAL 또는 EIGEN) — 요청 이름과 상관없이 같은 라이브러리. 실제 백엔드는 kg_backend().
  static DynamicLibrary _open(String backend) {
    if (Platform.isIOS) return DynamicLibrary.process();
    return DynamicLibrary.open(_libName(backend));
  }

  static String _libName(String backend) {
    final base = backend == 'opencl' ? 'katago_opencl' : 'katago_eigen';
    if (Platform.isWindows) return '$base.dll';
    return 'lib$base.so';
  }

  /// 설정 파일을 쓰고 엔진을 띄운다. ready(모델을 다 읽음)까지 기다린다.
  static Future<KataGoEngine> start({
    required String backend,
    required String modelPath,
    required String workDir,
    int searchThreads = 4,
    Map<String, String> extraConfig = const {},
    Duration readyTimeout = const Duration(minutes: 10),
  }) async {
    if (_running != null) throw StateError('KataGo 엔진이 이미 돌고 있음');
    final lib = _open(backend);
    if (!lib.providesSymbol('kg_start')) throw StateError('이 기기에는 KataGo 엔진이 들어 있지 않음');
    final e = KataGoEngine._(backend, lib);
    await Directory(workDir).create(recursive: true);
    final cfg = File('$workDir/analysis_$backend.cfg');
    final kv = <String, String>{
      'logToStderr': 'true', // stderr 는 라이브러리가 콜백으로 돌려준다
      'logSearchInfo': 'false',
      'logAllRequests': 'false',
      'logAllResponses': 'false',
      'reportAnalysisWinratesAs': 'BLACK',
      'numAnalysisThreads': '1',
      'numSearchThreadsPerAnalysisThread': '$searchThreads',
      'nnMaxBatchSize': '$searchThreads',
      'nnCacheSizePowerOfTwo': '17',
      'nnMutexPoolSizePowerOfTwo': '13',
      'homeDataDir': workDir, // OpenCL 튜닝 결과가 여기 남는다(두 번째부터 빠름)
      if (backend == 'eigen') 'numNNServerThreadsPerModel': '1',
      if (backend == 'eigen') 'numEigenThreadsPerModel': '$searchThreads',
      ...extraConfig,
    };
    await cfg.writeAsString(kv.entries.map((x) => '${x.key} = ${x.value}').join('\n'), flush: true);

    e._cb = NativeCallable<_CbN>.listener(e._onLine);
    final pc = cfg.path.toNativeUtf8(), pm = modelPath.toNativeUtf8(), po = ''.toNativeUtf8();
    e._sw.start();
    final r = e._start(pc, pm, po, e._cb!.nativeFunction);
    malloc.free(pc);
    malloc.free(pm);
    malloc.free(po);
    if (r != 0) {
      e._cb!.close();
      throw StateError('kg_start 실패($r)');
    }
    _running = e;
    await Future.any([e._ready.future, e._exit.future.then((c) => throw StateError('엔진이 시작 중 끝남($c): ${e.errors.take(3).join(' / ')} ${e.log.reversed.take(3).join(' / ')}'))])
        .timeout(readyTimeout);
    return e;
  }

  void _onLine(int kind, Pointer<Utf8> p) {
    final s = p.toDartString();
    _free(p);
    switch (kind) {
      case 0:
        Map<String, dynamic> m;
        try {
          m = Map<String, dynamic>.from(jsonDecode(s) as Map);
        } catch (_) {
          _addLog('bad json: ${s.length > 200 ? s.substring(0, 200) : s}');
          return;
        }
        _results.add(m);
        final id = '${m['id'] ?? ''}';
        final w = _waiting[id];
        if (w == null) return;
        if (m.containsKey('error')) {
          _waiting.remove(id);
          w.done.completeError(StateError('${m['error']}'));
        } else if (m['isDuringSearch'] == true) {
          w.firstMs ??= w.sw.elapsedMilliseconds;
          w.onPartial?.call(m);
        } else {
          w.firstMs ??= w.sw.elapsedMilliseconds;
          // 한 질의에 여러 수(analyzeTurns)가 있으면 수마다 결과가 온다
          w.got++;
          w.onPartial?.call(m);
          if (w.got >= w.expect) {
            _waiting.remove(id);
            w.done.complete(m);
          }
        }
      case 1:
        _addLog(s);
        if (!_ready.isCompleted && s.contains('ready to begin handling requests')) {
          readyMs = _sw.elapsedMilliseconds;
          _ready.complete();
        }
      case 2:
        errors.add(s);
        _addLog('ERROR $s');
      case 3:
        final code = int.tryParse(s) ?? -1;
        for (final w in _waiting.values) {
          w.done.completeError(StateError('엔진 끝남($code)'));
        }
        _waiting.clear();
        if (!_exit.isCompleted) _exit.complete(code);
        _cb?.close();
        _cb = null;
        if (identical(_running, this)) _running = null;
        _results.close();
    }
  }

  void _addLog(String s) {
    log.add(s);
    if (log.length > 200) log.removeAt(0);
  }

  /// 질의 하나를 보내고 마지막 결과를 받는다. firstMs = 첫 결과(중간 보고 포함)까지 밀리초.
  Future<KataGoResult> analyze(Map<String, dynamic> query, {void Function(Map<String, dynamic>)? onPartial}) async {
    final id = '${query['id']}';
    final turns = (query['analyzeTurns'] as List?)?.length ?? 1;
    final w = _Pending(turns, onPartial);
    _waiting[id] = w;
    final p = jsonEncode(query).toNativeUtf8();
    final r = _send(p);
    malloc.free(p);
    if (r != 0) {
      _waiting.remove(id);
      throw StateError('kg_send 실패($r)');
    }
    final last = await w.done.future;
    return KataGoResult(last, w.sw.elapsedMilliseconds, w.firstMs ?? w.sw.elapsedMilliseconds);
  }

  /// 입력을 닫고 끝날 때까지 기다린다.
  Future<int> stop({Duration timeout = const Duration(seconds: 60)}) async {
    if (!_exit.isCompleted) _closeInput();
    return _exit.future.timeout(timeout, onTimeout: () => -999);
  }
}

typedef _CbN = Void Function(Int32, Pointer<Utf8>);

class _Pending {
  _Pending(this.expect, this.onPartial);
  final int expect;
  final void Function(Map<String, dynamic>)? onPartial;
  final Completer<Map<String, dynamic>> done = Completer();
  final Stopwatch sw = Stopwatch()..start();
  int got = 0;
  int? firstMs;
}

class KataGoResult {
  KataGoResult(this.json, this.ms, this.firstMs);
  final Map<String, dynamic> json;
  final int ms;
  final int firstMs;

  int get visits => ((json['rootInfo'] as Map?)?['visits'] as num?)?.toInt() ?? 0;
  double? get winrate => ((json['rootInfo'] as Map?)?['winrate'] as num?)?.toDouble();
  double? get scoreLead => ((json['rootInfo'] as Map?)?['scoreLead'] as num?)?.toDouble();
  String? get bestMove => ((json['moveInfos'] as List?)?.firstOrNull as Map?)?['move'] as String?;
}
