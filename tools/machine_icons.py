"""Draws the CraftNet machine pictures and writes them as Lua, one file per mod.

Run from the repository root:  python tools/machine_icons.py [preview.json]

The pictures are data for packages/machine-icons*/files/blockos/lib/machine_icons/<set>.lua.
Change a drawing here and run the script again; never edit the generated Lua by hand.

Every picture comes in two sizes: large (12x12 dots, 6x4 text cells) for wall boards and
small (6x6 dots, 3x2 cells) for apps and the desktop. CC draws a text cell (2x3 dots) in
two colours only, so after drawing, each cell keeps its two most used colours and the rest
move to the nearer of the two (`fit`). The small picture is the large one shrunk, unless a
hand-drawn one is given.

Letters: k black, w white, s grey, l lightGray, o orange, y yellow, r red, b blue,
u cyan, c brown, g lime, p purple, and four that a wall board repaints (see
machine_icons.BOARD_PALETTE): d dark steel, h light steel, e ember, z brass.
"." is see-through.
"""
import json
import math
import os
import sys

RGB = {
    ".": 0x111111, "k": 0x111111, "w": 0xF0F0F0, "s": 0x4C4C4C, "l": 0x999999,
    "o": 0xF2B233, "y": 0xDEDE6C, "r": 0xCC4C4C, "b": 0x3366CC, "u": 0x4C99B2,
    "c": 0x7F664C, "g": 0x7FCC19, "p": 0xB266E5,
    "d": 0x2E3338, "h": 0xC9CED3, "e": 0xB8401E, "z": 0xC9A227,
}
N = 12


# ---------------------------------------------------------------- drawing helpers
class Pic:
    def __init__(self, fill="."):
        self.g = [[fill] * N for _ in range(N)]

    def set(self, x, y, c):
        x, y = int(round(x)), int(round(y))
        if 0 <= x < N and 0 <= y < N:
            self.g[y][x] = c

    def rect(self, x0, y0, x1, y1, c):
        for y in range(y0, y1 + 1):
            for x in range(x0, x1 + 1):
                self.set(x, y, c)

    def disc(self, cx, cy, r, c):
        for y in range(N):
            for x in range(N):
                if (x - cx) ** 2 + (y - cy) ** 2 <= r * r:
                    self.g[y][x] = c

    def line(self, x0, y0, x1, y1, c):
        steps = int(max(abs(x1 - x0), abs(y1 - y0)) * 2) + 1
        for i in range(steps + 1):
            t = i / steps
            self.set(x0 + (x1 - x0) * t, y0 + (y1 - y0) * t, c)

    def spoke(self, cx, cy, r0, r1, angle, c):
        a = math.radians(angle)
        self.line(cx + math.cos(a) * r0, cy + math.sin(a) * r0,
                  cx + math.cos(a) * r1, cy + math.sin(a) * r1, c)

    def stamp(self, x0, y0, rows, colour, background=None):
        """Draw a bitmap: '#' in `colour`, '.' in `background` (None leaves it)."""
        for dy, row in enumerate(rows):
            for dx, ch in enumerate(row):
                if ch == "#":
                    self.set(x0 + dx, y0 + dy, colour)
                elif background:
                    self.set(x0 + dx, y0 + dy, background)

    def rows(self):
        return ["".join(r) for r in self.g]


def dist(a, b):
    a, b = RGB[a], RGB[b]
    return sum((((a >> s) & 255) - ((b >> s) & 255)) ** 2 for s in (16, 8, 0))


def fit(rows):
    n = len(rows)
    g = [list(r) for r in rows]
    for cy in range(n // 3):
        for cx in range(n // 2):
            cells = [(cx * 2 + dx, cy * 3 + dy) for dy in range(3) for dx in range(2)]
            count = {}
            for (x, y) in cells:
                count[g[y][x]] = count.get(g[y][x], 0) + 1
            if len(count) <= 2:
                continue
            keep = sorted(count, key=lambda c: (-count[c], c))[:2]
            for (x, y) in cells:
                if g[y][x] not in keep:
                    g[y][x] = min(keep, key=lambda k: dist(k, g[y][x]))
    return ["".join(r) for r in g]


def shrink(rows):
    """12x12 -> 6x6: each 2x2 block becomes its most used letter (shapes beat see-through)."""
    out = []
    for y in range(0, N, 2):
        line = ""
        for x in range(0, N, 2):
            block = [rows[y][x], rows[y][x + 1], rows[y + 1][x], rows[y + 1][x + 1]]
            count = {}
            for ch in block:
                count[ch] = count.get(ch, 0) + (1 if ch == "." else 1.1)
            line += max(sorted(count), key=lambda c: count[c])
        out.append(line)
    return fit(out)


def colours_per_cell(rows):
    n = len(rows)
    most = 0
    for cy in range(n // 3):
        for cx in range(n // 2):
            seen = {rows[cy * 3 + dy][cx * 2 + dx] for dy in range(3) for dx in range(2)}
            most = max(most, len(seen))
    return most


# ---------------------------------------------------------------- machine-block template
# Most modded machines are a block with a front: the mod's casing colour, an emblem that
# says what the machine does, and a window whose contents move while it works.
#   cols 0 and 11: trim; emblem: x 2-9, y 1-4; window: x 2-9, y 6-11 (4x2 cells).

EMBLEMS = {
    "teeth": ["#.#.#.#.", "########", "########", ".#.#.#.#"],
    "flame": ["...#....", "..##.#..", ".######.", "..####.."],
    "ingots": ["........", "###..###", "####.###", "........"],
    "blade": [".#.##.#.", "########", ".######.", "..####.."],
    "drop": ["...##...", "..####..", ".######.", "..####.."],
    "leaf": ["....###.", "..#####.", ".####...", "##......"],
    "spiral": ["..####..", ".#....#.", ".#.##.#.", "..#..#.."],
    "snow": ["#..##..#", ".#.##.#.", ".#.##.#.", "#..##..#"],
    "bolt": ["....##..", "...##...", "..####..", "...##..."],
    "press": ["########", "...##...", "...##...", "########"],
    "gear": [".#.##.#.", "########", "##.##.##", ".#.##.#."],
    "bottle": ["...##...", "..#..#..", ".#....#.", ".######."],
    "chip": ["#.#.#.#.", ".######.", ".######.", "#.#.#.#."],
    "rune": ["#..##..#", ".#.##.#.", "..####..", "...##..."],
    "skull": [".######.", "##.##.##", ".######.", ".#.##.#."],
    "eye": ["..####..", ".#.##.#.", ".#.##.#.", "..####.."],
    "down": ["...##...", "...##...", ".######.", "...##..."],
    "star": ["...##...", ".######.", "..####..", ".##..##."],
    "seed": ["..#..#..", ".##.##..", "..####..", "...##..."],
    "hammer": ["######..", "######..", "..##....", "..##...."],
    "cube": ["..####..", ".#....#.", ".######.", ".######."],
    "plus": ["...##...", ".######.", ".######.", "...##..."],
    "minus": ["........", ".######.", ".######.", "........"],
    "mesh": ["#.#.#.#.", ".#.#.#.#", "#.#.#.#.", ".#.#.#.#"],
    "wave": ["........", ".##..##.", "#..##..#", "........"],
    "box": ["########", "#......#", "#......#", "########"],
    "arrows": ["#......#", ".#....#.", "..#..#..", "...##..."],
    "dna": ["#.....#.", ".#...#..", "..###...", ".#...#.."],
    "book": [".######.", "#.###..#", "#.###..#", ".######."],
}

FIRE = [[1, 2, 3, 4, 3, 2, 3, 1], [2, 3, 5, 3, 4, 5, 2, 1], [1, 3, 4, 6, 3, 3, 4, 2],
        [2, 4, 3, 5, 5, 2, 3, 2]]
SPARKS = [[(1, 1), (5, 3), (3, 5)], [(6, 0), (2, 2), (6, 4)], [(0, 4), (4, 1), (7, 5)],
          [(3, 0), (1, 3), (5, 5)]]


def window_effect(name, f, c, c2):
    """Dots of a window effect at frame f (None = idle): [(wx, wy, colour)], window 8x6."""
    dots = []
    if f is None:
        if name == "fire":
            dots = [(x, 5, "e") for x in range(8)]
        return dots
    if name == "fire":
        for x, h in enumerate(FIRE[f % 4]):
            for k in range(h):
                y = 5 - k
                dots.append((x, y, c if y >= 3 else c2))
    elif name == "grind":
        for x in range(8):
            dots.append((x, 5, c))
            if (x + f) % 2 == 0:
                dots.append((x, 4, c))
        for x in (1, 4, 6):
            dots.append((x, (f + x) % 3, c2))
    elif name == "liquid":
        level = 1 + f % 4
        for y in range(6 - level, 6):
            for x in range(8):
                dots.append((x, y, c))
        dots.append((2 + f % 3 * 2, 5, "k"))
    elif name == "spin":
        a = math.radians(f * 45)
        for t in range(-6, 7):
            dots.append((3.5 + math.cos(a) * t * 0.6, 2.5 + math.sin(a) * t * 0.45, c))
    elif name == "grow":
        h = 2 + f
        for k in range(min(h, 6)):
            dots.append((3, 5 - k, c))
            dots.append((4, 5 - k, c))
        if h >= 3:
            dots += [(2, 3, c), (5, 2, c)]
        if h >= 5:
            dots += [(1, 2, c), (6, 1, c), (3, 0, c2), (4, 0, c2)]
    elif name == "press":
        depth = [0, 2, 3, 1][f % 4]
        for y in range(0, depth + 1):
            for x in range(2, 6):
                dots.append((x, y, c))
        if depth >= 3:
            dots += [(x, 5, c2) for x in range(1, 7)]
        else:
            dots += [(x, y, c2) for x in range(3, 5) for y in (4, 5)]
    elif name == "spark":
        for (x, y) in SPARKS[f % 4]:
            dots.append((x, y, c))
            dots.append((x + 1, y, c))
    elif name == "progress":
        for x in range(0, min(8, (f + 1) * 2)):
            dots.append((x, 2, c))
            dots.append((x, 3, c))
    elif name == "swirl":
        for k in range(4):
            a = math.radians(f * 30 + k * 90)
            dots.append((3.5 + math.cos(a) * 3, 2.5 + math.sin(a) * 2.2, c))
        dots.append((3, 2, c2))
        dots.append((4, 3, c2))
    elif name == "drip":
        dots += [(x, 5, c) for x in range(8)]
        y = [0, 1, 3, 4][f % 4]
        dots += [(3, y, c), (4, y, c)]
    elif name == "frost":
        for (x, y) in [(0, 0), (3, 1), (6, 0), (1, 3), (5, 3), (7, 4)]:
            dots.append((x, (y + f) % 6, c))
    elif name == "pulse":
        shape = [(3, 0), (4, 0), (2, 1), (5, 1), (1, 2), (6, 2), (1, 3), (6, 3), (2, 4), (5, 4),
                 (3, 5), (4, 5)]
        inner = [(3, 2), (4, 2), (3, 3), (4, 3)]
        dots += [(x, y, c) for (x, y) in (shape if f % 2 == 0 else inner)]
        if f % 4 == 2:
            dots += [(x, y, c2) for (x, y) in inner]
    elif name == "beam":
        w = [1, 2, 3, 2][f % 4]
        for y in range(6):
            for x in range(4 - w, 4 + w):
                dots.append((x, y, c))
    elif name == "bubble":
        for y in range(2, 6):
            for x in range(8):
                dots.append((x, y, c))
        for (x, y) in [(1, 5), (5, 4), (3, 3)]:
            dots.append((x, 2 + (y - 2 - f) % 4, "k"))
    return dots


def machine(casing, trim, emblem, accent, effect, c="o", c2="y"):
    """A drawing function for a templated machine block."""
    def draw(f):
        p = Pic(casing)
        p.rect(0, 0, 0, 11, trim)
        p.rect(11, 0, 11, 11, trim)
        p.stamp(2, 1, EMBLEMS[emblem], accent)
        p.rect(2, 6, 9, 11, "k")
        for (x, y, col) in window_effect(effect, f, c, c2):
            if 0 <= x < 8 and 0 <= y < 6:
                p.set(2 + x, 6 + y, col)
        return p

    def small(f):
        """6x6: casing with the accent as a mark on top, the window below (black + effect)."""
        g = [[casing] * 6 for _ in range(6)]
        for y in range(3):
            g[y][0] = trim
            g[y][5] = trim
        for y in (1, 2):
            g[y][2] = accent
            g[y][3] = accent
        for y in range(3, 6):
            for x in range(6):
                g[y][x] = "k"
        for (x, y, col) in window_effect(effect, f, c, c2):
            if 0 <= x < 8 and 0 <= y < 6:
                g[3 + int(y) // 2][min(5, int(round(x)) * 6 // 8)] = col
        return ["".join(r) for r in g]

    draw.small = small
    return draw


# ---------------------------------------------------------------- custom drawings
def furnace(heights, low="o", high="y", body="s", top="l", idle=False):
    p = Pic(body)
    p.rect(0, 0, 11, 2, top)
    p.rect(0, 0, 11, 0, "h")
    p.rect(2, 6, 9, 11, "k")
    if idle:
        p.rect(2, 11, 9, 11, "e")
        return p
    for i, hgt in enumerate(heights):
        for k in range(hgt):
            y = 11 - k
            p.set(2 + i, y, low if y >= 9 else high)
    return p


def d_smelt(f):
    return furnace(None, idle=True) if f is None else furnace(FIRE[f % 3])


def d_blast(f):
    p = furnace(None, idle=True, body="l", top="h") if f is None else \
        furnace(FIRE[f % 3], low="y", high="w", body="l", top="h")
    p.rect(0, 0, 11, 2, ".")
    p.rect(4, 0, 7, 2, "s")
    p.rect(0, 3, 11, 3, "h")
    return p


def d_smoke(f):
    p = furnace(None, idle=True, body="c", top="d") if f is None else \
        furnace(FIRE[f % 3], body="c", top="d")
    p.rect(0, 3, 11, 3, "d")
    return p


def d_brew(f):
    p = Pic()
    p.rect(4, 0, 7, 1, "z")
    p.rect(5, 2, 6, 9, "l")
    p.rect(0, 10, 11, 11, "s")
    liquid = "b" if f is None else ("b", "p", "p", "r")[f % 4]
    for x0 in (0, 8):
        p.rect(x0, 6, x0 + 3, 8, "h")
        p.rect(x0 + 1, 7, x0 + 2, 8, liquid)
    if f is not None:
        y = 5 - f % 3
        p.set(1, y, "w")
        p.set(10, 5 - (f + 1) % 3, "w")
    return p


def d_workbench(f):
    slots = [(x, y) for y in (3, 6, 9) for x in (2, 5, 8)]
    order = [[], [0], [0, 1], [0, 1, 2, 4], [0, 1, 2, 4, 7], list(range(9)), "done"]
    step = [] if f is None else order[1 + f % 6]
    p = Pic("c")
    p.rect(0, 0, 11, 0, "z")
    p.rect(2, 3, 9, 11, "d")
    for i, (x, y) in enumerate(slots):
        colour = "y" if step == "done" else ("g" if i in step else "s")
        p.rect(x, y, x + 1, y + 1, colour)
    return p


def d_gear(f):
    a = 0 if f is None else f * 15
    p = Pic()
    for k in range(8):
        p.spoke(5.5, 5.5, 3.5, 5.6, a + k * 45, "l")
        p.spoke(5.5, 5.5, 3.5, 5.6, a + k * 45 + 8, "l")
    p.disc(5.5, 5.5, 4.0, "l")
    p.disc(5.5, 5.5, 2.6, "s")
    p.disc(5.5, 5.5, 1.3, ".")
    return p


def d_mix(f):
    p = Pic()
    p.rect(1, 0, 10, 2, "s")
    p.rect(1, 0, 10, 0, "h")
    p.rect(0, 6, 11, 11, "d")
    p.rect(0, 6, 1, 11, "c")
    p.rect(10, 6, 11, 11, "c")
    p.rect(5, 3, 6, 10, "h")
    half = 4 if f is None else [4, 1, 3, 1][f % 4]
    p.rect(6 - half, 9, 5 + half, 10, "h")
    return p


def press_frame(ram, squashed, basin=False):
    p = Pic()
    p.rect(0, 0, 11, 2, "s")
    p.rect(0, 0, 11, 0, "h")
    p.rect(4, 3, 7, 2 + ram, "l")
    p.rect(4, 2 + ram, 7, 2 + ram, "h")
    if basin:
        p.rect(0, 9, 11, 11, "d")
        p.rect(0, 9, 1, 11, "c")
        p.rect(10, 9, 11, 11, "c")
        p.rect(2, 10, 9, 11, "z" if squashed else "y")
        return p
    p.rect(2, 8, 9, 8, "y") if squashed else p.rect(4, 7, 7, 8, "y")
    p.rect(1, 9, 10, 11, "c")
    p.rect(1, 9, 10, 9, "z")
    return p


def d_press(f):
    if f is None:
        return press_frame(1, False)
    return press_frame(*[(2, False), (4, False), (5, True), (3, True), (1, False)][f % 5])


def d_compact(f):
    if f is None:
        return press_frame(1, False, True)
    return press_frame(*[(3, False), (5, False), (6, True), (3, True)][f % 4], basin=True)


def d_crush(f):
    angle, ore = (135, None) if f is None else [(135, 0), (180, 2), (225, 4), (270, None)][f % 4]
    p = Pic()
    for cx, sign in ((2.5, 1), (8.5, -1)):
        p.disc(cx, 8.5, 3.1, "l")
        p.spoke(cx, 8.5, -2.3, 2.3, sign * angle, ".")
    if ore is not None:
        p.rect(5, ore, 6, ore + 1, "o")
    return p


def d_mill(f):
    a = 0 if f is None else f * 45
    p = Pic()
    p.disc(5.5, 5.5, 5.8, "l")
    p.spoke(5.5, 5.5, 1.5, 5.4, a, "s")
    p.spoke(5.5, 5.5, 1.5, 5.4, a + 180, "s")
    p.disc(5.5, 5.5, 1.2, "d")
    return p


def d_saw(f):
    angle, planks = (0, 0) if f is None else [(20, 0), (40, 1), (0, 2), (20, 3)][f % 4]
    p = Pic()
    p.rect(0, 8, 11, 11, "s")
    p.rect(0, 8, 11, 8, "h")
    p.disc(5.5, 4.5, 3.3, "h")
    for k in range(6):
        p.spoke(5.5, 4.5, 3.0, 4.2, angle + k * 60, "l")
    p.disc(5.5, 4.5, 0.8, "d")
    p.rect(0, 5, 1, 7, "c")
    for i in range(planks):
        p.rect(10, 7 - i, 11, 7 - i, "y")
    return p


def fan(f, blade, drop, casing="s"):
    angle = 0 if f is None else f * 30
    p = Pic(casing)
    p.rect(0, 0, 11, 0, "h")
    p.rect(11, 0, 11, 11, "d")
    p.rect(0, 11, 11, 11, "d")
    p.disc(5.5, 5.5, 4.3, "k")
    for k in range(4):
        p.spoke(5.5, 5.5, 0.5, 4.0, angle + k * 90, blade)
    if f is not None:
        x, y = [(2, 2), (9, 3), (3, 9)][f % 3]
        p.set(x, y, drop)
    return p


def d_wash(f):
    return fan(f, "b", "u")


def d_haunt(f):
    return fan(f, "u", "w", casing="d")


def d_spout(f):
    drop, level = (None, 1) if f is None else \
        [(4, 1), (7, 1), (None, 2), (4, 2), (7, 2), (None, 3)][f % 6]
    p = Pic()
    p.rect(0, 0, 11, 1, "s")
    p.rect(0, 0, 11, 0, "h")
    p.rect(4, 2, 7, 2, "l")
    p.rect(5, 3, 6, 3, "l")
    p.rect(2, 6, 2, 11, "h")
    p.rect(9, 6, 9, 11, "h")
    p.rect(2, 11, 9, 11, "h")
    p.rect(3, 11 - level, 8, 10, "b")
    if drop is not None:
        p.rect(5, drop, 6, drop + 1, "b")
    return p


def d_deploy(f):
    reach = 1 if f is None else [2, 4, 5, 3][f % 4]
    p = Pic()
    p.rect(0, 0, 11, 3, "l")
    p.rect(0, 0, 1, 3, "c")
    p.rect(10, 0, 11, 3, "c")
    p.rect(5, 4, 6, 3 + reach, "h")
    p.rect(3, 4 + reach, 8, 4 + reach, "z")
    p.rect(4, 9, 7, 9, "y")
    p.rect(1, 10, 10, 11, "c")
    return p


def d_inscribe(f):
    gap, glint = (3, False) if f is None else [(2, False), (1, False), (0, True), (1, False),
                                               (2, False)][f % 5]
    p = Pic("p")
    p.rect(0, 0, 11, 0, "h")
    p.rect(2, 2, 9, 9, "d")
    top = 2 + (3 - gap)
    p.rect(3, 2, 8, top, "l")
    p.rect(3, 9 - (3 - gap), 8, 9, "l")
    if gap > 0:
        p.rect(5, top + gap, 6, top + gap, "u")
    if glint:
        p.rect(3, 5, 8, 6, "u")
    return p


def d_pool(f):
    p = Pic()
    p.rect(0, 8, 1, 11, "w")
    p.rect(10, 8, 11, 11, "w")
    p.rect(2, 9, 9, 11, "u")
    if f is not None:
        for (x, y) in [(3, 10), (7, 9), (5, 11)][: 1 + f % 3]:
            p.set(x + f % 2, y, "b")
        item = "g" if f % 4 == 3 else "y"
        bob = [4, 3, 4, 3][f % 4]
        p.rect(5, bob, 6, bob + 1, item)
    return p


def d_daisy(f):
    turned = 0 if f is None else 1 + f % 4
    p = Pic()
    p.rect(5, 3, 6, 5, "g")
    p.rect(4, 0, 7, 1, "w")
    p.rect(5, 1, 6, 1, "y")
    cells = [(0, 6), (2, 6), (4, 6), (6, 6), (8, 6), (10, 6), (0, 9), (2, 9), (4, 9), (6, 9),
             (8, 9), (10, 9)]
    for i, (x, y) in enumerate(cells):
        p.rect(x, y, x + 1, y + 2, "w" if i < turned * 3 else "s")
    return p


def d_sieve(f):
    gravel_top = 2 if f is None else 2 + f % 3
    p = Pic()
    p.rect(0, 3, 1, 11, "c")
    p.rect(10, 3, 11, 11, "c")
    p.rect(2, gravel_top, 9, 5, "l")
    for x in range(2, 10, 2):
        p.set(x, 5, "l")
        p.set(x + 1, 5, ".")
    if f is not None:
        for (x, y) in [(3, 6), (6, 8), (4, 10)]:
            p.set(x + f % 2, y + f % 2, "y")
    return p


def d_crucible(f):
    cobble, lava = [(2, 0), (2, 0), (1, 1), (1, 1), (0, 2)][0 if f is None else 1 + f % 4]
    p = Pic()
    p.rect(0, 3, 1, 11, "w")
    p.rect(10, 3, 11, 11, "w")
    p.rect(2, 11, 9, 11, "w")
    rows = [(3, 5), (6, 8), (9, 10)]
    for i in range(cobble):
        p.rect(2, rows[i][0], 9, rows[i][1], "s")
    for i in range(lava):
        y0, y1 = rows[2 - i]
        p.rect(2, y0, 9, y1, "o")
    if f is None:
        p.rect(2, 9, 9, 10, ".")
    return p


def d_barrel(f):
    stage = 0 if f is None else 1 + f % 4
    p = Pic("c")
    p.rect(0, 0, 11, 0, "s")
    p.rect(0, 11, 11, 11, "s")
    p.rect(2, 3, 9, 8, "k")
    fill = ["k", "g", "g", "d", "d"][stage]
    if stage:
        p.rect(2, 6, 9, 8, fill)
    if stage >= 2:
        p.rect(2, 3, 9, 5, "g" if stage == 2 else "d")
    return p


# ---------------------------------------------------------------- the sets
# kind = (title, [block id patterns (Lua patterns)], draw, frames, small hand-drawn or None)
T = machine  # short alias for the tables below

SETS = {}

SETS["vanilla"] = {
    "package": "machine-icons", "title": "Minecraft",
    "kinds": {
        "smelt": ("Furnace", ["^minecraft:furnace$"], d_smelt, 3),
        "blast": ("Blast Furnace", ["^minecraft:blast_furnace$"], d_blast, 3),
        "smoke": ("Smoker", ["^minecraft:smoker$"], d_smoke, 3),
        "brew": ("Brewing Stand", ["^minecraft:brewing_stand$"], d_brew, 4),
        "workbench": ("Workbench turtle", [], d_workbench, 7),
        "gear": ("Any machine", [], d_gear, 3),
    },
}

ANDESITE = dict(casing="l", trim="c")
SETS["create"] = {
    "package": "machine-icons-create", "title": "Create and addons",
    "kinds": {
        "mix": ("Mechanical Mixer", ["^create:mechanical_mixer$"], d_mix, 4),
        "press": ("Mechanical Press", ["^create:mechanical_press$"], d_press, 5),
        "compact": ("Press over Basin", [], d_compact, 4),
        "crush": ("Crushing Wheels", ["^create:crushing_wheel"], d_crush, 4),
        "mill": ("Millstone", ["^create:millstone$"], d_mill, 4),
        "saw": ("Mechanical Saw", ["^create:mechanical_saw$"], d_saw, 4),
        "wash": ("Fan washing", ["^create:encased_fan$"], d_wash, 3),
        "haunt": ("Fan haunting", [], d_haunt, 3),
        "spout": ("Spout", ["^create:spout$"], d_spout, 6),
        "deploy": ("Deployer", ["^create:deployer$"], d_deploy, 4),
        "craft": ("Mechanical Crafter", ["^create:mechanical_crafter$"],
                  T("z", "c", "plus", "c", "progress", "y"), 4),
        "sift": ("Sifter", ["^createsifter:.*sifter$"], T(**ANDESITE, emblem="mesh", accent="c",
                                                        effect="drip", c="y"), 4),
        "roll": ("Rolling Mill", ["^createaddition:rolling_mill$"],
                 T(**ANDESITE, emblem="press", accent="s", effect="press", c="h", c2="o"), 4),
        "extrude": ("Mechanical Extruder", ["^create_mechanical_extruder:mechanical_extruder$"],
                    T(**ANDESITE, emblem="down", accent="s", effect="progress", c="h"), 4),
        "disenchant": ("Disenchanter", ["^create_enchantment_industry:disenchanter$"],
                       T(**ANDESITE, emblem="book", accent="p", effect="liquid", c="g"), 4),
    },
}

TH = dict(casing="h", trim="o")
SETS["thermal"] = {
    "package": "machine-icons-thermal", "title": "Thermal Series",
    "kinds": {
        "pulverizer": ("Pulverizer", ["^thermal:machine_pulverizer$"],
                       T(**TH, emblem="teeth", accent="s", effect="grind", c="l", c2="o"), 4),
        "sawmill": ("Sawmill", ["^thermal:machine_sawmill$"],
                    T(**TH, emblem="blade", accent="s", effect="spin", c="l"), 4),
        "smelter": ("Induction Smelter", ["^thermal:machine_smelter$"],
                    T(**TH, emblem="ingots", accent="o", effect="fire", c="o", c2="y"), 4),
        "furnace": ("Redstone Furnace", ["^thermal:machine_furnace$"],
                    T(**TH, emblem="flame", accent="r", effect="fire", c="r", c2="o"), 4),
        "insolator": ("Phytogenic Insolator", ["^thermal:machine_insolator$"],
                      T(**TH, emblem="leaf", accent="g", effect="grow", c="g", c2="y"), 4),
        "centrifuge": ("Centrifugal Separator", ["^thermal:machine_centrifuge$"],
                       T(**TH, emblem="spiral", accent="s", effect="swirl", c="l", c2="y"), 4),
        "press": ("Multiservo Press", ["^thermal:machine_press$"],
                  T(**TH, emblem="press", accent="s", effect="press", c="l", c2="y"), 4),
        "crucible": ("Magma Crucible", ["^thermal:machine_crucible$"],
                     T(**TH, emblem="drop", accent="o", effect="liquid", c="o"), 4),
        "chiller": ("Blast Chiller", ["^thermal:machine_chiller$"],
                    T(**TH, emblem="snow", accent="u", effect="frost", c="w"), 4),
        "pyrolyzer": ("Pyrolyzer", ["^thermal:machine_pyrolyzer$"],
                      T(**TH, emblem="flame", accent="s", effect="fire", c="e", c2="o"), 4),
        "bottler": ("Fluid Encapsulator", ["^thermal:machine_bottler$"],
                    T(**TH, emblem="bottle", accent="b", effect="drip", c="b"), 4),
        "refinery": ("Fractionating Still", ["^thermal:machine_refinery$"],
                     T(**TH, emblem="drop", accent="s", effect="bubble", c="c"), 4),
        "brewer": ("Alchemical Imbuer", ["^thermal:machine_brewer$"],
                   T(**TH, emblem="bottle", accent="p", effect="bubble", c="p"), 4),
        "crystallizer": ("Crystallizer", ["^thermal:machine_crystallizer$"],
                         T(**TH, emblem="star", accent="u", effect="spark", c="u"), 4),
        "crafter": ("Sequential Fabricator", ["^thermal:machine_crafter$"],
                    T(**TH, emblem="plus", accent="s", effect="progress", c="o"), 4),
    },
}

IE = dict(casing="s", trim="y")
SETS["ie"] = {
    "package": "machine-icons-ie", "title": "Immersive Engineering",
    "kinds": {
        "metal_press": ("Metal Press", ["^immersiveengineering:metal_press$"],
                        T(**IE, emblem="press", accent="y", effect="press", c="h", c2="o"), 4),
        "crusher": ("Crusher", ["^immersiveengineering:crusher$"],
                    T(**IE, emblem="teeth", accent="y", effect="grind", c="l", c2="o"), 4),
        "arc_furnace": ("Arc Furnace", ["^immersiveengineering:arc_furnace$"],
                        T(**IE, emblem="bolt", accent="y", effect="fire", c="y", c2="w"), 4),
        "alloy_kiln": ("Alloy Kiln", ["^immersiveengineering:alloy_smelter$"],
                       T(casing="r", trim="c", emblem="ingots", accent="y", effect="fire"), 4),
        "coke_oven": ("Coke Oven", ["^immersiveengineering:coke_oven$"],
                      T(casing="c", trim="d", emblem="flame", accent="d", effect="fire",
                        c="e", c2="o"), 4),
        "blast_furnace": ("Blast Furnace", ["^immersiveengineering:blast_furnace$",
                                            "^immersiveengineering:advanced_blast_furnace$"],
                          T(casing="r", trim="d", emblem="flame", accent="y", effect="fire",
                            c="y", c2="w"), 4),
        "squeezer": ("Squeezer", ["^immersiveengineering:squeezer$"],
                     T(**IE, emblem="drop", accent="y", effect="drip", c="y"), 4),
        "fermenter": ("Fermenter", ["^immersiveengineering:fermenter$"],
                      T(**IE, emblem="bottle", accent="y", effect="bubble", c="g"), 4),
        "mixer": ("Mixer", ["^immersiveengineering:mixer$"],
                  T(**IE, emblem="spiral", accent="y", effect="swirl", c="u", c2="w"), 4),
        "sawmill": ("Sawmill", ["^immersiveengineering:sawmill$"],
                    T(**IE, emblem="blade", accent="y", effect="spin", c="h"), 4),
        "refinery": ("Refinery", ["^immersiveengineering:refinery$"],
                     T(**IE, emblem="drop", accent="y", effect="bubble", c="c"), 4),
        "bottling": ("Bottling Machine", ["^immersiveengineering:bottling_machine$"],
                     T(**IE, emblem="bottle", accent="y", effect="drip", c="b"), 4),
    },
}

EIO = dict(casing="d", trim="s")
SETS["enderio"] = {
    "package": "machine-icons-enderio", "title": "Ender IO",
    "kinds": {
        "alloy_smelter": ("Alloy Smelter", ["^enderio:alloy_smelter$",
                                            "^enderio:primitive_alloy_smelter$"],
                          T(**EIO, emblem="ingots", accent="o", effect="fire"), 4),
        "sag_mill": ("SAG Mill", ["^enderio:sag_mill$"],
                     T(**EIO, emblem="teeth", accent="l", effect="grind", c="l", c2="y"), 4),
        "slice_and_splice": ("Slice'N'Splice", ["^enderio:slice_and_splice$"],
                             T(**EIO, emblem="skull", accent="h", effect="progress", c="r"), 4),
        "soul_binder": ("Soul Binder", ["^enderio:soul_binder$"],
                        T(**EIO, emblem="skull", accent="g", effect="pulse", c="g", c2="w"), 4),
        "enchanter": ("Enchanter", ["^enderio:enchanter$"],
                      T(**EIO, emblem="book", accent="p", effect="spark", c="p"), 4),
        "crafter": ("Crafter", ["^enderio:crafter$"],
                    T(**EIO, emblem="plus", accent="h", effect="progress", c="o"), 4),
    },
}

SETS["ae2"] = {
    "package": "machine-icons-ae2", "title": "Applied Energistics 2",
    "kinds": {
        "inscriber": ("Inscriber", ["^ae2:inscriber$"], d_inscribe, 5),
        "charger": ("Charger", ["^ae2:charger$"],
                    T(casing="h", trim="p", emblem="bolt", accent="u", effect="spark", c="u"), 4),
    },
}

IF = dict(casing="l", trim="g")
SETS["foregoing"] = {
    "package": "machine-icons-foregoing", "title": "Industrial Foregoing",
    "kinds": {
        "dissolution": ("Dissolution Chamber", ["^industrialforegoing:dissolution_chamber$"],
                        T(**IF, emblem="drop", accent="g", effect="bubble", c="p"), 4),
        "fluid_extractor": ("Fluid Extractor", ["^industrialforegoing:fluid_extractor$"],
                            T(**IF, emblem="down", accent="g", effect="drip", c="o"), 4),
        "furnace": ("Resourceful Furnace", ["^industrialforegoing:resourceful_furnace$"],
                    T(**IF, emblem="flame", accent="g", effect="fire"), 4),
        "fermentation": ("Fermentation Station", ["^industrialforegoing:fermentation_station$"],
                         T(**IF, emblem="bottle", accent="g", effect="bubble", c="u"), 4),
        "potion_brewer": ("Potion Brewer", ["^industrialforegoing:potion_brewer$"],
                          T(**IF, emblem="bottle", accent="p", effect="bubble", c="r"), 4),
        "washing": ("Washing Factory", ["^industrialforegoing:washing_factory$"],
                    T(**IF, emblem="wave", accent="b", effect="liquid", c="b"), 4),
    },
}

BOT = dict(casing="w", trim="g")
SETS["botania"] = {
    "package": "machine-icons-botania", "title": "Botania",
    "kinds": {
        "mana_pool": ("Mana Pool", ["^botania:.*mana_pool$", "^botania:diluted_pool$",
                                    "^botania:fabulous_pool$"], d_pool, 4),
        "runic_altar": ("Runic Altar", ["^botania:runic_altar$"],
                        T(**BOT, emblem="rune", accent="u", effect="pulse", c="u", c2="w"), 4),
        "apothecary": ("Petal Apothecary", ["^botania:apothecary_"],
                       T(**BOT, emblem="leaf", accent="g", effect="liquid", c="b"), 4),
        "terra_plate": ("Terrestrial Agglomeration Plate", ["^botania:terra_plate$"],
                        T(**BOT, emblem="star", accent="g", effect="beam", c="g"), 4),
        "pure_daisy": ("Pure Daisy", ["pure_daisy$"], d_daisy, 4),
        "brewery": ("Botanical Brewery", ["^botania:brewery$"],
                    T(**BOT, emblem="bottle", accent="p", effect="bubble", c="p"), 4),
    },
}

MA = dict(casing="d", trim="g")
SETS["mystical"] = {
    "package": "machine-icons-mystical", "title": "Mystical Agriculture",
    "kinds": {
        "infusion_altar": ("Infusion Altar", ["^mysticalagriculture:infusion_altar$"],
                           T(**MA, emblem="seed", accent="g", effect="beam", c="g"), 4),
        "awakening_altar": ("Awakening Altar", ["^mysticalagriculture:awakening_altar$"],
                            T(**MA, emblem="star", accent="r", effect="beam", c="r"), 4),
        "reprocessor": ("Seed Reprocessor", ["^mysticalagriculture:.*reprocessor$"],
                        T(**MA, emblem="seed", accent="l", effect="grind", c="g", c2="y"), 4),
        "soul_extractor": ("Soul Extractor", ["^mysticalagriculture:soul_extractor$"],
                           T(**MA, emblem="skull", accent="l", effect="pulse", c="u", c2="w"), 4),
        "essence_furnace": ("Essence Furnace", ["^mysticalagriculture:.*_furnace$"],
                            T(**MA, emblem="flame", accent="g", effect="fire", c="g", c2="y"), 4),
    },
}

SETS["exnihilo"] = {
    "package": "machine-icons-exnihilo", "title": "Ex Nihilo Sequentia and Extractinator",
    "kinds": {
        "sieve": ("Sieve", ["^exnihilosequentia:.*_sieve$"], d_sieve, 4),
        "crucible": ("Crucible", ["^exnihilosequentia:.*_crucible$"], d_crucible, 4),
        "barrel": ("Barrel (composting)", ["^exnihilosequentia:.*_barrel$"], d_barrel, 4),
        "extractinator": ("Extractinator", ["^extractinator:extractinator$"],
                          T(casing="s", trim="c", emblem="mesh", accent="l", effect="grind",
                            c="c", c2="y"), 4),
    },
}

SETS["draconic"] = {
    "package": "machine-icons-draconic", "title": "Draconic Evolution",
    "kinds": {
        "fusion": ("Fusion Crafting Core", ["^draconicevolution:crafting_core$"],
                   T(casing="d", trim="p", emblem="star", accent="p", effect="beam", c="p"), 4),
    },
}

ARS = dict(casing="c", trim="p")
SETS["ars"] = {
    "package": "machine-icons-ars", "title": "Ars Nouveau",
    "kinds": {
        "imbuement": ("Imbuement Chamber", ["^ars_nouveau:imbuement_chamber$"],
                      T(**ARS, emblem="eye", accent="u", effect="pulse", c="u", c2="w"), 4),
        "apparatus": ("Enchanting Apparatus", ["^ars_nouveau:enchanting_apparatus$"],
                      T(**ARS, emblem="book", accent="p", effect="spark", c="p"), 4),
    },
}

SETS["hostilenet"] = {
    "package": "machine-icons-hostilenet", "title": "Hostile Neural Networks",
    "kinds": {
        "sim_chamber": ("Simulation Chamber", ["^hostilenetworks:sim_chamber$"],
                        T(casing="s", trim="u", emblem="chip", accent="u", effect="progress",
                          c="u"), 4),
        "loot_fabricator": ("Loot Fabricator", ["^hostilenetworks:loot_fabricator$"],
                            T(casing="s", trim="u", emblem="dna", accent="g", effect="spark",
                              c="g"), 4),
    },
}

CYC = dict(casing="u", trim="d")
SETS["cyclic"] = {
    "package": "machine-icons-cyclic", "title": "Cyclic",
    "kinds": {
        "crusher": ("Crusher", ["^cyclic:crusher$"],
                    T(**CYC, emblem="teeth", accent="d", effect="grind", c="l", c2="y"), 4),
        "melter": ("Melter", ["^cyclic:melter$"],
                   T(**CYC, emblem="flame", accent="o", effect="liquid", c="o"), 4),
        "solidifier": ("Solidifier", ["^cyclic:solidifier$"],
                       T(**CYC, emblem="cube", accent="w", effect="frost", c="w"), 4),
        "packager": ("Packager", ["^cyclic:packager$"],
                     T(**CYC, emblem="box", accent="d", effect="progress", c="y"), 4),
        "crafter": ("Crafter", ["^cyclic:crafter$"],
                    T(**CYC, emblem="plus", accent="d", effect="progress", c="o"), 4),
        "uncrafter": ("Uncrafter", ["^cyclic:uncrafter$"],
                      T(**CYC, emblem="minus", accent="d", effect="progress", c="r"), 4),
    },
}

SG = dict(casing="s", trim="r")
SETS["silentgear"] = {
    "package": "machine-icons-silentgear", "title": "Silent Gear",
    "kinds": {
        "metal_alloyer": ("Metal Alloyer", ["^silentgear:metal_alloyer$"],
                          T(**SG, emblem="ingots", accent="o", effect="fire"), 4),
        "metal_press": ("Metal Press", ["^silentgear:metal_press$"],
                        T(**SG, emblem="press", accent="l", effect="press", c="h", c2="o"), 4),
    },
}

# Hand-drawn 6x6 pictures (sharper than shrunk ones) where they exist.
SMALL = {
    ("vanilla", "smelt"): (
        ["ssssss", "slllls", "ssssss", "sskkss", "sskkss", "sskkss"],
        [
            ["ssssss", "slllls", "ssssss", "sskkss", "ssokss", "ssooss"],
            ["ssssss", "slllls", "ssssss", "sskkss", "sskoss", "ssooss"],
            ["ssssss", "slllls", "ssssss", "ssokss", "ssooss", "ssooss"],
        ]),
    ("vanilla", "blast"): (
        ["..ss..", "llllll", "llllll", "llkkll", "llkkll", "llkkll"],
        [
            ["..ss..", "llllll", "llllll", "llyoll", "llooll", "llooll"],
            ["..ss..", "llllll", "llllll", "lloyll", "llyoll", "llooll"],
            ["..ss..", "llllll", "llllll", "llooll", "lloyll", "llyoll"],
        ]),
    ("vanilla", "smoke"): (
        ["cccccc", "cddddc", "cccccc", "cckkcc", "cckkcc", "cckkcc"],
        [
            ["cccccc", "cddddc", "cccccc", "cckkcc", "ccokcc", "ccoocc"],
            ["cccccc", "cddddc", "cccccc", "cckkcc", "cckocc", "ccoocc"],
            ["cccccc", "cddddc", "cccccc", "ccokcc", "ccoocc", "ccoocc"],
        ]),
    ("vanilla", "brew"): (
        ["..zz..", "..ll..", "..ll..", "b.ll.b", "bbllbb", "bbllbb"],
        [
            ["w.zz..", "..ll..", "..ll..", "b.ll.b", "bbllbb", "bbllbb"],
            ["..zz.w", "..ll..", "..ll..", "p.ll.p", "ppllpp", "ppllpp"],
            ["..zz..", "w.ll..", "..ll..", "p.ll.p", "ppllpp", "ppllpp"],
            ["..zz..", "..ll.w", "..ll..", "r.ll.r", "rrllrr", "rrllrr"],
        ]),
    ("vanilla", "workbench"): (
        ["cccccc", "cccccc", "cccccc", "cccccc", "cccccc", "cccccc"],
        [
            ["ggcccc", "ggcccc", "cccccc", "cccccc", "cccccc", "cccccc"],
            ["ggggcc", "ggggcc", "cccccc", "cccccc", "cccccc", "cccccc"],
            ["gggggg", "gggggg", "ccggcc", "ccggcc", "cccccc", "cccccc"],
            ["gggggg", "gggggg", "ccggcc", "ccggcc", "ccggcc", "ccggcc"],
            ["gggggg", "gggggg", "gggggg", "gggggg", "gggggg", "gggggg"],
            ["cccccc", "cccccc", "cccccc", "cccccc", "cccccc", "cccccc"],
        ]),
    ("vanilla", "gear"): (
        [".s..s.", "ssssss", "ss..ss", "ss..ss", "ssssss", ".s..s."],
        [
            ["..ss..", ".ssss.", "ss..ss", "ss..ss", ".ssss.", "..ss.."],
            [".s..s.", "ssssss", "ss..ss", "ss..ss", "ssssss", ".s..s."],
        ]),
    ("create", "mix"): (
        ["ssssss", "..ll..", "..ll..", "cllllc", "ccllcc", "cccccc"],
        [
            ["ssssss", "..ls..", "..sl..", "cllllc", "ccllcc", "cccccc"],
            ["ssssss", "..sl..", "..ls..", "ccllcc", "ccllcc", "cccccc"],
            ["ssssss", "..ls..", "..sl..", "cclllc", "ccllcc", "cccccc"],
            ["ssssss", "..sl..", "..ls..", "ccllcc", "ccllcc", "cccccc"],
        ]),
    ("create", "press"): (
        ["ssssss", "..ss..", "......", "..yy..", "cccccc", "cccccc"],
        [
            ["ssssss", "..ss..", "..ss..", "..yy..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "..ss..", "..ss..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "..ss..", "..yy..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "......", "..yy..", "cccccc", "cccccc"],
        ]),
    ("create", "compact"): (
        ["ssssss", "..ss..", "......", "..zz..", "cccccc", "cccccc"],
        [
            ["ssssss", "..ss..", "..ss..", "..zz..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "..ss..", "..ss..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "..ss..", "..zz..", "cccccc", "cccccc"],
            ["ssssss", "..ss..", "......", "..zz..", "cccccc", "cccccc"],
        ]),
    ("create", "crush"): (
        ["......", "......", "......", "lsllsl", "ssssss", "lsllsl"],
        [
            ["..y...", "......", "......", "slssls", "lsllsl", "slssls"],
            ["......", "...y..", "......", "lsllsl", "ssssss", "lsllsl"],
            ["......", "......", "..y...", "slssls", "lsllsl", "slssls"],
            ["......", "......", "......", "lsllsl", "ssssss", "lsllsl"],
        ]),
    ("create", "mill"): (
        ["llssll", "llllll", "llssll", "llssll", "llllll", "llllll"],
        [
            ["llssll", "llllll", "llssll", "llssll", "llllll", "llllll"],
            ["llllll", "llllll", "llssls", "llssls", "llllll", "llllll"],
            ["llllll", "llllll", "llssll", "llssll", "llllll", "llssll"],
            ["llllll", "llllll", "slssll", "slssll", "llllll", "llllll"],
        ]),
    ("create", "saw"): (
        ["cc.l..", "ccll..", "ccl...", "ssssss", "ssssss", "s....s"],
        [
            ["ccl...", "ccll..", "cc.l..", "ssssss", "ssssss", "s....s"],
            ["cc.l..", "ccll..", "ccl.yy", "ssssss", "ssssss", "s....s"],
            ["ccl...", "ccllyy", "cc.lyy", "ssssss", "ssssss", "s....s"],
            ["cc.l..", "ccllyy", "ccl.yy", "ssssss", "ssssss", "s....s"],
        ]),
    ("create", "wash"): (
        ["ssssss", "sbssbs", "ssbbss", "ssbbss", "sbssbs", "ssssss"],
        [
            ["ssssss", "ssbbss", "sbbbbs", "sbbbbs", "ssbbss", "ssssss"],
            ["ssssss", "sbssbs", "ssbbss", "ssbbss", "sbssbs", "ssssss"],
        ]),
    ("create", "haunt"): (
        ["dddddd", "duddud", "dduudd", "dduudd", "duddud", "dddddd"],
        [
            ["dddddd", "dduudd", "duuuud", "duuuud", "dduudd", "dddddd"],
            ["dddddd", "duddud", "dduudd", "dduudd", "duddud", "dddddd"],
        ]),
    ("create", "spout"): (
        ["ssssss", "..ss..", "......", "c....c", "c....c", "ccbbcc"],
        [
            ["ssssss", "..ss..", "..bb..", "c....c", "c....c", "ccbbcc"],
            ["ssssss", "..ss..", "......", "c.bb.c", "c....c", "ccbbcc"],
            ["ssssss", "..ss..", "......", "c....c", "c.bb.c", "ccbbcc"],
            ["ssssss", "..ss..", "......", "c....c", "c....c", "ccbbcc"],
        ]),
    ("ae2", "inscriber"): (
        ["pppppp", "......", "......", "......", "......", "pppppp"],
        [
            ["pppppp", "pppppp", "......", "......", "pppppp", "pppppp"],
            ["pppppp", "pppppp", "ppuupp", "pppppp", "pppppp", "pppppp"],
            ["pppppp", "pppppp", "......", "......", "pppppp", "pppppp"],
        ]),
}


# ---------------------------------------------------------------- build + checks
def build():
    out = {}
    bad = []
    for set_name, s in SETS.items():
        kinds = {}
        for kind, (title, blocks, draw, frames) in s["kinds"].items():
            idle = fit(draw(None).rows())
            busy = [fit(draw(i).rows()) for i in range(frames)]
            hand = SMALL.get((set_name, kind))
            if hand:
                small_idle, small_busy = hand
            elif hasattr(draw, "small"):
                small_idle = fit(draw.small(None))
                small_busy = [fit(draw.small(i)) for i in range(frames)]
            else:
                small_idle, small_busy = shrink(idle), [shrink(b) for b in busy]
            for size, pics in (("large", [idle] + busy), ("small", [small_idle] + small_busy)):
                want = 12 if size == "large" else 6
                for i, sp in enumerate(pics):
                    if len(sp) != want or any(len(r) != want for r in sp):
                        bad.append((set_name, kind, size, i, "size"))
                    if colours_per_cell(sp) > 2:
                        bad.append((set_name, kind, size, i, "colours"))
                    if any(ch not in RGB for r in sp for ch in r):
                        bad.append((set_name, kind, size, i, "letter"))
            kinds[kind] = {"title": title, "blocks": blocks,
                           "large": {"idle": idle, "busy": busy},
                           "small": {"idle": small_idle, "busy": small_busy}}
        out[set_name] = {"package": s["package"], "title": s["title"], "kinds": kinds}
    if bad:
        print("BAD", bad)
        sys.exit(1)
    return out


def lua_string(text):
    return '"' + text.replace("\\", "\\\\").replace('"', '\\"') + '"'


def lua_picture(rows, indent):
    inner = "".join("%s  %s,\n" % (indent, lua_string(r)) for r in rows)
    return "{\n" + inner + indent + "}"


def lua_set(name, s):
    lines = [
        "--- Machine pictures: %s (set \"%s\", see machine_icons)." % (s["title"], name),
        "-- Generated by tools/machine_icons.py: change the drawings there, not here.",
        "-- @module machine_icons.%s" % name,
        "",
        "return {",
        "  set = %s," % lua_string(name),
        "  title = %s," % lua_string(s["title"]),
        "  kinds = {",
    ]
    for kind in sorted(s["kinds"]):
        k = s["kinds"][kind]
        lines.append("    %s = {" % kind)
        lines.append("      title = %s," % lua_string(k["title"]))
        blocks = ", ".join(lua_string(b) for b in k["blocks"])
        if len(blocks) > 70:
            lines.append("      blocks = {")
            lines += ["        %s," % lua_string(b) for b in k["blocks"]]
            lines.append("      },")
        else:
            lines.append("      blocks = { %s }," % blocks if blocks else "      blocks = {},")
        for size in ("large", "small"):
            lines.append("      %s = {" % size)
            lines.append("        idle = %s," % lua_picture(k[size]["idle"], "        "))
            lines.append("        busy = {")
            for frame in k[size]["busy"]:
                lines.append("          %s," % lua_picture(frame, "          "))
            lines.append("        },")
            lines.append("      },")
        lines.append("    },")
    lines += ["  },", "}", ""]
    return "\n".join(lines)


MANIFEST = """-- The version is set at build time: the release this package last changed in (tools/build.lua).
return {
  name = "%s",
  version = "0.0.0-dev",
  kind = "library",
  description = "%s",
  depends = { %s },
  optional = true,
  category = "Storage",
}
"""


def write(out):
    for name, s in out.items():
        base = os.path.join("packages", s["package"])
        lib = os.path.join(base, "files", "blockos", "lib", "machine_icons")
        os.makedirs(lib, exist_ok=True)
        with open(os.path.join(lib, name + ".lua"), "w", encoding="utf-8", newline="\n") as f:
            f.write(lua_set(name, s))
        if s["package"] == "machine-icons":
            continue
        with open(os.path.join(base, "package.lua"), "w", encoding="utf-8", newline="\n") as f:
            f.write(MANIFEST % (s["package"], "Machine pictures for " + s["title"],
                                '["machine-icons"] = ">=0.1.0-0"'))


if __name__ == "__main__":
    result = build()
    write(result)
    if len(sys.argv) > 1:
        with open(sys.argv[1], "w", encoding="utf-8") as f:
            json.dump({"sets": result, "rgb": {k: "#%06x" % v for k, v in RGB.items()}}, f)
    total = sum(len(s["kinds"]) for s in result.values())
    print("ok: %d sets, %d kinds" % (len(result), total))
