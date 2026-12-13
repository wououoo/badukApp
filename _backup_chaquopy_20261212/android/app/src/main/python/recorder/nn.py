"""모델 실행을 한 곳으로 모은다(12-12, 폰 이식).

RECORD_NN 이 없으면 원래대로 PyTorch(.pt)를 쓴다. RECORD_NN=onnx 면 model/mobile/*.onnx 를 onnxruntime 으로 돌린다.
폰(Chaquopy)에서는 RUNNER 에 안드로이드 쪽 실행기를 꽂는다: RUNNER(name, x float32 배열) -> 결과 배열.
"""
import os

import numpy as np

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUNNER = None          # 폰에서 꽂는 실행기
_sess = {}


def mode():
    return "runner" if RUNNER is not None else os.environ.get("RECORD_NN", "torch")


def run(name, x):
    """name = 'stone_v4f' | 'corner_v1_h8', x = float32 NCHW. 모델의 날 출력(softmax 전)을 돌려준다."""
    x = np.ascontiguousarray(x, dtype=np.float32)
    if RUNNER is not None:
        return np.asarray(RUNNER(name, x), dtype=np.float32)
    s = _sess.get(name)
    if s is None:
        import onnxruntime as ort
        s = _sess[name] = ort.InferenceSession(os.path.join(HERE, "model", "mobile", name + ".onnx"),
                                               providers=["CPUExecutionProvider"])
    return s.run(None, {"x": x})[0]


def softmax(a):
    a = a - a.max(1, keepdims=True)
    e = np.exp(a)
    return e / e.sum(1, keepdims=True)
