"""영상 → 관찰(361칸). 첫 버전: 학습 모델 없이 빈 판과의 차이로 가린다.

순서
1. 판의 네 귀(모서리 교차점)를 알면 판을 위에서 본 정사각형으로 편다.
2. 빈 판을 한 번 찍어 기준으로 삼는다.
3. 칸마다 기준과 비교해 빈칸 / 흑 / 백 / 가려짐으로 가린다.
   - 기준과 거의 같으면 빈칸
   - 훨씬 어두우면 흑
   - 더 밝고 색이 빠졌으면(나무색이 아니면) 백
   - 달라졌는데 둘 다 아니면 가려짐(손, 팔)
   - 직전 장과 달라지는 중인 칸도 가려짐

이 버전의 목적은 오늘 바로 돌려 보고 영상을 모으는 것이다. 모은 영상으로 학습한 모델이 이 파일의 classify를 대신하게 된다.
"""
import cv2
import numpy as np

from .rules import EMPTY, BLACK, WHITE, OCCLUDED

S = 32            # 편 그림에서 한 칸의 크기(px)
M = 32            # 바깥 여백
SIZE = 18 * S + 2 * M


def cell_xy(i):
    r, c = divmod(i, 19)
    return M + c * S, M + r * S


_XS = np.array([cell_xy(i)[0] for i in range(361)])
_YS = np.array([cell_xy(i)[1] for i in range(361)])


def homography(corners):
    """corners: 영상에서 찍은 네 귀 교차점 (왼쪽 위, 오른쪽 위, 오른쪽 아래, 왼쪽 아래)."""
    src = np.array(corners, dtype=np.float32)
    dst = np.array([[M, M], [M + 18 * S, M], [M + 18 * S, M + 18 * S], [M, M + 18 * S]], dtype=np.float32)
    return cv2.getPerspectiveTransform(src, dst)


def warp(frame, H):
    return cv2.warpPerspective(frame, H, (SIZE, SIZE), flags=cv2.INTER_AREA)


def _cells(img, k):
    """칸 중심 둘레 k×k 평균을 361개 뽑는다."""
    b = cv2.blur(img, (k, k))
    return b[_YS, _XS].astype(np.float32)


class Reader:
    def __init__(self, patch=0.6, t_same=10.0, t_motion=9.0):
        self.k = int(S * patch) | 1     # 칸에서 보는 영역의 한 변
        self.t_same = t_same            # 기준과의 차이가 이보다 작으면 빈칸
        self.t_motion = t_motion        # 직전 장과의 차이가 이보다 크면 움직이는 중
        self.base = None                # 빈 판 (편 그림, 회색)
        self.bV = self.bS = None
        self.prev = None
        self.last = None                # 마지막으로 뽑은 칸별 수치 (기록·학습용)

    def set_base(self, warped_frames):
        g = np.mean([cv2.cvtColor(w, cv2.COLOR_BGR2GRAY).astype(np.float32) for w in warped_frames], axis=0)
        hsv = cv2.cvtColor(warped_frames[-1], cv2.COLOR_BGR2HSV)
        self.base = g
        self._shift()
        self.bV = _cells(g, self.k)
        self.bS = _cells(hsv[:, :, 1], self.k)
        self.prev = None

    def classify(self, warped):
        gray = cv2.cvtColor(warped, cv2.COLOR_BGR2GRAY).astype(np.float32)
        sat = cv2.cvtColor(warped, cv2.COLOR_BGR2HSV)[:, :, 1]
        V = _cells(gray, self.k)
        Sa = _cells(sat, self.k)
        # 기준과의 차이는 기준을 상하좌우로 2px 까지 밀어 본 것 가운데 가장 작은 값으로 잰다.
        # 판이 1~2px 어긋나기만 해도 가는 줄이 엇갈려 "달라졌다"로 읽히는 것을 막기 위함이다.
        # (흐리게 해서 재는 방법은 줄무늬 단서가 사라져 손을 빈칸으로 읽었다. 쓰지 말 것.)
        P = gray[self._py, self._px]                                  # (361, k, k) 칸마다의 조각
        D = np.abs(self.base_shift - P[None]).mean(axis=(2, 3)).min(axis=0)
        if self.prev is None:
            Mo = np.zeros(361, np.float32)
        else:
            Mo = _cells(np.abs(gray - self.prev), self.k)
        self.prev = gray

        obs = np.full(361, OCCLUDED, np.uint8)
        same = D < self.t_same
        black = (~same) & (V < self.bV - np.maximum(35.0, 0.35 * self.bV))
        white = (~same) & (~black) & (V > self.bV + 8.0) & (Sa < 0.6 * self.bS + 6.0)
        obs[same] = EMPTY
        obs[black] = BLACK
        obs[white] = WHITE
        obs[Mo > self.t_motion] = OCCLUDED
        self.last = dict(V=V, S=Sa, D=D, Mo=Mo)
        return tuple(int(x) for x in obs)

    def adapt(self, warped, board):
        """확정된 판에서 빈칸인 곳의 기준을 조금씩 따라가게 한다(조명이 천천히 바뀌는 것 대응)."""
        gray = cv2.cvtColor(warped, cv2.COLOR_BGR2GRAY).astype(np.float32)
        if self.last is None:
            return
        still = self.last["Mo"] < 3.0
        for i in range(361):
            if board[i] == EMPTY and still[i] and self.last["D"][i] < self.t_same:
                x, y = cell_xy(i)
                h = self.k // 2
                sl = (slice(y - h, y + h + 1), slice(x - h, x + h + 1))
                self.base[sl] = 0.97 * self.base[sl] + 0.03 * gray[sl]
        self._shift()
        self.bV = _cells(self.base, self.k)

    def _shift(self):
        """기준에서 칸마다의 조각을 -2..2px 밀어 가며 뽑아 둔 것 (25, 361, k, k).
        classify 가 이 가운데 가장 잘 맞는 것과 비교한다."""
        h = self.k // 2
        off = np.arange(-h, h + 1)
        self._py = (_YS[:, None, None] + off[None, :, None])          # (361, k, 1)
        self._px = (_XS[:, None, None] + off[None, None, :])          # (361, 1, k)
        self.base_shift = np.stack([self.base[self._py + dy, self._px + dx]
                                    for dy in range(-2, 3) for dx in range(-2, 3)]).astype(np.float32)


def draw_board(obs, board, last=None):
    """읽은 결과를 그린 판(확인용). board=확정된 판, obs=이번 장 관찰."""
    img = np.full((SIZE, SIZE, 3), (110, 180, 220), np.uint8)
    for n in range(19):
        p = M + n * S
        cv2.line(img, (M, p), (M + 18 * S, p), (40, 70, 100), 1)
        cv2.line(img, (p, M), (p, M + 18 * S), (40, 70, 100), 1)
    for i in range(361):
        x, y = cell_xy(i)
        if board[i] == BLACK:
            cv2.circle(img, (x, y), 13, (20, 20, 20), -1, cv2.LINE_AA)
        elif board[i] == WHITE:
            cv2.circle(img, (x, y), 13, (245, 245, 245), -1, cv2.LINE_AA)
            cv2.circle(img, (x, y), 13, (60, 60, 60), 1, cv2.LINE_AA)
        if obs is not None and obs[i] == OCCLUDED:
            cv2.rectangle(img, (x - 5, y - 5), (x + 5, y + 5), (60, 60, 230), 1)
        elif obs is not None and obs[i] != board[i]:
            cv2.circle(img, (x, y), 6, (0, 140, 255), 2, cv2.LINE_AA)
    if last is not None:
        x, y = cell_xy(last)
        cv2.circle(img, (x, y), 5, (60, 60, 230), -1, cv2.LINE_AA)
    return img
