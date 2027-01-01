"""detrytus's ternary floats (isa.md 7.11) in exact arithmetic, for
tests/test_mandel.py: every operation works out the exact result as a
Fraction and rounds it once to the nearest float, ties toward zero, from
the format's definition alone, never from the emulator's code.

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
exponent past +363 is an infinity."""

from __future__ import annotations

from fractions import Fraction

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


def order(a: int, b: int) -> int:
    """-1, 0 or +1 between two floats that are not NaNs."""
    x = sign_of(a) * Fraction(10) ** 999 if is_inf(a) else value(a)
    y = sign_of(b) * Fraction(10) ** 999 if is_inf(b) else value(b)
    return (x > y) - (x < y)


def flt(a: int, b: int) -> int:
    """+1 true, -1 false, 0 when a NaN is in it."""
    if is_nan(a) or is_nan(b):
        return 0
    return 1 if order(a, b) < 0 else -1


def of(n: int, d: int = 1) -> int:
    """The float nearest n / d."""
    return round_float(Fraction(n, d))


SUB = -364 * 3**M_TRITS + 1  # the smallest subnormal
MIN_NORMAL = -363 * 3**M_TRITS + M_NORMAL
MAX = E_MAX * 3**M_TRITS + M_MAX
HALF = of(1, 2)  # E = -1, M = M_MAX: 1/2 = 0.+++... truncated
# A third of a place under 0.5's E = 0 bottom, M_MAX + 1 at E = -1:
# a tie, which goes toward zero (see test_float.py).
THIRD_PLACE = -21 * 3**M_TRITS + 3**20
