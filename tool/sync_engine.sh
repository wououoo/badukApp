#!/bin/bash
# 기록기 엔진 원본(윈도우 D:\git\record-lab\dart_engine) → 저장소 사본 packages/rec_engine
# 앱은 packages/rec_engine 을 쓴다(맥북도 같은 경로로 빌드). 엔진을 고쳤으면 이걸 돌려야 앱에 반영된다.
# 윈도우 전용. 맥북에서는 돌리지 않는다(원본이 없음).
#   bash tool/sync_engine.sh

set -e
export MSYS2_ARG_CONV_EXCL="*"

ENGINE='D:\git\record-lab\dart_engine'
APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DST="$(cygpath -w "$APP_DIR")\\packages\\rec_engine"

if [ ! -d "/d/git/record-lab/dart_engine/lib" ]; then
    echo "[에러] 엔진 원본이 없습니다: $ENGINE"
    exit 1
fi

set +e
robocopy "$ENGINE\\lib" "$DST\\lib" /MIR /NFL /NDL /NJH /NJS /NP > /dev/null
R1=$?
robocopy "$ENGINE\\third_party" "$DST\\third_party" /MIR /NFL /NDL /NJH /NJS /NP /XD .dart_tool build > /dev/null
R2=$?
set -e
if [ $R1 -ge 8 ] || [ $R2 -ge 8 ]; then echo "[에러] 엔진 복사 실패"; exit 1; fi
cp "/d/git/record-lab/dart_engine/pubspec.yaml" "$APP_DIR/packages/rec_engine/pubspec.yaml"

echo "[엔진] record-lab/dart_engine → packages/rec_engine 복사 완료"
