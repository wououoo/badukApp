"""폰에서 기록기 엔진(recorder.live)을 돌리는 다리(12-12).

Kotlin(RecorderEngine.kt)이 부른다:
    start(rate)                       새 대국
    feed(t, y, u, v, w, h, ys, uvs, ups)  카메라 한 장(YUV_420_888 세 면). 바이트 배열 그대로
    sgf(final)                        지금까지 기보
    moves()                           지금까지 수 수
모델은 recorder.nn.RUNNER 로 Kotlin 의 ONNX Runtime 실행기(OrtRunner)를 쓴다.
"""
import os
import time

import cv2
import numpy as np

os.chdir(os.path.dirname(os.path.abspath(__file__)))   # recorder 가 model/… 상대 경로를 쓴다(이름만 씀)

from recorder import nn  # noqa: E402

_ort = None
_OUT = {"corner_v1_h8": (4, 2), "stone_v4f": (4,)}
_live = None
_stat = {"frames": 0, "ms": 0.0}


def _runner(name, x):
    global _ort
    if _ort is None:
        from java import jclass
        _ort = jclass("com.swissbaduk.baduk_app.OrtRunner")
    shape = list(x.shape)
    out = _ort.run(name, x.tobytes(), shape)          # bytes(float32 little-endian) → bytes
    tail = _OUT.get(name, (-1,))                      # 모델마다 출력 모양(첫 축 = 입력 개수)
    return np.frombuffer(bytes(out), dtype=np.float32).reshape(shape[0], *tail)


nn.RUNNER = _runner


def start(rate=2.0):
    global _live
    from recorder.live import Live
    cv2.setNumThreads(2)
    _live = Live(rate=float(rate))
    _stat["frames"] = 0
    _stat["ms"] = 0.0
    return True


def _bgr(y, u, v, w, h, ys, uvs, ups):
    """YUV_420_888(면마다 줄 간격·화소 간격이 다를 수 있다) → BGR."""
    Y = np.frombuffer(bytes(y), np.uint8)
    U = np.frombuffer(bytes(u), np.uint8)
    V = np.frombuffer(bytes(v), np.uint8)
    Yp = np.lib.stride_tricks.as_strided(Y, (h, w), (ys, 1)) if len(Y) >= ys * (h - 1) + w else Y[: w * h].reshape(h, w)
    hw, hh = w // 2, h // 2
    need = uvs * (hh - 1) + ups * (hw - 1) + 1

    def plane(P):
        if len(P) < need:
            P = np.concatenate([P, np.zeros(need - len(P), np.uint8)])
        return np.lib.stride_tricks.as_strided(P, (hh, hw), (uvs, ups))

    i420 = np.concatenate([np.ascontiguousarray(Yp).ravel(), np.ascontiguousarray(plane(U)).ravel(),
                           np.ascontiguousarray(plane(V)).ravel()])
    return cv2.cvtColor(i420.reshape(h * 3 // 2, w), cv2.COLOR_YUV2BGR_I420)


def feed(t, y, u, v, w, h, ys, uvs, ups):
    if _live is None:
        start()
    t0 = time.time()
    f = _bgr(y, u, v, int(w), int(h), int(ys), int(uvs), int(ups))
    if f.shape[0] > f.shape[1]:
        f = cv2.rotate(f, cv2.ROTATE_90_CLOCKWISE)   # 세로로 들어오면 가로로(영상과 같은 방향)
    _live.feed(float(t), f)
    _stat["frames"] += 1
    _stat["ms"] += (time.time() - t0) * 1000
    return len(_live.best().moves)


def moves():
    return 0 if _live is None else len(_live.best().moves)


def sgf(final=False):
    return "" if _live is None else _live.sgf(final=bool(final))


def stats():
    n = max(1, _stat["frames"])
    return "frames=%d avg_ms=%.0f based=%s" % (_stat["frames"], _stat["ms"] / n, None if _live is None else _live.based)


def selftest(folder, rate=2.0):
    """개발용 자가 시험(12-12): folder 의 f*.jpg 를 차례로(파일 이름의 초) 넣고 기보·속도를 돌려준다.
    adb 로 사진을 넣고 앱을 rec_selftest 값과 함께 켜면 MainActivity 가 부른다. 결과는 logcat(RecSelfTest)."""
    names = sorted(n for n in os.listdir(folder) if n.endswith(".jpg"))
    start(rate)
    t0 = time.time()
    for n in names:
        f = cv2.imread(os.path.join(folder, n))
        t = float(n[1:-4]) / 1000.0
        a = time.time()
        _live.feed(t, f)
        _stat["frames"] += 1
        _stat["ms"] += (time.time() - a) * 1000
    s = _live.sgf(final=True)
    with open(os.path.join(folder, "result.sgf"), "w") as fh:
        fh.write(s)
    return "moves=%d %s total=%.0fs" % (len(_live.best().moves), stats(), time.time() - t0)
