"""학습한 모델로 읽는 판독기. train.py 가 만든 model/stone.pt 를 쓴다.

움직임 판단과 카메라 자세는 reader2 것을 그대로 쓰고, 칸이 빈칸/흑/백/가려짐 가운데 무엇인지만 모델이 정한다.
모델이 자신 없어 하는 칸(가장 높은 확률이 min_conf 미만)은 가려짐으로 둔다: 틀린 수를 적는 것보다 기다리는 쪽이 낫다.
"""
import os

import cv2
import numpy as np
try:
    import torch
except ImportError:      # 폰: torch 없이 nn.run 으로 돌린다
    torch = None

from . import nn

from .reader2 import Reader2, _XS, _YS
from .rules import OCCLUDED

P, CROP = 20, 34
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


class Reader3(Reader2):
    def __init__(self, path=None, min_conf=0.7, device=None, fallback=False, **kw):
        super().__init__(**kw)
        self.min_conf = min_conf
        self.fallback = fallback
        self.net2 = None
        self.dev = 'cpu'
        if nn.mode() != 'torch':
            # ONNX/폰: 모델 이름만 기억한다(파일 이름에서 확장자 뺀 것)
            self.nn_name = os.path.splitext(os.path.basename(path or 'stone.pt'))[0]
            return
        self.nn_name = None
        from train import StoneNet
        self.net = StoneNet()
        self.net.load_state_dict(torch.load(path or os.path.join(HERE, "model", "stone.pt"), map_location="cpu"))
        self.net.eval()
        # 둘째 모델(RECORD_MODEL2): 두 모델이 다르게 읽은 칸은 "모름"으로 둔다. 한쪽만 틀리는 칸을 막는다
        self.net2 = None
        m2 = os.environ.get("RECORD_MODEL2")
        if m2:
            self.net2 = StoneNet()
            self.net2.load_state_dict(torch.load(m2, map_location="cpu"))
            self.net2.eval()
        # GPU 가 있으면 쓴다: 361칸 판독이 CPU 한 줄기로 365ms, GPU 로 2ms (12-09 실측)
        self.dev = device or ("cuda" if torch.cuda.is_available() else "cpu")
        self.net.to(self.dev)
        if self.net2 is not None:
            self.net2.to(self.dev)
        self.min_conf = min_conf
        self.fallback = fallback
        torch.set_num_threads(max(1, min(4, os.cpu_count() or 1)))

    def _net(self, warped):
        o = P - CROP // 2
        pad = cv2.copyMakeBorder(warped, P, P, P, P, cv2.BORDER_REPLICATE)
        # 비스듬히 찍으면 돌 윗면이 교차점에서 밀려 보인다(판 각도에 따라, 칸마다 다르게). 그 자리를 본다(stone_offsets)
        xs, ys = _XS, _YS
        off = getattr(self, "off", None)
        if off is not None and os.environ.get("RECORD_HEIGHT"):      # 보정 자리로 학습한 모델에서만 켠다
            off = off * float(os.environ.get("RECORD_HEIGHT_K", "1"))   # 보정 크기 시험용(0.5 = 절반만 옮김)
            xs = np.clip(np.rint(_XS + off[:, 0]).astype(int), -o, warped.shape[1] - CROP + P - o)
            ys = np.clip(np.rint(_YS + off[:, 1]).astype(int), -o, warped.shape[0] - CROP + P - o)
        def crops(cx, cy):
            a = np.stack([pad[y + o:y + o + CROP, x + o:x + o + CROP] for x, y in zip(cx, cy)])
            a = (a.astype(np.float32) / 255.0).transpose(0, 3, 1, 2).copy()
            return a if self.nn_name else torch.from_numpy(a)
        x = crops(xs, ys)
        x2 = x
        if self.net2 is not None and off is not None and os.environ.get("RECORD_MODEL2_HEIGHT"):
            # 둘째 모델이 "돌이 떠 보이는 자리"로 학습된 것이면 그 자리를 잘라 준다(첫째 모델은 교차점 그대로)
            x2 = crops(np.clip(np.rint(_XS + off[:, 0]).astype(int), -o, warped.shape[1] - CROP + P - o),
                       np.clip(np.rint(_YS + off[:, 1]).astype(int), -o, warped.shape[0] - CROP + P - o))
        if self.nn_name:
            pr, pr2 = nn.softmax(nn.run(self.nn_name, x)), None
        else:
          with torch.no_grad():
            pr = torch.softmax(self.net(x.to(self.dev)), 1).cpu().numpy()
            pr2 = torch.softmax(self.net2(x2.to(self.dev)), 1).cpu().numpy() if self.net2 is not None else None
        obs = pr.argmax(1).astype(np.uint8)
        obs[pr.max(1) < self.min_conf] = OCCLUDED
        if pr2 is not None and os.environ.get("RECORD_MODEL2_MODE", "merge") == "merge":
            # 두 모델 합치기(칸마다): 세운 각도용(첫째)과 눕힌 각도용(둘째)은 서로 잘하는 곳이 다르다.
            #  둘 다 자신 있고 같다 → 그대로 / 하나만 자신 있다 → 그쪽 / 둘 다 자신 있는데 다르다 → 모름(틀린 확정을 막는다)
            #  둘 다 자신 없다 → 칸 위치로 무게를 둔 평균: 먼 쪽(돌이 많이 떠 보이는 칸)일수록 둘째를 믿는다
            c1, c2 = pr.max(1) >= self.min_conf, pr2.max(1) >= self.min_conf
            o1, o2 = pr.argmax(1), pr2.argmax(1)
            far = np.zeros(361, np.float32)
            if off is not None:
                n = np.linalg.norm(off, axis=1)
                far = n / max(1e-6, float(n.max())) if n.max() > 1 else far
            w = (0.5 + 0.4 * far)[:, None]
            pm = (1 - w) * pr + w * pr2
            om = pm.argmax(1)
            out = np.where(c1 & c2 & (o1 == o2), o1,
                  np.where(c1 & ~c2, o1,
                  np.where(c2 & ~c1, o2,
                  np.where(c1 & c2, OCCLUDED,
                  np.where(pm.max(1) >= self.min_conf, om, OCCLUDED)))))
            obs = out.astype(np.uint8)
            pr = pm
        elif pr2 is not None:
            o2 = pr2.argmax(1)
            obs[(o2 != obs) | (pr2.max(1) < self.min_conf)] = OCCLUDED
            pr = (pr + pr2) / 2
        return obs, pr

    def peek(self, warped):
        """이 편 그림을 모델로만 읽어 본다. 판독기의 상태(직전 장, 기준)는 건드리지 않는다:
        "이 자리가 판이 맞는가"를 기록과 견줘 볼 때 쓴다."""
        return tuple(int(v) for v in self._net(warped)[0])

    def classify(self, warped, board=None):
        rule = super().classify(warped, board)      # 움직임(Mo)과 기준 따라가기에 쓰는 값들 + 규칙 판독
        obs, pr = self._net(warped)
        if self.fallback:
            # 모델이 자신 없어 하는 칸은 규칙 판독에 묻는다. 처음 보는 판(밝은 판 위의 흰 돌, 흐린 영상)에서
            # 모델이 '모름'만 내고 한 수도 못 적는 일을 막는다. 이렇게 적힌 칸이 다음 학습의 어려운 자료가 된다.
            rule = np.array(rule, np.uint8)
            ask = (obs == OCCLUDED) & (rule != OCCLUDED) & (pr[:, 3] < 0.5)
            obs[ask] = rule[ask]
        obs[self.last["Mo"] > self.t_motion] = OCCLUDED
        if not os.environ.get("RECORD_NO_SOFT"):
            # 교차점에서 벗어나게 놓인 돌: 모델은 "가려짐"이라고 하지만(손처럼 낯선 모습) 빈칸일 가능성은 거의 없고
            # 한쪽 색일 가능성만 뚜렷하다. 손이라면 움직이거나 곧 치워진다. 그 모습 그대로 2초 넘게 가만히 있으면 돌로 읽는다.
            # (집에서 찍은 영상: 이렇게 안 읽힌 돌이 100개 중 6개, 그 돌 하나 때문에 차례와 따냄이 어긋나 기록이 멈췄다)
            stone = pr[:, 1] + pr[:, 2]
            col = np.where(pr[:, 1] >= pr[:, 2], 1, 2).astype(np.uint8)
            calm = self.last["Mo"] <= 0.5 * self.t_motion
            cand = ((obs == OCCLUDED) & (stone >= 0.3) & (pr[:, 0] <= 0.1 * stone)
                    & (np.maximum(pr[:, 1], pr[:, 2]) >= 4 * np.minimum(pr[:, 1], pr[:, 2])) & calm)
            # 빈칸도 마찬가지: "가려짐"이라지만 돌일 가능성은 거의 없고 빈칸 가능성만 뚜렷한 채 가만히 있는 칸
            # (따낸 돌을 들어낸 자리가 끝내 빈칸으로 안 읽히면, 패에서 같은 자리에 다시 둔 돌을 "아직 안 치운 돌"로 착각한다)
            empty = (obs == OCCLUDED) & (pr[:, 0] >= 0.3) & (stone <= 0.1 * pr[:, 0]) & calm
            col = np.where(empty, 0, col).astype(np.uint8)
            cand = cand | empty
            if getattr(self, "_soft_col", None) is None:
                self._soft_col, self._soft_run = np.zeros(361, np.uint8), np.zeros(361, np.int32)
            same = cand & (col == self._soft_col)
            self._soft_run = np.where(same, self._soft_run + 1, np.where(cand, 1, 0))
            self._soft_col = np.where(cand, col, 9).astype(np.uint8)
            take = cand & (self._soft_run >= 4)
            obs[take] = col[take]
            self.soft = getattr(self, "soft", 0) + int(take.sum())
        self.last["prob"] = pr
        return tuple(int(v) for v in obs)
