"""Synthetic signing transport measurements. Never consumes wallet data."""

from dataclasses import dataclass

REQUEST, RESPONSE = 4, 5
WIDE, MOBILE = 882, 420
BODY, PARTS, UNIQUE = 131072, 256, 512
ATTEMPTS, TEXT, INTERVAL_MS = 1024, 1572864, 167
DATA_LIMIT, FRAME_LIMIT = 1536, 4096
QR_LIMIT = 997  # One Byte segment at version 25, EC level M, 117 modules.
COARSE_LIMIT = 128


def ceil_div(n, d):
    return (n + d - 1) // d


def width(x):
    """Canonical local CBOR, for SDK admission and response scheduling."""
    if type(x) is not int or not 0 <= x <= 0xffffffff:
        raise ValueError("u32")
    return 1 if x < 24 else 2 if x < 256 else 3 if x < 65536 else 5


def varint(x):
    if type(x) is not int or not 0 <= x <= 0xffffffff:
        raise ValueError("u32")
    return max(1, ceil_div(x.bit_length(), 7))


def fits(size, piece):
    return 0 < size <= BODY and ceil_div(size, piece) <= PARTS


def shard_size(size, k):
    # Even lengths are required by GF(2^16).
    return 2 * ceil_div(size, 2 * k)


def check_header(size, k, payload, first):
    if not 1 <= size <= BODY:
        raise ValueError("body")
    if not 1 <= k <= min(PARTS, ceil_div(size, 2)):
        raise ValueError("source parts")
    if not 1 <= payload <= DATA_LIMIT:
        raise ValueError("data")
    packing, extra = divmod(payload, shard_size(size, k))
    if extra:
        raise ValueError("padding")
    if (not 0 <= first < 2 * k or first % k + packing > k
            or (k == 1 and first != 0)):
        raise ValueError("row")


def frame_size(size, k, packing, first):
    """Exact QR bytes. Eight one-byte tags, version, kind and two fixed32s."""
    payload = shard_size(size, k) * packing
    check_header(size, k, payload, first)
    return 18 + varint(size) + varint(k) + varint(first) + varint(payload) + payload


class Intake:
    """One simulated scan. Track row identities across changes in packing."""

    def __init__(self, family, k):
        self.family = family
        self.k = k
        self.seen = set()
        self.attempts = self.text = self.unique = 0

    def charge(self, family, first, packing, text):
        if family != self.family:
            raise ValueError("family")
        if not 1 <= text <= FRAME_LIMIT:
            raise ValueError("frame")
        if self.attempts >= ATTEMPTS:
            raise ValueError("attempts")
        if self.text + text > TEXT:
            raise ValueError("text")
        rows = set(range(first, first + packing))
        if (not rows or first < 0 or first >= 2 * self.k
                or first % self.k + packing > self.k or (self.k == 1 and first)):
            raise ValueError("row")
        self.attempts += 1
        self.text += text
        if rows - self.seen:
            self.unique += 1
            self.seen.update(rows)

    @property
    def progress(self):
        return min(len(self.seen), self.k)


@dataclass(frozen=True)
class Schedule:
    # Each density has its own playback cycle. Reducing packing keeps k fixed.
    k: int
    packing: int

    @property
    def primary(self):
        return self.k // self.packing

    @property
    def slots(self):
        return 1 if self.primary == 1 else 2 * self.primary

    @property
    def coarse(self):
        return Schedule(self.k, 1) if self.packing > 1 else None

    def sample(self):
        return dict(sourceRows=self.k, packing=self.packing, primary=self.primary,
                    slots=self.slots, coarseSlots=self.coarse.slots if self.coarse else 0)

    def frames(self):
        for slot in range(self.slots):
            yield slot * self.packing, self.packing

    def largest(self, wire_bytes):
        return frame_size(wire_bytes, self.k, self.packing, (self.slots - 1) * self.packing)


def request_schedule(wire_bytes, piece):
    if piece not in (MOBILE, WIDE) or not fits(wire_bytes, piece):
        raise ValueError("request")
    count = ceil_div(wire_bytes, piece)
    packing = 2 if 1 < count <= PARTS // 2 else 1
    return Schedule(count * packing, packing)


def response_schedule(canonical_bytes):
    if not 1 <= canonical_bytes <= BODY:
        raise ValueError("response")
    count = ceil_div(canonical_bytes, WIDE)
    packing = 2 if count * 2 <= COARSE_LIMIT else 1
    return Schedule(count * packing, packing)


def sweep():
    """Check every length and both playback options, with two full cycles."""
    checked = set()
    max_slots = max_text = max_bytes = 0

    def check(schedule, size):
        nonlocal max_slots, max_text, max_bytes
        for s in (schedule, schedule.coarse):
            if s is None:
                continue
            raw = s.largest(size)
            bridge = 3 + 2 * raw
            total = 2 * s.slots * bridge
            if raw > QR_LIMIT or bridge > FRAME_LIMIT or total > TEXT:
                raise AssertionError((size, s))
            max_slots = max(max_slots, s.slots)
            max_bytes = max(max_bytes, raw)
            max_text = max(max_text, total)
            if s not in checked:
                frames = list(s.frames())
                if (len(set(frames)) != s.slots or s.slots > UNIQUE
                        or 2 * s.slots > ATTEMPTS):
                    raise AssertionError((size, s))
                checked.add(s)

    requests = {}
    for piece in (WIDE, MOBILE):
        limit = min(BODY, PARTS * piece)
        for size in range(1, limit + 1):
            schedule = request_schedule(size, piece)
            check(schedule, size)
        requests[piece] = dict(lengths=limit, **schedule.sample())
    # Responses use the canonical local length to select their geometry.
    # Allow six extra wire bytes per member for nested and packed field
    # headers. Each member contains at least one signature (70 local bytes).
    # Even an otherwise empty single-frame response requires two GF16 rows.
    for size in range(3, BODY + 1):
        wire_bound = min(BODY, size + 6 * min(64, size // 70))
        check(response_schedule(size), wire_bound)
    return dict(requests=requests, responseLengths=BODY - 2, schedules=len(checked),
                maxSlots=max_slots, maxFrameBytes=max_bytes, maxTwoLoopTextBound=max_text)
