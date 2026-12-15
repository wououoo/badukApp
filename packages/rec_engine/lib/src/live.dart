// 실시간 기록기: 장면을 한 장씩 넣으면 그때까지의 기보를 돌려준다 (recorder/live.py 를 그대로 옮김)
//   final lv = Live(rate: 2.0);   // 1초에 넣는 장 수
//   lv.feed(t, bgr);              // t = 촬영 시작부터 초, bgr = 가로 영상 한 장(CV_8UC3)
//   lv.sgf();                     // 지금까지의 기보(대국 중이면 잠정)
import 'package:dartcv4/dartcv.dart' as cv;

import 'engine.dart';
import 'grid.dart' as grid;
import 'latecfg.dart';
import 'nn.dart';
import 'viscfg.dart';
import 'np.dart';
import 'postfix.dart';
import 'py.dart';
import 'reader.dart';
import 'rules.dart';
import 'session2.dart';
import 'sgfout.dart' as so;
import 'vision.dart';

List<List<int>> _rotTables() {
  final one = [for (var i = 0; i < 361; i++) (18 - (i % 19)) * 19 + (i ~/ 19)];
  final out = [List<int>.generate(361, (i) => i)];
  for (var k = 0; k < 3; k++) {
    out.add([for (final j in one) out.last[j]]);
  }
  return out;
}

final List<List<int>> _ROT = _rotTables();

class _Held {
  final Recorder rec;
  int back = 0;
  int? rot;
  _Held(this.rec);
}

class Live {
  final String model;
  final double rate;
  final double darkSec;
  late final int nCalm, nDark, nBack, nGone, nAlien;
  late Session2 sess;
  bool based = false;
  double? preT;
  List<double>? preH;
  List<double>? preW;
  int calmB = 0, preN = 0, calm = 0;
  List<double>? prevSmall;
  final List<_Held> held = [];
  int gone = 0, dark = 0, alien = 0, used = 0;

  /// settings: 서버 settings 번들의 late_* 값(늦은 돌 바로잡기). 주면 이 isolate 의 설정을 그 값으로 덮어쓴다(live.py 와 같음)
  Live({this.rate = 2.0, this.model = 'stone_v4f', this.darkSec = 45, Map? settings}) {
    if (settings != null) {
      configureLate(settings);
      configureVis(settings); // 12-15 tf12: 같은 번들의 vis_* 키(판독 앞단 보정, live.py 와 같음)
    }
    nCalm = framesFor(0.5);
    nDark = framesFor(7.5);
    nBack = framesFor(0.5);
    nGone = framesFor(1.5);
    nAlien = framesFor(20);
    sess = _new();
  }

  int framesFor(double sec) {
    final v = pyRound(sec * rate);
    return v > 3 ? v : 3;
  }

  // 12-15 vt80: 설정(vis_stone_model)이 기본 돌 모델을 고른다. 폰에 그 모델이 아직 없으면 model 그대로
  Session2 _new() {
    final sm = visStr('vis_stone_model');
    return Session2(Reader3(sm.isNotEmpty && (Nn.inject || Nn.has(sm)) ? sm : model));
  }

  void _holdOrDrop() {
    final r = sess.rec;
    if (r.moves.length >= 30 || r.board.where((v) => v != EMPTY).length >= 30) {
      held.add(_Held(r));
      if (held.length > 4) held.removeAt(0);
    }
  }

  static List<double> _grayF32(cv.Mat img, int w, int h) {
    final g = img.channels == 3 ? cv.cvtColor(img, cv.COLOR_BGR2GRAY) : img;
    return readU8(cv.resize(g, (w, h), interpolation: cv.INTER_AREA).convertTo(cv.MatType.CV_32FC1)).buffer.asFloat32List().toList();
  }

  static double _meanAbsDiff(List<double> a, List<double> b) =>
      mean32([for (var i = 0; i < a.length; i++) f32(a[i] - b[i]).abs()]);

  /// 한 장 넣는다. t 는 초.
  void feed(double t, cv.Mat frame) {
    if (!based) {
      final small = _grayF32(frame, 160, 90);
      calm = (prevSmall != null && _meanAbsDiff(small, prevSmall!) < 1.0) ? calm + 1 : 0;
      prevSmall = small;
      preN++;
      if ((preH == null && preN % 2 == 0) || preN % 20 == 0) {
        preH = grid.locate(frame).$1;
        preW = null;
        calmB = 0;
        if (preH != null && preT == null) preT = t;
      }
      if (preH != null) {
        final wg = _grayF32(warp(frame, preH!), 96, 96);
        calmB = (preW != null && _meanAbsDiff(wg, preW!) < 1.5) ? calmB + 1 : 0;
        preW = wg;
      }
      if (calm >= nCalm || calmB >= nCalm || (preH != null && preT != null && t - preT! >= 3.0)) {
        based = sess.setBase([frame]);
        calm = calmB = 0;
        preH = null;
      }
      return;
    }
    final obs = sess.process(t, frame);
    used++;
    if (sess.blind) {
      dark++;
      final stones = sess.rec.board.where((v) => v != EMPTY).length;
      if (dark >= (stones >= 30 ? framesFor(darkSec) : nDark)) {
        _holdOrDrop();
        sess = _new();
        based = false;
        gone = 0;
        dark = 0;
      }
      return;
    }
    dark = 0;
    for (final h in held) {
      final hb = h.rec.board;
      final hs = [for (var i = 0; i < 361; i++) if (hb[i] != EMPTY) i];
      int? okRot;
      for (var k = 0; k < 4; k++) {
        final o = k == 0 ? obs : [for (final j in _ROT[k]) obs[j]];
        final seen = [for (final i in hs) if (o[i] != OCCLUDED) i];
        final same = seen.where((i) => o[i] == hb[i]).length;
        if (seen.length >= 0.7 * hs.length && same >= 0.9 * seen.length) {
          okRot = k;
          break;
        }
      }
      h.back = okRot != null ? h.back + 1 : 0;
      h.rot = okRot;
    }
    int cmpRank(Recorder a, Recorder b) {
      final c = a.moves.length.compareTo(b.moves.length);
      if (c != 0) return c;
      return a.board.where((v) => v != EMPTY).length.compareTo(b.board.where((v) => v != EMPTY).length);
    }

    final sameGame = [for (final h in held) if (h.back >= nBack) h];
    _Held? hit;
    if (sameGame.isNotEmpty) {
      var best = sameGame[0];
      for (final h in sameGame.skip(1)) {
        if (cmpRank(h.rec, best.rec) > 0) best = h;
      }
      for (final h in sameGame) {
        held.remove(h);
      }
      hit = cmpRank(best.rec, sess.rec) > 0 ? best : null;
    }
    if (hit != null) {
      if (hit.rot != null && hit.rot != 0) {
        final hb = hit.rec.board;
        var bestH = sess.H!;
        var bestS = -1;
        for (final cand in grid.rotations(sess.H!)) {
          sess.reader.setView(cand, frame.rows, frame.cols);
          final o = sess.reader.classify(warp(frame, cand), null);
          var s = 0;
          for (var i = 0; i < 361; i++) {
            if (hb[i] != EMPTY && o[i] == hb[i]) s++;
          }
          if (s > bestS) {
            bestH = cand;
            bestS = s;
          }
        }
        sess.H = bestH;
        sess.reader.setView(sess.H!, frame.rows, frame.cols);
        sess.reader.rebase(warp(frame, sess.H!), hb);
      }
      sess.rec = hit.rec;
      gone = 0;
      return;
    }
    final stones = [for (var i = 0; i < 361; i++) if (sess.rec.board[i] != EMPTY) i];
    final contra = stones.where((i) => obs[i] != OCCLUDED && obs[i] != sess.rec.board[i]).length;
    var differ = 0;
    for (var i = 0; i < 361; i++) {
      if (obs[i] != OCCLUDED && obs[i] != sess.rec.board[i]) differ++;
    }
    final otherGame = stones.length >= 6 && differ >= 40 && contra >= (6 > 0.25 * stones.length ? 6 : 0.25 * stones.length);
    if (stones.length >= 6 && (stones.where((i) => obs[i] == EMPTY).length >= 0.8 * stones.length || otherGame)) {
      gone++;
    } else {
      gone = 0;
    }
    alien = (stones.length < 6 && differ >= 20) ? alien + 1 : 0;
    if (alien >= nAlien) {
      gone = nGone;
      alien = 0;
    }
    if (gone >= nGone) {
      _holdOrDrop();
      sess = _new();
      based = false;
      gone = 0;
    }
  }

  /// 지금 가장 긴 기록(붙들어 둔 판 포함)
  Recorder best() {
    final recs = [for (final h in held) h.rec, sess.rec];
    var b = recs[0];
    for (final r in recs.skip(1)) {
      if (r.moves.length > b.moves.length) b = r;
    }
    return b;
  }

  int get movesCount => best().moves.length;

  /// 지금까지의 기보. final_=true 면 못 본 수 채우기까지 한다
  String sgf({bool final_ = false}) {
    final r = best();
    var moves = List<Move>.of(r.moves);
    if (final_) moves = fillUnseen(moves, r.setupBoard).$1;
    return so.sgf(moves, r.setup, r.setupBoard);
  }

  /// 일치 검사용 장 상태 한 줄
  Map<String, Object?> debugState() => {
        'based': based,
        'n': sess.n,
        'H': sess.H,
        'obs': sess.lastObs.join(),
        'rec': sess.rec.debugState(),
        'held': held.length,
        'gone': gone,
        'dark': dark,
        'alien': alien,
        'calm': calm,
        'calm_b': calmB,
        'miss': sess.miss,
        'realigns': sess.realigns,
      };
}
