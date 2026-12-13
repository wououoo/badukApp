"""기보(SGF) 쓰기 — real_test.sgf 를 그대로 옮겼다(폰에서 real_test 를 안 싣기 위해). 두 곳을 같이 고칠 것."""
from .rules import name, EMPTY, BLACK, WHITE, OCCLUDED


def sgf(moves, setup=(), board=None):
    """setup: 시작할 때 이미 놓여 있던 칸들. board 를 주면 그 칸의 색을 거기서 읽는다(없으면 모두 흑)."""
    s = "(;GM[1]FF[4]SZ[19]KM[6.5]RU[Korean]"
    for tag, col in (("AB", BLACK), ("AW", WHITE)):
        cells = [i for i in setup if (board[i] if board else BLACK) == col]
        if cells:
            s += tag + "".join("[%s%s]" % (chr(97 + i % 19), chr(97 + i // 19)) for i in cells)
    cc = lambda cells: "".join("[%s%s]" % (chr(97 + i % 19), chr(97 + i // 19)) for i in cells)
    for m in moves:
        if getattr(m, "edit", None):
            # 판을 손으로 고친 곳: 규칙으로 설명 안 되는 변화를 그대로 받아들였다
            s += ";" + "".join(t + cc(c) for t, c in zip(("AE", "AB", "AW"), m.edit) if c) + "C[board corrected]"
            continue
        if m.at is None or m.at < 0:
            # 못 본 수: 누가 한 수 두었다는 것만 안다. 자리는 비워 둔다
            s += ";%s[]C[unseen move]" % ("B" if m.color == BLACK else "W")
            continue
        r, c = divmod(m.at, 19)
        s += ";%s[%s%s]" % ("B" if m.color == BLACK else "W", chr(97 + c), chr(97 + r))
        if getattr(m, "guess", False):
            s += "C[guessed point]"      # 못 본 수의 자리를 추정으로 채운 것
    return s + ")"
