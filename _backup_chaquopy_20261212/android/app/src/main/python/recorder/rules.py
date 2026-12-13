"""바둑 규칙: 돌 놓기, 따내기, 자충수 금지, 단순 패.

판은 길이 361의 튜플. 0 빈칸, 1 흑, 2 백. 칸 번호 = 줄*19 + 칸.
"""
N = 19
EMPTY, BLACK, WHITE = 0, 1, 2
OCCLUDED = 3  # 관찰에서만 쓰는 값: 손·팔에 가려 안 보임


def other(c):
    return 3 - c


def _nb():
    out = []
    for i in range(N * N):
        r, c = divmod(i, N)
        a = []
        if r > 0: a.append(i - N)
        if r < N - 1: a.append(i + N)
        if c > 0: a.append(i - 1)
        if c < N - 1: a.append(i + 1)
        out.append(tuple(a))
    return tuple(out)


NB = _nb()


def group(board, i):
    """i가 속한 돌 무리와 활로 유무."""
    color = board[i]
    seen = {i}
    stack = [i]
    libs = False
    while stack:
        x = stack.pop()
        for y in NB[x]:
            v = board[y]
            if v == EMPTY:
                libs = True
            elif v == color and y not in seen:
                seen.add(y)
                stack.append(y)
    return seen, libs


def play(board, i, color, ko=None):
    """color가 i에 둔 결과 (새 판, 따낸 칸들, 새 패 자리). 둘 수 없으면 None."""
    if board[i] != EMPTY or i == ko:
        return None
    b = list(board)
    b[i] = color
    captured = set()
    for y in NB[i]:
        if b[y] == other(color) and y not in captured:
            g, libs = group(b, y)
            if not libs:
                captured |= g
    for y in captured:
        b[y] = EMPTY
    g, libs = group(b, i)
    if not libs:
        return None  # 자충수
    new_ko = None
    if len(captured) == 1 and len(g) == 1:
        (cap,) = captured
        new_ko = cap
    return tuple(b), captured, new_ko


def name(i):
    if i is None or i < 0:
        return "pass"          # 못 본 수(자리를 모른다). 카타고에는 패스로 넘긴다
    r, c = divmod(i, N)
    return "ABCDEFGHJKLMNOPQRST"[c] + str(N - r)
