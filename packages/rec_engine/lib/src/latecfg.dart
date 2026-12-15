// 늦게 확정된 돌 바로잡기(12-14) 설정 (recorder/latecfg.py 를 그대로 옮김). 기본값은 여기 한 곳.
// 서버 settings 번들('late' 묶음, 같은 키)로 받아 configureLate() 로 덮어쓴다. late_enabled=false 면 이 기능이 없던 엔진과 같은 기보.
// isolate 마다 따로 있는 전역이므로 엔진을 돌리는 isolate 안에서 불러야 한다(Live(settings: ...) 가 부른다).
const Map<String, Object> lateDefaults = {
  'late_enabled': true, // 켜기/끄기
  'late_mark_check': true, // 자리를 못 정한 늦은 돌에 'check needed' 표시
  'late_weak_prob': 0.35, // 약한 감지: 판독 확률이 이 이상이면 '보였다'
  'late_hand_slack': 0.5, // 손이 첫 약한 감지보다 이 초까지 늦게 와도 손 구간으로 인정
  'late_hand_gap': 1.5, // 마지막 빈칸 뒤 이 초 안에 손이 왔고 그 뒤로 빈칸으로 안 보였으면
  'late_hand_after': 1.5, //   손이 온 때 + 이 초까지는 돌이 놓였다고 본다(약한 감지가 없을 때)
  'late_margin_sec': 1.0, // 시간 앞뒤를 확실하다고 볼 여유(초)
  'late_window': 16, // 이 수만큼 앞까지만 거꾸로 찾아 옮겨 본다
  'late_rounds': 40, // 한 기록에서 반복 고치기 최대 횟수
  'late_check_pad': 4, // 시간 거꾸로 쌍을 볼 때 옮긴 구간 앞뒤로 더 보는 수
  'unseen_occ_enabled': false, // 12-15 못 본 수 자리 채우기 시간 조건: 그 칸이 못 본 수 뒤로 한 번도 빈칸으로 안 보였어도 받는다
  'tfill_enabled': false, // 12-15 tf12: 잠깐 놓였다 따먹힌 돌로 못 본 수 채우기(engine._tfill). 꺼짐 = 이 기능 없던 엔진과 같은 기보
};

final Map<String, Object> lateCfg = Map<String, Object>.of(lateDefaults);

bool lateOn(String k) => lateCfg[k] as bool;
double lateNum(String k) => lateCfg[k] as double;
int lateInt(String k) => lateCfg[k] as int;

/// 서버에서 받은 값으로 덮어쓴다(모르는 키·못 읽는 값은 무시 → 기본값). null 이면 기본값으로.
/// 서버는 문자열("1"/"0", "0.35")로 보내므로 bool·수 모두 문자열도 받는다.
Map<String, Object> configureLate([Map? d]) {
  lateCfg
    ..clear()
    ..addAll(lateDefaults);
  (d ?? const {}).forEach((k, v) {
    final dflt = lateDefaults[k];
    if (dflt == null || v == null) return;
    Object? x;
    if (dflt is bool) {
      if (v is bool) {
        x = v;
      } else if (v is num) {
        x = v != 0;
      } else {
        final s = '$v'.trim().toLowerCase();
        if (const ['1', 'true', 'on', 'yes'].contains(s)) x = true;
        if (const ['0', 'false', 'off', 'no', ''].contains(s)) x = false;
      }
    } else if (dflt is int) {
      x = v is num ? v.toInt() : (int.tryParse('$v'.trim()) ?? double.tryParse('$v'.trim())?.toInt());
    } else if (dflt is double) {
      x = v is num ? v.toDouble() : double.tryParse('$v'.trim());
    }
    if (x != null) lateCfg[k as String] = x;
  });
  return lateCfg;
}
