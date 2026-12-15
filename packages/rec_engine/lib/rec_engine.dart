/// 기록기 엔진 (record-lab recorder 의 Dart 이식). 폰에서 판 찾기·읽기·수 판정을 다 한다.
library;

export 'src/engine.dart' show Move, Recorder;
export 'src/detect.dart' show detectBoard;
export 'src/photo.dart' show readPhoto;
export 'src/latecfg.dart' show configureLate, lateDefaults, lateCfg;
export 'src/viscfg.dart' show configureVis, visDefaults, visCfg;
export 'src/live.dart' show Live;
export 'src/nn.dart' show Nn, NnStats;
export 'src/sgfout.dart' show sgf;
export 'src/prof.dart' show Prof;
export 'src/vision.dart' show matU8;
