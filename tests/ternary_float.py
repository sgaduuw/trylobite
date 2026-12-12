"""detrytus's ternary floats (isa.md 7.11) in exact arithmetic, for the
tests: every operation works out the exact result as a Fraction and
rounds it once to the nearest float, ties toward zero, from the format's
definition alone, never from the emulator's or trynum's code.

A float is a word: exponent E in trits 26..21, significand M in 20..0,
so its word is E * 3^21 + M, worth M * 3^(E - 20). Normal floats have
|M| from (3^20 + 1)/2 to (3^21 - 1)/2 and E from -363 to +363; E = -364
is subnormal, worth M * 3^-383; E = +364 is an infinity when |M| = 3^20
and a NaN otherwise. There is no negative zero: the word 0 is 0.0.

Rounding to nearest picks the nearest float, ties toward zero. Just
above the bottom of an exponent's range the floats one exponent down
are three times closer together, so a value a third of a place or more
under the bottom significand rounds down to the largest of those: the
"exception" isa.md describes falls out of nearest without a special
case here. A result whose nearest float, the exponent unbounded, has an
exponent past +363 is an infinity.

`shortest` is Rust's `{}` for these floats (trynum's Float): the decimal
with the fewest significant digits that rounds back to the same float,
the nearest of those to it (ties toward zero), positional, no `.0`."""

from __future__ import annotations

from fractions import Fraction
from math import isqrt

M_TRITS = 21
M_MAX = (3**M_TRITS - 1) // 2  # the largest significand
M_NORMAL = (3 ** (M_TRITS - 1) + 1) // 2  # the smallest normalised one
E_MAX = 363
Q_MIN = -E_MAX - 20  # the place of a subnormal's (and E = -363's) last trit
Q_TOP = 364 - 20  # E = +364: only reached to be called infinite
WORD_MAX = (3**27 - 1) // 2

NAN = 364 * 3**M_TRITS  # the default NaN: E = +364, M = 0
INF = NAN + 3 ** (M_TRITS - 1)
NEG_INF = NAN - 3 ** (M_TRITS - 1)
ONE = 3 ** (M_TRITS - 1)  # E = 0, M = 3^20


def fields(word: int) -> tuple[int, int]:
    """A word's E and M, both balanced."""
    assert abs(word) <= WORD_MAX, word
    e = (word + (3**M_TRITS - 1) // 2) // 3**M_TRITS
    return e, word - e * 3**M_TRITS


def is_nan(word: int) -> bool:
    e, m = fields(word)
    return e == 364 and abs(m) != 3 ** (M_TRITS - 1)


def is_inf(word: int) -> bool:
    e, m = fields(word)
    return e == 364 and abs(m) == 3 ** (M_TRITS - 1)


def value(word: int) -> Fraction:
    """A finite float's exact value."""
    e, m = fields(word)
    assert e != 364, word
    q = Q_MIN if e == -364 else e - 20
    return m * Fraction(3) ** q


# A float's magnitude as (m, q), worth m * 3^q: m normalised (M_NORMAL
# to M_MAX), or q = Q_MIN and any m, or (0, Q_MIN) for zero. q may reach
# Q_TOP, past the largest finite float, which encode() makes infinite.


def succ(m: int, q: int) -> tuple[int, int]:
    """The next magnitude up."""
    return (m + 1, q) if m < M_MAX else (M_NORMAL, q + 1)


def worth(mq: tuple[int, int]) -> Fraction:
    return mq[0] * Fraction(3) ** mq[1]


def top_trit(a: Fraction) -> int:
    """The place p of a positive value's leading balanced trit:
    3^p / 2 <= a < 3^(p+1) / 2."""
    p = round((a.numerator.bit_length() - a.denominator.bit_length()) / 1.585)
    while a >= Fraction(3) ** (p + 1) / 2:
        p += 1
    while a < Fraction(3) ** p / 2:
        p -= 1
    return p


def floor_float(a: Fraction) -> tuple[int, int]:
    """The largest magnitude at most a, which is 0 or more."""
    if a == 0:
        return 0, Q_MIN
    q = max(top_trit(a) - 20, Q_MIN)
    m = a.numerator * 3 ** max(-q, 0) // (a.denominator * 3 ** max(q, 0))
    if q > Q_MIN and m < M_NORMAL:
        # Under the bottom of q's range: the floats below are q - 1's.
        return M_MAX, q - 1
    return m, q


def encode(sign: int, mq: tuple[int, int]) -> int:
    m, q = mq
    if m == 0:
        return 0
    if q > E_MAX - 20:
        return INF if sign > 0 else NEG_INF
    e = q + 20 if m >= M_NORMAL else -364
    return e * 3**M_TRITS + sign * m


def nearest(sign: int, low: tuple[int, int], above) -> int:
    """The float nearer the exact magnitude: `low` (at most it) or the
    next one up; `above(mid)` says whether it is past their midpoint.
    A tie goes toward zero, to `low`."""
    high = succ(*low)
    mid = (worth(low) + worth(high)) / 2
    return encode(sign, high if above(mid) else low)


def round_float(x: Fraction) -> int:
    """The float nearest x."""
    if x == 0:
        return 0
    a = abs(x)
    return nearest(1 if x > 0 else -1, floor_float(a), lambda mid: a > mid)


def round_sqrt(x: Fraction) -> int:
    """The float nearest the square root of x, x > 0: never a tie, since
    (2k + 1)^2 / 4 is not a whole number."""
    # A root a little under the true one, 80 trits finer than a float...
    k = 3**80 * 3 ** max(0, -top_trit(x))
    low = floor_float(Fraction(isqrt(x.numerator * k * k // x.denominator), k))
    # ...and then the largest float whose square is at most x.
    while worth(succ(*low)) ** 2 <= x:
        low = succ(*low)
    return nearest(1, low, lambda mid: x > mid * mid)


def neg(a: int) -> int:
    e, m = fields(a)
    return e * 3**M_TRITS - m


def inf(sign: int) -> int:
    return INF if sign > 0 else NEG_INF


def sign_of(word: int) -> int:
    """The sign of an infinity or a finite value: its significand's."""
    _, m = fields(word)
    return (m > 0) - (m < 0)


def add(a: int, b: int) -> int:
    if is_nan(a) or is_nan(b):
        return NAN
    if is_inf(a) and is_inf(b):
        return a if sign_of(a) == sign_of(b) else NAN
    if is_inf(a):
        return a
    if is_inf(b):
        return b
    return round_float(value(a) + value(b))


def sub(a: int, b: int) -> int:
    return NAN if is_nan(b) else add(a, neg(b))


def mul(a: int, b: int) -> int:
    if is_nan(a) or is_nan(b):
        return NAN
    if is_inf(a) or is_inf(b):
        s = sign_of(a) * sign_of(b)
        return inf(s) if s else NAN  # infinity times zero
    return round_float(value(a) * value(b))


def div(a: int, b: int) -> int:
    if is_nan(a) or is_nan(b):
        return NAN
    if is_inf(a):
        if is_inf(b):
            return NAN
        return inf(sign_of(a) * (sign_of(b) or 1))
    if is_inf(b):
        return 0
    if value(b) == 0:
        return NAN if value(a) == 0 else inf(sign_of(a))
    return round_float(value(a) / value(b))


def sqrt(a: int) -> int:
    if is_nan(a) or a == NEG_INF:
        return NAN
    if a == INF:
        return INF
    x = value(a)
    if x < 0:
        return NAN
    return 0 if x == 0 else round_sqrt(x)


def fma(a: int, b: int, c: int) -> int:
    """a * b + c, rounded once."""
    if is_nan(a) or is_nan(b) or is_nan(c):
        return NAN
    if is_inf(a) or is_inf(b):
        s = sign_of(a) * sign_of(b)
        if not s or (is_inf(c) and sign_of(c) != s):
            return NAN
        return inf(s)
    if is_inf(c):
        return c
    return round_float(value(a) * value(b) + value(c))


def order(a: int, b: int) -> int:
    """-1, 0 or +1 between two floats that are not NaNs."""
    x = sign_of(a) * Fraction(10) ** 999 if is_inf(a) else value(a)
    y = sign_of(b) * Fraction(10) ** 999 if is_inf(b) else value(b)
    return (x > y) - (x < y)


def fmin(a: int, b: int) -> int:
    if is_nan(a) and is_nan(b):
        return NAN
    if is_nan(a) or is_nan(b):
        return b if is_nan(a) else a
    return b if order(b, a) < 0 else a


def fmax(a: int, b: int) -> int:
    if is_nan(a) and is_nan(b):
        return NAN
    if is_nan(a) or is_nan(b):
        return b if is_nan(a) else a
    return b if order(b, a) > 0 else a


def total(a: int, b: int) -> int:
    """fcmp: NaNs with a negative significand below -inf, the others
    above +inf, NaNs among themselves by significand."""

    def rank(x: int) -> int:
        return (-1 if fields(x)[1] < 0 else 1) if is_nan(x) else 0

    ra, rb = rank(a), rank(b)
    if ra != rb:
        return (ra > rb) - (ra < rb)
    if ra:
        ma, mb = fields(a)[1], fields(b)[1]
        return (ma > mb) - (ma < mb)
    return order(a, b)


def relation(a: int, b: int, holds) -> int:
    """feq, flt and fle: +1 true, -1 false, 0 when a NaN is in it."""
    if is_nan(a) or is_nan(b):
        return 0
    return 1 if holds(order(a, b)) else -1


def feq(a: int, b: int) -> int:
    return relation(a, b, lambda o: o == 0)


def flt(a: int, b: int) -> int:
    return relation(a, b, lambda o: o < 0)


def fle(a: int, b: int) -> int:
    return relation(a, b, lambda o: o <= 0)


def fclass(a: int) -> int:
    """-4 -inf, -3 negative normal, -2 negative subnormal, 0 zero, +2
    positive subnormal, +3 positive normal, +4 +inf, +1 NaN."""
    if is_nan(a):
        return 1
    if is_inf(a):
        return 4 * sign_of(a)
    x = value(a)
    if x == 0:
        return 0
    s = 1 if x > 0 else -1
    return s * (3 if abs(x) >= M_NORMAL * Fraction(3) ** Q_MIN else 2)


def from_word(n: int) -> int:
    """fcvt.f.i: a word as a float."""
    assert abs(n) <= WORD_MAX
    return round_float(Fraction(n))


def _saturate(n: int) -> int:
    return max(-WORD_MAX, min(WORD_MAX, n))


def to_word(a: int) -> int:
    """fcvt.i.f.rtz, Rust's `as`: toward zero, saturating, NaN 0."""
    if is_nan(a):
        return 0
    if is_inf(a):
        return sign_of(a) * WORD_MAX
    x = value(a)
    n = abs(x.numerator) // x.denominator
    return _saturate(n if x >= 0 else -n)


def to_word_round(a: int) -> int:
    """fcvt.i.f: to the nearest (never a tie: a float's fraction has a
    finite ternary expansion), saturating, NaN 0."""
    if is_nan(a):
        return 0
    if is_inf(a):
        return sign_of(a) * WORD_MAX
    x = value(a)
    n = (2 * abs(x.numerator) + x.denominator) // (2 * x.denominator)
    return _saturate(n if x >= 0 else -n)


def of(n: int, d: int = 1) -> int:
    """The float nearest n / d."""
    return round_float(Fraction(n, d))


def positional(digits: int, k: int) -> str:
    """digits * 10^k with no exponent and no trailing zeros after a
    point, as Rust's `{}` writes a float."""
    s = str(digits)
    if k >= 0:
        return s + "0" * k
    s = s.rjust(-k + 1, "0")
    whole, frac = s[:k], s[k:].rstrip("0")
    return whole + ("." + frac if frac else "")


def shortest(a: int) -> str:
    """Rust's `{}` for a float: the decimal with the fewest significant
    digits that rounds back to it, the nearest of those (ties toward
    zero); NaN, inf and -inf as Rust writes them."""
    if is_nan(a):
        return "NaN"
    if is_inf(a):
        return "inf" if a == INF else "-inf"
    x = value(a)
    if x == 0:
        return "0"
    v = abs(x)
    sign = "-" if x < 0 else ""
    target = round_float(v)
    k = len(str(v.numerator // v.denominator)) + 1
    while True:
        unit = Fraction(10) ** k
        lo = v.numerator * 10 ** max(-k, 0) // (v.denominator * 10 ** max(k, 0))
        good = [d for d in (lo, lo + 1) if d and round_float(d * unit) == target]
        if good:
            # The nearer of the two that read back, the lower on a tie.
            d = min(good, key=lambda d: (abs(d * unit - v), d))
            return sign + positional(d, k)
        k -= 1


# The cases trynum's host tests (crates/trynum/tests/floats.rs) and the
# machine (tests/rfloat.rs, tests/test_float.py) are both held to: one a
# line, the operation, its operands and this model's answer, all words.
FIXTURE = "crates/trynum/tests/floats.txt"

UNARY = {
    "sqrt": sqrt,
    "class": fclass,
    "fromw": from_word,
    "tow": to_word,
    "towr": to_word_round,
}
BINARY = {
    "add": add,
    "sub": sub,
    "mul": mul,
    "div": div,
    "min": fmin,
    "max": fmax,
    "cmp": total,
    "eq": feq,
    "lt": flt,
    "le": fle,
}

SUB = -364 * 3**M_TRITS + 1  # the smallest subnormal
TOP_SUB = -364 * 3**M_TRITS + M_NORMAL - 1  # the largest
MIN_NORMAL = -363 * 3**M_TRITS + M_NORMAL
MAX = E_MAX * 3**M_TRITS + M_MAX
HALF = of(1, 2)  # E = -1, M = M_MAX: 1/2 = 0.+++... truncated
# A third of a place under 0.5's E = 0 bottom, M_MAX + 1 at E = -1:
# a tie, which goes toward zero (see test_float.py).
THIRD_PLACE = -21 * 3**M_TRITS + 3**20

# Words that are floats in every class, the edges of the rounding among
# them, and two encodings no operation makes (E = 0 with M[20] = 0, a
# subnormal's E with a normal's M), which still have a value.
SPECIAL = [
    0,
    ONE,
    neg(ONE),
    HALF,
    of(1, 3),
    of(-27, 10),
    of(10**12),
    THIRD_PLACE,
    SUB,
    neg(SUB),
    TOP_SUB,
    MIN_NORMAL,
    MAX,
    neg(MAX),
    INF,
    NEG_INF,
    NAN,
    NAN - 1,  # a NaN with a negative significand
    1,  # E = 0, M = 1: 3^-20, not normalised
    -364 * 3**M_TRITS + M_MAX,  # M_MAX at the subnormal exponent
]


def _random_float(rng) -> int:
    """A normal float, an exponent near 0 more often than not."""
    e = rng.choice([rng.randint(-25, 25), rng.randint(-363, 363)])
    m = rng.randint(M_NORMAL, M_MAX) * rng.choice([1, -1])
    return e * 3**M_TRITS + m


def _edges() -> list[tuple[str, list[int]]]:
    """Every operation on the special words, and the rounding's edges."""
    out = [(op, [a]) for op in UNARY for a in SPECIAL]
    out += [("sqrt", [of(a)]) for a in range(-12, 13)]
    words = [0, 1, -1, 7, M_MAX, M_MAX + 1, -(M_MAX + 2), 3**21, WORD_MAX, -WORD_MAX]
    out += [("fromw", [n]) for n in words]
    for op in BINARY:
        out += [(op, [a, b]) for a in SPECIAL[:14] for b in SPECIAL[:14]]
        out += [(op, [a, b]) for a in SPECIAL[14:] for b in SPECIAL]
    triples = [(b, c) for b in (ONE, HALF, SUB, MAX) for c in (0, MIN_NORMAL, neg(ONE))]
    out += [("fma", [a, b, c]) for a in SPECIAL[:14] for b, c in triples]
    out += [
        ("fma", [INF, 0, ONE]),
        ("fma", [INF, ONE, NEG_INF]),
        ("fma", [ONE, ONE, NAN]),
    ]
    # Under E = 0's bottom by 4/9 of its place (down an exponent), by a
    # third (the tie, toward zero), and by 2/9 (up to the bottom).
    ninth = -22 * 3**M_TRITS + 3**20
    out += [("add", [HALF, add(ninth, ninth)]), ("add", [HALF, THIRD_PLACE])]
    out += [("add", [HALF, add(THIRD_PLACE, ninth)])]
    # Roots whose 27 trits end in six of + with more than half left over:
    # rounding them needs the nearest root, not the floor.
    out += [("sqrt", [w]) for w in (1743392407, 12203745934, 1743394377)]
    # Quotients that tie: 5/2, -7/2, 1/2 of a subnormal's last place.
    out += [("div", [of(5), of(2)]), ("div", [of(-7), of(2)]), ("div", [SUB, of(2)])]
    return out


def _random(rng) -> list[tuple[str, list[int]]]:
    """Operations on random floats, near each other's exponent or not."""
    out = []
    for _ in range(250):
        a, b = _random_float(rng), _random_float(rng)
        op = rng.choice(["add", "sub", "mul", "div", "add", "sub"])
        if op in ("add", "sub") and rng.random() < 0.5:
            # Close exponents: cancellation, and the rounding around it.
            b = fields(a)[0] * 3**M_TRITS + fields(b)[1]
        out.append((op, [a, b]))
    out += [("fma", [_random_float(rng) for _ in range(3)]) for _ in range(60)]
    out += [("sqrt", [round_float(abs(value(_random_float(rng))))]) for _ in range(60)]
    for _ in range(40):
        x = round_float(
            Fraction(rng.randint(-(10**15), 10**15), rng.choice([1, 7, 1000]))
        )
        out += [("tow", [x]), ("towr", [x])]
    return out


def power(n: int, base: int = 3) -> int:
    """The float nearest base^n."""
    return round_float(Fraction(base) ** n)


def _shown(rng) -> list[int]:
    """Floats to write in decimal: every class, small numbers and their
    reciprocals, powers of 3 (exact) and of 10 (not) across the range,
    the two significands whose intervals are lopsided (M_NORMAL, whose
    float below is nearer, and M_MAX, whose float above is farther) at
    many exponents, square roots, and random ones."""
    out = list(SPECIAL)
    out += [of(n) for n in range(-30, 31)] + [of(1, n) for n in range(2, 31)]
    out += [power(n) for n in range(-383, 344, 5)]
    out += [power(n, 10) for n in range(-183, 175, 2)]
    for e in range(-363, 364, 22):
        out += [e * 3**M_TRITS + M_NORMAL, e * 3**M_TRITS - M_MAX]
    out += [sqrt(of(n)) for n in range(1, 100)]
    # Exactly half way between two decimals of the fewest digits, both
    # reading back (47071589535 between ...530 and ...540): toward zero.
    ties = [242331515874, 242331515894, 242331515934]
    out += ties + [neg(w) for w in ties]
    out += [_random_float(rng) for _ in range(200)]
    return out


def cases() -> list[tuple[str, list[int]]]:
    import random

    rng = random.Random(263)
    return _edges() + _random(rng) + [("show", [a]) for a in _shown(rng)]


def answer(op: str, args: list[int]) -> int | str:
    """A word, or for `show` the float in decimal."""
    f = UNARY.get(op) or BINARY.get(op) or {"show": shortest}.get(op) or fma
    return f(*args)


def fixture() -> str:
    lines = [
        "# Generated by tests/ternary_float.py (uv run python -m tests.ternary_float);",
        "# tests/test_float.py checks it is still what the model gives.",
        "# An operation, its operands and the answer, each a word in decimal;",
        "# `show`'s answer is the float in decimal, as Float::write_decimal writes it.",
    ]
    for op, args in cases():
        lines.append(" ".join([op, *map(str, args), str(answer(op, args))]))
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    from pathlib import Path

    (Path(__file__).resolve().parent.parent / FIXTURE).write_text(fixture())
