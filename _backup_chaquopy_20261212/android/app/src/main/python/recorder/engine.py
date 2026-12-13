"""수 판정기: 카메라가 읽은 판(관찰)의 흐름에서 기보를 뽑는다.

원칙
- 이미 확정한 기보가 기준이다. 관찰이 기준과 다를 때 수로 인정하는 것은
  "합법적인 수(들)로 설명되는 차이"뿐이다. 나머지는 흐트러짐으로 보고 적지 않는다.
- 과정은 보지 않고 결과만 본다. 같은 해석이 K장 연속으로 나올 때만 확정한다.
- 마지막 수는 다음 수가 확정될 때까지 고칠 수 있다(잘못 놓고 다시 놓기).
- 따낸 돌을 아직 치우지 않은 상태를 허용한다(치울 때까지 그 칸은 빈칸으로 본다).
"""
import os as _os

from .rules import EMPTY, BLACK, WHITE, OCCLUDED, other, play


class Move:
    __slots__ = ("color", "at", "t", "estimated", "amended", "edit", "lo", "hi", "guess", "shot", "p")

    def __init__(self, color, at, t, estimated=False):
        self.color, self.at, self.t = color, at, t
        self.estimated = estimated  # 순서를 추정으로 정한 수
        self.amended = False        # 다시 놓아서 고친 수
        self.lo = self.hi = t       # 이 돌이 놓인 때의 범위: 마지막으로 빈칸으로 보인 때 ~ 처음 돌로 보인 때
        self.p = 1.0                # 적을 때 판독이 이 돌을 얼마나 확신했나(0~1)
        self.shot = None            # 이 수를 적은 순간의 사진(검토 화면용)
        self.guess = False          # 못 본 수의 자리를 추정으로 채웠다
        self.edit = None            # 판을 손으로 고친 곳이면 (없앤 칸, 흑이 된 칸, 백이 된 칸)


class Recorder:
    def __init__(self, stable=3, max_gap=6, max_jump=12, patience=25, max_back=5):
        self.K = stable          # 같은 해석이 몇 장 연속이어야 확정하는가
        self.max_gap = max_gap   # 한 번에 설명을 시도하는 최대 수 개수
        self.board = tuple([EMPTY] * 361)
        self.turn = BLACK
        self.ko = None
        self.moves = []
        self.linger = {}         # 따냈지만 아직 판에 남아 있는 돌
        self._filt = [EMPTY] * 361   # 칸마다 안정된 값
        self._cand = [EMPTY] * 361
        self._cnt = [0] * 361
        self._seen_t = [0.0] * 361   # 칸마다 지금 후보 값이 처음 보인 시각: 한꺼번에 확정되는 돌들의 앞뒤를 가린다
        self._last_t = [-1e9] * 361  # 그 후보 값이 마지막으로 보인 시각
        self._other_t = [-1e9] * 361 # 후보와 다른 값(가림 말고)으로 마지막으로 보인 시각
        self._empty_t = [0.0] * 361  # 칸마다 마지막으로 빈칸으로 보인 시각(그 뒤에 놓였다는 것만은 확실하다)
        self.resorts = 0             # 가려져 늦게 드러난 돌 때문에 이미 적은 수들의 순서를 다시 정한 횟수
        self._now = 0.0
        self.max_jump = max_jump     # 한 장에서 이보다 많은 칸이 달라지면 흔들린 장으로 본다
        self.patience = patience     # 설명 안 되는 상태가 이만큼 이어지면 지난 수를 되짚는다
        self.max_back = max_back     # 되짚는 최대 수 개수
        self._hist = []              # 수마다 그 직전 상태 (board, turn, ko, linger)
        self.choose = None           # 순서가 여럿일 때 고르는 함수(order.KataOrder.choose). 없으면 첫 번째
        self.choose_failed = 0
        self.strength = None         # (칸, 색) → 지금 판독이 그 칸을 그 색 돌로 보는 확률(session2)
        self.phantoms = 0            # 헛읽은 돌을 제때로 옮긴 횟수
        self.locate = None           # 못 읽은 돌이 있을 만한 빈칸을 돌려주는 함수(session2 가 판독 확률로 답한다)
        self.prior = None            # 다음 수의 첫눈 확률(order.KataOrder.prior). 긴 구간을 이을 때 쓴다
        self.bulks = 0               # 긴 구간을 한꺼번에 이은 횟수
        self.skips = 0               # "못 본 수가 하나 있다"고 보고 차례를 바로잡은 횟수
        self.setup = []              # 시작할 때 이미 놓여 있던 돌(접바둑의 깔아 둔 돌, 또는 도중에 켠 경우의 판)
        self.turn_unknown = False    # 도중에 켜서 누구 차례인지 모르는 상태
        self.setup_board = None      # 시작 판(색 포함)
        self._shake_run, self._shake_obs = 0, None
        self._state = "same"
        self._stuck = 0
        self.disturbed_frames = 0
        self.shaken_frames = 0
        self.rewinds = 0
        self.edits = 0               # 규칙으로 설명 안 되는 판을 "손으로 고친 판"으로 받아들인 횟수
        self._edit_idx = -1          # 마지막으로 판을 고친 기록의 번째(그 앞으로는 되짚지 않는다)
        self._edit_board = None      # 그때의 판: 카타고에는 여기서부터의 수만 알려 준다
        self._changed_t = 0.0        # 안정된 판이 마지막으로 달라진 시각

    # ---- 관찰 정리 ----
    def _settle(self, obs):
        """칸마다 따로 안정시킨다. 새 값이 K장 연속으로 보여야 그 칸의 값이 바뀐다.
        가려진 칸은 직전 값을 그대로 둔다. 한두 장의 오독은 여기서 사라진다."""
        far = sum(1 for v, f in zip(obs, self._filt) if v != OCCLUDED and v != f)
        if far > self.max_jump and (self.moves or self.setup):   # 아직 아무것도 안 적었으면 도중에 켠 것일 수 있다
            # 판을 쳤거나 화면이 흔들린 장: 한 수로는 이만큼 달라지지 않는다. 읽지 않고 버린다.
            # 다만 똑같이 크게 달라진 모습이 오래 이어지면 흔들린 것이 아니라 그 사이에 여러 수가 놓인 것이다
            # (카메라가 오래 가려졌다가 돌아옴). 그때는 받아들인다.
            self._shake_run = self._shake_run + 1 if obs == self._shake_obs else 1
            self._shake_obs = obs
            if self._shake_run < 4 * self.K:
                self._cnt = [0] * 361
                self.shaken_frames += 1
                return False
        else:
            self._shake_run, self._shake_obs = 0, None
        changed = False
        for i, v in enumerate(obs):
            if v == EMPTY:
                self._empty_t[i] = self._now
            if v == OCCLUDED or v == self._filt[i]:
                if v != OCCLUDED:
                    self._other_t[i] = self._now     # 후보와 다른 값(예: 빈칸)으로 보였다
                self._cnt[i] = 0
                continue
            if v == self._cand[i]:
                # 한참(5초 넘게) 안 보이다 다시 보인 값은 새로 나타난 것으로 친다. 단 그 사이 가려져만 있었다면
                # (다른 값으로 보인 적이 없으면) 처음 본 시각을 지킨다: 새4 66수 N10 이 팔에 10초 가려졌다 다시 보이자
                # 시각이 지워져, 나중에 둔 5수와 한꺼번에 나타난 것으로 처리돼 순서가 뒤섞였다
                keep = not _os.environ.get("RECORD_NO_SEENKEEP") and self._other_t[i] <= self._last_t[i]
                if self._cnt[i] == 0 and self._now - self._last_t[i] > 5.0 and not keep:
                    self._seen_t[i] = self._now
                self._cnt[i] += 1
            else:
                self._cand[i], self._cnt[i] = v, 1
                self._seen_t[i] = self._now
            self._last_t[i] = self._now
            if self._cnt[i] >= self.K:
                self._filt[i], self._cnt[i] = v, 0
                changed = True
        return changed

    def _clean(self, linger=None, forget=True):
        """아직 안 치운 따낸 돌은 빈칸으로 본다. 빈칸으로 안정되면 치운 것으로 본다."""
        linger = self.linger if linger is None else linger
        o = list(self._filt)
        for cell in list(linger):
            if o[cell] == EMPTY:
                if forget:
                    del linger[cell]
            elif o[cell] == linger[cell]:
                o[cell] = EMPTY   # 따인 색 그대로 남아 있는 돌만 빈칸으로 본다
        return tuple(o)

    # ---- 차이를 수로 설명 ----
    @staticmethod
    def _diff(board, obs):
        added, other_diff = [], False
        for i, (b, o) in enumerate(zip(board, obs)):
            if o == OCCLUDED or o == b:
                continue
            if b == EMPTY:
                added.append(i)
            else:
                other_diff = True  # 있던 돌이 사라졌거나 색이 바뀜
        return added, other_diff

    @staticmethod
    def _fits(board, obs, captured):
        """수를 둔 뒤의 판이 관찰과 맞는가. 따낸 돌이 아직 남아 있는 것은 허용."""
        for i, (b, o) in enumerate(zip(board, obs)):
            if o == OCCLUDED or o == b:
                continue
            if b == EMPTY and i in captured:
                continue
            return False
        return True

    def _search(self, board, turn, ko, obs, added):
        """added의 돌들을 번갈아 둔 순서 가운데 관찰과 맞는 것을 모두 찾는다."""
        found = []

        def rec(b, t, k, rest, seq, caps):
            if len(found) > 8:
                return
            if not rest:
                if self._fits(b, obs, caps):
                    found.append((tuple(seq), b, t, k, frozenset(caps)))
                return
            for i in rest:
                if obs[i] != t:
                    continue
                r = play(b, i, t, k)
                if r is None:
                    continue
                nb, cap, nk = r
                if cap & set(seq):
                    continue  # 방금 둔 돌이 따인 경우는 여기서 다루지 않음
                rec(nb, other(t), nk, [x for x in rest if x != i], seq + [i], caps | cap)

        # 처음 보인 시각이 이른 돌부터 훑는다. 찾는 순서는 9개에서 멈추는데(6수면 순서가 36가지), 판 위치 순서로 훑으면
        # 보인 시각대로의 순서가 그 9개 안에 아예 안 들어간다(새4 66~71수: 시각은 정확했는데 다른 순서로 적힘)
        if not _os.environ.get("RECORD_NO_SEENORDER"):
            added = sorted(added, key=lambda i: self._seen_t[i])
        rec(board, turn, ko, added, [], set())
        return found

    def _inversions(self, seq, eps=0.3):
        """늦게 보인 돌이 앞에 놓인 쌍의 수(eps 초 안쪽 차이는 같은 때로 본다)."""
        return sum(1 for a in range(len(seq)) for b in range(a + 1, len(seq))
                   if self._seen_t[seq[a]] > self._seen_t[seq[b]] + eps)

    def _definite(self, seq):
        """순서 seq 가 어기는 "확실한 앞뒤"의 수. b 가 처음 돌로 보인 때에 a 의 자리가 아직 빈칸으로 보였다면
        b 가 확실히 먼저다(가려졌던 칸은 빈칸으로 보인 적이 없으므로 여기에 걸리지 않는다)."""
        return sum(1 for a in range(len(seq)) for b in range(a + 1, len(seq))
                   if self._seen_t[seq[b]] <= self._empty_t[seq[a]] - 0.4)

    def _unseen_at(self, board, color, seq, obs):
        """못 본 수의 자리를 찾는다. 그 돌은 지금 판에 없으므로, 뒤따른 수들(seq)에 따먹힌 자리여야 한다.
        후보가 하나면 그 자리, 여럿이면 카타고 첫눈 확률이 가장 높은 자리, 없으면 -1(자리 모름)."""
        cands = []
        for p in range(361):
            if board[p] != EMPTY or obs[p] not in (EMPTY, OCCLUDED):
                continue
            r = play(board, p, color, None)
            if r is None or r[1]:
                continue
            b, c, k, ok, caught = r[0], other(color), r[2], True, False
            for at in seq:
                r2 = play(b, at, c, k)
                if r2 is None:
                    ok = False
                    break
                b, cap, k = r2
                caught = caught or p in cap
                c = other(c)
            if ok and caught and self._fits(b, obs, set()):
                cands.append(p)
        if len(cands) == 1:
            return cands[0]
        if len(cands) > 1 and self.prior is not None:
            try:
                pol = self.prior(self.history())
                if pol is not None:
                    return max(cands, key=lambda i: pol[i])
            except Exception:
                self.choose_failed += 1
        return -1

    def _pick(self, found, moves, turn):
        """가능한 순서가 여럿이면 먼저 "돌이 처음 보인 시각"으로 가린다: 먼저 보인 돌이 먼저 둔 돌이다.
        시각으로 못 가리는 것(같은 장에 함께 나타남)만 choose(카타고 수순 추정)에 묻는다. 없거나 실패하면 첫 번째."""
        if len(found) > 1:
            inv = [self._inversions(f[0]) for f in found]
            found = [f for f, v in zip(found, inv) if v == min(inv)]
        if len(found) > 1 and self.choose is not None:
            try:
                k = self.choose(self.history(moves), turn, [f[0] for f in found])
                return found[k]
            except Exception:
                self.choose_failed += 1
        return found[0]

    def _explain(self, obs):
        if _os.environ.get("RECORD_SHADOW"):   # 시험 결과 새1이 200수에서 멈춤·새4 그대로 → 기본 꺼 둠(12-11)
            # 손 둘레(최근 3초 안에 손 2칸 안쪽이었던 칸)에서 "있던 돌이 사라짐"은 손 그림자로 본다(안 보임).
            # 진짜 따낸 돌은 수를 둘 때 규칙으로 함께 지워지니 영향이 없다. 새4 패싸움: 손 그림자 아래 P8·R8·A3 가
            # "사라짐"으로 읽혀 판이 설명 안 되고, 패 되따내기 앞의 수를 못 적어 40수가 꼬였다
            near_t = getattr(self, "_near_t", None)
            if near_t is not None:
                now = getattr(self, "_now", 0.0)
                obs = tuple(OCCLUDED if (b != EMPTY and o == EMPTY and now - near_t[i] <= 3.0) else o
                            for i, (b, o) in enumerate(zip(self.board, obs)))
        added, other_diff = self._diff(self.board, obs)
        if not added and not other_diff:
            return ("same",)
        if len(added) >= 2 and _os.environ.get("RECORD_SANDWICH"):
            # 위아래(카메라 쪽 축)가 같은 색 돌로 막힌 빈 칸은, 비스듬히 찍으면 두 돌이 밀려 보여 그 사이가 돌처럼 읽힌다
            # (새1 E7: 없는 흑돌이 다른 수들과 한꺼번에 적힘). 여러 수가 한꺼번에 보일 때는 이런 칸을 빼고 설명한다.
            # 혼자 생긴 경우(진짜로 사이를 메운 수)는 그대로 받는다.
            def sand(i):
                y = i // 19
                return (0 < y < 18 and obs[i] in (BLACK, WHITE)
                        and self.board[i - 19] == obs[i] and self.board[i + 19] == obs[i])
            sw = [i for i in added if sand(i)]
            if sw and len(sw) < len(added):
                obs = tuple(OCCLUDED if i in sw else o for i, o in enumerate(obs))
                added, other_diff = self._diff(self.board, obs)
        if self.turn_unknown and len(added) == 1 and obs[added[0]] in (BLACK, WHITE):
            self.turn, self.turn_unknown = obs[added[0]], False
        if added and len(added) <= self.max_gap:
            f = self._search(self.board, self.turn, self.ko, obs, added)
            if f and len(added) >= 2 and self.moves and not self.turn_unknown                     and not _os.environ.get("RECORD_NO_DEFINITE") and min(self._definite(x[0]) for x in f) > 0:
                # 규칙에 맞는 순서가 전부 "확실히 먼저 놓인 돌이 뒤"다(뒤의 돌 자리가 빈칸으로 보이던 때에 앞의 돌이 이미 있었다).
                # 차례가 하나 어긋난 것이다: 그사이에 못 본 수(읽히지 않은 돌)가 있었다. 자리를 몰라도 빈 수를 하나 적어
                # 차례를 맞춘다. 이렇게 하지 않으면 그 뒤가 둘씩 뒤바뀌어 적힌다(집 영상: 흑백이 20수 넘게 서로 바뀜).
                f2 = [x for x in self._search(self.board, other(self.turn), None, obs, added) if self._definite(x[0]) == 0]
                if f2:
                    return ("unseen", self._pick(f2, self.moves, other(self.turn)), len(f2) > 1)
            if f and len(added) >= 2 and self.moves and not self.turn_unknown                     and min(self._inversions(x[0], 1.0) for x in f) > 0:
                # 규칙에 맞는 순서가 전부 "나중에 보인 돌이 먼저"다. 차례를 하나 넘기면 본 순서대로 설명되는가:
                # 그렇다면 그 사이에 못 본 수가 있었던 것이다(순서를 뒤집어 적으면 그 뒤가 계속 한 박자씩 밀린다).
                f2 = [x for x in self._search(self.board, other(self.turn), None, obs, added)
                      if self._inversions(x[0], 1.0) == 0]
                if f2:
                    # 돌이 늦게 보인 것만으로는 부족하다(손이 머물거나 표시가 덮여 늦게 읽히는 돌이 있다).
                    # 못 본 수가 놓였다가 따먹힌 자리까지 찾아질 때만 받아들인다.
                    pick = self._pick(f2, self.moves, other(self.turn))
                    if self._unseen_at(self.board, self.turn, pick[0], obs) >= 0:
                        return ("unseen", pick, len(f2) > 1)
            if f:
                return ("move", self._pick(f, self.moves, self.turn), len(f) > 1)
        if self._hist:
            pb, pt, pk, _ = self._hist[-1]
            a2, _ = self._diff(pb, obs)
            if len(a2) == 1:
                f = self._search(pb, pt, pk, obs, a2)
                if f and self.moves[-1].at >= 0 and f[0][0][0] != self.moves[-1].at:
                    # 패 자리에서는 "방금 수 고치기"를 하지 않는다. 패는 같은 두 칸에서 따내고 되따내기를 되풀이해서,
                    # 되따낸 판이 "방금 수를 다른 데 둔 판"처럼 보인다(새4 A15·A16 패: 고치기가 앞 수를 덮어써 40수가 꼬임)
                    kc = getattr(self, "_kocells", {})
                    now = getattr(self, "_now", 0.0)
                    hot = lambda i: now - kc.get(i, -1e9) <= 120.0
                    if _os.environ.get("RECORD_NO_KOGUARD") or not (hot(self.moves[-1].at) or hot(f[0][0][0])):
                        return ("amend", f[0])
        return ("disturbed",)

    # ---- 한 장 받기 ----
    def feed(self, t, obs):
        self._now = t
        self._raw = obs
        self._occ_t = getattr(self, "_occ_t", 0.0)
        if sum(1 for v in obs if v == OCCLUDED) > 8:
            self._occ_t = t              # 손·팔이 판 위에 있다(가려진 칸이 많다)
        # 칸마다 "손 2칸 안쪽이었던 마지막 시각"(가려진 칸이 둘레에 3개 이상 = 손; 한두 개는 모델이 잠깐 자신 없는 칸)
        if not hasattr(self, "_near_t"):
            self._near_t = [-1e9] * 361
        occ = [i for i, v in enumerate(obs) if v == OCCLUDED]
        if len(occ) >= 3:
            cnt = [0] * 361
            for j in occ:
                jx, jy = j % 19, j // 19
                for yy in range(max(0, jy - 2), min(19, jy + 3)):
                    for xx in range(max(0, jx - 2), min(19, jx + 3)):
                        cnt[yy * 19 + xx] += 1
            for i in range(361):
                if cnt[i] >= 3:
                    self._near_t[i] = t
        _dd = _os.environ.get("DIFF_DEBUG")
        if _dd:
            t0, t1 = map(float, _dd.split(","))
            self._dd_n = getattr(self, "_dd_n", 0) + 1
            if t0 <= t <= t1 and self._dd_n % 4 == 0:
                from .rules import name as _nm
                new = [_nm(i) + "BW"[obs[i] - 1] for i in range(361) if self.board[i] == EMPTY and obs[i] in (1, 2)]
                gone = [_nm(i) for i in range(361) if self.board[i] != EMPTY and obs[i] == EMPTY]
                flip = [_nm(i) for i in range(361) if self.board[i] != EMPTY and obs[i] in (1, 2) and obs[i] != self.board[i]]
                print("    diff %.1f 수%d 상태 %s 막힘 %d 모름 %d 새 %s 사라짐 %s 색바뀜 %s" % (t, len(self.moves), self._state, getattr(self, "_stuck", 0),
                      sum(1 for v in obs if v == OCCLUDED), new[:8], gone[:8], flip[:5]), flush=True)
        changed = self._settle(obs)
        if changed:
            self._changed_t = t
        if not changed:
            if self._state == "disturbed":
                self.disturbed_frames += 1
                self._stuck += 1
                if self._stuck % self.patience == 0:
                    # 오래 막혀 있으면 더 멀리까지 되짚는다: 팔·손을 돌로 읽어 여러 수를 잘못 적은 경우
                    # (실제 영상에서 추정 6수를 한꺼번에 잘못 잇고 영영 못 돌아온 일이 있었다)
                    deep = self._stuck >= 4 * self.patience
                    (self._hidden_capture(t) or self._retract(t) or self._rewind(t, 40 if deep else self.max_back) or self._handicap()
                     or self._skip(t)
                     or (self._stuck >= 3 * self.patience and self._bulk(t))
                     or (self._stuck >= 2 * self.patience and self._resync(t, self._stuck >= 4 * self.patience)))
            return
        ex = self._explain(self._clean())
        self._state = ex[0]
        if ex[0] != "disturbed":
            self._stuck = 0
        if ex[0] in ("same", "disturbed"):
            return
        seq, board, turn, ko, caps = ex[1]
        when = t - self.K * 0.2  # 그 값이 처음 보인 시점
        if ex[0] == "unseen":
            nb = self._add_unseen(seq, when, self._clean(forget=False), board)
            self._commit(seq, nb or board, turn, ko, caps, when, ex[2])
            return
        if ex[0] == "amend":
            self._back(1)
            self._commit(seq, board, turn, ko, caps, when, False, amended=True)
        else:
            self._commit(seq, board, turn, ko, caps, when, ex[2])

    def _back(self, d):
        pb, pt, pk, pl = self._hist[-d]
        self.board, self.turn, self.ko, self.linger = pb, pt, pk, dict(pl)
        del self.moves[-d:]
        del self._hist[-d:]

    def _rewind(self, t, max_back=None):
        """설명 안 되는 상태가 오래가면, 지난 몇 수 가운데 잘못 적은 것이 있는지 되짚는다.
        d수 전 상태에서 지금 판이 설명되면 그 뒤를 지우고 다시 적는다."""
        for d in range(1, min(max_back or self.max_back, len(self._hist), len(self.moves) - 1 - self._edit_idx) + 1):
            pb, pt, pk, pl = self._hist[-d]
            obs = self._clean(dict(pl), forget=False)
            added, _ = self._diff(pb, obs)
            if len(added) > self.max_gap:
                continue
            f = self._search(pb, pt, pk, obs, added)
            if not f:
                continue
            seq, board, turn, ko, caps = self._pick(f, self.moves[:-d], pt)
            self._back(d)
            self._commit(seq, board, turn, ko, caps, t, len(f) > 1, amended=True)
            self.rewinds += 1
            self._state, self._stuck = "same", 0
            return True
        return False

    def _retract(self, t):
        """적어 둔 돌이 따내진 것도 아닌데 손 없이 계속 빈칸으로 보인다: 그 돌은 처음부터 잘못 읽은 것이다.
        그 수를 "못 본 수"로 바꾼다(흑백 차례는 그대로). 이렇게 하지 않으면 판이 설명 안 된 채 멈춰 있다가
        그사이 둔 수들을 한꺼번에 추정으로 받는다(새1 E7: 없는 흑돌을 적은 뒤 70초 동안 18수가 밀림. 12-11)."""
        if _os.environ.get("RECORD_NO_RETRACT"):
            return False
        obs = self._clean(forget=False)
        van = [i for i in range(361) if self.board[i] in (BLACK, WHITE) and obs[i] == EMPTY and i not in self.linger]
        if not van:
            return False
        # 활로가 하나도 없는 돌(판 고침으로 받아들인 판에서 생긴다): 규칙상 이미 따내진 돌이다. 들어낸 것이 맞으니 판에서 지운다
        # (새2 600초: 백 네 개에 둘러싸인 흑 G10 을 들어냈는데 기록 판에 남아 있어 끝까지 멈춤. 12-11)
        from .rules import group
        dead = set()
        for i in van:
            g, libs = group(self.board, i)
            if not libs and all(obs[q] in (EMPTY, OCCLUDED) for q in g):
                dead |= g
        if dead:
            self.board = tuple(EMPTY if i in dead else v for i, v in enumerate(self.board))
            self.retracts = getattr(self, "retracts", 0) + 1
            self._state, self._stuck = "same", 0
            return True
        if len(van) > 2:
            return False
        near_t = getattr(self, "_near_t", None)
        if near_t is not None and any(t - near_t[i] < 5.0 for i in van):
            return False                          # 손이 방금까지 근처에 있었다: 그림자일 수 있다
        if any(t - self._seen_t[i] < float(_os.environ.get("RECORD_RETRACT_S", "10")) for i in van):
            return False                          # 빈칸으로 보인 지 10초가 안 됐다(20초면 새1 가짜 돌을 못 지움)(유튜브 BcERF: 잠깐 안 보인 진짜 돌을 지웠다)
        idx = []
        for i in van:
            js = [j for j in range(len(self.moves)) if self.moves[j].at == i]
            if not js or js[-1] <= self._edit_idx or self.moves[js[-1]].color != self.board[i]:
                return False                      # 시작 돌·손으로 고친 돌은 건드리지 않는다
            idx.append(js[-1])
        nb = tuple(EMPTY if i in van else v for i, v in enumerate(self.board))
        added, other_diff = self._diff(nb, obs)
        if added:
            if len(added) > self.max_gap or not self._search(nb, self.turn, self.ko, obs, added):
                return False
        elif other_diff:
            return False
        for i, j in zip(van, idx):
            self.moves[j].at = -1
            self.moves[j].estimated = True
            # 그 뒤의 지난 판들에서도 지운다(되짚기가 그 돌을 되살리지 않게)
            for k in range(j + 1, len(self._hist)):
                pb, pt, pk, pl = self._hist[k]
                if pb[i] == self.moves[j].color:
                    self._hist[k] = (tuple(EMPTY if q == i else v for q, v in enumerate(pb)), pt, pk, pl)
        self.board = nb
        self.retracts = getattr(self, "retracts", 0) + 1
        self._state, self._stuck = "same", 0
        return True

    def _skip(self, t):
        """새로 놓인 돌들이 지금 차례로는 설명이 안 되는데 차례를 하나 넘기면 설명된다:
        그 사이에 못 본 수가 하나 있다(놓였다가 곧 따먹힌 돌, 가려진 채 놓이고 따인 돌).
        자리를 모르는 수를 하나 적어 차례를 바로잡는다. 이렇게 하지 않으면 그 뒤의 수들이
        끝까지 한 박자씩 밀려 적힌다(실제 중계 영상: 한 수를 놓친 뒤 130수의 순서가 어긋남)."""
        if not self.moves or self.turn_unknown:
            return False
        obs = self._clean(forget=False)
        added, _ = self._diff(self.board, obs)
        if not added or len(added) > self.max_gap or any(obs[i] not in (BLACK, WHITE) for i in added):
            return False
        if self._search(self.board, self.turn, self.ko, obs, added):
            return False
        f = self._search(self.board, other(self.turn), None, obs, added)
        if not f:
            return self._skip_captured(t, obs, added)
        seq, board, turn, ko, caps = self._pick(f, self.moves, other(self.turn))
        nb = self._add_unseen(seq, t, obs, board)
        self._commit(seq, nb or board, turn, ko, caps, t, len(f) > 1)
        self._state, self._stuck = "same", 0
        return True

    def _find_on_board(self, color, seq, board_after):
        """못 본 수의 돌이 판 위에 그대로 있는데 판독이 못 읽은 경우(교차점에서 벗어난 돌, 손 그림자 밑):
        같은 색이 연달아 놓였다면 그사이 상대 돌이 하나 놓인 것이고, 그 돌은 대개 판 어딘가에 "모름"으로 남아 있다.
        판독기에게 "이 색 돌일 가능성이 가장 큰 빈칸"을 물어(locate), 거기에 그 돌을 두고 뒤따른 수들을 다시 두어도
        규칙에 맞고 끝 판이 같으면(그 돌만 더해진 것) 그 자리로 적는다. (자리, 그 돌이 든 끝 판) 또는 None."""
        if self.locate is None or _os.environ.get("RECORD_NO_LOCATE"):
            return None
        try:
            cands = self.locate(color, self.board)
        except Exception:
            return None
        for at in cands[:3]:
            if self.board[at] != EMPTY or at in seq:
                continue
            r = play(self.board, at, color, self.ko)
            if r is None or r[1]:
                continue                     # 둘 수 없거나 무엇을 따내는 자리: 끝 판이 달라진다
            b, c, k, ok = r[0], other(color), r[2], True
            for m in seq:
                r2 = play(b, m, c, k)
                if r2 is None:
                    ok = False
                    break
                b, _, k = r2
                c = other(c)
            want = list(board_after)
            want[at] = color
            if ok and b == tuple(want):
                return at, b
        return None

    def _phantom(self, t):
        """지금 "못 본 수"(색 c)를 적으려는 참이다. 그런데 조금 전에 같은 색 돌 X 를 흐릿하게 읽어 적었고(옆 칸의 돌이
        걸쳐 보인 것), 바로 뒤에 반대 색 "못 본 수"를 끼워 넣었으며, 지금은 X 의 칸이 또렷한 돌로 읽힌다면:
        X 는 그때 놓인 것이 아니라 지금 놓인 돌이다(그때는 헛읽었다). X 를 지금 자리로 옮기고 끼워 넣었던 "못 본 수"를 없앤다.
        집 영상: 115번째에 헛읽은 흑 → 116번째 백 ?, 127번째 흑 ? 가 짝으로 생겼다. 실제로는 그 흑이 127번째에 놓였다."""
        if self.strength is None or _os.environ.get("RECORD_NO_PHANTOM"):
            return False
        c, n = self.turn, len(self.moves)
        for i in range(n - 2, max(self._edit_idx, n - 30), -1):
            x, u = self.moves[i], self.moves[i + 1]
            if x.edit is not None:
                break
            if not (x.at >= 0 and x.color == c and u.edit is None and u.at < 0 and u.color != c):
                continue
            try:
                now = float(self.strength(x.at, c))
            except Exception:
                return False
            if _os.environ.get("RESORT_DEBUG"):
                print("    phantom? t %.1f n %d cand index %d cell %d p_then %.2f p_now %.2f hist_turn_ok %s" % (t, n, i, x.at, x.p, now, self._hist[i][1] == c), flush=True)
            if not (now >= 0.95 and x.p <= 0.92):       # 제대로 읽힌 돌은 0.99 안팎이다
                continue
            b, cc, k, l0 = self._hist[i]
            if cc != c:
                continue
            tail, hist, ok = self.moves[i + 2:], [], True
            for m in tail:
                if m.edit is not None or m.color != cc:
                    ok = False
                    break
                hist.append((b, cc, k, dict(l0)))
                if m.at >= 0:
                    r = play(b, m.at, cc, k)
                    if r is None:
                        ok = False
                        break
                    b, _, k = r
                else:
                    k = None
                cc = other(cc)
            if not ok or cc != c:
                continue
            r = play(b, x.at, c, k)
            if r is None or r[0] != self.board:
                continue
            hist.append((b, c, k, dict(l0)))
            del self.moves[i:]
            del self._hist[i:]
            x.t, x.estimated, x.shot, x.p = t, True, None, now
            self.moves.extend(tail + [x])
            self._hist.extend(hist)
            self.turn, self.ko = other(c), r[2]
            self.skips -= 1
            self.phantoms += 1
            return True
        return False

    def _hidden_capture(self, t):
        """사라진 돌 + 손에 가린 칸 = 따낸 수의 짝. 판에 있던 무리가 통째로 빈칸으로 보이는데(따먹혔다), 새로 보인 돌만으로는
        그 무리의 활로가 다 안 막힌다. 남은 활로가 최근 손이 있던(시간 조건) '모름' 칸이면, 거기에 따낸 쪽 돌이 놓였던 것이다.
        그 칸을 따낸 쪽 돌로 보고 규칙대로 순서를 찾는다(바둑 규칙). 못 찾으면 아무것도 안 한다.
        (집2 225~227수: 흑 P7 이 손에 가려 안 보이는 채 흑 Q6 이 백 P6·P5 를 따냄 → 36초 막힘. 12-12)"""
        if _os.environ.get("RECORD_NO_HIDCAP"):
            return False
        from .rules import group, NB
        obs = self._clean()
        added, _ = self._diff(self.board, obs)
        if len(added) > self.max_gap:
            return False
        now = getattr(self, "_now", t)
        near = getattr(self, "_near_t", [-1e9] * 361)
        seen, groups = set(), []
        for i in range(361):
            if self.board[i] == EMPTY or obs[i] != EMPTY or i in seen:
                continue
            g, _ = group(self.board, i)
            libs = {y for x in g for y in NB[x] if self.board[y] == EMPTY}
            seen |= set(g)
            if all(obs[j] in (EMPTY, OCCLUDED) for j in g) and any(obs[j] == EMPTY for j in g):
                groups.append((g, libs, other(self.board[i])))
        if not groups:
            return False
        for g, libs, c in groups:
            if _os.environ.get("HIDCAP_DEBUG"):
                from .rules import name as _nm
                print("    hidcap", round(t, 1), "무리", [_nm(j) for j in g], "활로", [(_nm(j), obs[j], round(now - near[j], 1)) for j in libs],
                      "새", [_nm(j) + str(obs[j]) for j in added], flush=True)
            need = [j for j in libs if j not in added or obs[j] != c]
            hid = [j for j in need if obs[j] == OCCLUDED and now - near[j] <= 30.0]
            if not hid or len(hid) != len(need) or len(hid) > 2:
                continue
            o2 = tuple(c if j in hid else v for j, v in enumerate(obs))
            f = self._search(self.board, self.turn, self.ko, o2, list(added) + hid)
            if not f:
                continue
            seq, board, turn, ko, caps = self._pick(f, self.moves, self.turn)
            n0 = len(self.moves)
            self._commit(list(seq), board, turn, ko, caps, t, len(f) > 1)
            for m in self.moves[n0:]:
                if m.at in hid:
                    m.estimated = True
            self._state, self._stuck = "same", 0
            self.hidcaps = getattr(self, "hidcaps", 0) + 1
            return True
        return False

    def _skip_captured(self, t, obs, added):
        """못 본 수가 곧바로 따먹힌 경우: 지금 차례(c)의 돌이 놓였다가 바로 다음 상대 수에 함께 따먹혀 한 번도 안 보였다.
        새로 보인 상대 돌(added)만으로는 아무것도 못 따내 설명이 안 된다(따먹힌 무리에 그 못 본 돌이 숨은 활로를 막고 있었다).
        못 본 돌의 자리를 찾아(_unseen_at: 두고 나서 상대 수에 따먹히고 끝 판이 맞는 자리) 그 돌과 상대 수를 함께 적는다.
        (집 영상: 정답 253수 흑 D3 이 254수 백 C2 에 C3 와 함께 바로 따먹혔다 → 기록이 252수에서 멈춤)"""
        if _os.environ.get("RECORD_NO_SKIPCAP") or len(added) > 3:
            return False
        from itertools import permutations
        for seq in permutations(added):
            if any(obs[i] != (other(self.turn) if k % 2 == 0 else self.turn) for k, i in enumerate(seq)):   # 못 본 돌 뒤로 번갈아
                continue
            at = self._unseen_at(self.board, self.turn, list(seq), obs)
            if at < 0:
                continue
            r = play(self.board, at, self.turn, self.ko)
            b, c, k, caps = r[0], other(self.turn), r[2], set()
            for m in seq:
                b, cap, k = play(b, m, c, k)
                caps |= cap
                c = other(c)
            self._hist.append((self.board, self.turn, self.ko, dict(self.linger)))
            mv = Move(self.turn, at, t, estimated=True)
            mv.guess = True
            self.moves.append(mv)
            self.board = r[0]
            self.turn, self.ko = other(self.turn), r[2]
            self._commit(list(seq), b, c, k, caps, t, True)
            self._state, self._stuck = "same", 0
            self.skips += 1
            return True
        return False

    def _add_unseen(self, seq, t, obs, board_after=None):
        """못 본 수 하나를 적고 차례를 넘긴다. 자리를 알아낼 수 있으면 그 자리로 적는다:
        뒤따른 수에 따먹힌 자리(_unseen_at), 또는 판 위에 남아 있는데 못 읽은 돌(_find_on_board).
        뒤의 경우 그 돌이 든 끝 판을 돌려준다(부른 쪽이 그 판으로 이어 적는다)."""
        if self._phantom(t):
            return None                  # 못 본 수가 아니었다: 헛읽었던 돌이 지금 놓인 것
        at = self._unseen_at(self.board, self.turn, seq, obs)
        found = None
        if at < 0 and board_after is not None:
            found = self._find_on_board(self.turn, seq, board_after)
            if found:
                at = found[0]
        self._hist.append((self.board, self.turn, self.ko, dict(self.linger)))
        self.moves.append(Move(self.turn, at, t, estimated=True))
        self.moves[-1].guess = at >= 0
        if found:
            self.board = play(self.board, at, self.turn, self.ko)[0]
            self.located = getattr(self, "located", 0) + 1
        self.turn, self.ko = other(self.turn), None
        self.skips += 1
        return found[1] if found else None

    @property
    def base_board(self):
        """카타고에 알려 줄 출발 판: 마지막으로 손으로 고친 판, 없으면 시작할 때 놓여 있던 돌."""
        return self._edit_board if self._edit_board is not None else self.setup_board

    def history(self, moves=None):
        """카타고에 알려 줄 수순: 마지막으로 판을 고친 뒤의 수만."""
        moves = self.moves if moves is None else moves
        return [(m.color, m.at) for m in moves[self._edit_idx + 1:]]

    def _resync(self, t, added_too=False):
        """규칙으로는 어떻게도 설명이 안 되는 판이 오래 그대로다: 사람이 판을 손으로 고친 것이다
        (잘못 둔 돌을 옮김, 따낼 돌이 아닌 돌을 들어냄, 잘못 놓은 수순을 바로잡음).
        영영 멈춰 있지 않고 지금 보이는 판을 받아들여 거기서부터 이어 적는다. 기록에는 "판을 고쳤다"는 표시가 남는다.
        먼저 사라진·색이 바뀐 돌만 고친다(새로 놓인 돌은 그 뒤에 보통 수로 설명될 수 있으면 수순이 남는다).
        그것으로도 안 풀리면 다음 차례에 새로 놓인 돌까지 그대로 받아들인다."""
        if _os.environ.get("RECORD_NO_RESYNC"):
            return False
        obs = self._clean(forget=False)
        # 판 전체가 가만히 있기를 기다리지 않는다(대국은 계속된다). 문제가 된 칸이 그 모습으로 15초 넘게 있었는지만 본다
        old = lambda i: t - self._seen_t[i] >= 15.0
        diff = [i for i, (b, o) in enumerate(zip(self.board, obs)) if o in (EMPTY, BLACK, WHITE) and o != b]
        gone = [i for i in diff if self.board[i] != EMPTY and old(i)]
        cells = gone or ([i for i in diff if old(i)] if added_too and not _os.environ.get("RECORD_NO_EDIT_ADD") else [])
        if not cells:
            return False
        # 손으로 고치는 것은 돌 몇 개다. 한꺼번에 여러 돌이 사라지거나 생겼다면 판을 고친 것이 아니라
        # 다른 것을 보고 있는 것이다(방송의 광고·해설 그림 판, 판 위에 얹힌 물건). 그런 것은 받아들이지 않는다
        # (LG배 결승 중계: 판 고침 29번에 75돌이 들어오고 틀린 돌 4개가 생겼다)
        if len(cells) > (4 if gone else 10):
            # 예외: 기록이 1분 넘게 한 수도 못 나아갔고 지금 판 위에 손이 없다. 몇 수를 놓쳐 판이 어긋난 채
            # 대국이 계속돼서, 고칠 칸이 계속 늘어나 영영 못 따라잡는 것이다(새 거치대 새2: 38수에서 끝까지 멈춤).
            # 이때는 지금 보이는 판(15초 넘게 그대로인 칸)을 받아들이고 이어 간다. 그 사이 수순은 잃지만 멈추는 것보다 낫다.
            # 방송은 RECORD_NO_RESYNC 로 이 함수 자체를 끈다(광고·해설 그림 판)
            last = self.moves[-1].t if self.moves else 0.0
            raw = getattr(self, "_raw", None) or ()
            if _os.environ.get("RECORD_NO_BIGSYNC") or not (added_too and t - last >= 60.0):
                return False
            # 손이 있어도 손에서 먼 칸은 받아들인다(사용자: 손이 있어도 알 수 있는 곳은 입력). 손 둘레 2칸 안은
            # 그림자·손끝을 돌로 읽을 수 있어 손이 빠질 때까지 기다린다
            occ = [j for j in range(len(raw)) if raw[j] == OCCLUDED]
            near = lambda i: any(abs(j % 19 - i % 19) <= 2 and abs(j // 19 - i // 19) <= 2 for j in occ)
            cells = [i for i in diff if old(i) and not near(i)]
            if not cells:
                return False
            if _os.environ.get("RESORT_DEBUG"):
                print("    BIGSYNC t %.1f cells %d" % (t, len(cells)), flush=True)
        # 손이 판 위에 있는 동안, 또는 손이 빠진 지 얼마 안 됐으면 판을 고치지 않는다.
        # 손 그림자를 "돌이 사라졌다"로 읽고 멀쩡한 돌을 지운 일이 있었다(집 영상 19분: R17·N5 를 지움)
        if not _os.environ.get("RECORD_NO_HANDGUARD"):
            raw = getattr(self, "_raw", None) or ()
            for i in cells:
                x, y = i % 19, i // 19
                # 손은 여러 칸을 한꺼번에 덮는다. 가려진 칸 한두 개는 모델이 잠깐 자신 없어 한 칸일 수 있다(기타니–고세이겐: 꼭 필요한 판 고침을 막았다)
                if sum(1 for j in range(361) if raw[j] == OCCLUDED and abs(j % 19 - x) <= 2 and abs(j // 19 - y) <= 2) >= 3:
                    return False
        b = list(self.board)
        for i in cells:
            b[i] = obs[i]
        self._hist.append((self.board, self.turn, self.ko, dict(self.linger)))
        m = Move(0, -1, t, estimated=True)
        m.edit = ([i for i in cells if obs[i] == EMPTY], [i for i in cells if obs[i] == BLACK],
                  [i for i in cells if obs[i] == WHITE])
        self.moves.append(m)
        self.board, self.ko = tuple(b), None
        for i in cells:
            self.linger.pop(i, None)
        if not gone:
            self.turn_unknown = True      # 누구 차례인지 모른다: 다음에 놓이는 돌의 색으로 정한다
        self._edit_idx, self._edit_board = len(self.moves) - 1, self.board
        if _os.environ.get("RESORT_DEBUG"):
            print("    EDIT t %.1f moves %d cells %s gone %s" % (t, len(self.moves), cells, gone), flush=True)
        self.edits += 1
        self._state, self._stuck = "same", 0
        return True

    def _handicap(self):
        """아직 한 수도 없는데 흑돌만 2~9개 놓여 있고 그대로다: 접바둑의 깔아 둔 돌이다. 백 차례로 시작한다."""
        if self.moves or self.setup or any(self.board):
            return False
        obs = self._clean(forget=False)
        added, other_diff = self._diff(self.board, obs)
        if other_diff or len(added) < 2 or any(obs[i] not in (BLACK, WHITE) for i in added):
            return False
        b = list(self.board)
        for i in added:
            b[i] = obs[i]
        if len(added) <= 9 and all(obs[i] == BLACK for i in added):
            self.turn = WHITE
        else:
            # 대국 도중에 켰다(이미 돌이 여럿 놓여 있다): 지금 판을 출발점으로 삼는다.
            # 누구 차례인지는 모른다. 다음에 놓이는 돌의 색으로 정한다.
            self.turn_unknown = True
        self.board, self.setup = tuple(b), list(added)
        self.setup_board = self.board
        self._state, self._stuck = "same", 0
        return True

    def _bulk(self, t):
        """max_gap 보다 많은 수가 한꺼번에 나타났고 그 모습이 오래 그대로다(카메라가 오래 가려졌다 돌아옴).
        모든 순서를 다 따질 수는 없으니, 차례대로 "지금 가장 둘 만한 수"를 골라 잇는다(막히면 되돌아가 다른 수).
        카타고가 연결돼 있으면 첫눈 확률로, 없으면 판에서 읽은 순서대로 고른다. 이렇게 이은 수는 모두 추정이다."""
        obs = self._clean(forget=False)
        added, _ = self._diff(self.board, obs)
        if len(added) <= self.max_gap or len(added) > 40:
            return False
        if self.turn_unknown:
            # 도중에 켜서 차례를 모른다: 새로 놓인 돌의 색 수로 정하고, 같으면 판 위 돌 수로 정한다(흑이 더 많으면 백 차례)
            nb = sum(1 for i in added if obs[i] == BLACK)
            nw = len(added) - nb
            if nb != nw:
                self.turn = BLACK if nb > nw else WHITE
            else:
                self.turn = WHITE if sum(v == BLACK for v in self.board) > sum(v == WHITE for v in self.board) else BLACK
        n_turn = sum(1 for i in added if obs[i] == self.turn)
        if n_turn != (len(added) + 1) // 2 or any(obs[i] not in (BLACK, WHITE) for i in added):
            return False                       # 흑백 수가 번갈아 둔 것과 안 맞는다
        hist = self.history()
        nodes = [0]

        def rec(b, c, k, rest, seq, caps):
            nodes[0] += 1
            if nodes[0] > 4000:
                return None
            if not rest:
                return (tuple(seq), b, c, k, frozenset(caps)) if self._fits(b, obs, caps) else None
            cand = [i for i in rest if obs[i] == c]
            if self.prior is not None and len(cand) > 1:
                try:
                    cc, pos = self.turn, list(hist)
                    for at in seq:
                        pos.append((cc, at)); cc = other(cc)
                    pol = self.prior(pos)
                    if pol is not None:
                        cand.sort(key=lambda i: -pol[i])
                except Exception:
                    self.choose_failed += 1
            for i in cand:
                r = play(b, i, c, k)
                if r is None:
                    continue
                nb, cap, nk = r
                if cap & set(seq):
                    continue
                out = rec(nb, other(c), nk, [x for x in rest if x != i], seq + [i], caps | cap)
                if out is not None:
                    return out
            return None

        def beam(width=16):
            """전체 순서의 확률 곱이 가장 큰 것을 찾는다. 차례마다 한 수씩 고르는 것보다 잘 맞는다
            (프로 기보 시험, 끊긴 16수: 같은 번째 32% → 52%, 앞뒤 순서 73% → 85%. order_eval.py)."""
            import math
            beams = [(0.0, (), self.board, self.turn, self.ko, frozenset())]
            for _ in range(len(added)):
                nxt = []
                for sc, seq, b, c, k, caps in beams:
                    cc, pos = self.turn, list(hist)
                    for at in seq:
                        pos.append((cc, at)); cc = other(cc)
                    pol = self.prior(pos)
                    if pol is None:
                        continue
                    for i in added:
                        if i in seq or obs[i] != c:
                            continue
                        r = play(b, i, c, k)
                        if r is None:
                            continue
                        nb, cap, nk = r
                        if cap & set(seq):
                            continue
                        nxt.append((sc + math.log(max(pol[i], 1e-7)), seq + (i,), nb, other(c), nk, caps | cap))
                nxt.sort(key=lambda x: -x[0])
                beams = nxt[:width]
                if not beams:
                    return None
            for sc, seq, b, c, k, caps in beams:
                if self._fits(b, obs, caps):
                    return (seq, b, c, k, caps)
            return None

        f = None
        if self.prior is not None:
            try:
                f = beam()
            except Exception:
                self.choose_failed += 1
        if f is None:
            f = rec(self.board, self.turn, self.ko, added, [], set())
        if f is None:
            return False
        seq, board, turn, ko, caps = f
        self._commit(seq, board, turn, ko, caps, t, True)
        self.bulks += 1
        self._state, self._stuck = "same", 0
        return True

    def _fill_unseen(self):
        """방금 적은 돌이, 앞에서 "못 본 수"로 비워 둔 자리의 주인인가.
        돌이 놓였는데 한참 읽히지 않으면(손 밑, 판독이 자신 없어 하는 돌) 그사이 같은 색이 연달아 놓인 것처럼 보여
        "못 본 수"를 하나 적어 차례를 맞춰 둔다. 나중에 그 돌이 읽히면 새 수로 뒤에 붙일 것이 아니라
        비워 둔 그 자리에 넣어야 한다. 뒤에 붙이면 수가 하나 늘어 그 뒤가 다시 한 박자 밀린다.
        조건: 같은 색의 자리 모르는 "못 본 수"가 이 돌이 놓였을 수 있는 동안(lo~hi)에 적혔고,
        그 자리에 이 돌을 넣어 다시 두어도 규칙에 맞고 끝 판이 지금과 같다."""
        x = self.moves[-1]
        if x.at < 0 or x.edit is not None or _os.environ.get("RECORD_NO_FILL"):
            return False
        if x.hi - x.lo < 3.0:
            return False                 # 놓이자마자 읽힌 돌이다: 예전에 비워 둔 자리의 주인일 수 없다
        n = len(self.moves)
        dbg = _os.environ.get("RESORT_DEBUG")
        if dbg:
            print("    fill? n=%d cell %d lo %.1f hi %.1f; placeholders %s" % (n, x.at, x.lo, x.hi,
                  [(i, m.color, round(m.t, 1)) for i, m in enumerate(self.moves) if m.at < 0 and m.edit is None]), flush=True)
        for i in range(n - 2, max(self._edit_idx, n - 60), -1):
            u = self.moves[i]
            if u.edit is not None:
                break
            if u.at >= 0 or u.color != x.color or not (x.lo - 2.0 <= u.t <= x.hi):
                continue
            tail = self.moves[i + 1:n - 1]
            # 이 돌을 적으려고 방금 끼워 넣은 "못 본 수"(상대 색)가 바로 앞에 있으면 그것도 필요 없어진다
            if tail and tail[-1].at < 0 and tail[-1].edit is None and tail[-1].color != x.color and tail[-1].t >= x.t - 1.0:
                tail = tail[:-1]
            b, c, k, l0 = self._hist[i]
            if c != x.color:
                continue
            r = play(b, x.at, c, k)
            if r is None:
                continue
            hist, seq = [(b, c, k, dict(l0))], [x]
            b, _, k = r
            c = other(c)
            ok = True
            for m in tail:
                if m.color != c:
                    ok = False
                    break
                hist.append((b, c, k, dict(l0)))
                if m.at < 0:
                    k = None
                else:
                    r = play(b, m.at, c, k)
                    if r is None:
                        ok = False
                        break
                    b, _, k = r
                seq.append(m)
                c = other(c)
            if not ok or b != self.board:
                if dbg:
                    print("      reject at %d: ok %s board_same %s" % (i, ok, b == self.board), flush=True)
                continue
            del self.moves[i:]
            del self._hist[i:]
            if _os.environ.get("RESORT_DEBUG"):
                print("    FILL at index %d of %d: cell %d lo %.1f hi %.1f u.t %.1f tail %d" % (i, n, x.at, x.lo, x.hi, u.t, len(tail)), flush=True)
            x.t, x.estimated = u.t, True
            self.moves.extend(seq)
            self._hist.extend(hist)
            self.turn, self.ko = c, k
            self.skips -= 1
            self.filled = getattr(self, "filled", 0) + 1
            return True
        return False

    def _resort(self, k, back=12, limit=12):
        """방금 적은 k수 가운데 가려져 있다가 늦게 드러난 돌이 있으면, 그 돌이 놓였을 수 있는 때와 겹치는
        앞의 수들까지 묶어 순서를 다시 정한다.
        팔이 판을 가리면 그 밑에 놓인 돌은 팔이 빠진 뒤에야 보인다. 그사이 다른 곳에 놓인 돌이 먼저 보여 먼저 적힌다.
        돌마다 확실한 것은 "마지막으로 빈칸으로 보인 때(lo)와 처음 돌로 보인 때(hi) 사이에 놓였다"뿐이다.
        한 돌의 hi 가 다른 돌의 lo 보다 앞이면 그 둘의 앞뒤는 확실하다. 그렇지 않은 돌들의 앞뒤는 본 순서로는 모른다:
        규칙에 맞고 끝 판이 같은 순서들 가운데 카타고가 가장 그럴듯하다고 보는 것을 고른다(추정 표시)."""
        if k <= 0:
            return
        back = int(_os.environ.get("RECORD_RESORT_BACK") or back)
        n = len(self.moves)
        new = self.moves[n - k:]
        if any(m.at < 0 for m in new):
            return
        lo_new = min(m.lo for m in new)
        if _os.environ.get("RESORT_DEBUG"):
            print("    resort-in n=%d new=%s lohi=%s tail=%s" % (n, [m.at for m in new], [(round(m.lo,1),round(m.hi,1)) for m in new], [(m.color, m.at, round(m.t,1)) for m in self.moves[-6:]]), flush=True)
        # 새 돌 가운데 한참 안 읽히다 드러난 돌이 있고, 그 돌이 놓였을 수 있는 동안에 같은 색의 "못 본 수"를
        # 비워 둔 적이 있으면: 그 빈자리를 없애고 거기서부터의 수들을 이 돌까지 넣어 다시 정렬한다
        # (빈자리의 주인이 이 돌이다. 그대로 뒤에 붙이면 수가 하나 늘어 그 뒤가 한 박자 밀린다)
        hole = None
        pair = None      # 늦은 돌 때문에 함께 끼워 넣었던 반대 색 "못 본 수"(빈자리와 짝으로 없앤다)
        if not _os.environ.get("RECORD_NO_FILL"):
            late = [m for m in new if m.hi - m.lo >= 3.0]
            others = []
            for i in range(n - k - 1, max(self._edit_idx, n - k - 10), -1):
                u = self.moves[i]
                if u.edit is not None:
                    break
                if u.at < 0:
                    if any(u.color == m.color and m.lo - 2.0 <= u.t <= m.hi + 8.0 for m in late):
                        # 늦은 돌과 같은 색의 빈자리. 그 뒤에 있는 반대 색 빈자리는 하나까지만 짝으로 같이 없앤다
                        if len(others) <= 1 and all(m.at >= 0 for m in self.moves[i + 1:] if m not in others):
                            hole = i
                            pair = others[0] if others else None
                        break
                    if u.color in {m.color for m in late} or len(others) >= 1:
                        break
                    others.append(u)
        j, first = n - k, max(self._edit_idx + 1, n - k - back)
        if hole is not None:
            # 빈자리 앞의 수들도, 이 돌보다 확실히 먼저가 아니면 함께 묶는다(차례가 어긋난 동안 둘씩 뒤바뀌어 적힌 수들)
            j = hole
            lo_late = min(m.lo for m in late)
            # 너무 멀리 거슬러 묶지 않는다: 오래 가려졌던 돌 하나 때문에 십수 수를 카타고 순서로 다시 섞은 일이 있었다(기타니–고세이겐)
            while j > max(first, hole - 4) and self.moves[j - 1].at >= 0 and self.moves[j - 1].hi > lo_late:
                j -= 1
            group = [m for m in self.moves[j:hole] + self.moves[hole + 1:] if m is not pair]
        else:
            while j > first and self.moves[j - 1].at >= 0 and self.moves[j - 1].hi > lo_new:
                j -= 1
            if j == n - k:
                return                       # 앞의 수들은 모두 확실히 먼저 놓였다
            group = self.moves[j:]
        b0, c0, k0, l0 = self._hist[j]
        target = self.board
        found = []

        def rec(b, c, kk, rest, seq):
            if len(found) >= limit:
                return
            if not rest:
                if b == target:
                    found.append(seq)
                return
            for m in rest:
                if m.color != c or any(o is not m and o.hi <= m.lo for o in rest):
                    continue             # 차례가 아니거나, 확실히 먼저 놓인 돌이 아직 남아 있다
                r = play(b, m.at, c, kk)
                if r is None:
                    continue
                rec(r[0], other(c), r[2], [o for o in rest if o is not m], seq + [m])

        rec(b0, c0, k0, list(group), [])
        cur = [m.at for m in group]
        cands = [[m.at for m in f] for f in found]
        import os
        if os.environ.get("RESORT_DEBUG"):
            print("    resort n=%d group=%s found=%d lo/hi=%s" % (n, cur, len(found),
                  [(round(m.lo, 1), round(m.hi, 1)) for m in group]), flush=True)
        if not found or (hole is None and cands == [cur]):
            return
        if hole is not None:
            self.skips -= 1
            if pair is not None:
                self.skips -= 1
            self.filled = getattr(self, "filled", 0) + 1
        # 지금 적힌 순서가 후보에 없다: 확실한 앞뒤(먼저 보인 돌이 뒤에 적힘)를 어기고 있다. 차례가 안 맞아
        # 기다리던 돌이 뒤늦게 적힌 경우다. 후보가 하나면 그것이 답이다. 여럿이면 카타고에 묻는다
        pick = 0
        if len(found) > 1:
            if self.choose is None:
                if cur in cands:
                    return
                pick = min(range(len(found)), key=lambda q: sum(
                    1 for a in range(len(found[q])) for b in range(a + 1, len(found[q]))
                    if found[q][a].hi > found[q][b].hi))
            else:
                try:
                    pick = self.choose(self.history(self.moves[:j]), c0, [tuple(c) for c in cands])
                except Exception:
                    self.choose_failed += 1
                    if cur in cands:
                        return
        if os.environ.get("RESORT_DEBUG"):
            print("      pick", pick, cands[pick] != cur, flush=True)
        if hole is None and cands[pick] == cur:
            return
        del self.moves[j:]
        del self._hist[j:]
        b, c, kk = b0, c0, k0
        for was, m in zip(cur, found[pick]):
            self._hist.append((b, c, kk, dict(l0)))
            if m.at != was:
                m.estimated = True
            self.moves.append(m)
            b, _, kk = play(b, m.at, c, kk)
            c = other(c)
        self.turn, self.ko = c, kk
        self.resorts += 1

    def _commit(self, seq, board, turn, ko, caps, t, ambiguous, amended=False):
        b, c, k = self.board, self.turn, self.ko
        for n, at in enumerate(seq):
            self._hist.append((b, c, k, dict(self.linger)))
            m = Move(c, at, t, estimated=ambiguous)
            m.amended = amended
            m.hi = self._seen_t[at]
            m.lo = min(self._empty_t[at], m.hi)
            if self.strength is not None:
                try:
                    m.p = float(self.strength(at, c))
                except Exception:
                    m.p = 1.0
            self.moves.append(m)
            b, _, k = play(b, at, c, k)
            if k is not None:
                # 패가 생긴 두 칸(따낸 수 자리·따인 자리)을 기억한다: 이 두 칸에서 흑백이 바뀌는 것은 되따내기다
                self._kocells = getattr(self, "_kocells", {})
                self._kocells[at] = self._kocells[k] = t
            c = other(c)
        self.board, self.turn, self.ko = board, turn, ko
        if not (len(seq) == 1 and self._fill_unseen()):
            self._resort(len(seq))
        for cell in caps:
            # 이미 치워진 것으로 보이는 칸은 넣지 않는다. 넣어 두면 그 자리에 바로 둔 수를 놓친다
            if self._filt[cell] != EMPTY:
                self.linger[cell] = self._filt[cell]
