"""한 대국의 기록 흐름, 두 번째. 실제 영상에서 배운 것을 반영했다.

- 판의 위치는 줄(격자)로 맞춘다(grid.fit). 매 장 확인해 카메라가 조금씩 흐르는 것을 따라간다.
- 줄이 안 맞으면(카메라를 들었다 놨거나 크게 밀림) 판을 처음부터 다시 찾는다(grid.locate).
  네 귀를 사람이 찍지 않아도 된다.
- 돌 판독은 reader2(노출·그림자·돌 두께 반영).
"""
import os

import cv2
import numpy as np

from . import grid
from .engine import Recorder
from .reader2 import Reader2
from .rules import OCCLUDED, EMPTY, BLACK, WHITE
from .vision import homography, warp, M, S, _XS, _YS, SIZE as SIZE_


class Session2:
    def __init__(self, corners=None, reader=None):
        self.H = homography(corners).astype(np.float64) if corners else None
        self.reader = reader or Reader2()   # Reader3(학습 모델)을 넣을 수 있다
        self.rec = Recorder()
        self.rec.locate = self._locate
        self.rec.strength = self._strength
        self.n = 0
        self.miss = 0           # 연속으로 줄을 못 맞춘 장 수
        self.realigns = 0       # 판을 처음부터 다시 찾은 횟수
        self.drift = 0.0        # 흐름을 따라가며 고친 양의 합(px)
        self.blind = False      # 판의 위치를 모르는 상태: 이 동안 읽은 것은 기록에 넣지 않는다
        self.lost = False       # 오래 못 찾음
        self.can_track = True
        self._since_check = 0
        self._settle = 0
        self._ref = None        # 마지막으로 판이 잘 보인 장 (줄인 회색 그림, 줄인 비율, 그때의 H, 특징점)
        self.feat_relocs = 0    # 그 장과 지금 장을 맞대어(특징점) 판을 다시 찾은 횟수
        self.partial = False    # 판 일부가 화면 밖에 있다

    def _strength(self, cell, color):
        """지금 판독이 이 칸을 이 색 돌로 보는 확률(모델이 없으면 1)."""
        pr = getattr(self.reader, "last", None) and self.reader.last.get("prob")
        return 1.0 if pr is None else float(pr[cell][color])

    def _locate(self, color, board):
        """판독이 "모름"이라고 한 빈칸 가운데 이 색 돌일 가능성이 뚜렷한 곳을 가능성이 큰 순서로.
        (같은 색이 연달아 놓여 "못 본 수"를 적어야 할 때 엔진이 묻는다: 판 위에 남아 있는데 못 읽은 돌 찾기)"""
        pr = getattr(self.reader, "last", None) and self.reader.last.get("prob")
        if pr is None:
            return []
        pr = np.asarray(pr)
        p, q = pr[:, color], pr[:, 3 - color]
        idx = [i for i in range(361) if board[i] == EMPTY and p[i] >= 0.2 and pr[i, 0] <= 0.3 and p[i] >= 3 * q[i]]
        idx.sort(key=lambda i: -p[i])
        if len(idx) >= 2 and p[idx[0]] < 1.5 * p[idx[1]]:
            return []                        # 비슷한 후보가 여럿이면 찍지 않는다
        return idx[:1]

    # ── 기준 잡기 ──
    def set_base(self, frames):
        f = frames[-1]
        if self.H is None:
            H, conf = grid.locate(f)
            if H is None:
                return False
            self.H = H
        else:
            self._track(f, None)
        self.reader.set_view(self.H, f.shape)
        self.reader.set_base([warp(x, self.H) for x in frames])
        return True

    # ── 위치 ──
    def _track(self, frame, board):
        """줄로 조금씩 맞춘다. 맞았으면 True."""
        H = self.H
        moved_total = 0.0
        for _ in range(3):
            g = cv2.cvtColor(warp(frame, H), cv2.COLOR_BGR2GRAY)
            W, conf, moved = grid.fit(g, board)
            if W is None or conf < 0.4:
                return False
            if moved < 0.8:
                break
            H = np.linalg.inv(W) @ H
            moved_total += moved
        if not grid.in_frame(H, frame.shape) and self._agrees(frame, H) is not True:
            return False                # 화면 밖으로 나간 판은, 보이는 돌이 기록과 맞을 때만 받아들인다
        if moved_total > 0:
            # 고친 자리가 정말 판인지(한 칸 어긋나 붙지 않았는지) 확인하고 받아들인다
            if moved_total > 4 and not grid.good(grid.wide_gray(frame, H), board):
                return False
            self.H = H
            self.drift += moved_total
            self.reader.set_view(self.H, frame.shape)
        return True

    # ── 기록에 견줘 보기 ──
    @staticmethod
    def _vis(H, shape):
        """칸마다, 그 칸을 읽는 자리가 화면 안에 있는가."""
        h, w = shape[:2]
        Hi = np.linalg.inv(H)
        ok = np.ones(361, bool)
        d = S * 0.5
        for dx, dy in ((-d, -d), (d, -d), (d, d), (-d, d)):
            p = Hi @ np.stack([_XS + dx, _YS + dy, np.ones(361)])
            x, y = p[0] / p[2], p[1] / p[2]
            ok &= (p[2] > 0) == (p[2][180] > 0)
            ok &= (x > 2) & (x < w - 3) & (y > 2) & (y < h - 3)
        return ok

    def _agrees(self, frame, H):
        """이 자리에서 읽은 판이 적어 둔 기록과 맞는가. 기록이 적으면(돌 20개 미만) 판단하지 않는다(None).
        돌이 많이 놓인 판은 줄이 가려 줄로는 자리를 확인하기 어렵다. 그 대신 적어 둔 돌 자체가 가장 확실한 표지다:
        보이는 돌의 대부분이 기록과 같은 색으로 읽히면 그 자리가 맞다. 귀가 화면 밖으로 나가도 쓸 수 있다."""
        board = self.rec.board
        stones = [i for i in range(361) if board[i] != EMPTY]
        if len(stones) < 20 or not hasattr(self.reader, "peek") or os.environ.get("RECORD_NO_AGREE"):
            return None
        vis = self._vis(H, frame.shape)
        if vis.sum() < 0.5 * 361:
            return False
        obs = self.reader.peek(warp(frame, H))
        vs = [i for i in stones if vis[i]]
        seen = [i for i in vs if obs[i] != OCCLUDED]
        same = sum(1 for i in seen if obs[i] == board[i])
        # 기록에 없는 돌이 더 보이는 것은 흠이 아니다(못 보는 사이에 놓인 수). 자리가 한 줄이라도 어긋나면
        # 적어 둔 돌들이 같은 색으로 읽히지 않으므로 그것만으로 가려진다
        if os.environ.get('AGREE_DEBUG'): self._dbg('agree vs', len(vs), 'seen', len(seen), 'same', same)
        return bool(len(vs) >= 15 and len(seen) >= 0.6 * len(vs) and same >= float(os.environ.get('RECORD_AGREE', '0.92')) * len(seen))

    def _score(self, frame, H):
        """이 자리에서 읽은 돌이 기록과 얼마나 맞나: 같은 색 − 다른 것(보이는 기록 돌 기준)."""
        board = self.rec.board
        vis = self._vis(H, frame.shape)
        obs = self.reader.peek(warp(frame, H))
        sc = 0
        for i in range(361):
            if not vis[i] or obs[i] == OCCLUDED:
                continue
            if board[i] != EMPTY:
                sc += 1 if obs[i] == board[i] else -1
        return sc

    def _best_shift(self, frame, H):
        """판을 다시 찾은 자리가 한 칸 어긋났을 수 있다(카메라를 옮긴 집 영상: 한 칸 밀린 자리를 받아 기록이 멈췄다).
        상하좌우 한 칸씩 민 자리와 견줘 기록과 가장 잘 맞는 자리를 고른다."""
        if os.environ.get("RECORD_NO_SHIFT") or not hasattr(self.reader, "peek") or sum(1 for v in self.rec.board if v) < 20:
            return H
        best, best_s = H, self._score(frame, H)
        for dx, dy in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            T = np.array([[1, 0, dx * S], [0, 1, dy * S], [0, 0, 1]], np.float64)
            h = T @ H
            sc = self._score(frame, h)
            if sc > best_s + 5:
                best, best_s = h, sc
        if os.environ.get("RECORD_FINESHIFT"):   # 12-12 집2 그대로(95.9%) → 기본 꺼 둠
            # 반 칸 안쪽으로도 다듬는다(12-12 집2: 카메라가 움직인 뒤 다시 찾은 자리가 위로 0.4칸쯤 밀려 가장자리 쪽
            # 흑 O6·A6 이 빈칸으로 읽혔다 → 기록 판에서 지워지고, 그 돌이 있어야 되는 따냄(Q6 가 P5·P6)을 끝내 설명 못 함)
            base = best
            for fx in (-0.5, -0.25, 0.0, 0.25, 0.5):
                for fy in (-0.5, -0.25, 0.0, 0.25, 0.5):
                    if fx == 0 and fy == 0:
                        continue
                    T = np.array([[1, 0, fx * S], [0, 1, fy * S], [0, 0, 1]], np.float64)
                    h = T @ base
                    sc = self._score(frame, h)
                    if sc > best_s + 3:
                        best, best_s = h, sc
        if best is not H:
            self.shifts = getattr(self, "shifts", 0) + 1
        return best

    _sift = None

    def _feat(self, gray):
        if Session2._sift is None:
            Session2._sift = cv2.SIFT_create(nfeatures=3000)
        return Session2._sift.detectAndCompute(gray, None)

    def _remember(self, frame):
        """판이 잘 보인 장을 기억해 둔다(카메라가 움직인 뒤 이 장과 맞대어 판을 다시 찾는다)."""
        g = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        sc = 960.0 / max(g.shape)
        if sc < 1:
            g = cv2.resize(g, None, fx=sc, fy=sc, interpolation=cv2.INTER_AREA)
        else:
            sc = 1.0
        self._ref = [g, sc, self.H.copy(), None]

    def _dbg(self, *x):
        import os
        if os.environ.get('RELOC_DEBUG'):
            print('    reloc', self.n, *x, flush=True)

    def _reloc_feat(self, frame):
        """카메라가 움직였다(거치대를 침, 폰을 들었다 놓음). 판이 잘 보이던 마지막 장과 지금 장을 특징점으로 맞대어
        그 사이의 움직임을 구하고, 옛 자리를 그만큼 옮긴다. 줄이나 네 귀가 안 보여도(돌이 꽉 찬 판, 귀가 잘린 화면) 된다.
        옮긴 자리에서 읽은 돌이 기록과 맞을 때만 받아들인다."""
        if self._ref is None:
            self._dbg('no ref')
            return False
        g0, sc, H0, f0 = self._ref
        if f0 is None:
            f0 = self._ref[3] = self._feat(g0)
        g = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
        if sc < 1:
            g = cv2.resize(g, None, fx=sc, fy=sc, interpolation=cv2.INTER_AREA)
        k1, d1 = self._feat(g)
        k0, d0 = f0
        if d0 is None or d1 is None or len(k0) < 30 or len(k1) < 30:
            return False
        pairs = cv2.BFMatcher(cv2.NORM_L2).knnMatch(d0, d1, k=2)
        good = [a for a, b in (p for p in pairs if len(p) == 2) if a.distance < 0.75 * b.distance]
        if len(good) < 25:
            self._dbg('few matches', len(good))
            return False
        src = np.float32([k0[m.queryIdx].pt for m in good]) / sc
        dst = np.float32([k1[m.trainIdx].pt for m in good]) / sc
        F, inl = cv2.findHomography(src, dst, cv2.RANSAC, 4.0)
        # 12-12 집2: 1115초 inl 27 로 받아들인 자리가 어긋나, 그 뒤 inl 500~700 인 바른 맞춤이 전부 '기록과 안 맞음'으로 버려졌다
        if F is None or int(inl.sum()) < int(os.environ.get('RECORD_RELOC_MININL', '20')):
            self._dbg('few inliers', len(good))
            return False
        # 판이 거의 안 보이는 장면에서는 구한 변환이 뒤집히지 않는 꼴일 수 있다(바둑TV 두 영상이 여기서 멈췄다)
        try:
            H = H0 @ np.linalg.inv(F)
            if abs(H[2, 2]) < 1e-9 or abs(np.linalg.det(H)) < 1e-12:
                return False
            H = H / H[2, 2]
            np.linalg.inv(H)
        except np.linalg.LinAlgError:
            return False
        if self._agrees(frame, H) is not True:
            # 판 밖의 것(탁자 무늬)에 끌려 조금 어긋났을 수 있다. 줄로 한 번 다듬어 본다
            W, conf, moved = grid.fit(cv2.cvtColor(warp(frame, H), cv2.COLOR_BGR2GRAY), self.rec.board)
            if W is None or conf < 0.4:
                self._dbg('disagree, fit failed; inl', int(inl.sum()), 'agree', self._agrees(frame, H))
                return False
            H = np.linalg.inv(W) @ H
            if self._agrees(frame, H) is not True:
                self._dbg('disagree after fit; inl', int(inl.sum()))
                return False
        self._dbg('OK inl', int(inl.sum()))
        self.H = self._best_shift(frame, H)
        self.reader.set_view(self.H, frame.shape)
        self.reader.rebase(warp(frame, self.H), self.rec.board)
        self.realigns += 1
        self.feat_relocs += 1
        self._settle = 2
        return True

    def _agree(self, frame, H):
        """이 자리에서 읽으면 기록과 얼마나 맞는가(맞은 돌 − 틀린 돌)."""
        r = Reader2()
        r.bL, r.bC, r.bK = self.reader.bL, self.reader.bC, self.reader.bK
        r.set_view(H, frame.shape)
        obs = r.classify(warp(frame, H), None)
        good = bad = 0
        for o, b in zip(obs, self.rec.board):
            if o == OCCLUDED:
                continue
            if b != EMPTY:
                good += o == b
                bad += o != b
            elif o != EMPTY:
                bad += 1
        return good - bad

    def _relocate(self, frame):
        H, conf = grid.locate(frame)
        if H is None:
            return False
        stones = sum(1 for v in self.rec.board if v)
        cands = grid.rotations(H)
        if stones >= 3:
            scores = [self._agree(frame, h) for h in cands]
            k = int(np.argmax(scores))
            if scores[k] < 0.5 * stones:        # 어느 방향으로도 기록과 안 맞는다: 다른 판이거나 잘못 찾았다
                return False
        else:
            # 돌이 거의 없으면 방향을 가릴 단서가 없다. 예전과 가장 가까운 방향으로 둔다
            old = np.linalg.inv(self.H) @ np.array([M, M, 1.0])
            old = old[:2] / old[2]
            d = []
            for h in cands:
                p = np.linalg.inv(h) @ np.array([M, M, 1.0])
                d.append(float(np.linalg.norm(p[:2] / p[2] - old)))
            k = int(np.argmin(d))
        self.H = self._best_shift(frame, cands[k])
        self.reader.set_view(self.H, frame.shape)
        self.reader.rebase(warp(frame, self.H), self.rec.board)
        self.realigns += 1
        self._settle = 2            # 다시 찾은 직후 몇 장은 기록에 넣지 않고 지켜본다
        return True

    # ── 차이 덩어리로 새 돌 자리 채우기 (RECORD_BLOB, 시험 중) ──
    def _still_guard(self, w, obs):
        """돌을 놓으면 그 교차점 한가운데 그림이 바뀐다. 기록에 빈칸인 칸을 모델이 돌이라고 하는데, 그 칸 한가운데가
        마지막으로 빈칸이라고 읽혔을 때와 거의 같으면 "모름"으로 둔다.
        (새1 E7: 위아래 같은 색 돌이 비스듬한 각도에 밀려 보여 빈 교차점을 덮었고, 모델이 그 사이를 흑으로 읽어
         실제로 없는 돌을 적었다. 그 칸 그림은 돌이 놓인 적이 없으니 처음부터 그대로였다.)"""
        from .vision import S, _XS, _YS
        g = cv2.cvtColor(w, cv2.COLOR_BGR2GRAY).astype(np.int16)
        r = max(3, int(S * 0.18))
        cur = np.array([g[y - r:y + r + 1, x - r:x + r + 1].mean() for x, y in zip(_XS, _YS)], np.float32)
        ref = getattr(self, "_still_ref", None)
        if ref is None:
            ref = self._still_ref = np.full(361, np.nan, np.float32)
        board = self.rec.board
        thr = float(os.environ.get("RECORD_STILL_THR", "14"))
        out = list(obs)
        for i, o in enumerate(obs):
            if board[i] != EMPTY:
                ref[i] = np.nan              # 돌이 있는 칸: 그 돌이 따내지면 새로 잰다
                continue
            if o == EMPTY:
                ref[i] = cur[i]              # 빈칸으로 읽힌 마지막 그림(조명이 천천히 바뀌어도 따라간다)
            elif o != OCCLUDED and not np.isnan(ref[i]) and abs(cur[i] - ref[i]) < thr:
                out[i] = OCCLUDED
                self.still_n = getattr(self, "still_n", 0) + 1
        return tuple(out)

    def _blob_fill(self, w, obs):
        """눕혀 찍으면 먼 쪽 돌이 두 줄 사이에 떠 보여 모델이 '모름'이라 한다. 조용한 화면끼리의 차이에서 새 돌 덩어리를 찾고,
        판 각도로 계산한 '돌이 보이는 자리'(reader.off)에 가장 가까운 교차점에 놓는다. 모델이 모름이라 한 칸만 채운다."""
        # 3) 세워 찍은 판(기본 48도 이상)은 지금 방식으로 잘 읽힌다: 건드리지 않는다
        if getattr(self.reader, "elev", 90.0) >= float(os.environ.get("RECORD_BLOB_ELEV", "48")):
            return obs
        g = cv2.GaussianBlur(cv2.cvtColor(w, cv2.COLOR_BGR2GRAY), (5, 5), 0).astype(np.int16)
        st = getattr(self, "_bst", None)
        if st is None:
            st = self._bst = {"prev": None, "calm": 0, "base": None, "fill": {}}
        if st["prev"] is not None and st["prev"].shape == g.shape and np.abs(g - st["prev"]).mean() < 2.5:
            st["calm"] += 1
        else:
            st["calm"] = 0
        st["prev"] = g
        fill = st["fill"]
        if st["calm"] == 2:
            if st["base"] is not None and st["base"].shape == g.shape:
                d = g - st["base"]
                mask = cv2.morphologyEx((np.abs(d) > 35).astype(np.uint8), cv2.MORPH_OPEN, np.ones((5, 5), np.uint8))
                k, lab, stt, cen = cv2.connectedComponentsWithStats(mask)
                off = getattr(self.reader, "off", None)
                off = np.zeros((361, 2), np.float32) if off is None else off
                px, py = _XS + off[:, 0], _YS + off[:, 1]
                a0 = np.pi * (0.45 * S) ** 2
                mo = (getattr(self.reader, "last", None) or {}).get("Mo")
                for j in range(1, k):
                    area = stt[j, cv2.CC_STAT_AREA]
                    bw, bh = stt[j, cv2.CC_STAT_WIDTH], stt[j, cv2.CC_STAT_HEIGHT]
                    if not (0.35 * a0 < area < 2.2 * a0):
                        continue
                    # 2) 돌은 둥근 덩어리다: 길쭉하거나(그림자·팔 끝) 속이 빈 것은 거른다
                    if not os.environ.get("RECORD_BLOB_NOSHAPE") and (not (0.5 <= bw / max(1, bh) <= 2.0) or area < 0.5 * bw * bh):
                        continue
                    dist = np.hypot(px - cen[j][0], py - cen[j][1])
                    i = int(np.argmin(dist))
                    if dist[i] > 0.45 * S:
                        continue                # 교차점에서 먼 덩어리: 떨어뜨린 돌·물건
                    if not os.environ.get("RECORD_BLOB_NOMO") and mo is not None and mo[i] > 0.5 * self.reader.t_motion:
                        continue                # 아직 움직임이 있는 칸(손이 막 빠짐)
                    sign = float(np.median(d[lab == j]))
                    if self.rec.board[i] != EMPTY or i in fill:
                        fill.pop(i, None)       # 있던 돌이 바뀜(따냄 등): 채운 것을 거둔다
                        continue
                    fill[i] = BLACK if sign < 0 else WHITE
                    # 1) 덩어리 중심 바로 밑 교차점(각도 보정 없이) = 모델이 돌을 잘못 붙였을 칸.
                    # 그 칸이 기록엔 비어 있는데 모델이 같은 색 돌로 읽으면, 한 칸 위로 잘못 읽은 것이다
                    j0 = int(np.argmin(np.hypot(_XS - cen[j][0], _YS - cen[j][1])))
                    if j0 != i and self.rec.board[j0] == EMPTY and not os.environ.get("RECORD_BLOB_NOSWAP"):
                        st.setdefault("wrong", {})[j0] = i
            st["base"] = g
        wrong = st.setdefault("wrong", {})
        for i in list(fill):
            if self.rec.board[i] != EMPTY:
                del fill[i]                     # 기록에 들어갔다
        for j0, i in list(wrong.items()):
            if i not in fill or self.rec.board[j0] != EMPTY:
                del wrong[j0]
        if not fill:
            return obs
        o2 = list(obs)
        for j0, i in wrong.items():
            # 위아래 한 칸 다툼: 모델이 j0 에 같은 색 돌, 덩어리는 i → 덩어리를 따른다
            if o2[j0] == fill[i] and o2[i] in (EMPTY, OCCLUDED):
                o2[j0], o2[i] = EMPTY, fill[i]
        return tuple(fill.get(i, o) if o == OCCLUDED else o for i, o in enumerate(o2))

    # ── 한 장 ──
    def process(self, t, frame):
        try:
            return self._process(t, frame)
        except np.linalg.LinAlgError:
            # 계산이 안 되는 장면(판이 화면에서 사라진 순간 등)은 그 장면만 못 본 것으로 넘긴다. 기록 전체를 멈추지 않는다
            self.blind = True
            self.miss += 1
            return tuple([OCCLUDED] * 361), np.zeros((SIZE_, SIZE_, 3), np.uint8)

    def _process(self, t, frame):
        self.n += 1
        board = self.rec.board
        ok = self._track(frame, board)
        self._since_check += 1
        if ok and self._since_check >= 15:
            self._since_check = 0
            ok = grid.good(grid.wide_gray(frame, self.H), board) or self._agrees(frame, self.H) is True
        elif not ok and self._agrees(frame, self.H) is True:
            ok = True                   # 줄은 못 맞췄지만(돌이 꽉 찬 판) 돌이 기록과 맞는다: 자리는 그대로다
        if ok:
            self.miss = 0
        else:
            self.miss += 1
            # 한두 장은 손이 가린 것일 수 있다. 이어지면 판을 다시 찾는다
            if self.miss >= 2 and (self._relocate(frame) or (self.miss % 2 == 0 and self._reloc_feat(frame))):
                self.miss = 0
                ok = True
        if (ok and os.environ.get("RECORD_STUCKSHIFT") and getattr(self.rec, "_state", "") == "disturbed"
                and getattr(self.rec, "_stuck", 0) % 20 == 10):
            # 기록이 막혀 있다: 줄 맞추기로 따라간 자리가 조금 어긋났을 수 있다(12-12 집2 1115초 카메라가 움직인 뒤
            # 가장자리 흑 A6·O6 이 빈칸으로 읽혀 30초 넘게 막힘). 다시 찾기와 같은 방법으로 자리를 다듬어 본다
            H2 = self._best_shift(frame, self.H)
            if H2 is not self.H:
                self.H = H2
                self.reader.set_view(self.H, frame.shape)
                self.stuck_shifts = getattr(self, "stuck_shifts", 0) + 1
                if os.environ.get("RELOC_DEBUG"): print("    stuck shift", round(t, 1), flush=True)
        w = warp(frame, self.H)
        obs = self.reader.classify(w, board)
        vis = self._vis(self.H, frame.shape)
        self.partial = not bool(vis.all())
        if self.partial:
            obs = tuple(o if v else OCCLUDED for o, v in zip(obs, vis))     # 화면 밖의 칸은 안 보이는 칸이다
        if ok and not self._settle and self.n % 4 == 0 and sum(1 for o in obs if o == OCCLUDED) < 60:
            self._remember(frame)
        if ok and self._settle:
            self._settle -= 1
            ok = False
        self.blind = not ok
        self.lost = self.miss >= 10
        if self.blind:
            return obs, w
        if os.environ.get("RECORD_BLOB"):
            obs = self._blob_fill(w, obs)
        if os.environ.get("RECORD_STILL"):     # 12-11 시험: 집1 137수에서 멈춤·집2 78.8%, 새1 가짜 돌도 못 막음 → 기본 꺼 둠
            obs = self._still_guard(w, obs)
        self.rec.feed(t, obs)
        self.reader.adapt(obs, self.rec.board)
        return obs, w
