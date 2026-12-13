"""줄(격자)로 판의 위치를 맞춘다.

테두리 추적(session.Aligner)은 실제 대회 영상에서 통하지 않았다: 두꺼운 판은 옆면이 같이 보이고,
카메라가 조금씩 계속 흐른다. 여기서는 편 그림에서 19×19 줄이 실제로 어디에 있는지를 재서 맞춘다.

- 줄은 가늘고 어두운 선이다. 블랙햇(닫기 − 원본)으로 그런 선만 남긴다(돌처럼 큰 덩어리는 사라진다).
- 줄마다 여러 자리에서, 줄에 수직인 방향으로 ±reach px 안의 가장 강한 자리를 찾는다.
- 그 어긋남들을 한꺼번에 설명하는 변환(8개 값)을 최소제곱으로 구한다. 돌·손에 가린 자리는
  반응이 약해 빠지고, 엉뚱한 자리는 되풀이 맞춤에서 걸러진다.
- reach 가 반 칸(16px)보다 작으므로, 반 칸 안쪽으로 들어와 있는 한 옆 줄과 헷갈리지 않는다.
  그보다 크게 밀린 경우는 score() 로 후보를 견줘 고른다(바깥 줄 자리에 줄이 없어야 한다).
"""
import cv2
import numpy as np

from .vision import S, M, SIZE

_K = cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (7, 7))
_POS = M + S * np.arange(19)


def line_maps(gray):
    """(가로줄 반응, 세로줄 반응). 줄 방향으로 평균해 잡음을 줄인다."""
    bh = cv2.morphologyEx(gray, cv2.MORPH_BLACKHAT, _K).astype(np.float32)
    return cv2.blur(bh, (9, 1)), cv2.blur(bh, (1, 9))


def _samples(resp, horizontal, reach, skip):
    """줄 위의 자리마다 (모델 x, 모델 y, 어긋남, 세기)."""
    # 19줄 × 줄 위의 자리들을 한꺼번에 계산한다(자리마다 파이썬으로 돌면 한 장에 수십 ms 가 든다)
    along = np.arange(M + 4, M + 18 * S - 3, 8)
    offs = np.arange(-reach, reach + 1)
    pp = _POS[:, None, None] + offs[None, None, :]            # (19, 1, R) 줄에 수직인 방향
    qq = along[None, :, None]                                 # (1, A, 1) 줄을 따라가는 방향
    if horizontal:
        P = resp[pp, qq]                                      # (19, A, R)
        xs, ys = np.broadcast_to(along[None, :], (19, len(along))), np.broadcast_to(_POS[:, None], (19, len(along)))
    else:
        P = resp[qq, pp]
        xs, ys = np.broadcast_to(_POS[:, None], (19, len(along))), np.broadcast_to(along[None, :], (19, len(along)))
    k = P.argmax(axis=2)
    v = P.max(axis=2)
    ok = (v >= 6.0) & (k > 0) & (k < len(offs) - 1)
    if skip is not None:
        ok &= skip[ys, xs] == 0
    # 다른 봉우리가 비슷하게 세면(어느 줄인지 모호) 버린다
    far = np.abs(offs[None, None, :] - offs[k][:, :, None]) > 5
    ok &= np.where(far, P, 0.0).max(axis=2) <= 0.7 * v
    kc = np.clip(k, 1, len(offs) - 2)[:, :, None]
    a = np.take_along_axis(P, kc - 1, 2)[:, :, 0]
    c = np.take_along_axis(P, kc + 1, 2)[:, :, 0]
    den = a - 2 * v + c
    d = offs[k] + np.where(den != 0, 0.5 * (a - c) / np.where(den != 0, den, 1.0), 0.0)
    return xs[ok].astype(np.float64), ys[ok].astype(np.float64), d[ok].astype(np.float64)


def stone_mask(board):
    """기록에 돌이 있는 자리 둘레(줄이 안 보이는 곳)."""
    m = np.zeros((SIZE, SIZE), np.uint8)
    for i, v in enumerate(board):
        if v:
            r, c = divmod(i, 19)
            cv2.circle(m, (M + c * S, M + r * S), 17, 1, -1)
    return m


def fit(gray, board=None, reach=11):
    """(W, 믿을 만한 정도, 네 귀가 밀린 크기 px). 모델의 점 x 는 지금 그림의 W·x 에 있다.
    못 구하면 (None, 0, 0)."""
    rh, rv = line_maps(gray)
    skip = stone_mask(board) if board is not None else None
    hs = _samples(rh, True, reach, skip)
    vs = _samples(rv, False, reach, skip)
    total = 2 * 19 * len(np.arange(M + 4, M + 18 * S - 3, 8))
    nh0, nv0 = len(hs[0]), len(vs[0])
    if nh0 < 60 or nv0 < 60:
        return None, 0.0, 0.0
    c, s = SIZE / 2.0, SIZE / 2.0
    u, v = (hs[0] - c) / s, (hs[1] - c) / s     # 가로줄: y' − y = d
    z, o = np.zeros(nh0), np.ones(nh0)
    Ah = np.stack([z, z, z, u, v, o, -u * v, -v * v], 1)
    u, v = (vs[0] - c) / s, (vs[1] - c) / s     # 세로줄: x' − x = d
    z, o = np.zeros(nv0), np.ones(nv0)
    Av = np.stack([u, v, o, z, z, z, -u * u, -u * v], 1)
    A, b = np.vstack([Ah, Av]), np.concatenate([hs[2], vs[2]]) / s
    keep = np.ones(len(b), bool)
    p = np.zeros(8)
    for _ in range(5):
        if keep.sum() < 80:
            return None, 0.0, 0.0
        p = np.linalg.lstsq(A[keep], b[keep], rcond=None)[0]
        r = np.abs(A @ p - b) * s
        keep = r <= max(1.5, 2.5 * float(np.median(r[keep])))
    D = np.array([[1 + p[0], p[1], p[2]], [p[3], 1 + p[4], p[5]], [p[6], p[7], 1]])
    N = np.array([[1 / s, 0, -c / s], [0, 1 / s, -c / s], [0, 0, 1]])
    W = np.linalg.inv(N) @ D @ N
    g = np.array([[M, M, 1], [M + 18 * S, M, 1], [M + 18 * S, M + 18 * S, 1], [M, M + 18 * S, 1]], np.float64).T
    q = W @ g
    q = q[:2] / q[2]
    # 가로줄·세로줄 양쪽에서 고르게 남아야 믿는다
    nh = int(keep[:nh0].sum()); nv = int(keep[nh0:].sum())
    if skip is not None:                        # 돌에 가려 애초에 못 재는 자리는 분모에서 뺀다
        along = np.arange(M + 4, M + 18 * S - 3, 8)
        free = sum(int((skip[p, along] == 0).sum()) + int((skip[along, p] == 0).sum()) for p in _POS)
        total = max(200, free)
    conf = min(nh, nv) * 2.0 / total
    return W, float(conf), float(np.abs(q - g[:2]).max())


PAD = 48
_T = np.array([[1, 0, PAD], [0, 1, PAD], [0, 0, 1]], np.float64)
WS = SIZE + 2 * PAD


def wide_gray(frame, H):
    """판 바깥 한 칸 반까지 넓게 편 회색 그림."""
    g = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY) if frame.ndim == 3 else frame
    return cv2.warpPerspective(g, _T @ H, (WS, WS), flags=cv2.INTER_AREA)


def check(wide, board=None):
    """제자리에 맞았는가: (안쪽 줄 세기, 가장 약한 끝줄 / 안쪽, 가장 센 바깥 자리 / 안쪽).
    한 칸 어긋나면 한쪽 바깥 자리에 줄이 걸리고 반대쪽 끝줄 자리가 빈다."""
    rh, rv = line_maps(wide)
    skip = stone_mask(board) if board is not None else np.zeros((SIZE, SIZE), np.uint8)
    lo, hi = PAD + M, PAD + M + 18 * S

    def band(p, horizontal):
        if horizontal:
            return np.max(rh[p - 2:p + 3, lo:hi + 1], axis=0)
        return np.max(rv[lo:hi + 1, p - 2:p + 3], axis=1)

    ins, edge, out = [], [], []
    for k in range(-1, 20):
        p = PAD + M + k * S
        a, b = band(p, True), band(p, False)
        if 0 <= k <= 18:
            mh = skip[M + k * S, M:M + 18 * S + 1] == 0
            mv = skip[M:M + 18 * S + 1, M + k * S] == 0
            if mh.sum() > 60:
                (edge if k in (0, 18) else ins).append(float(a[mh].mean()))
            if mv.sum() > 60:
                (edge if k in (0, 18) else ins).append(float(b[mv].mean()))
        else:
            out.append(float(a.mean())); out.append(float(b.mean()))
    if len(ins) < 10 or not edge:
        return 0.0, 0.0, 9.0
    inside = float(np.median(ins))
    return inside, min(edge) / max(inside, 1e-6), max(out) / max(inside, 1e-6)


def hoshi_votes(wide):
    """화점(별점) 아홉 자리 가운데, 그 자리가 한 칸 옆 네 자리보다 또렷이 어두운 곳의 수.
    판 테두리가 바깥 줄에서 한 칸쯤 떨어진 판은 "바깥에 줄이 하나 더 있다"처럼 보여 한 칸 어긋난 것과 구별이 안 된다.
    화점은 제자리에 맞았을 때만 그 아홉 자리에 온다. 돌에 덮인 화점은 세지 않는다."""
    g = wide.astype(np.float32)
    votes = 0
    for i in (3, 9, 15):
        for j in (3, 9, 15):
            x, y = PAD + M + i * S, PAD + M + j * S
            c = float(g[y - 2:y + 3, x - 2:x + 3].mean())
            nb = [float(g[y + dy - 2:y + dy + 3, x + dx - 2:x + dx + 3].mean()) for dx, dy in ((S, 0), (-S, 0), (0, S), (0, -S))]
            if min(nb) < 90 or max(nb) - min(nb) > 40:      # 옆 자리에 돌이 있다: 비교할 수 없다
                continue
            if c < min(nb) - 6.0 and c > 40:                # 화점은 줄 교차점보다 어둡지만 검은 돌만큼은 아니다
                votes += 1
    return votes


def good(wide, board=None):
    inside, e, o = check(wide, board)
    return inside >= 5.0 and e >= 0.45 and (o <= 0.55 or hoshi_votes(wide) >= 3)


def _quad(hull):
    """볼록 껍질에서 가장 큰 네 변을 골라 네 귀를 구한다. 못 구하면 None."""
    pts = hull.reshape(-1, 2).astype(np.float64)
    n = len(pts)
    if n < 4:
        return None
    peri = cv2.arcLength(hull, True)
    for eps in np.linspace(0.01, 0.08, 15):
        ap = cv2.approxPolyDP(hull, eps * peri, True)
        if len(ap) == 4:
            q = ap.reshape(4, 2).astype(np.float64)
            break
    else:
        return None
    # 껍질의 점들을 가까운 변에 나눠 직선을 다시 맞춘다(approxPolyDP 의 귀는 껍질의 점이라 조금 안쪽이다)
    dense = []
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]
        k = max(2, int(np.linalg.norm(b - a) / 4))
        dense.extend(a + (b - a) * t for t in np.linspace(0, 1, k, endpoint=False))
    dense = np.array(dense)
    lines = []
    for i in range(4):
        a, b = q[i], q[(i + 1) % 4]
        d = (b - a) / max(np.linalg.norm(b - a), 1e-9)
        nrm = np.array([-d[1], d[0]])
        t = (dense - a) @ d
        dist = np.abs((dense - a) @ nrm)
        sel = dense[(dist < 6) & (t > 0.1 * np.linalg.norm(b - a)) & (t < 0.9 * np.linalg.norm(b - a))]
        if len(sel) < 5:
            lines.append((a, d))
            continue
        vx, vy, x0, y0 = cv2.fitLine(sel.astype(np.float32), cv2.DIST_HUBER, 0, 0.01, 0.01).ravel()
        lines.append((np.array([x0, y0], np.float64), np.array([vx, vy], np.float64)))
    out = []
    for i in range(4):
        (p1, d1), (p2, d2) = lines[i - 1], lines[i]
        A = np.array([d1, -d2]).T
        if abs(np.linalg.det(A)) < 1e-9:
            return None
        t = np.linalg.solve(A, p2 - p1)
        out.append(p1 + d1 * t[0])
    return np.array(out)


def _quad_long(hull):
    """껍질의 변을 방향이 같은 것끼리 이어 붙여 가장 긴 넷을 고르고, 이웃한 것끼리 만나는 점을 귀로 삼는다.
    귀 근처가 돌에 가려 껍질의 귀가 잘려 나가도 변의 긴 부분만 남아 있으면 귀를 되살린다."""
    pts = hull.reshape(-1, 2).astype(np.float64)
    n = len(pts)
    if n < 4:
        return None
    segs = []                                   # [시작 번호, 끝 번호, 길이]
    for i in range(n):
        a, b = pts[i], pts[(i + 1) % n]
        L = float(np.linalg.norm(b - a))
        if L < 1e-6:
            continue
        ang = np.arctan2(b[1] - a[1], b[0] - a[0])
        if segs:
            s = segs[-1]
            a0, b0 = pts[s[0]], pts[s[1] % n]
            ang0 = np.arctan2(b0[1] - a0[1], b0[0] - a0[0])
            d = abs((ang - ang0 + np.pi) % (2 * np.pi) - np.pi)
            if d < np.radians(4):
                s[1] = i + 1; s[2] += L
                continue
        segs.append([i, i + 1, L])
    if len(segs) > 1:                           # 처음과 끝이 같은 변이면 잇는다
        s, e = segs[0], segs[-1]
        a0, b0 = pts[s[0]], pts[s[1] % n]; a1, b1 = pts[e[0]], pts[e[1] % n]
        d = abs((np.arctan2(b0[1] - a0[1], b0[0] - a0[0]) - np.arctan2(b1[1] - a1[1], b1[0] - a1[0]) + np.pi) % (2 * np.pi) - np.pi)
        if d < np.radians(4):
            segs[0] = [e[0] - n, s[1], s[2] + e[2]]; segs.pop()
    if len(segs) < 4:
        return None
    top = sorted(sorted(segs, key=lambda s: -s[2])[:4], key=lambda s: s[0])
    lines = []
    for s in top:
        a, b = pts[s[0] % n], pts[s[1] % n]
        lines.append((a, (b - a) / np.linalg.norm(b - a)))
    out = []
    for i in range(4):
        (p1, d1), (p2, d2) = lines[i - 1], lines[i]
        A = np.array([d1, -d2]).T
        if abs(np.linalg.det(A)) < 0.2:
            return None
        t = np.linalg.solve(A, p2 - p1)
        out.append(p1 + d1 * t[0])
    return np.array(out)


def find(frame):
    """영상에서 줄무늬 덩어리를 찾아 판의 네 귀 후보를 돌려준다(영상 좌표, 시계 방향, 시작 귀는 모름).
    줄들이 서로 이어진 그물의 볼록 껍질이 곧 바깥 줄 네 개다. 돌은 블랙햇에서 사라지므로 껍질을 밀어내지 않는다."""
    gray = cv2.cvtColor(frame, cv2.COLOR_BGR2GRAY)
    h, w = gray.shape
    sc = 720.0 / max(h, w)
    g = cv2.resize(gray, None, fx=sc, fy=sc, interpolation=cv2.INTER_AREA) if sc < 1 else gray
    if sc >= 1:
        sc = 1.0
    bh = cv2.morphologyEx(g, cv2.MORPH_BLACKHAT, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5)))
    out = []
    for thr in (10, 16, 24):
        m = (bh > thr).astype(np.uint8)
        m = cv2.dilate(m, np.ones((3, 3), np.uint8))
        n, lab, st, _ = cv2.connectedComponentsWithStats(m, connectivity=8)
        if n < 2:
            continue
        order = np.argsort(-st[1:, cv2.CC_STAT_AREA])[:3] + 1
        order = [k for k in order if st[k, cv2.CC_STAT_AREA] >= 0.004 * g.size]
        # 돌이 많으면 그물이 여러 조각으로 끊긴다. 큰 조각 하나씩과, 큰 것부터 합친 것도 후보로 본다
        groups = [[k] for k in order] + [list(order[:j]) for j in range(2, len(order) + 1)]
        for grp in groups:
            ys, xs = np.nonzero(np.isin(lab, grp))
            if len(xs) < 50:
                continue
            hull = cv2.convexHull(np.stack([xs, ys], 1).astype(np.int32))
            if cv2.contourArea(hull) < 0.04 * g.size:
                continue
            for fn in (_quad, _quad_long):
                q = fn(hull)
                if q is not None and cv2.contourArea(q.astype(np.float32)) > 0.03 * g.size:
                    out.append(q / sc)
    return out


def in_frame(H, shape, margin=4):
    """판의 네 귀(바깥 줄의 교차점)가 모두 화면 안에 있는가. 판이 잘린 화면에서는 줄이 화면 끝까지 이어져
    어디가 첫 줄인지 알 수 없다."""
    g = np.array([[M, M, 1], [M + 18 * S, M, 1], [M + 18 * S, M + 18 * S, 1], [M, M + 18 * S, 1]], np.float64).T
    p = np.linalg.inv(H) @ g
    p = p[:2] / p[2]
    h, w = shape[:2]
    return bool((p[0] > margin).all() and (p[0] < w - margin).all() and (p[1] > margin).all() and (p[1] < h - margin).all())


_corner_net = [None, False]      # (모델, 불러 보았는가)


def model_quad(frame):
    """귀 찾기 모델(CornerNet)이 본 네 귀. 줄무늬 방식이 판 옆의 물건·자막과 판을 한 덩어리로 묶어 엉뚱한 네모를 잡는
    화면에서도 이 모델은 판을 제대로 짚는다(신한은행 중계 6장 중 줄무늬 2장 오답·4장 실패, 모델 6장 정답).
    정밀하지는 않으므로(판 변의 2~6%) 출발점으로만 쓰고, 줄에 맞추는 일은 fit 이 한다. 모델이 없으면 빈 목록."""
    import os
    from . import nn
    if nn.mode() != 'torch':
        h, w = frame.shape[:2]
        x = (cv2.resize(frame, (256, 256), interpolation=cv2.INTER_AREA).astype(np.float32) / 255.0).transpose(2, 0, 1)[None]
        q = nn.run('corner_v1_h8', x)[0].astype(np.float64) * np.array([w, h])
        return [q]
    if not _corner_net[1]:
        _corner_net[1] = True
        path = os.environ.get("RECORD_CORNER_MODEL") or os.path.join(
            os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "model", "corner_v1_h8.pt")
        try:
            import torch
            from train_corners import CornerNet
            net = CornerNet()
            net.load_state_dict(torch.load(path, map_location="cpu"))
            net.eval()
            _corner_net[0] = net
        except Exception:
            _corner_net[0] = None
    net = _corner_net[0]
    if net is None:
        return []
    import torch
    h, w = frame.shape[:2]
    x = torch.from_numpy(cv2.resize(frame, (256, 256), interpolation=cv2.INTER_AREA)).float().permute(2, 0, 1)[None] / 255.0
    with torch.no_grad():
        q = net(x)[0].numpy().astype(np.float64) * np.array([w, h])
    return [q]


def locate(frame, board=None, prev_H=None):
    """영상에서 판을 처음부터 찾는다. (H, 믿을 만한 정도) 또는 (None, 0).
    돌이 놓인 판이면 board(기록)를 주면 네 방향 가운데 돌이 맞는 쪽을 고른다. 없으면 prev_H 와 가까운 쪽."""
    from .vision import homography, warp
    best = None
    seen = []
    lines = find(frame)
    for n_q, q in enumerate(lines + model_quad(frame)):
        from_model = n_q >= len(lines)
        q = order_cw(q)
        if any(np.abs(q - s).max() < 6 for s in seen):
            continue
        seen.append(q)
        H = homography(q).astype(np.float64)
        conf, total = 0.0, 0.0
        for _ in range(5):
            W, conf, moved = fit(cv2.cvtColor(warp(frame, H), cv2.COLOR_BGR2GRAY))
            if W is None:
                break
            H = np.linalg.inv(W) @ H
            total += moved
            if moved < 0.5:
                break
        if W is None or conf < 0.45:
            continue
        if not in_frame(H, frame.shape):
            continue
        wide = wide_gray(frame, H)
        inside, e, o = check(wide)
        if inside < 5.0 or e < 0.2:
            continue
        if o > 0.5:
            # 바깥에 줄처럼 보이는 것이 있다: 한 칸 어긋났거나, 판 테두리가 가까운 판이다. 화점으로 가린다
            # 돌이 많아 화점이 가려진 판은 화점으로 못 가린다. 그때는 귀 찾기 모델이 짚은 자리에서
            # 반 칸 넘게 움직이지 않았고 양 끝줄이 또렷하면 받아들인다(한 칸 어긋났다면 모델과 한 칸 차이가 난다)
            if hoshi_votes(wide) < 3 and not (from_model and total <= 0.5 * S and e >= 0.45):
                continue
            o = 0.5
        if best is None or conf - o > best[1]:
            best = (H, conf - o, conf)
    if best is None:
        return None, 0.0
    return best[0], best[2]


_ROT = np.array([[0, -1, SIZE], [1, 0, 0], [0, 0, 1]], np.float64)     # 편 그림을 90도 돌리기


def rotations(H):
    out = [H]
    for _ in range(3):
        out.append(_ROT @ out[-1])
    return out


def order_cw(q):
    """네 귀를 시계 방향(영상 좌표, y 아래)으로, 왼쪽 위에 가장 가까운 귀부터."""
    c = q.mean(axis=0)
    ang = np.arctan2(q[:, 1] - c[1], q[:, 0] - c[0])
    q = q[np.argsort(ang)]
    k = int(np.argmin(q[:, 0] + q[:, 1]))
    return np.roll(q, -k, axis=0)


