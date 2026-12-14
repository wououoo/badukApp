import 'dart:async';

import 'package:flutter/material.dart';
import '../../core/widgets/confirm_sheet.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_game_screen.dart';
import 'recorder_tour.dart';
import 'recorder_ui.dart';
import 'score/score_screen.dart';
import 'recorder_uploader.dart';

/// 기록기: 내 대국 목록 + 새 대국 기록(12-13 정리판).
/// - 폴더 2단계(폴더 > 하위 폴더). 어느 폴더에도 없는 기보는 '정리 안 됨'. 위에 경로, 눌러 위로.
/// - 검색(대국자·메모·결과·폴더 이름), 필터 칩(기간·상태·분석), 정렬(최신·오래된·수 많은 순).
/// - 길게 눌러 여러 개 골라 폴더로 옮기기.
/// - 줄 높이·버튼 자리는 고정(데이터가 늘고 줄어도 화면이 흔들리지 않게).
class RecorderHomeScreen extends StatefulWidget {
  const RecorderHomeScreen({super.key, this.isTab = false});

  /// 하단 탭으로 열렸으면 뒤로 화살표가 없다
  final bool isTab;

  @override
  State<RecorderHomeScreen> createState() => _RecorderHomeScreenState();
}

/// 지금 보는 곳: 전체(맨 위) / 정리 안 됨 / 폴더 id
class _Place {
  const _Place.root()
      : folderId = null,
        unsorted = false,
        trash = false;
  const _Place.unsorted()
      : folderId = null,
        unsorted = true,
        trash = false;
  const _Place.trash()
      : folderId = null,
        unsorted = false,
        trash = true;
  const _Place.folder(this.folderId)
      : unsorted = false,
        trash = false;
  final int? folderId;
  final bool unsorted;
  final bool trash; // 휴지통(12-13 논리삭제)
  bool get isRoot => folderId == null && !unsorted && !trash;
  String get query => unsorted ? 'none' : (folderId == null ? 'all' : '$folderId');
}

class _RecorderHomeScreenState extends State<RecorderHomeScreen> {
  static const _rowH = 92.0; // 기보 한 줄(고정)
  static const _folderH = 56.0; // 폴더 한 줄(고정)
  static const _pageSize = 50;

  final List<RecorderGame> _games = [];
  List<RecFolder> _folders = [];
  int _total = 0;
  int _trashN = 0;
  bool _loading = false, _loaded = false;
  String? _error;
  _Place _at = const _Place.root();

  // 검색·필터·정렬
  final _q = TextEditingController();
  Timer? _qDebounce;
  String _period = ''; // '' today week month custom
  DateTimeRange? _range;
  String _status = ''; // '' done making failed
  String _analyzed = ''; // '' 1 0
  String _sort = 'new';

  // 여러 개 고르기
  final Set<String> _picked = {};
  bool get _picking => _picked.isNotEmpty;

  Timer? _poll;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    RecorderUploader.instance.kick(); // 지난번에 못 올린 조각이 있으면 이어서 올린다
    _reload();
    // 올리는 중·만드는 중인 대국이 있으면 5초마다 지금 보이는 만큼 새로 받는다
    _poll = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_games.any((x) => x.status != 'done' && x.status != 'failed') && !_loading) _reload(keep: true);
    });
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 400 && !_loading && _games.length < _total)
        _more();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    _qDebounce?.cancel();
    _q.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<GamePage> _fetch(int page, int size) => RecorderApi.instance.gamesQuery(
        folder: _q.text.trim().isNotEmpty ? 'all' : _at.query, // 검색은 모든 폴더에서
        q: _q.text.trim(),
        period: _period,
        from: _range?.start,
        to: _range == null ? null : _range!.end.add(const Duration(days: 1)),
        status: _status,
        analyzed: _analyzed,
        sort: _sort,
        page: page,
        size: size,
        trash: _at.trash,
      );

  /// 처음부터 다시(keep = 지금 보이는 개수만큼 다시 받아 자리 유지)
  Future<void> _reload({bool keep = false}) async {
    _loading = true;
    try {
      final n = keep ? _games.length.clamp(_pageSize, 200) : _pageSize;
      final p = await _fetch(0, n);
      if (!mounted) return;
      setState(() {
        _games
          ..clear()
          ..addAll(p.games);
        _total = p.total;
        _folders = p.folders;
        _trashN = p.trash;
        _error = null;
        _loaded = true;
        _picked.removeWhere((id) => !_games.any((g) => g.id == id));
      });
    } catch (e) {
      if (mounted) setState(() => _error = '목록을 불러오지 못했습니다');
    } finally {
      _loading = false;
    }
  }

  Future<void> _more() async {
    _loading = true;
    try {
      final p = await _fetch(_games.length ~/ _pageSize, _pageSize);
      if (!mounted) return;
      setState(() {
        final have = {for (final g in _games) g.id};
        _games.addAll(p.games.where((g) => !have.contains(g.id)));
        _total = p.total;
      });
    } catch (_) {
    } finally {
      _loading = false;
    }
  }

  void _go(_Place p) {
    setState(() {
      _at = p;
      _picked.clear();
    });
    _reload();
  }

  RecFolder? _folder(int? id) => id == null ? null : _folders.where((f) => f.id == id).firstOrNull;

  // ------------------------------------------------------------ 폴더 만들기·고치기·지우기

  Future<String?> _askText(String title, {String init = '', String hint = ''}) {
    final c = TextEditingController(text: init);
    return showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: title,
        okText: '저장',
        onCancel: () => Navigator.pop(ctx),
        onOk: () => Navigator.pop(ctx, c.text.trim()),
        content: TextField(
            controller: c,
            autofocus: true,
            maxLength: 40,
            decoration: InputDecoration(hintText: hint),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim())),
      ),
    );
  }

  void _snack(String t) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t)));

  Future<void> _newFolder() async {
    final parent = _folder(_at.folderId);
    final name = await _askText(parent == null ? '새 폴더' : '「${parent.name}」 안에 새 폴더', hint: '예: 12월 연습');
    if (name == null || name.isEmpty) return;
    try {
      final fs = await RecorderApi.instance.folderNew(name, parentId: parent?.id);
      if (mounted) setState(() => _folders = fs);
    } catch (_) {
      if (mounted) _snack('폴더를 만들지 못했습니다');
    }
  }

  Future<void> _folderMenu(RecFolder f) async {
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('이름 바꾸기'),
              onTap: () => Navigator.pop(ctx, 'rename')),
          ListTile(
              leading: const Icon(Icons.delete_outline, color: Bl.bad),
              title: const Text('폴더 지우기'),
              subtitle: const Text('안의 기보는 지우지 않고 \'정리 안 됨\'으로 옮깁니다'),
              onTap: () => Navigator.pop(ctx, 'delete')),
        ]),
      ),
    );
    if (!mounted || v == null) return;
    try {
      if (v == 'rename') {
        final name = await _askText('폴더 이름 바꾸기', init: f.name);
        if (name == null || name.isEmpty) return;
        final fs = await RecorderApi.instance.folderRename(f.id, name);
        if (mounted) setState(() => _folders = fs);
      } else {
        final ok = await showConfirm(context, title: '「${f.name}」 폴더를 지울까요?', message: '하위 폴더도 같이 지워집니다. 안의 기보는 \'정리 안 됨\'으로 옮겨집니다.', cancelText: '취소', okText: '지우기', danger: true);
        if (ok != true) return;
        await RecorderApi.instance.folderDelete(f.id);
        if (!mounted) return;
        // 지운 폴더(또는 그 하위) 안에 있었으면 위로
        final inside = _at.folderId == f.id || _folder(_at.folderId)?.parentId == f.id;
        if (inside) {
          _go(f.parentId == null ? const _Place.root() : _Place.folder(f.parentId));
        } else {
          _reload();
        }
      }
    } catch (_) {
      if (mounted) _snack('폴더를 바꾸지 못했습니다');
    }
  }

  // ------------------------------------------------------------ 여러 개 옮기기

  Future<void> _moveTo() async {
    final top = _folders.where((f) => f.parentId == null).toList();
    final target = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: ListView(shrinkWrap: true, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('${_picked.length}개를 어디로 옮길까요?',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            ListTile(
                leading: const Icon(Icons.inbox_outlined),
                title: const Text('정리 안 됨'),
                onTap: () => Navigator.pop(ctx, -1)),
            for (final f in top) ...[
              ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: Text(f.name),
                  onTap: () => Navigator.pop(ctx, f.id)),
              for (final s in _folders.where((x) => x.parentId == f.id))
                ListTile(
                    contentPadding: const EdgeInsets.only(left: 48, right: 16),
                    leading: const Icon(Icons.subdirectory_arrow_right),
                    title: Text(s.name),
                    onTap: () => Navigator.pop(ctx, s.id)),
            ],
            if (top.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('아직 폴더가 없어요. 목록 위의 폴더 버튼으로 먼저 만들어 주세요.', style: TextStyle(color: Bl.mute)),
              ),
          ]),
        ),
      ),
    );
    if (target == null || !mounted) return;
    try {
      final n = await RecorderApi.instance.moveGames(_picked.toList(), target < 0 ? null : target);
      if (!mounted) return;
      setState(() => _picked.clear());
      _snack('$n개를 옮겼습니다');
      _reload();
    } catch (_) {
      if (mounted) _snack('옮기지 못했습니다');
    }
  }

  /// 고른 것 중 내가 찍은 대회·확정 판(선수는 못 지움, 대회 기록 보존)
  bool _keep(RecorderGame g) => !g.tourAdmin && !g.shared && (g.tour != null || g.locked); // 대회 관리자는 지울 수 있음

  /// 휴지통으로: 내 기보는 지움 표시만(되살릴 수 있음), 받은 기보는 내 목록에서 빼기
  Future<void> _toTrash() async {
    final pick = _games.where((g) => _picked.contains(g.id)).toList();
    final kept = pick.where(_keep).length;
    final go = pick.where((g) => !_keep(g)).map((g) => g.id).toList();
    if (go.isEmpty) {
      await showNotice(context, title: '지울 수 없어요', message: '대회 기록은 대회 결과로 남아야 해서 지울 수 없어요.');
      return;
    }
    final ok = await showConfirm(context,
        title: '${go.length}개를 휴지통으로 옮길까요?',
        message: '휴지통에서 되살릴 수 있어요.${kept > 0 ? '\n대회 기록 $kept개는 지울 수 없어서 빼고 옮겨요.' : ''}',
        okText: '휴지통으로',
        danger: true);
    if (!ok) return;
    try {
      final r = await RecorderApi.instance.trash(go);
      if (!mounted) return;
      setState(() => _picked.clear());
      _snack('${r['moved']}개를 휴지통으로 옮겼습니다');
      _reload();
    } catch (_) {
      if (mounted) _snack('옮기지 못했습니다');
    }
  }

  Future<void> _restore() async {
    try {
      final r = await RecorderApi.instance.restore(_picked.toList());
      if (!mounted) return;
      setState(() => _picked.clear());
      _snack('${r['restored']}개를 되살렸습니다');
      _reload();
    } catch (_) {
      if (mounted) _snack('되살리지 못했습니다');
    }
  }

  /// 기보 정보: 흑·백 이름(매번 직접 입력), 결과(선택), 메모. 날짜는 자동이라 안 받는다
  Future<void> _editInfo(RecorderGame g) async {
    final b = TextEditingController(text: g.black ?? ''), w = TextEditingController(text: g.white ?? '');
    final m = TextEditingController(text: g.memo ?? '');
    final pts = TextEditingController();
    final r0 = (g.result ?? '').trim();
    String who = r0.startsWith('흑') ? '흑' : (r0.startsWith('백') ? '백' : '');
    final mm = RegExp(r'([0-9.]+)집').firstMatch(r0);
    if (mm != null) pts.text = mm.group(1)!;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding: EdgeInsets.fromLTRB(
              20, 20, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('기보 정보', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text('날짜: ${DateFormat('yyyy.M.d HH:mm').format(g.created)} (자동)', style: const TextStyle(color: Bl.mute)),
            const SizedBox(height: 12),
            TextField(
                controller: b,
                maxLength: 40,
                readOnly: g.shared,
                decoration: const InputDecoration(labelText: '흑', counterText: '', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            TextField(
                controller: w,
                maxLength: 40,
                readOnly: g.shared,
                decoration: const InputDecoration(labelText: '백', counterText: '', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            if (g.shared) const Text('받은 기보는 메모만 내 것으로 고칠 수 있어요.', style: TextStyle(color: Bl.mute, fontSize: 12)),
            if (!g.shared)
              Row(children: [
                for (final x in const ['', '흑', '백'])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                        label: Text(x.isEmpty ? '결과 없음' : '$x승'),
                        selected: who == x,
                        onSelected: (_) => set(() => who = x)),
                  ),
                const SizedBox(width: 4),
                Expanded(
                  child: TextField(
                    controller: pts,
                    enabled: who.isNotEmpty,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration:
                        const InputDecoration(labelText: '집 수(선택)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ]),
            const SizedBox(height: 12),
            TextField(
                controller: m,
                maxLength: 500,
                maxLines: 3,
                decoration: const InputDecoration(labelText: '메모', border: OutlineInputBorder())),
            const SizedBox(height: 8),
            FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('저장', style: TextStyle(fontSize: 16))),
          ]),
        ),
      ),
    );
    if (ok != true || !mounted) return;
    final p = pts.text.trim();
    final result = who.isEmpty ? null : (p.isEmpty ? '$who승' : '$who $p집승');
    try {
      await RecorderApi.instance.updateInfo(
          g.id, g.shared ? {'memo': m.text} : {'black': b.text, 'white': w.text, 'result': result, 'memo': m.text});
      if (!mounted) return;
      setState(() => _picked.clear());
      _reload(keep: true);
    } catch (_) {
      if (mounted) _snack('저장하지 못했습니다');
    }
  }

  // ------------------------------------------------------------ 위쪽: 경로·검색·필터

  Widget _crumbs() {
    final f = _folder(_at.folderId);
    final parent = _folder(f?.parentId);
    final parts = <(String, _Place)>[('전체', const _Place.root())];
    if (_at.unsorted) parts.add(('정리 안 됨', const _Place.unsorted()));
    if (_at.trash) parts.add(('휴지통', const _Place.trash()));
    if (parent != null) parts.add((parent.name, _Place.folder(parent.id)));
    if (f != null) parts.add((f.name, _Place.folder(f.id)));
    final canAdd = !_at.unsorted && !_at.trash && (f == null || f.parentId == null); // 2단계까지만
    return Container(
      height: 44,
      color: Bl.card,
      padding: const EdgeInsets.only(left: 8),
      child: Row(children: [
        Expanded(
          child: ListView(scrollDirection: Axis.horizontal, reverse: true, children: [
            Row(children: [
              for (var i = 0; i < parts.length; i++) ...[
                if (i > 0) const Icon(Icons.chevron_right, size: 18, color: Bl.mute),
                InkWell(
                  onTap: i == parts.length - 1 ? null : () => _go(parts[i].$2),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
                    child: Text(parts[i].$1,
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: i == parts.length - 1 ? FontWeight.w700 : FontWeight.w500,
                            color: i == parts.length - 1 ? Bl.ink : Bl.ours)),
                  ),
                ),
              ],
            ]),
          ]),
        ),
        // 버튼 자리 고정: 못 쓸 때는 흐리게만
        IconButton(
            tooltip: '새 폴더',
            icon: const Icon(Icons.create_new_folder_outlined),
            onPressed: canAdd && !_picking ? _newFolder : null),
        IconButton(
            tooltip: '폴더 고치기',
            icon: const Icon(Icons.more_vert),
            onPressed: f != null && f.system == null && !_picking ? () => _folderMenu(f) : null),
      ]),
    );
  }

  Widget _searchBox() => Container(
        height: 52,
        color: Bl.card,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Row(children: [
          Expanded(child: _searchField()),
        ]),
      );

  /// + 새 대국 기록: 영상으로 기록하기 / 공유받은 기보 넣기
  Future<void> _newRecord() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('새 대국 기록', textAlign: TextAlign.center, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 16),
          FilledButton.icon(
              style: appPrimaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52))),
              onPressed: () => Navigator.pop(ctx, 'video'),
              icon: const Icon(Icons.videocam),
              label: const Text('영상으로 기록하기', style: TextStyle(fontSize: 16))),
          const SizedBox(height: 10),
          FilledButton.icon(
              style: appSecondaryButton().copyWith(minimumSize: const WidgetStatePropertyAll(Size.fromHeight(52))),
              onPressed: () => Navigator.pop(ctx, 'code'),
              icon: const Icon(Icons.pin_outlined),
              label: const Text('공유받은 기보 넣기', style: TextStyle(fontSize: 16))),
        ]),
      ),
    );
    if (!mounted || v == null) return;
    if (v == 'code') return _joinByCode();
    final names = await _askNames(context);
    if (names == null || !mounted) return;
    await context.push('/recorder/capture', extra: names);
    _reload();
  }

  int get _digits => int.tryParse('${RecAppConfig.instance.group('share')['join_digits'] ?? ''}') ?? 6;

  Future<void> _joinByCode() async {
    final n = _digits;
    final ctl = TextEditingController();
    String? err;
    bool busy = false;
    final g = await showModalBottomSheet<RecorderGame>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        Future<void> go() async {
          if (ctl.text.length != n || busy) return;
          set(() {
            busy = true;
            err = null;
          });
          try {
            final g = await RecorderApi.instance.join(ctl.text);
            if (ctx.mounted) Navigator.pop(ctx, g);
          } catch (e) {
            set(() {
              busy = false;
              err = e is JoinError ? e.message : '번호를 찾을 수 없어요';
            });
          }
        }

        return Padding(
          padding: EdgeInsets.fromLTRB(
              20, 20, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('공유받은 기보 넣기', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            const Text('찍는 사람이 \'기보 공유하기\'로 보여 준 번호를 넣으세요.', style: TextStyle(color: Bl.mute)),
            const SizedBox(height: 16),
            // 숫자 n칸(3자리씩 띄움). 투명한 입력칸이 위를 덮어 숫자패드를 받는다
            SizedBox(
              height: 56,
              child: Stack(children: [
                Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  for (var i = 0; i < n; i++) ...[
                    if (i > 0 && i == n - 3) const SizedBox(width: 14),
                    Container(
                      width: 40,
                      height: 52,
                      margin: const EdgeInsets.symmetric(horizontal: 3),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Bl.soft,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: i == ctl.text.length ? Bl.ours : Bl.line, width: i == ctl.text.length ? 2 : 1),
                      ),
                      child: Text(i < ctl.text.length ? ctl.text[i] : '',
                          style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Bl.ink)),
                    ),
                  ],
                ]),
                Positioned.fill(
                  child: Opacity(
                    opacity: 0,
                    child: TextField(
                      controller: ctl,
                      autofocus: true,
                      keyboardType: TextInputType.number,
                      maxLength: n,
                      showCursor: false,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      onChanged: (v) {
                        set(() => err = null);
                        if (v.length == n) go();
                      },
                    ),
                  ),
                ),
              ]),
            ),
            SizedBox(
              height: 28,
              child: Center(child: Text(err ?? '', style: const TextStyle(color: Bl.bad, fontSize: 13))),
            ),
            FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: busy ? null : go,
                child: const Text('들어가기', style: TextStyle(fontSize: 16))),
          ]),
        );
      }),
    );
    if (g == null || !mounted) return;
    _reload(keep: true);
    if (g.status == 'done') {
      _snack('\'받은 기보\' 폴더에 넣었어요');
    } else {
      _watchLive(g);
    }
  }

  /// 진행 중인 판: 기존 웹 실시간 기보 보기를 연다
  void _watchLive(RecorderGame g) {
    final u = g.liveUrl;
    if (u == null) {
      _snack('들어갔어요. 아직 실시간 기보가 없어요 — 잠시 뒤 목록에서 눌러 주세요');
      return;
    }
    launchUrl(Uri.parse(u), mode: LaunchMode.externalApplication);
  }

  // 검색어가 없으면 비활성 모양(회색), 입력 중일 때만 활성(파랑) — 12-13 test32
  bool get _qOn => _q.text.trim().isNotEmpty;
  OutlineInputBorder _qBorder(bool on) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(Bl.rs),
      borderSide: BorderSide(color: on ? Bl.ours : Bl.line, width: on ? 1.5 : 1));

  Widget _searchField() => TextField(
        controller: _q,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: Icon(Icons.search, size: 20, color: _qOn ? Bl.ours : Bl.mute),
          suffixIcon: _q.text.isEmpty
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _q.clear();
                    setState(() {});
                    _reload();
                  }),
          hintText: '대국자·메모·폴더 이름 찾기',
          filled: true,
          fillColor: _qOn ? Bl.card : Bl.soft,
          hintStyle: const TextStyle(color: Bl.mute, fontSize: 14),
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          border: _qBorder(_qOn),
          enabledBorder: _qBorder(_qOn),
          focusedBorder: _qBorder(_qOn),
        ),
        onChanged: (_) {
          setState(() {});
          _qDebounce?.cancel();
          _qDebounce = Timer(const Duration(milliseconds: 350), _reload);
        },
      );

  Future<String?> _pick(String title, List<(String, String)> items, String cur) => showModalBottomSheet<String>(
        context: context,
        builder: (ctx) => SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700))),
            for (final it in items)
              ListTile(
                title: Text(it.$1),
                trailing: it.$2 == cur ? const Icon(Icons.check, color: Bl.ours) : null,
                onTap: () => Navigator.pop(ctx, it.$2),
              ),
          ]),
        ),
      );

  Widget _chip(String label, bool on, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: on ? Bl.oursSoft : Bl.soft,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: on ? Bl.ours : Bl.line),
            ),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(label, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: on ? Bl.ours : Bl.ink)),
              const Icon(Icons.arrow_drop_down, size: 18, color: Bl.mute),
            ]),
          ),
        ),
      );

  static const _periods = [('기간 전체', ''), ('오늘', 'today'), ('이번 주', 'week'), ('이번 달', 'month'), ('직접 고르기', 'custom')];
  static const _statuses = [('상태 전체', ''), ('완료', 'done'), ('만드는 중', 'making'), ('실패', 'failed')];
  static const _analyzeds = [('분석 전체', ''), ('분석함', '1'), ('분석 안 함', '0')];
  static const _sorts = [('최신순', 'new'), ('오래된 순', 'old'), ('수 많은 순', 'moves')];

  String _label(List<(String, String)> items, String v) =>
      items.firstWhere((x) => x.$2 == v, orElse: () => items.first).$1;

  Widget _filters() {
    String period = _label(_periods, _period);
    if (_period == 'custom' && _range != null) {
      period = '${DateFormat('M/d').format(_range!.start)}~${DateFormat('M/d').format(_range!.end)}';
    }
    return Container(
      height: 44,
      color: Bl.card,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
        children: [
          _chip(period, _period.isNotEmpty, () async {
            final v = await _pick('기간', _periods, _period);
            if (v == null || !mounted) return;
            if (v == 'custom') {
              final now = DateTime.now();
              final r = await showDateRangePicker(
                  context: context,
                  firstDate: DateTime(2025),
                  lastDate: now,
                  initialDateRange: _range,
                  locale: const Locale('ko'));
              if (r == null) return;
              _range = r;
            } else {
              _range = null;
            }
            setState(() => _period = v);
            _reload();
          }),
          _chip(_label(_statuses, _status), _status.isNotEmpty, () async {
            final v = await _pick('상태', _statuses, _status);
            if (v == null) return;
            setState(() => _status = v);
            _reload();
          }),
          _chip(_label(_analyzeds, _analyzed), _analyzed.isNotEmpty, () async {
            final v = await _pick('AI 분석', _analyzeds, _analyzed);
            if (v == null) return;
            setState(() => _analyzed = v);
            _reload();
          }),
          _chip(_label(_sorts, _sort), _sort != 'new', () async {
            final v = await _pick('정렬', _sorts, _sort);
            if (v == null) return;
            setState(() => _sort = v);
            _reload();
          }),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 목록 줄

  Widget _folderRow(String name, int? count, IconData icon, VoidCallback onTap, {VoidCallback? onMenu}) => SizedBox(
        height: _folderH,
        child: Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Material(
            color: Bl.card,
            borderRadius: BorderRadius.circular(Bl.rs),
            child: InkWell(
              borderRadius: BorderRadius.circular(Bl.rs),
              onTap: _picking ? null : onTap,
              onLongPress: onMenu,
              child: Row(children: [
                const SizedBox(width: 12),
                Icon(icon, color: Bl.ours),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(name,
                        style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: Bl.ink),
                        overflow: TextOverflow.ellipsis)),
                if (count != null)
                  Text('$count', style: const TextStyle(fontSize: 13, color: Bl.mute, fontFeatures: Bl.tnum)),
                const Icon(Icons.chevron_right, color: Bl.mute),
                const SizedBox(width: 4),
              ]),
            ),
          ),
        ),
      );

  // 상태 배지(바둑랩 .pill 색): 만드는 중=파랑, 올리는 중=노랑, 실패=빨강. 완료는 배지 없이 수·결과
  Widget? _badge(RecorderGame g) {
    final left = RecorderUploader.instance.pendingByGame[g.id];
    if (g.status == 'recording' && left != null) {
      return Bl.pill(left > 0 ? '올리는 중 · $left분' : '올리기 마무리', Bl.warnSoft, Bl.warn);
    }
    return switch (g.status) {
      'done' => null,
      'queued' || 'working' => Bl.pill('기보 만드는 중', Bl.oursSoft, Bl.ours),
      'failed' => Bl.pill('실패', Bl.badSoft, Bl.bad),
      _ => Bl.pill('촬영 중', Bl.hover, const Color(0xFF334155)),
    };
  }

  String _day(DateTime d) {
    final now = DateTime.now();
    final a = DateTime(d.year, d.month, d.day), b = DateTime(now.year, now.month, now.day);
    final diff = b.difference(a).inDays;
    final t = DateFormat('HH:mm').format(d);
    if (diff == 0) return '오늘 $t';
    if (diff == 1) return '어제 $t';
    if (d.year == now.year) return DateFormat('M월 d일 HH:mm', 'ko').format(d);
    return DateFormat('yyyy.M.d', 'ko').format(d);
  }

  void _open(RecorderGame g) {
    if (_picking) {
      setState(() => _picked.contains(g.id) ? _picked.remove(g.id) : _picked.add(g.id));
      return;
    }
    // 완료 전(촬영·올리기·기보 만드는 중)에는 열지 않고 기다리라고만 알린다(12-13 사용자 요청)
    if (g.status != 'done' && g.shared && g.status == 'recording') {
      _watchLive(g);
      return;
    }
    if (g.status != 'done') {
      _snack('기보를 만드는 중이에요. 완료되면 열 수 있어요.');
      return;
    }
    Navigator.of(context, rootNavigator: true)
        .push(MaterialPageRoute(builder: (_) => RecorderGameScreen(game: g)))
        .then((_) => _reload(keep: true));
  }

  Widget _gameRow(RecorderGame g) {
    final b = (g.black ?? '').trim(), w = (g.white ?? '').trim();
    final picked = _picked.contains(g.id);
    const nm = TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Bl.ink);
    final folder = _folder(g.folderId);
    final sub = <String>[
      _day(g.created),
      if (g.status == 'done') '${g.moves ?? 0}수',
      if ((g.result ?? '').isNotEmpty) g.result!,
    ].join(' · ');
    return SizedBox(
      height: _rowH,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: picked ? Bl.oursSoft : Bl.card,
          borderRadius: BorderRadius.circular(Bl.r),
          child: InkWell(
            borderRadius: BorderRadius.circular(Bl.r),
            onTap: () => _open(g),
            onLongPress: () => setState(() => _picked.contains(g.id) ? _picked.remove(g.id) : _picked.add(g.id)),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(Bl.r),
                border: Border.all(color: picked ? Bl.ours : Bl.line, width: picked ? 2 : 1),
              ),
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                // 작은 판(마지막 장면). 고르는 중이면 그 자리에 체크
                SizedBox(
                  width: 68,
                  height: 68,
                  child: picked
                      ? const Center(child: Icon(Icons.check_circle, color: Bl.ours, size: 32))
                      : CustomPaint(painter: _MiniBoard(g.board)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        SizedBox(
                          height: 22,
                          child: Row(children: [
                            Bl.dot(true),
                            const SizedBox(width: 4),
                            Flexible(child: Text(b.isEmpty ? '흑' : b, style: nm, overflow: TextOverflow.ellipsis)),
                            const Text('  vs  ', style: TextStyle(fontSize: 12, color: Bl.mute)),
                            Bl.dot(false),
                            const SizedBox(width: 4),
                            Flexible(child: Text(w.isEmpty ? '백' : w, style: nm, overflow: TextOverflow.ellipsis)),
                          ]),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 18,
                          child: Text(sub,
                              style: const TextStyle(fontSize: 12, color: Bl.mute, fontFeatures: Bl.tnum),
                              overflow: TextOverflow.ellipsis),
                        ),
                        const SizedBox(height: 4),
                        SizedBox(
                          height: 20,
                          child: Row(children: [
                            if (g.shared)
                              Padding(
                                  padding: const EdgeInsets.only(right: 4), child: Bl.pill('받은 기보', Bl.soft, Bl.mute)),
                            AnimatedBuilder(
                                animation: RecorderUploader.instance,
                                builder: (_, __) => _badge(g) ?? const SizedBox()),
                            if (folder != null && (_at.isRoot || _q.text.isNotEmpty))
                              Flexible(
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                                    const Icon(Icons.folder_outlined, size: 13, color: Bl.mute),
                                    const SizedBox(width: 2),
                                    Flexible(
                                        child: Text(folder.name,
                                            style: const TextStyle(fontSize: 11, color: Bl.mute),
                                            overflow: TextOverflow.ellipsis)),
                                  ]),
                                ),
                              ),
                            if ((g.memo ?? '').isNotEmpty)
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: Text(g.memo!.replaceAll('\n', ' '),
                                      style: const TextStyle(fontSize: 11, color: Bl.mute),
                                      overflow: TextOverflow.ellipsis),
                                ),
                              )
                            else
                              const Spacer(),
                          ]),
                        ),
                      ]),
                ),
                // 분석했으면 작은 승률선(흑 승률, 가운데 50%)
                SizedBox(
                  width: 56,
                  height: 40,
                  child: g.analysisWr == null ? null : CustomPaint(painter: _Spark(g.analysisWr!)),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final searching = _q.text.trim().isNotEmpty;
    final kids = searching
        ? const <RecFolder>[]
        : (_at.isRoot
            ? _folders.where((f) => f.parentId == null).toList()
            : (_at.folderId != null
                ? _folders.where((f) => f.parentId == _at.folderId).toList()
                : const <RecFolder>[]));
    // 시스템 뒤로(12-13 test32): 하단 탭 셸(main_screen.dart BackButtonListener)이 먼저 받아 '/home' 으로 보내던 것.
    // 이 화면의 BackButtonListener 가 더 나중에 등록돼 먼저 불린다 → 검색어 지우기 → 고르기 끝 → 상위 폴더 → 맨 위에서만 원래대로.
    return BackButtonListener(
      onBackButtonPressed: () async {
        if (!(ModalRoute.of(context)?.isCurrent ?? true)) return false; // 위에 다른 화면(기보 등)이 떠 있으면 그 화면 몫
        if (_q.text.isNotEmpty) {
          _q.clear();
          setState(() {});
          _reload();
          return true;
        }
        if (_picking) {
          setState(() => _picked.clear());
          return true;
        }
        if (!_at.isRoot) {
          final f = _folder(_at.folderId);
          _go(f?.parentId != null ? _Place.folder(f!.parentId) : const _Place.root());
          return true;
        }
        return false;
      },
      child: PopScope(
        canPop: !_picking && _at.isRoot,
        onPopInvokedWithResult: (did, _) {
          if (did) return;
          if (_picking) {
            setState(() => _picked.clear());
          } else if (!_at.isRoot) {
            final f = _folder(_at.folderId);
            _go(f?.parentId != null ? _Place.folder(f!.parentId) : const _Place.root());
          }
        },
        child: Scaffold(
          backgroundColor: Bl.bg,
          appBar: AppBar(
            backgroundColor: Bl.card,
            foregroundColor: Bl.ink,
            elevation: 0,
            // 뒤로(자리 고정, 12-13 test32): 고르는 중 = 고르기 끝, 폴더 안 = 상위 폴더, 맨 위 = 이전 화면(탭이면 없음)
            automaticallyImplyLeading: false,
            leading: _picking
                ? IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() => _picked.clear()))
                : !_at.isRoot
                    ? IconButton(
                        tooltip: '위로',
                        icon: const BackButtonIcon(),
                        onPressed: () {
                          final f = _folder(_at.folderId);
                          _go(f?.parentId != null ? _Place.folder(f!.parentId) : const _Place.root());
                        })
                    : (!widget.isTab && Navigator.of(context).canPop())
                        ? IconButton(
                            tooltip: '뒤로',
                            icon: const BackButtonIcon(),
                            onPressed: () => Navigator.of(context).maybePop())
                        : null,
            // 고르는 중 오른쪽 자리 고정: 하나만 골랐을 때만 정보 고치기가 눌린다
            actions: _picking
                ? [
                    IconButton(
                        tooltip: '기보 정보 고치기',
                        icon: const Icon(Icons.edit_note),
                        onPressed: _picked.length == 1
                            ? () => _editInfo(_games.firstWhere((g) => g.id == _picked.first))
                            : null),
                    // 휴지통으로(내 기보·받은 기보 모두). 고른 것이 전부 대회 기록이면 비활성(이유는 툴팁)
                    IconButton(
                        tooltip: _games.where((g) => _picked.contains(g.id)).every(_keep)
                            ? '대회 기록은 지울 수 없어요'
                            : '휴지통으로',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: !_at.trash && _games.where((g) => _picked.contains(g.id)).any((g) => !_keep(g))
                            ? _toTrash
                            : null),
                  ]
                : [
                    // 대회 모드 입구(자리 고정)
                    TextButton.icon(
                      onPressed: () => Navigator.of(context, rootNavigator: true)
                          .push(MaterialPageRoute(builder: (_) => const TourHomeScreen()))
                          .then((_) => _reload(keep: true)),
                      icon: const Icon(Icons.emoji_events_outlined, size: 20),
                      label: const Text('대회 모드'),
                    ),
                  ],
            title: Text(_picking ? '${_picked.length}개 선택' : '대국 기록',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          ),
          // 아래 고정 줄: 평소엔 새 대국 기록, 고르는 중엔 폴더로 옮기기(같은 자리·같은 크기)
          bottomNavigationBar: Container(
            color: Bl.card,
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
            child: SizedBox(
              height: 52,
              child: _picking && _at.trash
                  ? FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: Bl.ours,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs))),
                      onPressed: _restore,
                      icon: const Icon(Icons.restore_from_trash_outlined),
                      label: Text('${_picked.length}개 되살리기', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    )
                  : _picking
                  ? FilledButton.icon(
                      style: FilledButton.styleFrom(
                          backgroundColor: Bl.ours,
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs))),
                      onPressed: _moveTo,
                      icon: const Icon(Icons.drive_file_move_outline),
                      label: Text('${_picked.length}개 폴더로 옮기기',
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                    )
                  : Row(children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(52),
                              backgroundColor: Bl.ours,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs))),
                          onPressed: _newRecord,
                          icon: const Icon(Icons.add),
                          label: const Text('새 대국 기록', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                        ),
                      ),
                      // 사진으로 계가(12-14, 무료): 아무 판이나 사진 한 장으로. 서버 score.enabled 로 끈다
                      if (ScoreScreen.enabled) ...[
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                              minimumSize: const Size(0, 52),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(Bl.rs))),
                          onPressed: () => Navigator.of(context, rootNavigator: true)
                              .push(MaterialPageRoute(builder: (_) => const ScoreScreen())),
                          icon: const Icon(Icons.calculate_outlined),
                          label: Text(ScoreScreen.buttonText),
                        ),
                      ],
                    ]),
            ),
          ),
          body: Column(children: [
            _crumbs(),
            _searchBox(),
            _filters(),
            const Divider(height: 1, color: Bl.line),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _reload,
                child: ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  children: [
                    AnimatedBuilder(
                      animation: RecorderUploader.instance,
                      builder: (_, __) {
                        final n = RecorderUploader.instance.pending;
                        if (n == 0) return const SizedBox.shrink();
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Bl.warnSoft,
                            borderRadius: BorderRadius.circular(Bl.r),
                            border: Border.all(color: const Color(0xFFFCD34D)),
                          ),
                          child: Row(children: [
                            const Icon(Icons.cloud_upload_outlined, color: Bl.warn),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                RecorderUploader.instance.lastError == null
                                    ? '영상 $n분을 올리는 중이에요. 앱을 켜 두세요.'
                                    : '인터넷 연결을 기다리는 중이에요 (영상 $n분 남음)',
                                style: const TextStyle(fontSize: 14, color: Bl.ink),
                              ),
                            ),
                          ]),
                        );
                      },
                    ),
                    for (final f in kids)
                      _folderRow(
                          f.name,
                          f.games + _folders.where((x) => x.parentId == f.id).fold(0, (s, x) => s + x.games),
                          Icons.folder_outlined,
                          () => _go(_Place.folder(f.id)),
                          onMenu: f.system != null ? null : () => _folderMenu(f)),
                    if (_at.isRoot && !searching && _folders.isNotEmpty)
                      _folderRow('정리 안 됨', null, Icons.inbox_outlined, () => _go(const _Place.unsorted())),
                    // 휴지통: 시스템 폴더, 폴더 맨 아래 고정
                    if (_at.isRoot && !searching)
                      _folderRow('휴지통', _trashN, Icons.delete_outline, () => _go(const _Place.trash())),
                    if (_at.isRoot && !searching)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(4, 8, 4, 6),
                        child:
                            Text('모든 기보', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.mute)),
                      ),
                    if (_error != null)
                      Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(_error!, style: const TextStyle(color: Bl.mute))),
                    if (!_loaded && _error == null)
                      const Padding(padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator())),
                    if (_loaded && _games.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(48),
                        child: Center(
                          child: Text(
                              searching || _period.isNotEmpty || _status.isNotEmpty || _analyzed.isNotEmpty
                                  ? '찾는 기보가 없어요.'
                                  : _at.trash
                                  ? '휴지통이 비어 있어요.'
                                  : (_at.isRoot
                                      ? '아직 기록한 대국이 없어요.\n아래 버튼으로 시작하세요.'
                                      : '이 폴더에 기보가 없어요.\n목록에서 길게 눌러 옮길 수 있어요.'),
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: Bl.mute)),
                        ),
                      ),
                    for (final g in _games) _gameRow(g),
                    if (_games.length < _total)
                      const SizedBox(height: 48, child: Center(child: CircularProgressIndicator(strokeWidth: 2))),
                  ],
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// 목록의 작은 판(마지막 장면, 361글자)
class _MiniBoard extends CustomPainter {
  _MiniBoard(this.board);
  final String? board;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.shortestSide;
    canvas.drawRRect(
        RRect.fromRectAndRadius(Offset.zero & Size(s, s), const Radius.circular(4)), Paint()..color = Bl.wood);
    final cell = s / 19;
    final ln = Paint()
      ..color = Bl.woodLine.withValues(alpha: 0.5)
      ..strokeWidth = 0.5;
    for (var i = 0; i < 19; i++) {
      final p = cell / 2 + i * cell;
      canvas.drawLine(Offset(cell / 2, p), Offset(s - cell / 2, p), ln);
      canvas.drawLine(Offset(p, cell / 2), Offset(p, s - cell / 2), ln);
    }
    final b = board;
    if (b == null || b.length < 361) return;
    final black = Paint()..color = const Color(0xFF151515), white = Paint()..color = const Color(0xFFFAFAFA);
    for (var i = 0; i < 361; i++) {
      final c = b.codeUnitAt(i);
      if (c == 48) continue; // '0'
      canvas.drawCircle(
          Offset(cell / 2 + (i % 19) * cell, cell / 2 + (i ~/ 19) * cell), cell * 0.47, c == 49 ? black : white);
    }
  }

  @override
  bool shouldRepaint(covariant _MiniBoard o) => o.board != board;
}

/// 작은 승률선(흑 승률 0~100, 가운데 줄 50%)
class _Spark extends CustomPainter {
  _Spark(this.wr);
  final List<int> wr;

  @override
  void paint(Canvas canvas, Size size) {
    if (wr.length < 2) return;
    final mid = size.height / 2;
    canvas.drawLine(Offset(0, mid), Offset(size.width, mid), Paint()..color = Bl.line);
    final path = Path();
    for (var i = 0; i < wr.length; i++) {
      final x = i / (wr.length - 1) * size.width, y = (1 - wr[i] / 100) * size.height;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = const Color(0xFF1F2937)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4);
  }

  @override
  bool shouldRepaint(covariant _Spark o) => o.wr != wr;
}

/// 촬영 전에 흑·백 이름을 받는다(둘 다 선택). 취소하면 null.
Future<Map<String, String?>?> _askNames(BuildContext context) {
  final b = TextEditingController(), w = TextEditingController();
  String? v(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
  return showModalBottomSheet<Map<String, String?>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    // 아래 시스템 버튼 줄(내비게이션 바)에 버튼이 가려지지 않게 그 높이만큼 띄운다
    builder: (ctx) => Padding(
      padding: EdgeInsets.fromLTRB(
          20, 20, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).viewPadding.bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('누구의 대국인가요?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          const Text('비워 두어도 됩니다. 나중에 기보에 이름이 붙습니다.', style: TextStyle(color: Colors.black54)),
          const SizedBox(height: 16),
          TextField(
            controller: b,
            maxLength: 40,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: '흑', counterText: '', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: w,
            maxLength: 40,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(labelText: '백', counterText: '', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: () => Navigator.pop(ctx, {'black': v(b), 'white': v(w)}),
            icon: const Icon(Icons.videocam),
            label: const Text('촬영 화면으로', style: TextStyle(fontSize: 16)),
          ),
        ],
      ),
    ),
  );
}

/// 내 정보 화면에 붙는 메뉴. 기록기 권한이 있는 사람에게만 보인다.
class RecorderMenuEntry extends StatefulWidget {
  const RecorderMenuEntry({super.key});

  @override
  State<RecorderMenuEntry> createState() => _RecorderMenuEntryState();
}

class _RecorderMenuEntryState extends State<RecorderMenuEntry> {
  bool _allowed = false;

  @override
  void initState() {
    super.initState();
    RecorderApi.instance.me().then((m) {
      if (mounted && m.allowed) setState(() => _allowed = true);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const SizedBox.shrink();
    return Card(
      margin: const EdgeInsets.only(bottom: 24),
      child: ListTile(
        leading: const Icon(Icons.videocam_outlined),
        title: const Text('대국 기록'),
        subtitle: const Text('폰으로 대국을 찍으면 기보를 만들어 드립니다'),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => context.push('/recorder'),
      ),
    );
  }
}
