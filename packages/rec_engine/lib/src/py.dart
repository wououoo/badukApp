// 파이썬과 결과를 한 글자도 다르지 않게 맞추기 위한 부품들.
// - round: 파이썬은 반올림이 짝수 쪽(round(2.5)=2), Dart 의 round() 는 0에서 먼 쪽이다.
// - 정렬: 파이썬 sorted 는 안정 정렬, Dart List.sort 는 안정이 보장되지 않는다.
// - 집합: 파이썬 set 의 순회 순서(해시 표 자리 순서)를 그대로 흉내 낸다. 순회 순서가 결과에 닿는 곳에만 쓴다.
// - float32: numpy float32 연산은 연산마다 float32 로 반올림된다. f32() 로 같은 값을 만든다.
import 'dart:typed_data';

/// 파이썬 round(x) (정수로, 짝수 쪽 반올림)
int pyRound(double x) {
  final f = x.floorToDouble();
  final d = x - f;
  if (d > 0.5) return f.toInt() + 1;
  if (d < 0.5) return f.toInt();
  final fi = f.toInt();
  return fi.isEven ? fi : fi + 1;
}

final Float32List _f = Float32List(1);

/// float32 로 반올림
double f32(double x) {
  _f[0] = x;
  return _f[0];
}

/// 안정 정렬(병합). 파이썬 sorted(key=...) 와 같은 결과.
List<T> stableSorted<T>(Iterable<T> xs, int Function(T a, T b) cmp) {
  final a = List<T>.of(xs);
  if (a.length < 2) return a;
  final tmp = List<T>.of(a);
  void ms(int lo, int hi) {
    if (hi - lo < 2) return;
    final mid = (lo + hi) >> 1;
    ms(lo, mid);
    ms(mid, hi);
    int i = lo, j = mid, k = lo;
    while (i < mid && j < hi) {
      if (cmp(a[j], a[i]) < 0) {
        tmp[k++] = a[j++];
      } else {
        tmp[k++] = a[i++];
      }
    }
    while (i < mid) {
      tmp[k++] = a[i++];
    }
    while (j < hi) {
      tmp[k++] = a[j++];
    }
    for (var q = lo; q < hi; q++) {
      a[q] = tmp[q];
    }
  }

  ms(0, a.length);
  return a;
}

bool listEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// CPython 3.13 set (음 아닌 작은 정수 전용, 지우기 없음) 의 순회 순서를 흉내 낸다.
class PySet extends Iterable<int> {
  static const _linear = 9;
  List<int?> _t = List<int?>.filled(8, null);
  int _mask = 7, _fill = 0, _used = 0;

  PySet();
  factory PySet.of(Iterable<int> xs) {
    final s = PySet();
    for (final x in xs) {
      s.add(x);
    }
    return s;
  }

  @override
  bool contains(Object? x) {
    if (x is! int) return false;
    int i = x & _mask, perturb = x;
    while (true) {
      final probes = (i + _linear <= _mask) ? _linear : 0;
      for (var j = 0; j <= probes; j++) {
        final e = _t[i + j];
        if (e == null) return false;
        if (e == x) return true;
      }
      perturb >>= 5;
      i = (i * 5 + 1 + perturb) & _mask;
    }
  }

  void add(int x) {
    int i = x & _mask, perturb = x;
    while (true) {
      final probes = (i + _linear <= _mask) ? _linear : 0;
      for (var j = 0; j <= probes; j++) {
        final e = _t[i + j];
        if (e == null) {
          _t[i + j] = x;
          _fill++;
          _used++;
          if (_fill * 5 >= _mask * 3) _resize(_used > 50000 ? _used * 2 : _used * 4);
          return;
        }
        if (e == x) return;
      }
      perturb >>= 5;
      i = (i * 5 + 1 + perturb) & _mask;
    }
  }

  void addAll(Iterable<int> xs) {
    for (final x in xs) {
      add(x);
    }
  }

  void _resize(int minused) {
    var n = 8;
    while (n <= minused) {
      n <<= 1;
    }
    final old = _t;
    _t = List<int?>.filled(n, null);
    _mask = n - 1;
    _fill = _used;
    for (final x in old) {
      if (x == null) continue;
      int i = x & _mask, perturb = x;
      while (true) {
        if (_t[i] == null) {
          _t[i] = x;
          break;
        }
        var put = false;
        if (i + _linear <= _mask) {
          for (var j = 1; j <= _linear; j++) {
            if (_t[i + j] == null) {
              _t[i + j] = x;
              put = true;
              break;
            }
          }
        }
        if (put) break;
        perturb >>= 5;
        i = (i * 5 + 1 + perturb) & _mask;
      }
    }
  }

  @override
  int get length => _used;

  @override
  Iterator<int> get iterator => _t.whereType<int>().iterator;
}
