#!/bin/sh
# 기록기 엔진을 record-lab 에서 앱으로 복사한다. record-lab 을 고친 뒤 앱을 빌드하기 전에 돌린다(12-12).
LAB=/d/git/record-lab
APP=$(dirname "$0")/..
rm -rf "$APP/android/app/src/main/python/recorder"
mkdir -p "$APP/android/app/src/main/python/recorder" "$APP/android/app/src/main/assets/recorder"
for f in __init__ engine session2 reader2 reader3 grid vision postfix rules live nn sgfout; do
  cp "$LAB/recorder/$f.py" "$APP/android/app/src/main/python/recorder/"
done
cp "$LAB/model/mobile/stone_v4f.onnx" "$LAB/model/mobile/corner_v1_h8.onnx" "$APP/android/app/src/main/assets/recorder/"
echo 복사함
