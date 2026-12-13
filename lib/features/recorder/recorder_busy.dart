import 'package:flutter/foundation.dart';

/// 녹화 화면이 열려 있는지(12-13). 열려 있는 동안 KataGo 측정·분석은 절대 돌지 않는다.
/// test26 에서 녹화 중에 측정이 돌다 앱이 죽어 녹화 2판이 날아간 사고 뒤에 만들었다.
class RecorderBusy {
  RecorderBusy._();

  /// 열린 녹화 화면 수(0 이면 한가함)
  static final ValueNotifier<int> screens = ValueNotifier(0);

  static bool get busy => screens.value > 0;
  static void enter() => screens.value++;
  static void leave() => screens.value = screens.value > 0 ? screens.value - 1 : 0;
}
