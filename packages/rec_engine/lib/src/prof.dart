/// 단계별 걸린 시간 모으기(폰 로그용). 판 찾기(locate, 귀 모델 포함)·줄 맞추기(fit)·모델(nn)·SIFT 재찾기(feat).
class Prof {
  static final Map<String, double> ms = {};
  static final Map<String, int> n = {};

  static T time<T>(String key, T Function() f) {
    final sw = Stopwatch()..start();
    try {
      return f();
    } finally {
      ms[key] = (ms[key] ?? 0) + sw.elapsedMicroseconds / 1000.0;
      n[key] = (n[key] ?? 0) + 1;
    }
  }

  /// 지금까지 모은 것을 돌려주고 비운다
  static Map<String, dynamic> take() {
    final r = <String, dynamic>{for (final k in ms.keys) k: {'ms': double.parse(ms[k]!.toStringAsFixed(1)), 'n': n[k]}};
    ms.clear();
    n.clear();
    return r;
  }
}
