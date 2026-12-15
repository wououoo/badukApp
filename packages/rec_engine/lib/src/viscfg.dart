// 판독 앞단 보정(12-14 새2 진단, 12-15 tf12 채택) 설정 (recorder/viscfg.py 를 그대로 옮김). 기본값은 파이썬과 같다(꺼짐).
// 서버 settings 번들('vis' 묶음, 같은 키)로 받아 configureVis() 로 덮어쓴다. vis_norm_enabled·vis_shift_enabled 가 꺼지면
// 이 기능이 없던 판독과 같은 기보. 보조 모델(vis_aux_*·vis_sel_*)은 아직 옮기지 않았다(파이썬도 기본 꺼짐).
// isolate 마다 따로 있는 전역이므로 엔진을 돌리는 isolate 안에서 불러야 한다(Live(settings: ...) 가 부른다).
import 'dart:math' as math;
import 'dart:typed_data';

import 'np.dart';

const Map<String, Object> visDefaults = {
  'vis_norm_enabled': false,
  'vis_norm_lo': 110.0, // 판(빈 칸 사이 나무) 회색 중앙값이 이 범위 안이면 보정 안 함
  'vis_norm_hi': 160.0,
  'vis_norm_max_gamma': 1.6, // 감마 보정 최대(1/최대 ~ 최대)
  'vis_norm_every': 10, // 이 장마다 판 밝기를 다시 잰다
  'vis_norm_ema': 0.5, // 다시 잰 값을 섞는 비율(새 값 쪽)
  'vis_norm_min_cells': 20, // 잴 수 있는 빈 칸 네모가 이보다 적으면 이번엔 안 잰다
  'vis_norm_gate_unk': 0.15, // 기록 돌 '모름' 비율(EMA)이 이 이상일 때만 보정(0 = 밝기만 보고 건다)
  'vis_norm_gate_min_stones': 20, // 비율을 잴 최소 기록 돌 수
  'vis_shift_enabled': false, // '모름' 칸을 조금 밀어 다시 보기(비껴 놓인 돌)
  'vis_shift_frac': 0.25, // 미는 거리(칸의 몇 배)
  'vis_shift_diag': true, // 대각선 4방향도 본다
  'vis_shift_min_stone': 0.2, // 원래 자리에서 흑+백 확률이 이 이상인 칸만
  'vis_shift_max_empty': 0.3, // 원래 자리에서 빈칸 확률이 이 이하인 칸만
  'vis_shift_max_cells': 40, // 한 장에 다시 보는 칸 최대(속도)
  'vis_shift_no_out': true, // 가장자리 칸은 판 밖 방향으로 밀지 않는다
  'vis_shift_new_agree': 0, // 기록 판에서 빈 칸이면 동의 수 하한을 이만큼으로(0 = 안 씀)
  'vis_shift_min_agree': 2, // 자신 있게 같은 색이라 한 민 자리 수 하한
  'vis_aux_model': '', // 12-15 보조 모델 이름(model/mobile/<이름>.onnx), 비면 안 씀
  'vis_aux_enabled': false, // 기본 모델이 '모름'이라 한 칸만 보조 모델로 다시 읽는다
  'vis_aux_conf': 0.7, // 보조가 이 확률 이상일 때만 받는다
  'vis_aux_max_cells': 60, // 한 장에 다시 읽는 칸 최대(속도)
  'vis_aux_empty_conf': 0.0, // 보조가 '빈칸'이라 할 때 따로 요구하는 확률(0 = vis_aux_conf 그대로)
  'vis_aux_min_stone': 0.0, // 보조가 '돌'이라 할 때 기본 모델 흑+백 확률 하한(0 = 안 봄)
  'vis_loc_partial': 0.0, // 칸 가운데가 화면 밖이어도 자른 네모의 이 비율 이상이 보이면 화면 밖을 판 색으로 메워 읽는다(0 = 안 함)
  'vis_loc_partial_conf': 0.9, // 그때 받는 최소 확률
  'vis_loc_color': false, // 12-15 판 색 덩어리로도 네 귀 후보를 낸다(grid.board_masked)
  'vis_stone_model': '', // 12-15 vt80 기본 돌 모델 이름(예 stone_v6gC). 비거나 폰에 아직 없으면 Live(model) 그대로
  'vis_veto_model': '', // 12-15 vt80 둘째 모델(v4f): 기록과 다르게 읽힌 칸만 다시 읽어 다르면 모름. 비면 안 씀
  'vis_veto_max_cells': 40, // 한 장에 다시 읽는 칸 최대(속도)
  'vis_veto_trust': 0.0, // 둘째 모델이 이 장의 기록 돌(표본)을 이 비율 이상 자신 있게 맞게 읽을 때만 거부권(0 = 늘)
  'vis_veto_sample': 24, // 그 표본 기록 돌 수
  'vis_loc_crop': 0.0, // 귀 하나가 화면 밖으로 판 변의 이 배까지 나가도 받는다(0 = 안 받음). 화면 밖 칸은 '모름'
};

final Map<String, Object> visCfg = Map<String, Object>.of(visDefaults);

bool visOn(String k) => visCfg[k] as bool;
double visNum(String k) => visCfg[k] as double;
int visInt(String k) => visCfg[k] as int;
String visStr(String k) => visCfg[k] as String;

/// 서버에서 받은 값으로 덮어쓴다(모르는 키·못 읽는 값은 무시). null 이면 기본값으로. viscfg.py configure 와 같게:
/// bool 문자열은 1/true/on/yes 만 참, int 는 int(float(v)).
Map<String, Object> configureVis([Map? d]) {
  visCfg
    ..clear()
    ..addAll(visDefaults);
  (d ?? const {}).forEach((k, v) {
    final dflt = visDefaults[k];
    if (dflt == null || v == null) return;
    Object? x;
    if (dflt is bool) {
      if (v is bool) {
        x = v;
      } else if (v is num) {
        x = v != 0;
      } else {
        x = const ['1', 'true', 'on', 'yes'].contains('$v'.trim().toLowerCase());
      }
    } else if (dflt is int) {
      x = v is num ? v.toInt() : double.tryParse('$v'.trim())?.toInt();
    } else if (dflt is double) {
      x = v is num ? v.toDouble() : double.tryParse('$v'.trim());
    } else if (dflt is String) {
      x = '$v';
    }
    if (x != null) visCfg[k as String] = x;
  });
  return visCfg;
}

/// 빈 교차점 넷으로 둘러싸인 칸 가운데(줄이 없는 나무)의 회색 중앙값. 못 재면 null. (viscfg.measure)
/// gray: 편 그림 회색(size×size, cv2 BGR2GRAY)
double? visMeasure(Uint8List gray, int size, List<int> board, int s, List<int> xs, List<int> ys) {
  final h = math.max(2, s ~/ 5);
  final vals = <double>[];
  final buf = <double>[];
  for (var r = 0; r < 18; r++) {
    for (var c = 0; c < 18; c++) {
      final i = r * 19 + c;
      if (board[i] != 0 || board[i + 1] != 0 || board[i + 19] != 0 || board[i + 20] != 0) continue;
      final x = xs[i] + s ~/ 2, y = ys[i] + s ~/ 2;
      buf.clear();
      for (var yy = math.max(0, y - h); yy < math.min(size, y + h + 1); yy++) {
        for (var xx = math.max(0, x - h); xx < math.min(size, x + h + 1); xx++) {
          buf.add(gray[yy * size + xx].toDouble());
        }
      }
      vals.add(median64(buf));
    }
  }
  if (vals.length < visInt('vis_norm_min_cells')) return null;
  return median64(vals);
}

/// 판 밝기 b 를 범위 끝까지만 당기는 감마(범위 안이면 null). (viscfg.gamma_for)
double? visGammaFor(double? b) {
  final lo = visNum('vis_norm_lo'), hi = visNum('vis_norm_hi');
  if (b == null || (lo <= b && b <= hi)) return null;
  final t = b > hi ? hi : lo;
  final gm = math.log(t / 255.0) / math.log(math.min(254.0, math.max(1.0, b)) / 255.0);
  final mx = visNum('vis_norm_max_gamma');
  return math.min(mx, math.max(1.0 / mx, gm));
}

/// cv2.LUT 용 표: 255*(i/255)**gm 을 0~255 로 자르고 uint8 로(소수점 버림)
Uint8List visLut(double gm) {
  final lut = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    final v = 255.0 * math.pow(i / 255.0, gm);
    lut[i] = v.isNaN ? 0 : v.clamp(0.0, 255.0).toInt();
  }
  return lut;
}
