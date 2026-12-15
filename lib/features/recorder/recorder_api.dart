import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/constants/api_constants.dart';
import '../../core/constants/app_constants.dart';
import '../../data/api/api_client.dart';

/// 기록기 서버(바둑패스 서버와 별개) 호출.
/// 로그인은 바둑패스 토큰을 그대로 보낸다. 서버가 바둑패스 서버에 누구인지 물어본다.
class RecorderApi {
  RecorderApi._();
  static final RecorderApi instance = RecorderApi._();

  final _storage = const FlutterSecureStorage();
  final Dio _dio = Dio(BaseOptions(
    baseUrl: ApiConstants.recorderBaseUrl,
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 20),
    contentType: 'application/json',
  ));

  /// S3 업로드 전용(헤더에 토큰을 넣지 않는다)
  final Dio _s3 = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 20),
    sendTimeout: const Duration(minutes: 10),
    receiveTimeout: const Duration(minutes: 2),
  ));

  // ------------------------------------------------ 운영 장비 열쇠(12-13, 관리형 대회)
  // 로그인 없이 그 대회·그 판만 찍는 열쇠. 안전 저장소에만 두고 로그·화면에 내지 않는다.
  static const _devKeyName = 'rec_device_key';
  static const _devGamesName = 'rec_device_games';
  String? _devKey;
  final Set<String> _devGames = {}; // 이 장비로 만든 대국(업로드·live·beat·결과가 열쇠로 간다)
  bool _devLoaded = false;

  Future<void> _devLoad() async {
    if (_devLoaded) return;
    _devLoaded = true;
    _devKey = await _storage.read(key: _devKeyName);
    final g = await _storage.read(key: _devGamesName);
    if (g != null && g.isNotEmpty) _devGames.addAll(g.split(','));
  }

  Future<void> _devGameAdd(String gid) async {
    _devGames.add(gid);
    final keep = _devGames.toList();
    await _storage.write(key: _devGamesName, value: keep.sublist(keep.length > 50 ? keep.length - 50 : 0).join(','));
  }

  Future<bool> get hasDeviceKey async {
    await _devLoad();
    return _devKey != null;
  }

  /// 관리형 대회 번호 + 판 번호 → 장비 열쇠(로그인 없음). 승인 상태와 대회 정보를 돌려준다
  Future<Map<String, dynamic>> deviceRegister(String code, int table, String label) async {
    try {
      final r = await _dio.post('/rec/device/register', data: {'code': code, 'table': table, 'label': label});
      final d = Map<String, dynamic>.from(r.data as Map);
      _devKey = d.remove('key') as String;
      _devLoaded = true;
      await _storage.write(key: _devKeyName, value: _devKey);
      return d;
    } on DioException catch (e) {
      final d = e.response?.data;
      throw JoinError(d is Map && d['detail'] is String ? d['detail'] as String : '등록하지 못했습니다. 인터넷을 확인해 주세요');
    }
  }

  /// 장비 상태(pending | ok)·지금 라운드·대진. 열쇠가 끊겼으면 DeviceGone
  Future<Map<String, dynamic>> deviceMe() async {
    await _devLoad();
    if (_devKey == null) throw DeviceGone();
    try {
      final r = await _dio.get('/rec/device/me', options: Options(headers: {'X-Device-Key': _devKey}));
      return Map<String, dynamic>.from(r.data as Map);
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) {
        await deviceForget();
        throw DeviceGone();
      }
      rethrow;
    }
  }

  /// 대회 모드 끝내기(운영자 PIN). 맞으면 서버가 열쇠를 끊는다
  Future<void> deviceExit(String pin) async {
    await _devLoad();
    try {
      await _dio.post('/rec/device/exit', data: {'pin': pin}, options: Options(headers: {'X-Device-Key': _devKey}));
    } on DioException catch (e) {
      if (e.response?.statusCode == 401) return; // 이미 끊김
      final d = e.response?.data;
      throw JoinError(d is Map && d['detail'] is String ? d['detail'] as String : '끝내지 못했습니다. 인터넷을 확인해 주세요');
    }
  }

  /// 장비의 기보 모음(서버 tour.device_view)
  Future<Map<String, dynamic>> deviceGames({int round = 0}) async {
    await _devLoad();
    final r = await _dio.get('/rec/device/games?round=$round', options: Options(headers: {'X-Device-Key': _devKey}));
    return Map<String, dynamic>.from(r.data as Map);
  }

  Future<String> deviceSgf(String gid) async {
    await _devLoad();
    final r = await _dio.get('/rec/device/games/$gid/sgf', options: Options(headers: {'X-Device-Key': _devKey}));
    return r.data.toString();
  }

  Future<void> deviceForget() async {
    _devKey = null;
    _devGames.clear();
    await _storage.delete(key: _devKeyName);
    await _storage.delete(key: _devGamesName);
  }

  Future<void> deviceAct(int tourId, int deviceId, String action) =>
      _call('POST', '/rec/tours/$tourId/devices/$deviceId', data: {'action': action});

  bool _devPath(String path) => _devKey != null && _devGames.any((g) => path.startsWith('/rec/games/$g'));

  Future<Response<dynamic>> _call(String method, String path, {Object? data, String? contentType, bool device = false}) async {
    await _devLoad();
    final useDev = _devKey != null && (device || _devPath(path));
    Future<Response<dynamic>> go() async {
      final token = useDev ? null : await _storage.read(key: AppConstants.accessTokenKey);
      return _dio.request(path,
          data: data,
          options: Options(method: method, contentType: contentType, headers: {
            if (useDev) 'X-Device-Key': _devKey,
            if (token != null) 'Authorization': 'Bearer $token',
          }));
    }

    try {
      return await go();
    } on DioException catch (e) {
      // 토큰 만료 → 바둑패스 서버를 한 번 불러 토큰을 새로 받은 뒤 다시 시도(장비 열쇠는 해당 없음)
      if (e.response?.statusCode == 401 && !useDev) {
        try {
          await ApiClient.instance.get('/mobile/users/me');
        } catch (_) {}
        return await go();
      }
      rethrow;
    }
  }

  /// 앱 로그 묶음(JSON 배열 문자열)을 서버에 보낸다
  Future<void> sendLog(String json) => _call('POST', '/rec/log', data: json, contentType: 'application/json');

  Future<RecorderMe> me() async {
    final r = await _call('GET', '/rec/me');
    final m = RecorderMe.fromJson(r.data as Map<String, dynamic>);
    allowed.value = m.allowed;
    return m;
  }

  /// 기록기 권한(홈 아이콘을 보일지). 홈이 열릴 때 [refreshAllowed] 로 한 번 묻는다.
  final ValueNotifier<bool> allowed = ValueNotifier(false);
  DateTime? _askedAt;

  void refreshAllowed() {
    final t = _askedAt;
    if (t != null && DateTime.now().difference(t) < const Duration(minutes: 5)) return;
    _askedAt = DateTime.now();
    me().catchError((_) => RecorderMe(id: 0, name: '', allowed: allowed.value));
  }

  /// 마지막 newGame 응답의 upload 묶음(mode full/light/none, why, light_*, wifi_only)
  Map<String, dynamic>? lastUpload;

  Future<String> newGame(
      {String? black, String? white, String? device, int? tourId, int? round, int? table, bool byDevice = false}) async {
    final Response<dynamic> r;
    try {
      r = await _call('POST', '/rec/games', device: byDevice, data: {
        'black': black,
        'white': white,
        'device': device,
        if (tourId != null) ...{'tour_id': tourId, 'round': round, 'table': table},
      });
    } on DioException catch (e) {
      // 대회: 같은 판을 다른 폰이 이미 찍는 중(동호인이면 서버가 이 사람을 그 판 참여자로 넣었다)
      final d = e.response?.data;
      if (e.response?.statusCode == 409 && d is Map && d['detail'] is Map) {
        final m = d['detail'] as Map;
        throw TableBusy('${m['message']}', m['joined'] == true);
      }
      if (d is Map && d['detail'] is String) throw TableBusy(d['detail'] as String, false, conflict: false);
      rethrow;
    }
    lastJoinCode = r.data['join_code'] as String?;
    // 12-15 이 판의 영상·사진 올리기 설정(서버가 대회 덮어쓰기까지 계산). 옛 서버면 null → 앱 설정 upload 묶음
    final up = r.data['upload'];
    lastUpload = up is Map ? Map<String, dynamic>.from(up) : null;
    if (byDevice) await _devGameAdd(r.data['id'] as String);
    return r.data['id'] as String;
  }

  /// 방금 시작한 대국의 공유 번호(받는 사람이 '공유받은 기보 넣기'에 넣는 것)
  String? lastJoinCode;

  /// 공유받은 기보 넣기. 못 찾으면 JoinError(서버 글 그대로)
  Future<RecorderGame> join(String code) async {
    try {
      final r = await _call('POST', '/rec/join', data: {'code': code});
      return RecorderGame.fromJson(Map<String, dynamic>.from(r.data as Map));
    } on DioException catch (e) {
      final d = e.response?.data;
      throw JoinError(d is Map && d['detail'] is String ? d['detail'] as String : '들어가지 못했습니다. 인터넷을 확인해 주세요');
    }
  }

  // ------------------------------------------------ 대회 모드(12-13)
  Future<Map<String, dynamic>> tourNew(String name, int rounds, String kind, {String? pin}) async => Map<String, dynamic>.from(
      (await _call('POST', '/rec/tours', data: {'name': name, 'rounds': rounds, 'kind': kind, if (pin != null) 'pin': pin})).data
          as Map);
  Future<List<Map<String, dynamic>>> toursMine() async =>
      [for (final t in ((await _call('GET', '/rec/tours')).data as Map)['tours'] as List) Map<String, dynamic>.from(t as Map)];
  Future<Map<String, dynamic>> tourEdit(int id, Map<String, dynamic> body) async =>
      Map<String, dynamic>.from((await _call('PATCH', '/rec/tours/$id', data: body)).data as Map);
  Future<Map<String, dynamic>> tourBoard(int id, {int round = 0}) async =>
      Map<String, dynamic>.from((await _call('GET', '/rec/tours/$id?round=$round')).data as Map);
  Future<void> tourResult(int id, String gid, {String? result, bool? confirm}) =>
      _call('PATCH', '/rec/tours/$id/games/$gid', data: {'result': result, if (confirm != null) 'confirm': confirm});
  Future<void> tourPairs(int id, int round, List<Map<String, dynamic>> pairs) =>
      _call('PUT', '/rec/tours/$id/pairs', data: {'round': round, 'pairs': pairs});

  /// 대회 번호 넣기. 못 찾으면 JoinError
  Future<Map<String, dynamic>> tourJoin(String code) async {
    try {
      return Map<String, dynamic>.from((await _call('POST', '/rec/tours/join', data: {'code': code})).data as Map);
    } on DioException catch (e) {
      final d = e.response?.data;
      throw JoinError(d is Map && d['detail'] is String ? d['detail'] as String : '들어가지 못했습니다. 인터넷을 확인해 주세요');
    }
  }

  /// 기보를 볼 수 있는 대회(들어간 대회·내 대회) + q 로 찾은 공개 대회(12-13)
  Future<Map<String, dynamic>> toursSeen({String q = ''}) async =>
      Map<String, dynamic>.from((await _call('GET', '/rec/tours/seen?q=${Uri.encodeQueryComponent(q)}')).data as Map);

  /// 라운드별 기보(참가자·공개는 끝난 판만, 관리자는 진행 중도)
  Future<Map<String, dynamic>> tourGames(int id, {int round = 0}) async =>
      Map<String, dynamic>.from((await _call('GET', '/rec/tours/$id/games?round=$round')).data as Map);
  Future<Map<String, dynamic>> tourNow(int id) async =>
      Map<String, dynamic>.from((await _call('GET', '/rec/tours/$id/now')).data as Map);

  /// 촬영 중 폰 상태(배터리·충전·온도)
  Future<void> beat(String gid, Map<String, dynamic> body) => _call('POST', '/rec/games/$gid/beat', data: body);

  // ------------------------------------------------ 원본·수정 분리(12-13)
  Future<List<Map<String, dynamic>>> edits(String gid) async =>
      [for (final e in ((await _call('GET', '/rec/games/$gid/edits')).data as Map)['edits'] as List) Map<String, dynamic>.from(e as Map)];
  Future<RecorderGame> revert(String gid, String field) async =>
      RecorderGame.fromJson(Map<String, dynamic>.from((await _call('POST', '/rec/games/$gid/revert', data: {'field': field})).data as Map));
  Future<RecorderGame> putMoves(String gid, String sgf) async =>
      RecorderGame.fromJson(Map<String, dynamic>.from((await _call('PUT', '/rec/games/$gid/moves', data: sgf, contentType: 'text/plain')).data as Map));
  Future<RecorderGame> swapColors(String gid) async =>
      RecorderGame.fromJson(Map<String, dynamic>.from((await _call('POST', '/rec/games/$gid/swap')).data as Map));

  /// 받은 기보를 내 목록에서만 숨긴다
  /// 휴지통으로(논리삭제, 12-13): 내 기보는 지움 표시만, 받은 기보는 내 목록에서 빼기. 대회·확정 판은 blocked 로 돌아온다
  Future<Map<String, dynamic>> trash(List<String> ids) async =>
      Map<String, dynamic>.from((await _call('POST', '/rec/games/trash', data: {'ids': ids})).data as Map);

  /// 휴지통에서 되살리기
  Future<Map<String, dynamic>> restore(List<String> ids) async =>
      Map<String, dynamic>.from((await _call('POST', '/rec/games/restore', data: {'ids': ids})).data as Map);

  Future<void> leaveShared(String gid) => _call('DELETE', '/rec/games/$gid/membership');

  /// 조각 하나를 S3 에 올리고 서버에 알린다. 성공해야 true.
  Future<bool> uploadChunk(String gameId, int seq, File file, {double? t0}) async {
    final r = await _call('POST', '/rec/games/$gameId/chunks', data: {'seq': seq, 't0': t0});
    final url = r.data['url'] as String;
    final type = r.data['contentType'] as String;
    final len = await file.length();
    await _s3.put(url,
        data: file.openRead(),
        options: Options(headers: {
          Headers.contentTypeHeader: type,
          Headers.contentLengthHeader: len,
        }));
    final d = await _call('POST', '/rec/games/$gameId/chunks/$seq/done');
    return d.data['ok'] == true;
  }

  /// 앱 설정(서버 DB, 전체 기본 + 사용자별). 대국 시작 때 받는다.
  Future<Map<String, dynamic>> config() async {
    final r = await _call('GET', '/rec/config');
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// 앱 설정·기능 한 번에(12-13, 서버가 기본 < 요금제 < 사용자로 계산한 최종 값). 옛 서버면 /rec/config
  Future<Map<String, dynamic>> meFeatures() async {
    try {
      final r = await _call('GET', '/me/features');
      return Map<String, dynamic>.from(r.data as Map);
    } on DioException catch (e) {
      if (e.response?.statusCode == 404) return config();
      rethrow;
    }
  }

  /// 분석 한 번 쓰기(켜짐·횟수 한도 확인). 안 되면 서버 안내 글을 담은 [AnalysisDenied]
  Future<Map<String, dynamic>> analysisStart(String gameId, String mode) async {
    try {
      final r = await _call('POST', '/rec/analysis/start', data: {'game_id': gameId, 'mode': mode});
      return Map<String, dynamic>.from(r.data as Map);
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) throw AnalysisDenied('${(e.response?.data as Map?)?['detail'] ?? ''}');
      rethrow;
    }
  }

  /// 서버 분석 맡기기 → 일 id
  Future<String> analysisJob(String gameId, String sgf) async {
    try {
      final r = await _call('POST', '/rec/analysis/jobs', data: {'game_id': gameId, 'sgf': sgf});
      return '${(r.data as Map)['id']}';
    } on DioException catch (e) {
      if (e.response?.statusCode == 403) throw AnalysisDenied('${(e.response?.data as Map?)?['detail'] ?? ''}');
      rethrow;
    }
  }

  /// 서버 분석 진행(status, progress, ahead, waiting_gpu, result)
  Future<Map<String, dynamic>> analysisJobGet(String id) async {
    final r = await _call('GET', '/rec/analysis/jobs/$id');
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// 폰 AI 모델 목록(서버 DB 가 정한 현재 버전, 파일마다 sha256·크기·5분짜리 서명 URL). 로그인 필요.
  Future<Map<String, dynamic>> modelManifest() async {
    final r = await _call('GET', '/rec/models/manifest');
    return Map<String, dynamic>.from(r.data as Map);
  }

  /// 서명 URL 의 파일을 [path] 로 받는다(토큰을 넣지 않는다).
  Future<void> download(String url, String path, {void Function(int got, int total)? onProgress, CancelToken? cancel}) =>
      _s3.download(url, path, onReceiveProgress: onProgress, cancelToken: cancel);

  /// 엔진에 넣은 장 묶음(.rfb) 하나를 S3 에 올리고 서버에 알린다(개발 단계 저장, 12-12).
  Future<bool> uploadFrames(String gameId, int seq, File file) async {
    final r = await _call('POST', '/rec/games/$gameId/frames', data: {'seq': seq});
    final url = r.data['url'] as String;
    final type = r.data['contentType'] as String;
    final len = await file.length();
    await _s3.put(url,
        data: file.openRead(),
        options: Options(headers: {
          Headers.contentTypeHeader: type,
          Headers.contentLengthHeader: len,
        }));
    final d = await _call('POST', '/rec/games/$gameId/frames/$seq/done');
    return d.data['ok'] == true;
  }

  /// light 모드 애매한 장면 사진 한 장(jpg)을 S3 에 올리고 서버에 알린다(12-15).
  Future<bool> uploadShot(String gameId, int seq, File file, {double? t, String? why}) async {
    final r = await _call('POST', '/rec/games/$gameId/shots', data: {'seq': seq, 't': t, 'why': why});
    final url = r.data['url'] as String;
    final type = r.data['contentType'] as String;
    final len = await file.length();
    await _s3.put(url,
        data: file.openRead(),
        options: Options(headers: {
          Headers.contentTypeHeader: type,
          Headers.contentLengthHeader: len,
        }));
    final d = await _call('POST', '/rec/games/$gameId/shots/$seq/done');
    return d.data['ok'] == true;
  }

  /// 미리보기 사진 한 장(JPEG)으로 판을 찾는다.
  Future<BoardCheck> detect(List<int> jpeg) async {
    final r = await _call('POST', '/rec/detect', data: Uint8List.fromList(jpeg), contentType: 'image/jpeg');
    return BoardCheck.fromJson(r.data as Map<String, dynamic>);
  }

  Future<String> finish(String gameId) async {
    final r = await _call('POST', '/rec/games/$gameId/finish');
    return r.data['status'] as String;
  }

  /// 끝난 직후 첫 결과(원본 칸): src ai = 폰 카타고 집 계산, user = 불계로 끝냄
  Future<RecorderGame> resultFirst(String gid, String result, {String src = 'ai'}) async {
    final r = await _call('POST', '/rec/games/$gid/result_first', data: {'result': result, 'src': src});
    return RecorderGame.fromJson(Map<String, dynamic>.from(r.data as Map));
  }

  /// 대국 하나(공유 창에서 보는 주소 열쇠를 받을 때)
  Future<RecorderGame> game(String gid) async {
    final r = await _call('GET', '/rec/games/$gid');
    return RecorderGame.fromJson(Map<String, dynamic>.from(r.data as Map));
  }

  /// 흑·백 이름 고치기(올린 사람만)
  Future<RecorderGame> rename(String gid, {String? black, String? white}) async {
    final r = await _call('PATCH', '/rec/games/$gid', data: {'black': black, 'white': white});
    return RecorderGame.fromJson(r.data as Map<String, dynamic>);
  }

  /// 기보 정보 고치기(12-13): 흑·백 이름, 결과, 메모. 넣은 칸만 바꾼다
  Future<RecorderGame> updateInfo(String gid, Map<String, String?> fields) async {
    final r = await _call('PATCH', '/rec/games/$gid', data: fields);
    return RecorderGame.fromJson(r.data as Map<String, dynamic>);
  }

  /// 목록(12-13): 폴더·검색·필터·정렬·페이지. folder = all | none | 폴더 id
  Future<GamePage> gamesQuery({
    String folder = 'all',
    String q = '',
    String period = '',
    DateTime? from,
    DateTime? to,
    String status = '',
    String analyzed = '',
    String sort = 'new',
    int page = 0,
    int size = 50,
    bool trash = false,
  }) async {
    final qp = <String, String>{
      'folder': folder,
      if (trash) 'trash': '1',
      if (q.isNotEmpty) 'q': q,
      if (period.isNotEmpty) 'period': period,
      if (from != null) 'date_from': '${from.millisecondsSinceEpoch / 1000}',
      if (to != null) 'date_to': '${to.millisecondsSinceEpoch / 1000}',
      if (status.isNotEmpty) 'status': status,
      if (analyzed.isNotEmpty) 'analyzed': analyzed,
      'sort': sort,
      'page': '$page',
      'size': '$size',
    };
    final r = await _call('GET', '/rec/games?${Uri(queryParameters: qp).query}');
    final d = r.data as Map;
    return GamePage(
      [for (final e in d['games'] as List) RecorderGame.fromJson(Map<String, dynamic>.from(e as Map))],
      (d['total'] ?? 0) as int,
      [for (final e in (d['folders'] as List? ?? const [])) RecFolder.fromJson(Map<String, dynamic>.from(e as Map))],
      (d['trash'] as int?) ?? 0,
    );
  }

  Future<List<RecFolder>> _folders(Response<dynamic> r) async =>
      [for (final e in ((r.data as Map)['folders'] as List)) RecFolder.fromJson(Map<String, dynamic>.from(e as Map))];

  Future<List<RecFolder>> folders() async => _folders(await _call('GET', '/rec/folders'));
  Future<List<RecFolder>> folderNew(String name, {int? parentId}) async =>
      _folders(await _call('POST', '/rec/folders', data: {'name': name, 'parent_id': parentId}));
  Future<List<RecFolder>> folderRename(int id, String name) async =>
      _folders(await _call('PATCH', '/rec/folders/$id', data: {'name': name}));
  Future<List<RecFolder>> folderDelete(int id) async => _folders(await _call('DELETE', '/rec/folders/$id'));

  /// 여러 기보를 폴더로(folderId null = 정리 안 됨)
  Future<int> moveGames(List<String> ids, int? folderId) async {
    final r = await _call('POST', '/rec/games/move', data: {'ids': ids, 'folder_id': folderId});
    return ((r.data as Map)['moved'] ?? 0) as int;
  }

  /// 분석 요약(흑 승률 0~100, 120점 이하)을 올려 목록의 작은 승률선·'분석함' 필터에 쓴다
  Future<void> analysisSummary(String gid, List<int> wr) =>
      _call('PUT', '/rec/games/$gid/analysis_summary', data: {'wr': wr});

  /// 폰 엔진이 만든 실시간 기보를 올린다(finalize = 촬영 끝)
  Future<void> sendLive(String gid, String sgf, {bool finalize = false}) =>
      _call('POST', '/rec/games/$gid/live?final=${finalize ? 1 : 0}', data: sgf, contentType: 'text/plain');

  Future<List<RecorderGame>> games() async {
    final r = await _call('GET', '/rec/games');
    return (r.data['games'] as List).map((e) => RecorderGame.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<String> sgf(String gameId) async {
    final r = await _call('GET', '/rec/games/$gameId/sgf');
    return r.data.toString();
  }
}

/// 판 찾기 결과. state: ok(초록) / warn(노랑) / none(못 찾음)
class BoardCheck {
  final bool found;
  final String state;
  final String message;
  final List<List<double>> corners; // 보낸 사진 좌표, 시계 방향 네 귀
  final double width, height;
  final double? angle, cell;
  BoardCheck(this.found, this.state, this.message, this.corners, this.width, this.height, this.angle, this.cell,
      {this.reason, this.source = 'server'});

  /// 왜 그런지(12-14): ok | none 판이 안 보임 | dark 어두움 | steep 너무 비스듬함 | far 너무 멂. 옛 서버는 null
  final String? reason;

  /// 어디서 찾았나: phone(폰 안 엔진) | server
  final String source;

  factory BoardCheck.fromJson(Map<String, dynamic> j, {String source = 'server', String? message}) => BoardCheck(
        j['found'] == true,
        (j['state'] ?? 'none') as String,
        message ?? (j['message'] ?? '') as String,
        ((j['corners'] ?? []) as List)
            .map((p) => (p as List).map((v) => (v as num).toDouble()).toList())
            .toList(),
        ((j['width'] ?? 1) as num).toDouble(),
        ((j['height'] ?? 1) as num).toDouble(),
        (j['angle'] as num?)?.toDouble(),
        (j['cell'] as num?)?.toDouble(),
        reason: j['reason'] as String?,
        source: source,
      );
}

class RecorderMe {
  final int id;
  final String name;
  final bool allowed;
  RecorderMe({required this.id, required this.name, required this.allowed});
  factory RecorderMe.fromJson(Map<String, dynamic> j) =>
      RecorderMe(id: j['id'] as int, name: (j['name'] ?? '') as String, allowed: j['allowed'] == true);
}

class RecorderGame {
  final String id;
  final String title;
  final String status;
  final DateTime created;
  final int chunks;
  final int? moves;
  final String? error;
  final String? black;
  final String? white;
  final String? liveKey; // 로그인 없이 보는 실시간 주소 열쇠
  final int liveMoves;
  final int? folderId; // null = 정리 안 됨
  final String? result; // 예: 흑승, 백 3.5집승
  final String? memo;
  final String? board; // 마지막 장면 361글자(0 빈칸 1 흑 2 백), 목록 미리보기
  final List<int>? analysisWr; // 분석했으면 흑 승률 0~100
  final bool shared; // 번호로 들어와 받은 기보(수순은 찍은 사람 것)
  final String? joinCode; // 살아 있는 공유 번호(주인에게만 의미)
  final List<String> edited; // 고친 칸(black white result moves swap_colors) — '수정됨' 표시
  final Map<String, dynamic>? orig; // 원본 이름·결과
  final bool locked; // 운영자 확정
  final Map<String, dynamic>? tour; // 대회 대국이면 {id, round, table}
  final String? resultSrc; // ai = AI 계산, user = 사람이 넣음
  final String? resultState; // need_check = 확인 필요, confirmed = 관리자 확정
  final bool tourAdmin; // 이 판 대회를 내가 만들었나(관리자는 대회 판도 휴지통으로)
  RecorderGame(
      {required this.id,
      required this.title,
      required this.status,
      required this.created,
      required this.chunks,
      this.moves,
      this.error,
      this.black,
      this.white,
      this.liveKey,
      this.liveMoves = 0,
      this.folderId,
      this.result,
      this.memo,
      this.board,
      this.analysisWr,
      this.shared = false,
      this.joinCode,
      this.edited = const [],
      this.orig,
      this.locked = false,
      this.tour,
      this.resultSrc,
      this.resultState,
      this.tourAdmin = false});

  factory RecorderGame.fromJson(Map<String, dynamic> j) => RecorderGame(
        id: j['id'] as String,
        title: (j['title'] ?? '') as String,
        status: j['status'] as String,
        created: DateTime.fromMillisecondsSinceEpoch(((j['created_at'] as num) * 1000).round()),
        chunks: (j['chunks'] ?? 0) as int,
        moves: j['moves'] as int?,
        error: j['error'] as String?,
        black: j['black'] as String?,
        white: j['white'] as String?,
        liveKey: j['live_key'] as String?,
        liveMoves: (j['live_moves'] ?? 0) as int,
        folderId: (j['folder_id'] as num?)?.toInt(),
        result: j['result'] as String?,
        memo: j['memo'] as String?,
        board: j['board'] as String?,
        analysisWr: (j['analysis_wr'] as List?)?.map((e) => (e as num).toInt()).toList(),
        shared: j['shared'] == true,
        joinCode: j['join_code'] as String?,
        edited: [for (final e in (j['edited'] as List? ?? const [])) '$e'],
        orig: j['orig'] is Map ? Map<String, dynamic>.from(j['orig'] as Map) : null,
        locked: j['locked'] == true,
        tour: j['tour'] is Map ? Map<String, dynamic>.from(j['tour'] as Map) : null,
        resultSrc: j['result_src'] as String?,
        resultState: j['result_state'] as String?,
        tourAdmin: j['tour_admin'] == true,
      );

  /// 누구나 보는 실시간 기보 주소(바둑랩 모양 웹)
  String? get liveUrl => liveKey == null ? null : 'https://swissbaduk.org/recorder-api/rec/live/$liveKey';

  /// 목록에 보일 이름: 흑·백을 넣었으면 '흑 vs 백', 아니면 null
  String? get players {
    final b = (black ?? '').trim(), w = (white ?? '').trim();
    if (b.isEmpty && w.isEmpty) return null;
    return '${b.isEmpty ? '흑' : b} vs ${w.isEmpty ? '백' : w}';
  }

  String get statusText => switch (status) {
        'recording' => '촬영 중',
        'queued' => '기보 만드는 중(대기)',
        'working' => '기보 만드는 중',
        'done' => '완료',
        'failed' => '실패',
        _ => status,
      };
}


/// 서버가 분석을 막음(꺼짐·횟수 한도). [text] 는 서버 문구
class AnalysisDenied implements Exception {
  AnalysisDenied(this.text);
  final String text;
  @override
  String toString() => text;
}

/// 목록 한 쪽
class GamePage {
  GamePage(this.games, this.total, this.folders, [this.trash = 0]);
  final List<RecorderGame> games;
  final int total;
  final List<RecFolder> folders;
  final int trash; // 휴지통 개수
}

/// 기보 폴더(2단계까지: 폴더 > 하위 폴더)
class RecFolder {
  RecFolder(this.id, this.parentId, this.name, this.games, {this.system});
  final String? system; // 'received' = 받은 기보(자동, 못 고침)
  final int id;
  final int? parentId;
  final String name;
  final int games;
  factory RecFolder.fromJson(Map<String, dynamic> j) =>
      RecFolder((j['id'] as num).toInt(), (j['parent_id'] as num?)?.toInt(), '${j['name']}', (j['games'] as num?)?.toInt() ?? 0,
          system: j['system'] as String?);
}

class JoinError implements Exception {
  JoinError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 공유 번호를 3자리씩 띄워 보인다(482 715)
String spacedCode(String c) => c.length > 3 ? '${c.substring(0, c.length - 3)} ${c.substring(c.length - 3)}' : c;

/// 대회: 같은 판을 이미 찍는 중(joined = 그 판 참여자로 들어가 기보를 받는다)
class TableBusy implements Exception {
  TableBusy(this.message, this.joined, {this.conflict = true});
  final String message;
  final bool joined;
  final bool conflict;
  @override
  String toString() => message;
}

/// 장비 열쇠가 없거나 끊김(대회 끝·운영자 끊기)
class DeviceGone implements Exception {}
