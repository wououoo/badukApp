import 'dart:async';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/widgets/confirm_sheet.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'device_mode.dart';
import 'rec_app_config.dart';
import 'recorder_api.dart';
import 'recorder_game_screen.dart';
import 'recorder_ui.dart';
import 'recorder_uploader.dart';

/// 대회 모드(12-13).
/// - 동호인(club, 콩그레스): 선수가 자기 폰으로 찍는다. 대회 번호 → 판 번호 → 내 이름·상대 이름·내 색 → 촬영 → 결과.
/// - 관리형(managed): 운영 요원이 폰을 판에 고정해 둔다(운영 장비 모드, TourDeviceScreen).
/// 대회 번호는 기보 공유 번호와 따로(서버 tour.code_digits, 화면엔 3자리씩).
class TourHomeScreen extends StatefulWidget {
  const TourHomeScreen({super.key});

  @override
  State<TourHomeScreen> createState() => _TourHomeScreenState();
}

class _TourHomeScreenState extends State<TourHomeScreen> {
  List<Map<String, dynamic>>? _mine;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final t = await RecorderApi.instance.toursMine();
      if (mounted) setState(() => _mine = t);
    } catch (_) {
      if (mounted) setState(() => _mine = const []);
    }
  }

  Future<void> _make() async {
    final name = TextEditingController();
    final pin = TextEditingController();
    var rounds = 5;
    var kind = 'club';
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => Padding(
          padding:
              EdgeInsets.fromLTRB(20, 20, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).viewPadding.bottom),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('대회 만들기', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
            const SizedBox(height: 16),
            TextField(
                controller: name,
                maxLength: 40,
                decoration: const InputDecoration(labelText: '대회 이름', counterText: '', border: OutlineInputBorder())),
            const SizedBox(height: 12),
            const Text('대회 종류', style: TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'club', label: Text('동호인'), icon: Icon(Icons.groups_outlined)),
                ButtonSegment(value: 'managed', label: Text('관리형'), icon: Icon(Icons.admin_panel_settings_outlined)),
              ],
              selected: {kind},
              onSelectionChanged: (v) => set(() => kind = v.first),
            ),
            const SizedBox(height: 4),
            Text(kind == 'club' ? '선수가 자기 폰으로 찍어요.' : '운영 요원이 폰을 판마다 고정해 찍어요. 대진표를 미리 넣을 수 있어요.',
                style: const TextStyle(color: Bl.mute, fontSize: 12)),
            if (kind == 'managed') ...[
              const SizedBox(height: 10),
              TextField(
                controller: pin,
                maxLength: 4,
                obscureText: false,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                    labelText: '운영자 PIN 4자리(장비의 대회 모드 끝내기용)', counterText: '', border: OutlineInputBorder()),
              ),
            ],
            const SizedBox(height: 12),
            Row(children: [
              const Text('전체 라운드', style: TextStyle(fontWeight: FontWeight.w600)),
              const Spacer(),
              IconButton(onPressed: rounds > 1 ? () => set(() => rounds--) : null, icon: const Icon(Icons.remove_circle_outline)),
              SizedBox(width: 36, child: Text('$rounds', textAlign: TextAlign.center, style: const TextStyle(fontSize: 18))),
              IconButton(onPressed: rounds < 20 ? () => set(() => rounds++) : null, icon: const Icon(Icons.add_circle_outline)),
            ]),
            const SizedBox(height: 12),
            FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => Navigator.pop(ctx, name.text.trim().isNotEmpty && (kind != 'managed' || pin.text.length == 4)),
                child: const Text('만들기', style: TextStyle(fontSize: 16))),
          ]),
        ),
      ),
    );
    if (ok != true || !mounted) return;
    try {
      final t = await RecorderApi.instance.tourNew(name.text.trim(), rounds, kind, pin: kind == 'managed' ? pin.text : null);
      // PIN 은 서버엔 해시만: 운영자 폰에만 보이게 둔다
      if (kind == 'managed') (await SharedPreferences.getInstance()).setString('tour_pin_${t['id']}', pin.text);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TourAdminScreen(tourId: t['id'] as int)));
      _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('대회를 만들지 못했습니다')));
    }
  }

  Widget _big(IconData icon, String title, String sub, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: Bl.card,
          borderRadius: BorderRadius.circular(Bl.r),
          child: InkWell(
            borderRadius: BorderRadius.circular(Bl.r),
            onTap: onTap,
            child: Container(
              height: 76,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(borderRadius: BorderRadius.circular(Bl.r), border: Border.all(color: Bl.line)),
              child: Row(children: [
                Icon(icon, color: Bl.ours, size: 30),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: Bl.ink)),
                        const SizedBox(height: 2),
                        Text(sub, style: const TextStyle(fontSize: 12, color: Bl.mute), overflow: TextOverflow.ellipsis),
                      ]),
                ),
                const Icon(Icons.chevron_right, color: Bl.mute),
              ]),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
          backgroundColor: Bl.card,
          foregroundColor: Bl.ink,
          elevation: 0,
          title: const Text('대회 모드', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          _big(Icons.videocam_outlined, '대회 번호로 들어가 찍기', '선수(동호인 대회): 내 대국을 내 폰으로',
              () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TourFilmScreen()))),
          _big(Icons.phone_android, '운영 장비 모드', '관리형 대회: 이 폰을 판 하나에 고정', () => context.go('/device')),
          _big(Icons.view_list_outlined, '라운드별 기보', '들어간 대회·공개 대회의 끝난 판 보기',
              () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const TourKifuScreen()))),
          _big(Icons.add_box_outlined, '대회 만들기', '운영자: 대회 번호를 받아 선수·요원에게 알려 주세요', _make),
          const Padding(
            padding: EdgeInsets.fromLTRB(4, 12, 4, 8),
            child: Text('내가 만든 대회', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.mute)),
          ),
          if (_mine == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (_mine != null && _mine!.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('아직 만든 대회가 없어요.', style: TextStyle(color: Bl.mute))),
          for (final t in _mine ?? const <Map<String, dynamic>>[])
            SizedBox(
              height: 64,
              child: Card(
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  title: Text('${t['name']}', overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                      '${t['kind'] == 'managed' ? '관리형' : '동호인'} · ${t['current_round']}/${t['rounds']}라운드'
                      '${t['code_live'] == true ? ' · 번호 ${spacedCode('${t['code']}')}' : ' · 번호 꺼짐'}',
                      overflow: TextOverflow.ellipsis),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => TourAdminScreen(tourId: t['id'] as int)));
                    _load();
                  },
                ),
              ),
            ),
        ]),
      ),
    );
  }
}

// ------------------------------------------------------------------ 결과 입력(공용)

/// 결과 고르기: 흑승/백승(집 수 선택)/불계/미확정. 미확정이면 '미확정' 글자를 돌려준다. 취소면 null
Future<String?> askResult(BuildContext context, {String? current, String title = '대국 결과'}) {
  final cur = (current ?? '').replaceAll(' ', '');
  var who = cur.startsWith('흑') ? '흑' : (cur.startsWith('백') ? '백' : '');
  var how = cur.contains('불계') ? '불계' : '집';
  final m = RegExp(r'([0-9.]+)집').firstMatch(cur);
  final pts = TextEditingController(text: m?.group(1) ?? '');
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => Padding(
        padding:
            EdgeInsets.fromLTRB(20, 20, 20, 24 + MediaQuery.of(ctx).viewInsets.bottom + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 12),
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: '흑', label: Text('흑승')),
              ButtonSegment(value: '백', label: Text('백승')),
              ButtonSegment(value: '', label: Text('미확정')),
            ],
            selected: {who},
            onSelectionChanged: (v) => set(() => who = v.first),
          ),
          const SizedBox(height: 10),
          // 자리 고정: 미확정이면 흐리게만
          Opacity(
            opacity: who.isEmpty ? 0.35 : 1,
            child: IgnorePointer(
              ignoring: who.isEmpty,
              child: Row(children: [
                ChoiceChip(label: const Text('집'), selected: how == '집', onSelected: (_) => set(() => how = '집')),
                const SizedBox(width: 6),
                ChoiceChip(label: const Text('불계'), selected: how == '불계', onSelected: (_) => set(() => how = '불계')),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: pts,
                    enabled: how == '집',
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: '집 수(선택)', isDense: true, border: OutlineInputBorder()),
                  ),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 16),
          AppDialogButtons(
            cancelText: '나중에',
            okText: '저장',
            onCancel: () => Navigator.pop(ctx),
            onOk: () {
              if (who.isEmpty) return Navigator.pop(ctx, '미확정');
              if (how == '불계') return Navigator.pop(ctx, '$who 불계승');
              // 집 수는 0.5 단위로 맞춘다(덤 6.5)
              final v = double.tryParse(pts.text.trim());
              if (v == null || v <= 0) return Navigator.pop(ctx, '$who승');
              final h = ((v * 2).round() / 2).toStringAsFixed(1);
              Navigator.pop(ctx, '$who ${h.endsWith('.0') ? h.substring(0, h.length - 2) : h}집 승');
            },
          ),
        ]),
      ),
    ),
  );
}

// ------------------------------------------------------------------ 기보 공유하기(공용)

/// 기보 공유하기 창: 6자리 공유 번호를 크게(3자리씩) + 링크 보내기(서버 share_link 스위치).
/// code 가 없으면(번호 시간이 지남) 링크만. 촬영 화면·기보 화면이 같이 쓴다
Future<void> showShareGame(BuildContext context, {required String gameId, String? code, String? liveUrl}) async {
  var url = liveUrl;
  final linkOn = RecAppConfig.instance.feature('share_link');
  if (linkOn && url == null) {
    try {
      url = (await RecorderApi.instance.game(gameId)).liveUrl;
    } catch (_) {}
  }
  if (!context.mounted) return;
  final canLink = linkOn && url != null;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AppDialog(
      title: '기보 공유하기',
      message: code != null ? '받는 사람이 대국 기록의 \'+ 새 대국 기록 → 공유받은 기보 넣기\'에 이 번호를 넣어요.' : '공유 번호 시간이 지났어요.',
      content: code == null
          ? null
          : Text(spacedCode(code),
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 40, fontWeight: FontWeight.w800, letterSpacing: 4, fontFeatures: [FontFeature.tabularFigures()])),
      single: !canLink,
      cancelText: '닫기',
      okText: canLink ? '카톡 등으로 링크 보내기' : '닫기',
      onCancel: () => Navigator.pop(ctx),
      onOk: () {
        Navigator.pop(ctx);
        if (canLink) Share.share(url!, subject: '대국 기록 보기');
      },
    ),
  );
}

// ------------------------------------------------------------------ 번호 칸(공용)

/// 숫자 n칸(3자리씩 띄움). 다 넣으면 onDone
class CodeBoxes extends StatefulWidget {
  const CodeBoxes({super.key, required this.digits, required this.onDone, this.error});
  final int digits;
  final void Function(String code) onDone;
  final String? error;

  @override
  State<CodeBoxes> createState() => _CodeBoxesState();
}

class _CodeBoxesState extends State<CodeBoxes> {
  final _c = TextEditingController();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.digits;
    return Column(mainAxisSize: MainAxisSize.min, children: [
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
                  border: Border.all(color: i == _c.text.length ? Bl.ours : Bl.line, width: i == _c.text.length ? 2 : 1),
                ),
                child: Text(i < _c.text.length ? _c.text[i] : '',
                    style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Bl.ink)),
              ),
            ],
          ]),
          Positioned.fill(
            child: Opacity(
              opacity: 0,
              child: TextField(
                controller: _c,
                autofocus: true,
                keyboardType: TextInputType.number,
                maxLength: n,
                showCursor: false,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                onChanged: (v) {
                  setState(() {});
                  if (v.length == n) widget.onDone(v);
                },
              ),
            ),
          ),
        ]),
      ),
      SizedBox(height: 28, child: Center(child: Text(widget.error ?? '', style: const TextStyle(color: Bl.bad, fontSize: 13)))),
    ]);
  }
}

int tourDigits() => int.tryParse('${RecAppConfig.instance.group('tour')['code_digits'] ?? ''}') ?? 6;

// ------------------------------------------------------------------ 운영자 화면

class TourAdminScreen extends StatefulWidget {
  const TourAdminScreen({super.key, required this.tourId});
  final int tourId;

  @override
  State<TourAdminScreen> createState() => _TourAdminScreenState();
}

class _TourAdminScreenState extends State<TourAdminScreen> {
  Map<String, dynamic>? _d;
  Timer? _poll;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await RecorderApi.instance.tourBoard(widget.tourId);
      if (mounted)
        setState(() {
          _d = d;
          _error = null;
        });
    } catch (_) {
      if (mounted) setState(() => _error = '불러오지 못했습니다');
    }
  }

  Map<String, dynamic> get _t => Map<String, dynamic>.from(_d!['tour'] as Map);

  /// 운영자 PIN 보기(이 폰에 둔 것)·바꾸기(서버엔 해시만)
  /// 참가자 안내 문구. 동호인=선수 자기 폰, 관리형=요원 폰(로그인 없이 대회모드)
  void _sendCode() {
    final code = spacedCode('${_t['code']}');
    final name = '${_t['name']}';
    final how = _t['kind'] == 'managed'
        ? '바둑패스 앱 로그인 화면 아래(또는 설정)의 \'대회모드\' → 대회 번호 $code 입력 → 맡은 판 번호 입력. 운영자가 승인하면 시작돼요.'
        : '바둑패스 앱 → 대국 기록 → 오른쪽 위 \'대회 모드\' → \'대회 번호로 들어가 찍기\' → $code 입력 → 판 번호·이름 입력 후 촬영.';
    Share.share('[$name] 대회 번호 $code\n$how', subject: '$name 대회 번호');
  }

  Future<void> _pinSheet() async {
    final p = await SharedPreferences.getInstance();
    final cur = p.getString('tour_pin_${widget.tourId}');
    final c = TextEditingController();
    if (!mounted) return;
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AppDialog(
        title: '운영자 PIN',
        cancelText: '닫기',
        okText: '바꾸기',
        onCancel: () => Navigator.pop(ctx),
        onOk: () => Navigator.pop(ctx, c.text),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(cur == null ? '이 폰엔 PIN 이 저장돼 있지 않아요(다른 폰에서 만든 대회).' : '지금 PIN: $cur',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            maxLength: 4,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: '새 PIN 4자리', counterText: '', border: OutlineInputBorder()),
          ),
        ]),
      ),
    );
    if (v == null || v.length != 4) return;
    await _edit({'pin': v});
    await p.setString('tour_pin_${widget.tourId}', v);
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('PIN 을 바꿨어요')));
  }

  Future<void> _edit(Map<String, dynamic> body) async {
    try {
      await RecorderApi.instance.tourEdit(widget.tourId, body);
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('바꾸지 못했습니다')));
    }
  }

  Future<void> _nextRound(int to) async {
    final ok =
        await showConfirm(context, title: '$to라운드로 바꿀까요?', message: '촬영 폰들이 이 라운드를 따라갑니다.', cancelText: '취소', okText: '바꾸기');
    if (ok == true) await _edit({'current_round': to});
  }

  /// 판 줄 누름: 그 판 기보 열기(촬영 중이면 10초마다 따라가는 실시간 보기)
  Future<void> _openGame(Map<String, dynamic> x) async {
    final gid = x['game_id'] as String?;
    if (gid == null) return;
    try {
      final g = await RecorderApi.instance.game(gid);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecorderGameScreen(game: g)));
      if (mounted) await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('기보를 열지 못했습니다')));
    }
  }

  /// 결과 확정(관리자만). 확정하면 선수·장비는 더 못 고친다
  Future<void> _confirm(Map<String, dynamic> x) async {
    final gid = x['game_id'] as String?;
    if (gid == null) return;
    final ok = await showConfirm(context,
        title: '${x['table']}번 판 결과를 확정할까요?', message: '${x['result']}\n확정하면 선수는 더 고칠 수 없어요.', okText: '확정');
    if (!ok) return;
    try {
      await RecorderApi.instance.tourResult(widget.tourId, gid, confirm: true);
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('확정하지 못했습니다')));
    }
  }

  /// 판 줄 길게 누름: 결과 넣기·고치기 / 확정 풀기
  Future<void> _tableTap(Map<String, dynamic> x) async {
    final gid = x['game_id'] as String?;
    if (gid == null) return;
    final v = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('결과 넣기·고치기'),
              onTap: () => Navigator.pop(ctx, 'result')),
          ListTile(
              leading: Icon(x['confirmed'] == true ? Icons.lock_open : Icons.lock_outline),
              title: Text(x['confirmed'] == true ? '확정 풀기' : '결과 확정(선수·요원은 더 못 고침)'),
              onTap: () => Navigator.pop(ctx, 'confirm')),
          ListTile(
              leading: const Icon(Icons.delete_outline, color: Bl.bad),
              title: const Text('휴지통으로'),
              onTap: () => Navigator.pop(ctx, 'trash')),
        ]),
      ),
    );
    if (!mounted || v == null) return;
    if (v == 'trash') {
      final ok = await showConfirm(context,
          title: '${x['table']}번 판을 휴지통으로 옮길까요?',
          message: '대회 판 목록·라운드별 기보·공개 웹에서 빠져요. 대국 기록의 휴지통에서 되살릴 수 있어요.',
          okText: '휴지통으로',
          danger: true);
      if (!ok || !mounted) return;
      try {
        await RecorderApi.instance.trash([gid]);
        await _load();
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('옮기지 못했습니다')));
      }
      return;
    }
    try {
      if (v == 'result') {
        final r = await askResult(context, current: x['result'] as String?, title: '${x['table']}번 판 결과');
        if (r == null) return;
        await RecorderApi.instance.tourResult(widget.tourId, gid, result: r == '미확정' ? '' : r);
      } else {
        await RecorderApi.instance
            .tourResult(widget.tourId, gid, result: x['result'] as String?, confirm: x['confirmed'] != true);
      }
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('저장하지 못했습니다')));
    }
  }

  Future<void> _device(Map<String, dynamic> d, String action) async {
    if (action == 'cut') {
      final ok = await showConfirm(context,
          title: '${d['table_no']}번 판 장비를 끊을까요?',
          message: '그 폰의 장비 열쇠는 바로 무효가 돼요. 다시 쓰려면 새로 등록해야 해요.',
          cancelText: '취소',
          okText: '끊기',
          danger: true);
      if (ok != true) return;
    }
    try {
      await RecorderApi.instance.deviceAct(widget.tourId, d['id'] as int, action);
      await _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('처리하지 못했습니다')));
    }
  }

  Widget _row(Map<String, dynamic> x) {
    final st = '${x['state']}';
    final pill = switch (st) {
      'recording' => Bl.pill('촬영 중', Bl.oursSoft, Bl.ours),
      'paused' => Bl.pill('멈춤', Bl.badSoft, Bl.bad),
      'done' => Bl.pill('끝', Bl.goodSoft, Bl.good),
      'failed' => Bl.pill('실패', Bl.badSoft, Bl.bad),
      _ => Bl.pill('대기', Bl.soft, Bl.mute),
    };
    final devs = [for (final d in (x['devices'] as List? ?? const [])) Map<String, dynamic>.from(d as Map)];
    final waitDev = devs.where((d) => d['status'] == 'pending').toList();
    final bat = x['battery'];
    final res = (x['result'] ?? '').toString();
    final warn = x['warn'] != null || st == 'paused';
    return SizedBox(
      height: 66,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Material(
          color: warn ? Bl.badSoft : Bl.card,
          borderRadius: BorderRadius.circular(Bl.rs),
          child: InkWell(
            borderRadius: BorderRadius.circular(Bl.rs),
            onTap: () => _openGame(x),
            onLongPress: () => _tableTap(x),
            child: Row(children: [
              SizedBox(
                  width: 52,
                  child: Text('${x['table']}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, fontFeatures: Bl.tnum))),
              Expanded(
                child:
                    Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${x['black'] ?? '흑'} vs ${x['white'] ?? '백'}',
                      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
                  const SizedBox(height: 2),
                  Text(
                      [
                        if (x['moves'] != null) '${x['moves']}수',
                        if (bat != null) '배터리 $bat%${x['charging'] == true ? '(충전 중)' : ''}',
                        if (x['temp'] != null) '${x['temp']}℃',
                        res.isEmpty
                            ? (st == 'done' ? '결과 미입력' : '')
                            : x['confirmed'] == true
                                ? '$res · 확정'
                                : [
                                    res,
                                    if (x['result_src'] == 'ai') 'AI 계산',
                                    if (x['player_edited'] == true) '선수가 고침',
                                    if (x['result_state'] == 'need_check') '확인 필요',
                                  ].join(' · '),
                      ].where((e) => e.isNotEmpty).join(' · '),
                      style: const TextStyle(fontSize: 12, color: Bl.mute, fontFeatures: Bl.tnum),
                      overflow: TextOverflow.ellipsis),
                ]),
              ),
              // 장비: 승인 대기면 '승인' 버튼, 등록돼 있으면 휴대폰 표시(눌러 끊기). 자리 고정 폭
              SizedBox(
                width: 64,
                child: waitDev.isNotEmpty
                    ? FilledButton(
                        style: FilledButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(60, 34)),
                        onPressed: () => _device(waitDev.first, 'approve'),
                        child: const Text('승인', style: TextStyle(fontSize: 13)))
                    : devs.isNotEmpty
                        ? IconButton(
                            tooltip: '장비 끊기',
                            onPressed: () => _device(devs.first, 'cut'),
                            icon: Badge(
                                isLabelVisible: devs.length > 1,
                                label: Text('${devs.length}'),
                                child: const Icon(Icons.phone_android, color: Bl.good)))
                        : null,
              ),
              // 끝난 판에 결과가 있고 아직 확정 전이면 '확정' 버튼, 아니면 상태 표시(같은 자리·같은 폭)
              SizedBox(
                width: 64,
                child: st == 'done' && res.isNotEmpty && x['confirmed'] != true
                    ? FilledButton(
                        style: appPrimaryButton().copyWith(
                            minimumSize: const WidgetStatePropertyAll(Size(60, 34)),
                            padding: const WidgetStatePropertyAll(EdgeInsets.zero)),
                        onPressed: () => _confirm(x),
                        child: const Text('확정', style: TextStyle(fontSize: 13)))
                    : Center(child: pill),
              ),
              const SizedBox(width: 10),
            ]),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
        backgroundColor: Bl.card,
        foregroundColor: Bl.ink,
        elevation: 0,
        title: Text(d == null ? '대회' : '${_t['name']}',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        actions: [
          if (d != null && _t['kind'] == 'managed')
            IconButton(tooltip: '운영자 PIN', icon: const Icon(Icons.pin_outlined), onPressed: _pinSheet),
          if (d != null && _t['kind'] == 'managed')
            IconButton(
                tooltip: '대진표 넣기',
                icon: const Icon(Icons.table_rows_outlined),
                onPressed: () => Navigator.of(context)
                    .push(MaterialPageRoute(builder: (_) => TourPairsScreen(tourId: widget.tourId, round: d['round'] as int)))
                    .then((_) => _load())),
        ],
      ),
      body: d == null
          ? Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator())
          : Column(children: [
              Container(
                color: Bl.card,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Column(children: [
                  // 좁은 폰에서 잘리지 않게: 번호는 남는 폭에 맞춰 줄이고, 스위치는 오른쪽 고정
                  Row(children: [
                    const Text('대회 번호', style: TextStyle(color: Bl.mute, fontSize: 13)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(_t['code'] == null ? '------' : spacedCode('${_t['code']}'),
                            maxLines: 1,
                            style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w800,
                                fontFeatures: Bl.tnum,
                                color: _t['code_live'] == true ? Bl.ink : Bl.line)),
                      ),
                    ),
                    Switch(value: _t['code_on'] == 1, onChanged: (v) => _edit({'code_on': v})),
                  ]),
                  // 기보 공개(12-13): 켜면 바둑패스 누구나(대회 찾기)·링크 있는 누구나 끝난 판을 본다. 진행 중인 판은 늘 관리자만
                  SizedBox(
                    height: 56,
                    child: Row(children: [
                      const Expanded(
                        child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('기보 공개', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: Bl.ink)),
                              Text('끄면 참가자만 · 켜면 누구나 끝난 판을 봐요',
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Bl.mute)),
                            ]),
                      ),
                      Switch(value: _t['public'] == true, onChanged: (v) => _edit({'public': v})),
                    ]),
                  ),
                  // 다른 사람이 들어오는 길: 번호 + 들어오는 방법을 카톡 등으로 보낸다
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      icon: const Icon(Icons.share_outlined, size: 18),
                      label: const Text('참가자에게 번호 보내기'),
                      onPressed: _t['code'] == null || _t['code_live'] != true ? null : _sendCode,
                    ),
                  ),
                  Row(children: [
                    Text(_t['kind'] == 'managed' ? '관리형' : '동호인', style: const TextStyle(color: Bl.mute)),
                    const Spacer(),
                    IconButton(
                        onPressed: (_t['current_round'] as int) > 1 ? () => _nextRound((_t['current_round'] as int) - 1) : null,
                        icon: const Icon(Icons.chevron_left)),
                    Text('${_t['current_round']} / ${_t['rounds']}라운드',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700, fontFeatures: Bl.tnum)),
                    IconButton(
                        onPressed: (_t['current_round'] as int) < (_t['rounds'] as int)
                            ? () => _nextRound((_t['current_round'] as int) + 1)
                            : null,
                        icon: const Icon(Icons.chevron_right)),
                  ]),
                ]),
              ),
              // 장비 등록 요청(자리 고정: 없으면 빈 줄)
              Container(
                height: 32,
                color: (d['pending'] ?? 0) > 0 ? Bl.warnSoft : Bl.card,
                alignment: Alignment.center,
                child: Text((d['pending'] ?? 0) > 0 ? '장비 등록 요청 ${d['pending']}건 — 판 줄의 \'승인\'을 눌러 주세요' : '',
                    style: const TextStyle(fontSize: 13, color: Bl.warn, fontWeight: FontWeight.w600)),
              ),
              const Divider(height: 1, color: Bl.line),
              Expanded(
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  if ((d['tables'] as List).isEmpty)
                    const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('이 라운드에 아직 찍는 판이 없어요.', textAlign: TextAlign.center, style: TextStyle(color: Bl.mute))),
                  for (final x in d['tables'] as List) _row(Map<String, dynamic>.from(x as Map)),
                ]),
              ),
            ]),
    );
  }
}

// ------------------------------------------------------------------ 촬영자(동호인 선수)

class TourFilmScreen extends StatefulWidget {
  const TourFilmScreen({super.key});

  @override
  State<TourFilmScreen> createState() => _TourFilmScreenState();
}

class _TourFilmScreenState extends State<TourFilmScreen> {
  Map<String, dynamic>? _tour;
  String? _err;
  bool _busy = false;
  final _table = TextEditingController();
  final _me = TextEditingController();
  final _opp = TextEditingController();
  String _color = '흑';
  int? _round; // null = 운영자가 정한 지금 라운드를 따라간다
  Timer? _follow;

  static String _today() => DateTime.now().toIso8601String().substring(0, 10);

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _follow?.cancel();
    super.dispose();
  }

  /// 그날 넣은 대회 번호·판 번호·내 이름은 기억한다
  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    _me.text = p.getString('tour_my_name') ?? '';
    if (p.getString('tour_day') == _today() && p.getInt('tour_id') != null) {
      try {
        final t = await RecorderApi.instance.tourNow(p.getInt('tour_id')!);
        _table.text = p.getString('tour_table_${t['id']}') ?? '';
        _set(t);
      } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  void _set(Map<String, dynamic> t) {
    setState(() => _tour = t);
    _follow?.cancel();
    _follow = Timer.periodic(const Duration(seconds: 20), (_) async {
      try {
        final n = await RecorderApi.instance.tourNow(t['id'] as int);
        if (mounted) setState(() => _tour = n);
      } catch (_) {}
    });
  }

  Future<void> _join(String code) async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      final t = await RecorderApi.instance.tourJoin(code);
      final p = await SharedPreferences.getInstance();
      await p.setString('tour_day', _today());
      await p.setInt('tour_id', t['id'] as int);
      _table.text = p.getString('tour_table_${t['id']}') ?? '';
      _set(t);
    } catch (e) {
      setState(() => _err = e is JoinError ? e.message : '대회 번호를 찾을 수 없어요');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _go() async {
    final t = _tour!;
    final table = int.tryParse(_table.text.trim());
    if (table == null || table < 1) {
      setState(() => _err = '판 번호를 넣어 주세요');
      return;
    }
    final p = await SharedPreferences.getInstance();
    await p.setString('tour_table_${t['id']}', '$table');
    await p.setString('tour_my_name', _me.text.trim());
    final me = _me.text.trim(), opp = _opp.text.trim();
    final black = _color == '흑' ? me : opp, white = _color == '흑' ? opp : me;
    if (!mounted) return;
    await context.push('/recorder/capture', extra: {
      'black': black.isEmpty ? null : black,
      'white': white.isEmpty ? null : white,
      'tour_id': t['id'],
      'tour_name': t['name'],
      'kind': t['kind'],
      'round': _round ?? t['current_round'],
      'table': table,
    });
    _opp.clear();
    if (mounted) setState(() => _round = null);
  }

  @override
  Widget build(BuildContext context) {
    final t = _tour;
    final rounds = (t?['rounds'] as int?) ?? 1;
    final round = _round ?? (t?['current_round'] as int?) ?? 1;
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
        backgroundColor: Bl.card,
        foregroundColor: Bl.ink,
        elevation: 0,
        title: Text(t == null ? '대회 번호 넣기' : '${t['name']}',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
        actions: [
          if (t != null)
            TextButton(
              onPressed: () async {
                final p = await SharedPreferences.getInstance();
                await p.remove('tour_id');
                _follow?.cancel();
                setState(() => _tour = null);
              },
              child: const Text('다른 대회'),
            ),
        ],
      ),
      bottomNavigationBar: t == null
          ? null
          : Container(
              color: Bl.card,
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
              child: SafeArea(
                top: false,
                child: SizedBox(
                  height: 52,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Bl.ours),
                    onPressed: _go,
                    icon: const Icon(Icons.videocam),
                    label: const Text('촬영 화면으로', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                ),
              ),
            ),
      body: t == null
          ? Padding(
              padding: const EdgeInsets.all(24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                const Text('운영자에게 받은 대회 번호를 넣으세요.', style: TextStyle(color: Bl.mute)),
                const SizedBox(height: 16),
                AbsorbPointer(absorbing: _busy, child: CodeBoxes(digits: tourDigits(), onDone: _join, error: _err)),
              ]),
            )
          : ListView(padding: const EdgeInsets.all(16), children: [
              // 라운드: 운영자가 정한 지금 라운드를 따라가고, 직접 바꿀 수도 있다
              Row(children: [
                const Text('라운드', style: TextStyle(fontWeight: FontWeight.w700)),
                const Spacer(),
                IconButton(
                    onPressed: round > 1 ? () => setState(() => _round = round - 1) : null, icon: const Icon(Icons.chevron_left)),
                Text('$round / $rounds',
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700, fontFeatures: Bl.tnum)),
                IconButton(
                    onPressed: round < rounds ? () => setState(() => _round = round + 1) : null,
                    icon: const Icon(Icons.chevron_right)),
              ]),
              SizedBox(
                height: 18,
                child: Text(_round == null ? '운영자가 정한 라운드를 따라가요' : '직접 바꾼 라운드예요',
                    textAlign: TextAlign.right, style: const TextStyle(fontSize: 12, color: Bl.mute)),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _table,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(labelText: '판 번호(라운드마다 확인해 주세요)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                  controller: _me,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: '내 이름', counterText: '', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              TextField(
                  controller: _opp,
                  maxLength: 40,
                  decoration: const InputDecoration(labelText: '상대 이름', counterText: '', border: OutlineInputBorder())),
              const SizedBox(height: 12),
              Row(children: [
                const Text('나는', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(width: 12),
                SegmentedButton<String>(
                  segments: const [ButtonSegment(value: '흑', label: Text('흑')), ButtonSegment(value: '백', label: Text('백'))],
                  selected: {_color},
                  onSelectionChanged: (v) => setState(() => _color = v.first),
                ),
              ]),
              SizedBox(height: 28, child: Text(_err ?? '', style: const TextStyle(color: Bl.bad))),
            ]),
    );
  }
}

// ------------------------------------------------------------------ 관리형: 대진표 넣기

class TourPairsScreen extends StatefulWidget {
  const TourPairsScreen({super.key, required this.tourId, required this.round});
  final int tourId;
  final int round;

  @override
  State<TourPairsScreen> createState() => _TourPairsScreenState();
}

class _TourPairsScreenState extends State<TourPairsScreen> {
  final _text = TextEditingController();
  late int _round = widget.round;
  String? _msg;

  /// 한 줄에 '판 흑 백'(탭·쉼표·공백 구분). 예: 1 김철수 이영희
  List<Map<String, dynamic>> _parse() {
    final out = <Map<String, dynamic>>[];
    for (final line in _text.text.split('\n')) {
      final p = line.trim().split(RegExp(r'[\t,]+|\s{2,}|\s')).where((e) => e.trim().isNotEmpty).toList();
      if (p.length < 3) continue;
      final t = int.tryParse(p[0].replaceAll(RegExp(r'[^0-9]'), ''));
      if (t == null) continue;
      out.add({'table': t, 'black': p[1].trim(), 'white': p.sublist(2).join(' ').trim()});
    }
    return out;
  }

  Future<void> _save() async {
    final ps = _parse();
    if (ps.isEmpty) {
      setState(() => _msg = '읽을 수 있는 줄이 없어요. 한 줄에 "판 흑 백" 으로 넣어 주세요');
      return;
    }
    try {
      await RecorderApi.instance.tourPairs(widget.tourId, _round, ps);
      if (mounted) setState(() => _msg = '$_round라운드 대진 ${ps.length}판을 넣었어요');
    } catch (_) {
      if (mounted) setState(() => _msg = '저장하지 못했습니다');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(backgroundColor: Bl.card, foregroundColor: Bl.ink, elevation: 0, title: const Text('대진표 넣기')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          const Text('라운드', style: TextStyle(fontWeight: FontWeight.w700)),
          const Spacer(),
          IconButton(onPressed: _round > 1 ? () => setState(() => _round--) : null, icon: const Icon(Icons.chevron_left)),
          Text('$_round', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          IconButton(onPressed: () => setState(() => _round++), icon: const Icon(Icons.chevron_right)),
        ]),
        const Text('한 줄에 판 번호, 흑, 백(엑셀에서 복사해 붙여넣어도 돼요). 같은 판을 다시 넣으면 바뀝니다.', style: TextStyle(color: Bl.mute, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(
          controller: _text,
          maxLines: 14,
          decoration: const InputDecoration(hintText: '1\t김철수\t이영희\n2\t박민수\t최지우', border: OutlineInputBorder()),
        ),
        SizedBox(height: 28, child: Text(_msg ?? '', style: const TextStyle(color: Bl.mute))),
        FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _save,
            child: const Text('저장', style: TextStyle(fontSize: 16))),
      ]),
    );
  }
}

// ------------------------------------------------------------------ 관리형: 운영 장비 모드

/// 운영 요원이 폰을 판 하나에 고정한다(대회 내내). 로그인 없이 '장비 열쇠'(관리형 대회 번호 + 판 번호로 발급,
/// 그 대회·그 판만, 운영자 승인 뒤 촬영 — 서버 tour.device_approve). 운영자가 라운드를 넘기면 다음 라운드 대기,
/// 한 판이 끝나면 자동으로 다음 라운드 대기. 대진표가 있으면 이름이 저절로 들어간다. 개인 대국기록엔 안 쌓인다.
class TourDeviceScreen extends StatefulWidget {
  const TourDeviceScreen({super.key});

  @override
  State<TourDeviceScreen> createState() => _TourDeviceScreenState();
}

class _TourDeviceScreenState extends State<TourDeviceScreen> {
  Map<String, dynamic>? _me; // {status, table, tour}
  bool _loading = true;
  int? _doneRound; // 이 라운드는 이미 찍었다 → 다음 라운드 대기
  String? _err;
  String? _code; // 번호 넣은 뒤 판 번호 고르는 중
  Timer? _poll;
  final _tableCtl = TextEditingController();
  final _b = TextEditingController(), _w = TextEditingController();
  bool _going = false;

  @override
  void initState() {
    super.initState();
    WakelockPlus.enable(); // 운영 장비: 기다리는 동안에도 화면이 꺼지지 않게
    RecorderUploader.instance.kick(); // 지난번에 못 올린 조각이 있으면 이어서(대국기록 화면을 거치지 않으므로)
    _restore();
  }

  @override
  void dispose() {
    _poll?.cancel();
    WakelockPlus.disable();
    super.dispose();
  }

  Future<void> _restore() async {
    final p = await SharedPreferences.getInstance();
    _doneRound = p.getInt('dev_done_round');
    if (await RecorderApi.instance.hasDeviceKey) await _refresh();
    if (mounted) setState(() => _loading = false);
    _poll = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  Future<void> _refresh() async {
    if (_going || !await RecorderApi.instance.hasDeviceKey) return;
    try {
      final m = await RecorderApi.instance.deviceMe();
      if (!mounted) return;
      setState(() => _me = m);
      _fillNames();
    } on DeviceGone {
      // 대회 끝·운영자 끊기: 대회 모드를 저절로 푼다
      if (!mounted) return;
      final wasOn = _me != null;
      setState(() {
        _me = null;
        _err = '장비 등록이 끊겼어요';
      });
      if (wasOn) await _leave(msg: '대회가 끝났거나 운영자가 장비를 끊어 대회 모드를 끝냈어요');
    } catch (_) {}
  }

  Map<String, dynamic>? get _tour => _me == null ? null : Map<String, dynamic>.from(_me!['tour'] as Map);
  int? get _table => _me?['table'] as int?;

  /// 대진표에 이 판이 있으면 이름을 채운다(요원이 바꾼 건 그대로)
  void _fillNames() {
    final t = _tour;
    if (t == null) return;
    for (final p in (t['pairs'] as List? ?? const [])) {
      final m = Map<String, dynamic>.from(p as Map);
      if (m['table_no'] == _table) {
        if (_b.text.isEmpty) _b.text = '${m['black'] ?? ''}';
        if (_w.text.isEmpty) _w.text = '${m['white'] ?? ''}';
      }
    }
  }

  Future<void> _register() async {
    final n = int.tryParse(_tableCtl.text.trim());
    if (n == null || n < 1 || _code == null) return;
    try {
      final d = await RecorderApi.instance.deviceRegister(_code!, n, '$n번 판 장비');
      await DeviceMode.instance.enter();
      final p = await SharedPreferences.getInstance();
      await p.remove('dev_done_round');
      _doneRound = null;
      if (mounted)
        setState(() {
          _me = d;
          _err = null;
          _code = null;
        });
      _fillNames();
    } catch (e) {
      if (mounted)
        setState(() {
          _err = e is JoinError ? e.message : '등록하지 못했습니다';
          _code = null;
        });
    }
  }

  Future<void> _start() async {
    final t = _tour!;
    final round = t['current_round'] as int;
    setState(() => _going = true);
    await context.push('/recorder/capture', extra: {
      'black': _b.text.trim().isEmpty ? null : _b.text.trim(),
      'white': _w.text.trim().isEmpty ? null : _w.text.trim(),
      'tour_id': t['id'],
      'tour_name': t['name'],
      'kind': 'managed',
      'round': round,
      'table': _table,
      'device_mode': true,
    });
    WakelockPlus.enable(); // 촬영 화면이 끄고 나와도 다시 켠다
    // 한 판이 끝나면 자동으로 다음 라운드 대기
    final p = await SharedPreferences.getInstance();
    await p.setInt('dev_done_round', round);
    _b.clear();
    _w.clear();
    if (mounted)
      setState(() {
        _doneRound = round;
        _going = false;
      });
    _refresh();
  }

  /// 대회 모드 나가기: 등록·승인된 장비는 운영자 PIN 이 있어야. 등록 전이면 그냥 나간다
  Future<void> _exitAsk() async {
    if (_me == null || _me!['status'] != 'ok') return _leave();
    final pin = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AppDialog(
          title: '대회 모드 끝내기',
          message: '운영자 PIN 4자리를 넣어 주세요.',
          okText: '끝내기',
          danger: true,
          onOk: () async {
            try {
              await RecorderApi.instance.deviceExit(pin.text);
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              set(() => err = '$e');
            }
          },
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: pin,
              autofocus: true,
              obscureText: true,
              maxLength: 4,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              decoration: InputDecoration(counterText: '', errorText: err, border: const OutlineInputBorder()),
            ),
          ]),
        ),
      ),
    );
    if (ok == true) await _leave();
  }

  Future<void> _leave({String? msg}) async {
    _poll?.cancel();
    await DeviceMode.instance.exit();
    if (!mounted) return;
    if (msg != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    context.go('/login'); // 로그인돼 있던 사람은 원래 화면으로 넘어간다(라우터)
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final t = _tour;
    if (t == null) {
      if (_code == null) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('관리형 대회 번호를 넣으세요. 로그인은 필요 없어요.', style: TextStyle(color: Bl.mute)),
          const SizedBox(height: 16),
          CodeBoxes(digits: tourDigits(), onDone: (c) => setState(() => _code = c), error: _err),
        ]);
      }
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('이 폰을 몇 번 판에 고정할까요? 대회 내내 이 판만 찍어요.', style: TextStyle(color: Bl.mute)),
        const SizedBox(height: 12),
        TextField(
          controller: _tableCtl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(labelText: '판 번호', border: OutlineInputBorder()),
        ),
        const SizedBox(height: 12),
        FilledButton(
            style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            onPressed: _register,
            child: const Text('장비 등록')),
      ]);
    }
    final round = (t['current_round'] as int?) ?? 0;
    final head = [
      Text('$_table번 판', textAlign: TextAlign.center, style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w800)),
      Text('$round / ${t['rounds']}라운드', textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, color: Bl.mute)),
      const SizedBox(height: 20),
    ];
    if (_me!['status'] != 'ok') {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ...head,
        const Expanded(
          child: Center(
            child: Text('운영자 승인을 기다리는 중이에요.\n운영자 화면에 \'장비 등록 요청\'이 떠 있어요.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: Bl.mute)),
          ),
        ),
      ]);
    }
    if (_doneRound != null && _doneRound! >= round) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        ...head,
        const Expanded(
          child: Center(
            child: Text('이 라운드는 찍었어요.\n운영자가 다음 라운드로 넘기면 바로 준비돼요.',
                textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: Bl.mute)),
          ),
        ),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ...head,
      TextField(controller: _b, decoration: const InputDecoration(labelText: '흑(대진표에 있으면 저절로)', border: OutlineInputBorder())),
      const SizedBox(height: 10),
      TextField(controller: _w, decoration: const InputDecoration(labelText: '백(대진표에 있으면 저절로)', border: OutlineInputBorder())),
      const Spacer(),
      SizedBox(
        height: 64,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: Bl.ours),
          onPressed: _going ? null : _start,
          icon: const Icon(Icons.videocam),
          label: const Text('촬영 화면으로', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
        ),
      ),
    ]);
  }

  int _tab = 2;

  @override
  Widget build(BuildContext context) {
    final t = _tour;
    final ready = t != null && _me!['status'] == 'ok';
    // 뒤로 가기로 대회 모드를 못 빠져나간다(끝내기는 PIN)
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: Bl.bg,
        appBar: AppBar(
          backgroundColor: Bl.card,
          foregroundColor: Bl.ink,
          elevation: 0,
          automaticallyImplyLeading: false,
          // 아직 대회 모드가 켜지기 전(등록 전)엔 뒤로 = 들어오기 전 화면(12-13 test32 뒤로 버튼 없음)
          leading: DeviceMode.instance.on
              ? null
              : IconButton(
                  tooltip: '뒤로',
                  icon: const BackButtonIcon(),
                  onPressed: () => Navigator.of(context).canPop() ? Navigator.of(context).pop() : _leave()),
          title: Text(t == null ? '대회 모드' : '${t['name']} · ${_table}번 판',
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700), overflow: TextOverflow.ellipsis),
          actions: [TextButton(onPressed: _exitAsk, child: const Text('대회 모드 끝내기'))],
        ),
        // 승인된 장비: 탭 3개만(① 기보 ② 라운드별 기보 ③ 영상 찍기)
        body: !ready
            ? Padding(padding: const EdgeInsets.all(20), child: _body())
            : IndexedStack(index: _tab, children: [
                const DeviceNowTab(),
                const DeviceRoundsTab(),
                Padding(padding: const EdgeInsets.all(20), child: _body()),
              ]),
        bottomNavigationBar: !ready
            ? null
            : NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) => setState(() => _tab = i),
                destinations: const [
                  NavigationDestination(icon: Icon(Icons.grid_on), label: '기보'),
                  NavigationDestination(icon: Icon(Icons.view_list_outlined), label: '라운드별 기보'),
                  NavigationDestination(icon: Icon(Icons.videocam_outlined), label: '영상 찍기'),
                ],
              ),
      ),
    );
  }
}

// ------------------------------------------------------------------ 라운드별 기보(12-13, 동호인·관리형 같음)

/// 볼 수 있는 대회 목록: 내가 들어간 대회·만든 대회 + 이름으로 찾은 공개 대회
class TourKifuScreen extends StatefulWidget {
  const TourKifuScreen({super.key});

  @override
  State<TourKifuScreen> createState() => _TourKifuScreenState();
}

class _TourKifuScreenState extends State<TourKifuScreen> {
  Map<String, dynamic>? _d;
  final _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final d = await RecorderApi.instance.toursSeen(q: _q.text.trim());
      if (mounted) setState(() => _d = d);
    } catch (_) {
      if (mounted) setState(() => _d = const {'tours': [], 'found': []});
    }
  }

  Widget _row(Map t) => SizedBox(
        height: 64,
        child: Card(
          margin: const EdgeInsets.only(bottom: 6),
          child: ListTile(
            title: Text('${t['name']}', maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
                '${t['kind'] == 'managed' ? '관리형' : '동호인'} · ${t['rounds']}라운드${t['mine'] == true ? ' · 내 대회' : ''}${t['public'] == true ? ' · 공개' : ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TourRoundsScreen(tourId: t['id'] as int))),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final mine = [for (final t in (d?['tours'] as List? ?? const [])) t as Map];
    final found = [for (final t in (d?['found'] as List? ?? const [])) t as Map];
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
          backgroundColor: Bl.card,
          foregroundColor: Bl.ink,
          elevation: 0,
          title: const Text('라운드별 기보', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.all(12), children: [
          SizedBox(
            height: 52,
            child: TextField(
              controller: _q,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _load(),
              decoration: InputDecoration(
                hintText: '공개 대회 이름 찾기',
                isDense: true,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(icon: const Icon(Icons.search), onPressed: _load),
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (d == null) const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator())),
          if (d != null && _q.text.trim().isNotEmpty) ...[
            const Padding(
                padding: EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Text('찾은 공개 대회', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.mute))),
            if (found.isEmpty)
              const Padding(padding: EdgeInsets.all(12), child: Text('찾은 공개 대회가 없어요.', style: TextStyle(color: Bl.mute))),
            for (final t in found) _row(t),
          ],
          if (d != null) ...[
            const Padding(
                padding: EdgeInsets.fromLTRB(4, 8, 4, 8),
                child: Text('내가 들어간 대회', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Bl.mute))),
            if (mine.isEmpty)
              const Padding(padding: EdgeInsets.all(12), child: Text('대회 번호를 넣고 참가하면 여기 보여요.', style: TextStyle(color: Bl.mute))),
            for (final t in mine) _row(t),
          ],
        ]),
      ),
    );
  }
}

/// 한 대회의 라운드 고르기 → 판 목록. 누르면 기보(분석이 저장돼 있으면 바로 분석 화면)
class TourRoundsScreen extends StatefulWidget {
  const TourRoundsScreen({super.key, required this.tourId});
  final int tourId;

  @override
  State<TourRoundsScreen> createState() => _TourRoundsScreenState();
}

class _TourRoundsScreenState extends State<TourRoundsScreen> {
  Map<String, dynamic>? _d;
  int _round = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await RecorderApi.instance.tourGames(widget.tourId, round: _round);
      if (mounted) {
        setState(() {
          _d = d;
          _round = d['round'] as int;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = '기보를 불러오지 못했어요');
    }
  }

  Future<void> _open(Map g) async {
    try {
      final game = await RecorderApi.instance.game(g['id'] as String);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(builder: (_) => RecorderGameScreen(game: game)));
      if (mounted) _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('기보를 열지 못했습니다')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final t = (d?['tour'] as Map?) ?? const {};
    final rounds = (t['rounds'] as int?) ?? 1;
    final gs = [for (final g in (d?['games'] as List? ?? const [])) g as Map];
    return Scaffold(
      backgroundColor: Bl.bg,
      appBar: AppBar(
          backgroundColor: Bl.card,
          foregroundColor: Bl.ink,
          elevation: 0,
          title: Text('${t['name'] ?? '대회'}',
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
      body: Column(children: [
        Container(
          height: 52,
          color: Bl.card,
          child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              children: [
                for (var r = 1; r <= rounds; r++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                        label: Text('${r}R'),
                        selected: r == _round,
                        onSelected: (_) {
                          setState(() => _round = r);
                          _load();
                        }),
                  ),
              ]),
        ),
        const Divider(height: 1),
        Expanded(
          child: RefreshIndicator(
            onRefresh: _load,
            child: ListView(children: [
              if (d == null && _error == null)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
              if (_error != null) Padding(padding: const EdgeInsets.all(32), child: Center(child: Text(_error!))),
              if (d != null && gs.isEmpty)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('이 라운드에 끝난 판이 아직 없어요.'))),
              for (final g in gs)
                SizedBox(
                  height: 64,
                  child: ListTile(
                    leading: CircleAvatar(child: Text('${g['table']}')),
                    title: Text('${g['black'] ?? '흑'} vs ${g['white'] ?? '백'}', maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                        [
                          '${g['moves']}수',
                          if (g['status'] != 'done') '두는 중',
                          if ((g['result'] ?? '').toString().isNotEmpty) '${g['result']}',
                          if (g['mine'] == true) '내 판',
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _open(g),
                  ),
                ),
            ]),
          ),
        ),
      ]),
    );
  }
}
