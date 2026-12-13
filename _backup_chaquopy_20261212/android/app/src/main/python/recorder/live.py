"""실시간 기록기: 장면을 한 장씩 넣으면 그때까지의 기보를 돌려준다(12-12, 폰 이식).

harvest.py 의 영상 읽기 고리에서 "수 적기"에 닿는 부분만 그대로 옮겼다(학습 자료 모으기·검토 사진은 뺐다).
수를 적는 판단은 harvest 와 똑같아야 한다: live_check.py 로 같은 영상의 기보가 harvest 와 같은지 본다.
폰(Chaquopy)에서는 recorder.nn.RUNNER 에 안드로이드 모델 실행기를 꽂고 이 클래스를 쓴다.

    lv = Live(rate=2.0)            # 1초에 넣는 장 수(harvest 의 fps/step)
    lv.feed(t, bgr)                # t = 촬영 시작부터 초, bgr = 가로 영상 한 장
    lv.sgf()                       # 지금까지의 기보(대국 중이면 잠정)
"""
import os

import cv2
import numpy as np

from . import grid
from .rules import EMPTY, OCCLUDED
from .session2 import Session2
from .vision import warp


def _rot_tables():
    # harvest.py 와 같은 표: _ROT[k][i] = 판을 90도씩 k번 돌렸을 때 i번 칸에 오는 원래 칸
    one = [(18 - (i % 19)) * 19 + (i // 19) for i in range(361)]
    out = [list(range(361))]
    for _ in range(3):
        out.append([out[-1][j] for j in one])
    return out


class Live:
    def __init__(self, rate=2.0, model="stone_v4f"):
        self.model = model
        self.rate = rate
        ff = lambda sec: max(3, int(round(sec * rate)))
        self.frames_for = ff
        self.N_CALM, self.N_DARK, self.N_BACK, self.N_GONE, self.N_ALIEN = ff(0.5), ff(7.5), ff(0.5), ff(1.5), ff(20)
        self.sess = self._new()
        self.based = False
        self.pre_t = None
        self.pre_H, self.pre_w, self.calm_b, self.pre_n = None, None, 0, 0
        self.calm = 0
        self.prev_small = None
        self.held = []
        self.gone = self.dark = self.alien = 0
        self.used = 0

    def _new(self):
        from .reader3 import Reader3
        return Session2(reader=Reader3(os.path.join("model", self.model + ".pt")))

    def _hold_or_drop(self):
        r = self.sess.rec
        if len(r.moves) >= 30 or sum(v != EMPTY for v in r.board) >= 30:
            self.held.append({"rec": r, "back": 0})
            if len(self.held) > 4:
                self.held.pop(0)

    def feed(self, t, frame):
        """한 장 넣는다. t 는 초(harvest 의 n/fps 와 같은 뜻)."""
        if not self.based:
            small = cv2.resize(cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY), (160, 90), interpolation=cv2.INTER_AREA).astype(np.float32)
            self.calm = self.calm + 1 if self.prev_small is not None and float(np.abs(small - self.prev_small).mean()) < 1.0 else 0
            self.prev_small = small
            self.pre_n += 1
            if (self.pre_H is None and self.pre_n % 2 == 0) or self.pre_n % 20 == 0:
                self.pre_H, self.pre_w, self.calm_b = grid.locate(frame)[0], None, 0
                if self.pre_H is not None and self.pre_t is None:
                    self.pre_t = t
            if self.pre_H is not None:
                wg = cv2.resize(cv2.cvtColor(warp(frame, self.pre_H), cv2.COLOR_BGR2GRAY), (96, 96),
                                interpolation=cv2.INTER_AREA).astype(np.float32)
                self.calm_b = self.calm_b + 1 if self.pre_w is not None and float(np.abs(wg - self.pre_w).mean()) < 1.5 else 0
                self.pre_w = wg
            if self.calm >= self.N_CALM or self.calm_b >= self.N_CALM or (
                    self.pre_H is not None and self.pre_t is not None and t - self.pre_t >= 3.0):
                self.based = self.sess.set_base([frame])
                self.calm = self.calm_b = 0
                self.pre_H = None
            return
        sess = self.sess
        obs, w = sess.process(t, frame)
        self.used += 1
        if sess.blind:
            self.dark += 1
            if self.dark >= (self.frames_for(float(os.environ.get('RECORD_DARK_SEC') or 45))
                             if sum(v != EMPTY for v in sess.rec.board) >= 30 else self.N_DARK):
                self._hold_or_drop()
                self.sess, self.based, self.gone, self.dark = self._new(), False, 0, 0
            return
        self.dark = 0
        hit = None
        for h in self.held:
            hb = h["rec"].board
            hs = [i for i in range(361) if hb[i] != EMPTY]
            ok_rot = None
            for k in range(4):
                o = obs if k == 0 else [obs[j] for j in _ROT[k]]
                seen = [i for i in hs if o[i] != OCCLUDED]
                same = sum(1 for i in seen if o[i] == hb[i])
                if len(seen) >= 0.7 * len(hs) and same >= 0.9 * len(seen):
                    ok_rot = k
                    break
            h["back"] = h["back"] + 1 if ok_rot is not None else 0
            h["rot"] = ok_rot
        rank = lambda r: (len(r.moves), sum(v != EMPTY for v in r.board))
        same_game = [h for h in self.held if h["back"] >= self.N_BACK]
        if same_game:
            best = max(same_game, key=lambda h: rank(h["rec"]))
            for h in same_game:
                self.held.remove(h)
            hit = best if rank(best["rec"]) > rank(sess.rec) else None
        if hit:
            if hit.get("rot"):
                hb = hit["rec"].board
                best_h, best_s = sess.H, -1
                for cand in grid.rotations(sess.H):
                    sess.reader.set_view(cand, frame.shape)
                    o = sess.reader.classify(warp(frame, cand), None)
                    s = sum(1 for i in range(361) if hb[i] != EMPTY and o[i] == hb[i])
                    if s > best_s:
                        best_h, best_s = cand, s
                sess.H = best_h
                sess.reader.set_view(sess.H, frame.shape)
                sess.reader.rebase(warp(frame, sess.H), hb)
            sess.rec = hit["rec"]
            self.gone = 0
            return
        stones = [i for i in range(361) if sess.rec.board[i] != EMPTY]
        contra = sum(1 for i in stones if obs[i] != OCCLUDED and obs[i] != sess.rec.board[i])
        differ = sum(1 for i in range(361) if obs[i] != OCCLUDED and obs[i] != sess.rec.board[i])
        other_game = len(stones) >= 6 and differ >= 40 and contra >= max(6, 0.25 * len(stones))
        if len(stones) >= 6 and (sum(obs[i] == EMPTY for i in stones) >= 0.8 * len(stones) or other_game):
            self.gone += 1
        else:
            self.gone = 0
        self.alien = self.alien + 1 if len(stones) < 6 and differ >= 20 else 0
        if self.alien >= self.N_ALIEN:
            self.gone = self.N_GONE
            self.alien = 0
        if self.gone >= self.N_GONE:
            self._hold_or_drop()
            self.sess, self.based, self.gone = self._new(), False, 0

    def best(self):
        """지금 가장 긴 기록(붙들어 둔 판 포함)."""
        recs = [h["rec"] for h in self.held] + [self.sess.rec]
        return max(recs, key=lambda r: len(r.moves))

    def moves_count(self):
        return len(self.best().moves)

    def sgf(self, final=False):
        """지금까지의 기보. final=True 면 못 본 수 채우기까지 한다(harvest 의 저장과 같음)."""
        import copy
        from .postfix import fill_unseen
        from .sgfout import sgf
        r = self.best()
        moves = list(r.moves)
        if final:
            moves, _ = fill_unseen(copy.copy(moves), r.setup_board)
        return sgf(moves, r.setup, r.setup_board)


_ROT = _rot_tables()
