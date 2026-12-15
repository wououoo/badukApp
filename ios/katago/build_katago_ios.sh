#!/usr/bin/env bash
# KataGo 를 iOS(arm64 실기기) 정적 라이브러리 → KataGoFFI.xcframework 로 만든다. 맥에서만 돈다.
# 안드로이드와 같은 FFI 래퍼(native/katago_ffi/katago_ffi.cpp, CMakeLists.txt)를 그대로 쓴다.
#
# 사용: ios/katago/build_katago_ios.sh [EIGEN|METAL]   (기본 EIGEN = CPU, 확실히 빌드됨. METAL = GPU, 검증 필요)
# 준비물: Xcode, cmake(3.24+), ninja, python3   →  brew install cmake ninja
# 결과: ios/katago/KataGoFFI.xcframework  (ios/katago/KataGoFFI.podspec 이 이걸 앱에 붙인다)
set -euo pipefail

BACKEND="${1:-EIGEN}"
KATAGO_TAG="v1.18.2"          # 안드로이드와 같은 판
HERE="$(cd "$(dirname "$0")" && pwd)"
APP="$(cd "$HERE/../.." && pwd)"
FFI="$APP/native/katago_ffi"
WORK="${KG_WORK:-$HOME/build/katago-ios}"
DEPS="$WORK/deps"
mkdir -p "$WORK" "$DEPS"

# 1) 소스 받기(한 번만)
[ -d "$WORK/katago-src" ] || git clone --depth 1 --branch "$KATAGO_TAG" https://github.com/lightvector/KataGo "$WORK/katago-src"
if [ ! -d "$DEPS/eigen-3.4.0" ]; then
  curl -L https://gitlab.com/libeigen/eigen/-/archive/3.4.0/eigen-3.4.0.tar.gz | tar xz -C "$DEPS"
fi
if [ ! -d "$DEPS/zlib-1.3.1" ]; then
  curl -L https://zlib.net/fossils/zlib-1.3.1.tar.gz | tar xz -C "$DEPS"
fi
# OpenCL 헤더는 iOS 에서 안 쓰지만 CMakeLists 가 경로를 받으므로 빈 폴더
mkdir -p "$DEPS/OpenCL-Headers"

# 안드로이드와 같은 소스 수정(OpenCL 장치 열거만 건드림 — iOS 빌드에는 영향 없음, 소스를 같게 두려고)
python3 "$FFI/patch_katago.py" "$WORK/katago-src" || echo "patch_katago.py 건너뜀"

if [ "$BACKEND" = "METAL" ]; then
  for f in metalbackend.cpp metalbackend.swift; do
    [ -f "$WORK/katago-src/cpp/neuralnet/$f" ] || { echo "KataGo $KATAGO_TAG 에 neuralnet/$f 가 없음 → CMakeLists 의 METAL 부분을 원본 cpp/CMakeLists.txt 에 맞춰 고칠 것"; exit 1; }
  done
fi

# 2) 빌드(Ninja + CMake 내장 iOS 지원)
BD="$WORK/build-$(echo "$BACKEND" | tr A-Z a-z)"
cmake -S "$FFI" -B "$BD" -G Ninja \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_BUILD_TYPE=Release \
  -DKG_BACKEND="$BACKEND" \
  -DKG_LIB_TYPE=STATIC \
  -DKATAGO_SRC="$WORK/katago-src" \
  -DEIGEN_DIR="$DEPS/eigen-3.4.0" \
  -DOPENCL_HEADERS="$DEPS/OpenCL-Headers" \
  -DZLIB_SRC="$DEPS/zlib-1.3.1"
cmake --build "$BD" -j "$(sysctl -n hw.ncpu)"

# 3) 정적 라이브러리들(katago_* + zlib + Swift)을 하나로 합친다
OUT="$WORK/out"
rm -rf "$OUT" && mkdir -p "$OUT/include"
LIBS=$(find "$BD" -name "*.a")
echo "합치는 라이브러리:"; echo "$LIBS"
libtool -static -o "$OUT/libkatago_ffi.a" $LIBS
cp "$FFI/katago_ffi.h" "$OUT/include/"

# 옛 iOS 에 없는 함수가 섞이면 앱이 켜지자마자 죽는다(1.3.6 quick_exit)
if nm -u "$OUT/libkatago_ffi.a" 2>/dev/null | grep -qE "_(at_)?quick_exit$"; then echo "오류: quick_exit 가 남아 있음"; exit 1; fi

rm -rf "$HERE/KataGoFFI.xcframework"
xcodebuild -create-xcframework -library "$OUT/libkatago_ffi.a" -headers "$OUT/include" \
  -output "$HERE/KataGoFFI.xcframework"

echo "완료: $HERE/KataGoFFI.xcframework  (백엔드 $BACKEND)"
echo "확인: nm -gU $OUT/libkatago_ffi.a | grep kg_   → kg_start, kg_send ... 가 보여야 한다"
