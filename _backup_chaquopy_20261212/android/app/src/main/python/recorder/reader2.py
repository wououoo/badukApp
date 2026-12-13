"""영상 → 관찰(361칸), 두 번째 판독기. 실제 대회 영상에서 첫 판독기(vision.Reader)가 무너져서 새로 만들었다.

첫 판독기는 빈 판 그림과 픽셀 단위로 견줬다. 실제로는 노출이 바뀌고 팔 그림자가 지고 카메라가 흐르면
판 전체가 "달라졌다"로 읽혔다. 여기서는 빈 판에서 칸마다의 밝기·색·줄 세기만 기억해 두고,

1. 그 장의 밝기가 기준의 몇 배인지를 판 전체에 걸친 평면으로 맞춘다(빈칸으로 믿는 곳만으로).
2. 칸마다 "빈칸이라면 이 밝기·이 색·이 줄 세기여야 한다"와 견준다.
   - 맞으면 빈칸
   - 훨씬 어두우면 흑
   - 색이 빠졌고(나무색이 아님) 어둡지 않으면 백
   - 어느 쪽도 아니면 가려짐(손, 팔, 그림자)
3. 돌은 두께가 있어서 비스듬히 보면 교차점보다 카메라 반대쪽으로 밀려 보인다.
   카메라 자세를 구해 그만큼 옮긴 자리에서 돌을 본다(빈칸 여부는 교차점 자리에서 본다).
"""
import cv2
import numpy as np

from .rules import EMPTY, BLACK, WHITE, OCCLUDED
from .vision import S, M, SIZE

_XS = M + S * (np.arange(361) % 19)
_YS = M + S * (np.arange(361) // 19)
_BH = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
PITCH = (22.0, 23.7)          # 줄 간격 mm (가로, 세로)
STONE_H = 4.5                 # 돌이 보이는 덩어리의 가운데 높이 mm


def focal_from_board(H, shape):
    """판이 찌그러진 모양으로 카메라 초점거리(px)를 역으로 구한다. 판은 줄 간격이 정해진 평면이라,
    평면→화면 변환의 두 축이 실제로는 서로 수직이고 길이 비가 줄 간격 비와 같아야 한다는 조건에서 f 가 나온다
    (주점은 화면 가운데, 화소는 정사각형이라고 둔다). 판을 거의 정면에서 찍으면 f 가 잘 안 정해진다 → None."""
    hh, ww = shape[:2]
    Hi = np.linalg.inv(H)
    # 편 그림 px → 실제 mm 의 반대: 실제 (X, Y) mm → 편 그림 (u, v)
    A = np.array([[S / PITCH[0], 0, M], [0, S / PITCH[1], M], [0, 0, 1]], np.float64)
    T = np.array([[1, 0, -ww / 2.0], [0, 1, -hh / 2.0], [0, 0, 1]], np.float64)
    G = T @ Hi @ A
    g1, g2 = G[:, 0], G[:, 1]
    fs = []
    d = g1[2] * g2[2]
    if abs(d) > 1e-12:
        v = -(g1[0] * g2[0] + g1[1] * g2[1]) / d
        if v > 0:
            fs.append(np.sqrt(v))
    d = g1[2] ** 2 - g2[2] ** 2
    if abs(d) > 1e-12:
        v = -(g1[0] ** 2 + g1[1] ** 2 - g2[0] ** 2 - g2[1] ** 2) / d
        if v > 0:
            fs.append(np.sqrt(v))
    fs = [f for f in fs if 0.3 * max(hh, ww) < f < 4.0 * max(hh, ww)]
    return float(np.median(fs)) if fs else None


def view_elevation(H, shape):
    """카메라가 판 가운데를 내려다보는 각도(도). 90 = 바로 위. 초점거리를 못 구하면(거의 정면) 90."""
    hh, ww = shape[:2]
    f = focal_from_board(H, shape)
    if f is None:
        return 90.0
    try:
        K = np.array([[f, 0, ww / 2.0], [0, f, hh / 2.0], [0, 0, 1]], np.float64)
        Hi = np.linalg.inv(H)
        cw = np.array([[M, M, 1], [M + 18 * S, M, 1], [M + 18 * S, M + 18 * S, 1], [M, M + 18 * S, 1]], np.float64).T
        ci = Hi @ cw
        ci = (ci[:2] / ci[2]).T
        obj = np.array([[0, 0, 0], [18 * PITCH[0], 0, 0], [18 * PITCH[0], 18 * PITCH[1], 0], [0, 18 * PITCH[1], 0]], np.float64)
        ok, rvec, tvec = cv2.solvePnP(obj, ci, K, None, flags=cv2.SOLVEPNP_IPPE)
        R = cv2.Rodrigues(rvec)[0]
        d = -R.T @ tvec.ravel() - np.array([9 * PITCH[0], 9 * PITCH[1], 0])
        return float(np.degrees(np.arcsin(abs(d[2]) / np.linalg.norm(d))))
    except Exception:
        return 90.0


def stone_offsets(H, shape, h=STONE_H):
    """칸마다 돌이 교차점에서 얼마나 밀려 보이는가 (361, 2), 편 그림 px.
    카메라 초점거리는 모른다고 보고 흔한 값(화면 긴 변의 0.8배)을 쓴다. 조금 틀려도 밀림의 방향과 크기는 비슷하다."""
    hh, ww = shape[:2]
    # 초점거리는 판 모양에서 구한다(영상마다 다르다). 못 구하면(거의 정면) 흔한 값
    f = focal_from_board(H, shape) if not __import__("os").environ.get("RECORD_FIXED_F") else None
    if f is None:
        # 초점거리가 안 정해진다 = 판을 거의 정면에서 찍었다 = 돌이 떠 보이지 않는다
        return np.zeros((361, 2), np.float32)
    K = np.array([[f, 0, ww / 2.0], [0, f, hh / 2.0], [0, 0, 1]], np.float64)
    Hi = np.linalg.inv(H)
    cw = np.array([[M, M, 1], [M + 18 * S, M, 1], [M + 18 * S, M + 18 * S, 1], [M, M + 18 * S, 1]], np.float64).T
    ci = Hi @ cw
    ci = (ci[:2] / ci[2]).T
    obj = np.array([[0, 0, 0], [18 * PITCH[0], 0, 0], [18 * PITCH[0], 18 * PITCH[1], 0], [0, 18 * PITCH[1], 0]], np.float64)
    ok, rvec, tvec = cv2.solvePnP(obj, ci, K, None, flags=cv2.SOLVEPNP_IPPE)
    if not ok:
        return np.zeros((361, 2), np.float32)
    R = cv2.Rodrigues(rvec)[0]
    cam = -R.T @ tvec.ravel()
    z = h if cam[2] > 0 else -h
    c, r = np.arange(361) % 19, np.arange(361) // 19
    top = np.stack([c * PITCH[0], r * PITCH[1], np.full(361, z)], 1)
    pi = cv2.projectPoints(top, rvec, tvec, K, None)[0].reshape(-1, 2)
    pw = np.hstack([pi, np.ones((361, 1))]) @ H.T
    pw = pw[:, :2] / pw[:, 2:3]
    off = pw - np.stack([_XS, _YS], 1)
    n = np.linalg.norm(off, axis=1, keepdims=True)
    off = off * np.minimum(1.0, 14.0 / np.maximum(n, 1e-6))        # 말이 안 되게 크면 줄인다
    return off.astype(np.float32)


class Reader2:
    def __init__(self, k=13, t_motion=10.0):
        self.k = k
        self.t_motion = float(__import__("os").environ.get("RECORD_TMOTION", t_motion))
        self.off = np.zeros((361, 2), np.float32)
        self.bL = self.bC = self.bK = None
        self.prev = None
        self.last = None
        self._run = np.zeros(361, np.int32)

    def set_view(self, H, shape):
        self.off = stone_offsets(H, shape)
        self.elev = view_elevation(H, shape)
        self.prev = None

    def _feat(self, warped):
        lab = cv2.cvtColor(warped, cv2.COLOR_BGR2LAB).astype(np.float32)
        L = lab[:, :, 0]
        C = np.hypot(lab[:, :, 1] - 128.0, lab[:, :, 2] - 128.0)
        Lb = cv2.blur(L, (self.k, self.k))
        Cb = cv2.blur(C, (self.k, self.k))
        bh = cv2.morphologyEx(L.astype(np.uint8), cv2.MORPH_BLACKHAT, _BH).astype(np.float32)
        Kb = cv2.blur(bh, (21, 21))
        sx = np.clip(np.rint(_XS + self.off[:, 0]).astype(int), 0, SIZE - 1)
        sy = np.clip(np.rint(_YS + self.off[:, 1]).astype(int), 0, SIZE - 1)
        return L, Lb[_YS, _XS], Cb[_YS, _XS], Kb[_YS, _XS], Lb[sy, sx], Cb[sy, sx]

    def set_base(self, warped_frames):
        fs = [self._feat(w) for w in warped_frames]
        self.bL = np.maximum(np.mean([f[1] for f in fs], axis=0), 1.0)
        self.bC = np.maximum(np.mean([f[2] for f in fs], axis=0), 1.0)
        self.bK = np.maximum(np.mean([f[3] for f in fs], axis=0), 0.5)
        self.prev = None
        # 기준을 잡는 순간 판 위에 뭔가 있던 칸(손, 이미 놓인 돌)은 둘레에서 짐작한 값으로 바꾼다
        x, y = (_XS - SIZE / 2) / SIZE, (_YS - SIZE / 2) / SIZE
        A = np.stack([x * x, x * y, y * y, x, y, np.ones(361)], 1)
        for b in (self.bL, self.bC):
            keep = np.ones(361, bool)
            for _ in range(3):
                pred = A @ np.linalg.lstsq(A[keep], b[keep], rcond=None)[0]
                keep = np.abs(b / np.maximum(pred, 1.0) - 1.0) < 0.12
                if keep.sum() < 60:
                    break
            else:
                b[~keep] = pred[~keep]
        bad = self.bK < 0.4 * np.median(self.bK)
        inner = (_XS > M) & (_XS < M + 18 * S) & (_YS > M) & (_YS < M + 18 * S)
        self.bK[bad & inner] = np.median(self.bK[inner])

    def _gain(self, v, base, cand):
        """이 장의 값이 기준의 몇 배인가를 판 위의 평면으로(밝기와 색 각각)."""
        ratio = v / base
        if cand.sum() < 12:
            return np.full(361, float(np.median(ratio)), np.float32)
        x, y = (_XS - SIZE / 2) / SIZE, (_YS - SIZE / 2) / SIZE
        A = np.stack([x, y, np.ones(361)], 1)
        pred = np.full(361, float(np.median(ratio[cand])))
        for tol in (0.25, 0.12, 0.08):
            keep = cand & (np.abs(ratio / pred - 1.0) < tol)
            if keep.sum() < 12:
                break
            p = np.linalg.lstsq(A[keep], ratio[keep], rcond=None)[0]
            pred = np.maximum(A @ p, 0.05)
        return np.clip(pred, 0.3, 3.0).astype(np.float32)

    def classify(self, warped, board=None):
        L, Lg, Cg, Kg, Ls, Cs = self._feat(warped)
        # 줄이 또렷이 보이는 칸은 빈칸이다. 그런 칸들로 그 장의 밝기와 색이 기준의 몇 배인지 맞춘다
        # (사진마다 노출도 색온도도 다르다. 밝기만 맞추면 색이 달라졌다는 이유로 빈칸을 가려짐으로 읽었다)
        cand = Kg > 0.55 * self.bK
        if board is not None:
            cand &= np.array(board) == EMPTY
        gain = self._gain(Lg, self.bL, cand)
        gc = self._gain(Cg, self.bC, cand)
        expL, expC = gain * self.bL, gc * self.bC
        if self.prev is None:
            Mo = np.zeros(361, np.float32)
        else:
            Mo = cv2.blur(np.abs(L - self.prev), (self.k, self.k))[_YS, _XS]
        self.prev = L

        rl, rc = Lg / expL, Cg / expC
        rs, cs = Ls / expL, Cs / expC
        kr = Kg / (self.bK * gain)                 # 줄이 얼마나 보이는가(1 = 빈 판 때만큼)
        empty = (np.abs(rl - 1.0) < 0.13) & (np.abs(rc - 1.0) < 0.35) & (kr > 0.4)
        # 돌은 두께 때문에 밀려 보이는데 그 양을 정확히는 모른다. 교차점 자리와 밀린 자리 둘 다 본다
        lo, hi = np.minimum(rl, rs), np.maximum(rl, rs)
        black = (~empty) & ((lo < 0.5) | (hi < 0.65))
        # 흰 돌: 줄이 안 보이고, 색이 빠졌거나(흰 조개·유리) 판보다 뚜렷이 밝다(누런 돌)
        white = (~empty) & (~black) & (kr < 0.5) & (((np.minimum(rc, cs) < 0.6) & (hi > 0.8)) | (hi > 1.15))
        obs = np.full(361, OCCLUDED, np.uint8)
        obs[empty] = EMPTY
        obs[black] = BLACK
        obs[white] = WHITE
        obs[Mo > self.t_motion] = OCCLUDED
        self.last = dict(Mo=Mo, rl=rl, rc=rc, rs=rs, cs=cs, K=kr, gain=gain, gc=gc, Lg=Lg, Cg=Cg, Kg=Kg)
        return tuple(int(v) for v in obs)

    def adapt(self, obs, board, rate=0.05):
        """기록도 빈칸이고 지금도 빈칸으로 읽힌 칸은 기준을 조금씩 따라가게 한다(조명·그림자가 천천히 바뀜)."""
        if self.last is None:
            return
        o, bd = np.array(obs), np.array(board)
        ok = (o == EMPTY) & (bd == EMPTY) & (self.last["Mo"] < 4.0)
        for b, cur in ((self.bL, self.last["Lg"]), (self.bC, self.last["Cg"]), (self.bK, self.last["Kg"])):
            b[ok] += rate * (cur[ok] - b[ok])
        # 기준이 틀린 칸 고치기: 줄이 또렷이 보이고 오래 가만히 있는데도 "가려짐"으로 읽히는 칸은
        # 가려진 것이 아니라 기준이 잘못 잡힌 것이다(기준을 잡는 순간 손이 걸쳐 있었다 등). 지금 모습으로 바꾼다.
        stuck = (o == OCCLUDED) & (bd == EMPTY) & (self.last["Mo"] < 4.0) & (self.last["K"] > 0.6)
        self._run = np.where(stuck, self._run + 1, 0)
        fix = self._run >= 15
        if fix.any():
            g = self.last["gain"]
            self.bL[fix] = np.maximum(self.last["Lg"][fix] / g[fix], 1.0)
            self.bC[fix] = np.maximum(self.last["Cg"][fix] / np.maximum(self.last["gc"][fix], 0.05), 1.0)
            self._run[fix] = 0

    def rebase(self, warped, board):
        """카메라 자리가 바뀌었다: 빛이 드는 모양도 달라졌으니 기준을 지금 그림에서 다시 잡는다.
        칸마다의 값을 그대로 쓰면 그 순간 손이 걸친 칸이 기준에 박히므로, 빈칸들에 매끈한 면을 맞춰 쓴다."""
        _, Lg, Cg, Kg, _, _ = self._feat(warped)
        emp = np.array(board) == EMPTY
        if emp.sum() < 30:
            return
        cand = emp & (np.abs(Cg / np.median(Cg[emp]) - 1) < 0.35) & (np.abs(Lg / np.median(Lg[emp]) - 1) < 0.25)
        x, y = (_XS - SIZE / 2) / SIZE, (_YS - SIZE / 2) / SIZE
        A = np.stack([x * x, x * y, y * y, x, y, np.ones(361)], 1)
        out = []
        for v in (Lg, Cg):
            keep = cand.copy()
            pred = np.full(361, float(np.median(v[cand])))
            for tol in (0.2, 0.1):
                keep = cand & (np.abs(v / pred - 1) < tol)
                if keep.sum() < 20:
                    break
                pred = A @ np.linalg.lstsq(A[keep], v[keep], rcond=None)[0]
            out.append(np.maximum(pred, 1.0).astype(np.float32))
        self.bL, self.bC = out
        self.bK = np.maximum(self.bK * float(np.median(Kg[cand] / self.bK[cand])), 0.5)
        self.prev = None
