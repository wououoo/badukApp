import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'recorder_api.dart';
import 'recorder_game_screen.dart' show Kifu;
import 'recorder_ui.dart';

/// 대회 모드(관리형 운영 장비, 12-13): 켜지면 앱 전체가 대회 전용 화면(/device)이 된다.
/// 앱을 껐다 켜도 유지. 나가기는 운영자 PIN, 또는 대회 끝·장비 끊김 때 저절로. 로그인 상태는 건드리지 않는다.
class DeviceMode extends ValueNotifier<bool> {
  DeviceMode._() : super(false);
  static final instance = DeviceMode._();
  static const _k = 'device_mode_on';

  bool get on => value;

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    value = p.getBool(_k) ?? false;
  }

  Future<void> enter() async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_k, true);
    value = true;
  }

  Future<void> exit() async {
    final p = await SharedPreferences.getInstance();
    await p.remove(_k);
    await p.remove('dev_done_round');
    await RecorderApi.instance.deviceForget();
    value = false;
  }
}

/// 기보 하나 보기(장비 열쇠로 받음). live 면 10초마다 새로 받고, 끝 수를 보고 있으면 따라간다
class DeviceKifuView extends StatefulWidget {
  const DeviceKifuView({super.key, required this.gameId, this.live = false});
  final String gameId;
  final bool live;

  @override
  State<DeviceKifuView> createState() => _DeviceKifuViewState();
}

class _DeviceKifuViewState extends State<DeviceKifuView> {
  Kifu? _k;
  int _at = 0;
  Timer? _t;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.live) _t = Timer.periodic(const Duration(seconds: 10), (_) => _load());
  }

  @override
  void didUpdateWidget(DeviceKifuView o) {
    super.didUpdateWidget(o);
    if (o.gameId != widget.gameId) {
      _k = null;
      _load();
    }
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final k = Kifu.parse(await RecorderApi.instance.deviceSgf(widget.gameId));
      if (!mounted) return;
      setState(() {
        final atEnd = _k == null || _at >= _k!.moves.length;
        _k = k;
        _at = atEnd ? k.moves.length : _at.clamp(0, k.moves.length);
        _err = null;
      });
    } catch (_) {
      if (mounted && _k == null) setState(() => _err = '기보를 불러오지 못했습니다');
    }
  }

  @override
  Widget build(BuildContext context) {
    final k = _k;
    if (k == null) return Center(child: _err != null ? Text(_err!) : const CircularProgressIndicator());
    final pos = k.position(_at);
    return Column(children: [
      Expanded(
        child: Center(
          child: AspectRatio(
            aspectRatio: 1,
            child: CustomPaint(painter: BlBoardPainter(pos.board, lastAt: pos.lastAt, lastNo: _at)),
          ),
        ),
      ),
      SizedBox(
        height: 56,
        child: Row(children: [
          IconButton(onPressed: _at > 0 ? () => setState(() => _at = 0) : null, icon: const Icon(Icons.skip_previous)),
          IconButton(onPressed: _at > 0 ? () => setState(() => _at--) : null, icon: const Icon(Icons.chevron_left)),
          Expanded(
            child: Text('$_at / ${k.moves.length}',
                textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, fontFeatures: Bl.tnum)),
          ),
          IconButton(onPressed: _at < k.moves.length ? () => setState(() => _at++) : null, icon: const Icon(Icons.chevron_right)),
          IconButton(
              onPressed: _at < k.moves.length ? () => setState(() => _at = k.moves.length) : null, icon: const Icon(Icons.skip_next)),
        ]),
      ),
    ]);
  }
}

/// ① 기보: 이 판의 지금(또는 방금) 기보
class DeviceNowTab extends StatefulWidget {
  const DeviceNowTab({super.key});

  @override
  State<DeviceNowTab> createState() => _DeviceNowTabState();
}

class _DeviceNowTabState extends State<DeviceNowTab> {
  Map<String, dynamic>? _g;
  bool _loaded = false;
  Timer? _t;

  @override
  void initState() {
    super.initState();
    _load();
    _t = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await RecorderApi.instance.deviceGames();
      final mine = [for (final g in d['games'] as List) Map<String, dynamic>.from(g as Map)]
          .where((g) => g['table'] == d['table'])
          .toList()
        ..sort((a, b) => (a['created_at'] as num).compareTo(b['created_at'] as num));
      if (mounted) setState(() {
        _g = mine.isEmpty ? null : mine.last;
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = _g;
    if (!_loaded) return const Center(child: CircularProgressIndicator());
    if (g == null) {
      return const Center(child: Text('아직 이 판에서 찍은 기보가 없어요.\n아래 \'영상 찍기\'에서 시작하세요.', textAlign: TextAlign.center));
    }
    return Column(children: [
      SizedBox(
        height: 44,
        child: Center(
          child: Text('${g['round']}라운드 ${g['table']}번 판 · ${g['black'] ?? '흑'} vs ${g['white'] ?? '백'}'
              '${(g['result'] ?? '').toString().isEmpty ? '' : ' · ${g['result']}'}',
              style: const TextStyle(fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        ),
      ),
      Expanded(child: DeviceKifuView(gameId: g['id'] as String, live: g['status'] == 'recording')),
    ]);
  }
}

/// ② 라운드별 기보 모음(서버 tour.device_view: all = 대회 모든 판, table = 이 판만)
class DeviceRoundsTab extends StatefulWidget {
  const DeviceRoundsTab({super.key});

  @override
  State<DeviceRoundsTab> createState() => _DeviceRoundsTabState();
}

class _DeviceRoundsTabState extends State<DeviceRoundsTab> {
  Map<String, dynamic>? _d;
  int _round = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await RecorderApi.instance.deviceGames();
      if (mounted) setState(() {
        _d = d;
        if (_round == 0) _round = (d['current_round'] as int?) ?? 1;
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    if (d == null) return const Center(child: CircularProgressIndicator());
    final rounds = (d['rounds'] as int?) ?? 1;
    final gs = [for (final g in d['games'] as List) Map<String, dynamic>.from(g as Map)].where((g) => g['round'] == _round).toList();
    return Column(children: [
      SizedBox(
        height: 48,
        child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6), children: [
          for (var r = 1; r <= rounds; r++)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(label: Text('${r}R'), selected: r == _round, onSelected: (_) => setState(() => _round = r)),
            ),
        ]),
      ),
      const Divider(height: 1),
      Expanded(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(children: [
            if (gs.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('이 라운드 기보가 아직 없어요.'))),
            for (final g in gs)
              SizedBox(
                height: 60,
                child: ListTile(
                  leading: CircleAvatar(child: Text('${g['table']}')),
                  title: Text('${g['black'] ?? '흑'} vs ${g['white'] ?? '백'}', overflow: TextOverflow.ellipsis),
                  subtitle: Text([
                    '${g['moves']}수',
                    if (g['status'] == 'recording') '두는 중',
                    if ((g['result'] ?? '').toString().isNotEmpty) '${g['result']}',
                  ].join(' · ')),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => Scaffold(
                            appBar: AppBar(title: Text('${g['round']}R ${g['table']}번 판')),
                            body: DeviceKifuView(gameId: g['id'] as String, live: g['status'] == 'recording'),
                          ))),
                ),
              ),
          ]),
        ),
      ),
    ]);
  }
}
