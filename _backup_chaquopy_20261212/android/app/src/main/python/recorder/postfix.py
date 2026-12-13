"""기록이 끝난 뒤 한 번 훑어 "못 본 수"를 바둑 규칙으로 채운다.

흑이 둔 것은 아는데 자리를 못 봐서 "못 본 수"로 적은 뒤, 같은 색 돌이 늦게 보여 몇 수 뒤에 따로 적히는 일이 있다.
그러면 차례를 맞추느라 반대 색 "못 본 수"가 하나 더 끼고, 그 사이 수들은 한 칸씩 밀린다.
(우경주 1판 42°: 19수 흑 H2 가 교차점에서 비껴 놓여 늦게 읽힘 → 25번째에 적힘, 28번째에 백 "못 본 수")

규칙: 못 본 수 u(색 c) 뒤 몇 수 안에, 같은 색으로 늦게 적힌 돌 m 과 반대 색 못 본 수 v(m 뒤)가 있으면
  m 을 u 자리로 옮기고 v 를 지운 뒤, m 과 v 사이 수들을 흑백 차례가 맞게 다시 세운다.
  바둑 규칙(놓을 수 있는 자리·따냄·패)으로 처음부터 다시 둬 봐서 말이 되고, 그렇게 세우는 방법이 딱 하나일 때만 고친다.
"""
import itertools
import os

from .rules import EMPTY, BLACK, WHITE, play

WINDOW = 12     # 못 본 수 뒤로 이만큼 안에서만 찾는다
MAXSEG = 5      # 다시 세우는 사이 수의 최대 개수


def _unseen(m):
    return m.edit is None and (m.at is None or m.at < 0)


def _legal(moves, setup_board):
    """처음부터 다시 둬 본다. 못 본 수는 그 색이 어딘가 둔 것이라 판은 그대로 둔다(차례만 넘김)."""
    board = list(setup_board) if setup_board else [EMPTY] * 361
    board, ko = tuple(board), None
    for m in moves:
        if m.edit is not None:
            b = list(board)
            for i in m.edit[0]:
                b[i] = EMPTY
            for i in m.edit[1]:
                b[i] = BLACK
            for i in m.edit[2]:
                b[i] = WHITE
            board, ko = tuple(b), None
            continue
        if _unseen(m):
            ko = None
            continue
        r = play(board, m.at, m.color, ko)
        if r is None:
            return False
        board, _, ko = r[0], r[1], r[2]
    return True


def _fits(m, slot_t):
    return True     # 자리 검사는 _timely 가 새 순서 전체로 한다


def _timely(cand, moved):
    """시간 조건: 옮긴 돌마다, 그 돌이 놓인 때(마지막으로 빈칸으로 보인 때 lo ~ 처음 돌로 보인 때 hi)가
    새 순서의 바로 앞 수·바로 뒤 수가 놓인 때와 겹쳐야 한다. 앞 수보다 먼저 놓였거나 뒤 수보다 늦게 놓인 돌은 그 자리일 수 없다.
    (못 본 수가 적힌 시각은 '알아챈 때'라 쓰지 않는다)"""
    lo = lambda m: getattr(m, "lo", m.t)
    hi = lambda m: getattr(m, "hi", m.t)
    for m in moved:
        j = cand.index(m)
        p = next((x for x in reversed(cand[:j]) if x.edit is None and not _unseen(x)), None)
        q = next((x for x in cand[j + 1:] if x.edit is None and not _unseen(x)), None)
        if p is not None and hi(m) < lo(p) - 1.0:
            return False
        if q is not None and lo(m) > hi(q) + 1.0:
            return False
    return True


def _strict(m, p, q):
    lo = lambda x: getattr(x, "lo", x.t)
    hi = lambda x: getattr(x, "hi", x.t)
    if p is not None and (_unseen(p) or p.edit is not None or lo(m) < hi(p) - 0.5):
        return False
    if q is not None and (_unseen(q) or q.edit is not None or hi(m) >= lo(q)):
        return False
    return True


def fill_unseen(moves, setup_board=None):
    """moves(엔진의 Move 목록)를 고쳐 돌려준다. 고친 횟수도 함께."""
    if os.environ.get("RECORD_NO_FILL"):
        return moves, 0
    moves = list(moves)
    fixed = 0
    u = 0
    while u < len(moves):
        mu = moves[u]
        if not _unseen(mu):
            u += 1
            continue
        c = mu.color
        done = False
        end = min(len(moves), u + 1 + WINDOW)
        for mi in range(u + 1, end):
            mm = moves[mi]
            if mm.edit is not None:
                break
            if mm.color != c or _unseen(mm):
                continue
            # 추정 표시 없는 돌은 시간이 딱 떨어질 때만: 앞 수가 끝난 뒤에 빈칸이었고(lo ≥ 앞 수 hi) 뒤 수보다 먼저 돌로 보였다(hi < 뒤 수 lo).
            # (새3 34: 백 Q5 가 114.5~116초, 앞 수 112초·뒤 수 117초 → 34수가 맞다. 느슨하게 하면 1판·새3 다른 곳이 나빠졌다)
            if not mm.estimated and not _strict(mm, moves[u - 1] if u else None, moves[u + 1] if u + 1 < len(moves) else None):
                continue
            for vi in range(mi + 1, min(len(moves), mi + 1 + MAXSEG + 1)):
                mv = moves[vi]
                if mv.edit is not None:
                    break
                if not (_unseen(mv) and mv.color != c):
                    continue
                seg = moves[mi + 1:vi]
                if any(s.edit is not None or _unseen(s) for s in seg):
                    break
                good = []
                for perm in itertools.permutations(seg):
                    if any(p.color != (c if k % 2 == 0 else (BLACK + WHITE - c)) for k, p in enumerate(perm)):
                        continue
                    cand = moves[:u] + [mm] + moves[u + 1:mi] + list(perm) + moves[vi + 1:]
                    if _legal(cand, setup_board) and _timely(cand, [mm] + list(perm)):
                        good.append(cand)
                if len(good) == 1:
                    mm.estimated = True
                    moves = good[0]
                    fixed += 1
                    if os.environ.get('FILL_DEBUG'): print('모양1', u + 1, mi + 1, vi + 1)
                    done = True
                break
            if done:
                break
        if not done:
            # 둘째 모양: 못 본 수 둘(u 흑?, v 백?)이 먼저 있고, 그 뒤에 그 두 돌이 한 쌍으로 늦게 적혔다(m 흑, n 백).
            # (우경주 1판: 165 흑?·168 백? 다음 169 흑 E6·170 백 D5 — 둘 다 손에 가려 늦게 보임)
            # m→u, n→v 로 옮기고 뒤의 m·n 을 지운다. 그렇게 둘 수 있는 쌍이 딱 하나일 때만.
            good = []
            for vi in range(u + 1, end):
                mv = moves[vi]
                if mv.edit is not None:
                    break
                if not (_unseen(mv) and mv.color != c):
                    continue
                for mi in range(vi + 1, min(len(moves) - 1, u + 1 + WINDOW)):
                    mm, mn = moves[mi], moves[mi + 1]
                    if mm.edit is not None or mn.edit is not None:
                        break
                    # 늦게 적힌 쌍은 "추정" 표시가 없을 수도 있다(한꺼번에 보였지만 순서가 하나뿐이었던 경우).
                    # 못 본 수 둘이 이미 있으니 그것만으로 근거가 된다. 대신 v 바로 뒤의 쌍만 본다
                    if mi != vi + 1:
                        break
                    # 그 쌍은 v 와 같은 순간에 한꺼번에 적힌 것이어야 한다(따로 보인 수를 끌어오면 새1·새3 이 나빠졌다)
                    if abs(mm.t - mv.t) > 0.6 or abs(mn.t - mv.t) > 0.6:
                        break
                    if mm.color != c or mn.color == c or _unseen(mm) or _unseen(mn) or not _fits(mm, mu.t) or not _fits(mn, mv.t):
                        continue
                    cand = moves[:u] + [mm] + moves[u + 1:vi] + [mn] + moves[vi + 1:mi] + moves[mi + 2:]
                    if _legal(cand, setup_board) and _timely(cand, [mm, mn]):
                        good.append((cand, mm, mn))
                break
            if len(good) == 1:
                cand, mm, mn = good[0]
                mm.estimated = mn.estimated = True
                moves = cand
                fixed += 1
                if os.environ.get('FILL_DEBUG'): print('모양2', u + 1)
        u += 1
    # 넷째: 안 보인 패 되따냄 한 쌍. 패를 서로 한 번씩 되따내면 판이 그대로라 두 수가 통째로 안 보인다.
    # 그 대신 이웃한 두 수 a(색 X), b(색 Y)의 시간이 거꾸로다(b 가 a 보다 확실히 먼저 돌로 보임).
    # 앞 수 p 가 Y 라면 p 와 b 사이에 X 한 수, a 뒤 q(X) 앞에 Y 한 수가 있었다 → 최근 패 자리의 되따냄으로 채운다.
    # (새3 222~225: 백 B3·흑 B2 패 되따냄이 빠져 흑 B12·백 E13 이 뒤바뀜. 12-12)
    from .engine import Move
    lo = lambda x: getattr(x, "lo", x.t)
    hi = lambda x: getattr(x, "hi", x.t)
    real = lambda x: x.edit is None and not _unseen(x)
    i = 1
    while i + 2 < len(moves):
        p, a, b, q = moves[i - 1], moves[i], moves[i + 1], moves[i + 2]
        if (all(real(x) for x in (p, a, b, q)) and a.color != b.color and p.color == b.color and q.color == a.color
                and hi(b) < lo(a) - 0.5 and hi(p) <= lo(b) + 0.5):
            # 최근 40수 안에서 같은 칸에 두 번 이상 둔 자리(패) — 색마다 가장 최근 것
            def ko_cell(color):
                seen = {}
                for x in reversed(moves[max(0, i - 40):i]):
                    if real(x) and x.color == color:
                        seen[x.at] = seen.get(x.at, 0) + 1
                        if seen[x.at] >= 2:
                            return x.at
                return None
            ka, kb = ko_cell(a.color), ko_cell(b.color)
            if ka is not None and kb is not None:
                ma, mb = Move(a.color, ka, p.t), Move(b.color, kb, a.t)
                ma.estimated = mb.estimated = True
                ma.lo = ma.hi = hi(p)
                mb.lo = mb.hi = hi(a)
                cand = moves[:i] + [ma, b, a, mb] + moves[i + 2:]
                if _legal(cand, setup_board):
                    moves = cand
                    fixed += 1
                    if os.environ.get('FILL_DEBUG'): print('모양4', i + 1)
                    i += 4
                    continue
        i += 1
    # 다섯째: 이웃한 두 수 a(X), b(Y)의 시간이 거꾸로이고 바로 뒤가 X 의 못 본 수 u 면, u 는 사실 a 앞이었다:
    # 못 본 X 를 앞에 두고 b, a 순서로(시간 순) 세운다. (새1 끝: 흑 K11 을 못 봐서 흑 H19 를 백 J11 보다 먼저 적음.
    # J11 1008~1010초, H19 1011~1013초)
    i = 0
    while i + 2 < len(moves):
        a, b, u = moves[i], moves[i + 1], moves[i + 2]
        if (real(a) and real(b) and _unseen(u) and u.color == a.color and b.color != a.color
                and hi(b) < lo(a) - 0.5):
            cand = moves[:i] + [u, b, a] + moves[i + 3:]
            if _legal(cand, setup_board):
                moves = cand
                fixed += 1
                if os.environ.get('FILL_DEBUG'): print('모양5', i + 1)
                i += 3
                continue
        i += 1
    # 셋째: 같은 순간에 함께 적힌 반대 색 못 본 수 둘(돌이 끝내 어디에도 안 나타남)은 차례만 맞추던 자리라 둘 다 지운다.
    # (새1 92·93: 가짜 돌을 취소하며 생긴 흑? 과 그 전에 차례를 맞추느라 넣은 백? — 둘 다 실제 수가 아니다)
    i = 0
    while i + 1 < len(moves):
        a, b = moves[i], moves[i + 1]
        if _unseen(a) and _unseen(b) and a.color != b.color and abs(a.t - b.t) <= 0.6:
            cand = moves[:i] + moves[i + 2:]
            if _legal(cand, setup_board):
                moves = cand
                fixed += 1
                if os.environ.get('FILL_DEBUG'): print('모양3', i + 1)
                continue
        i += 1
    return moves, fixed
