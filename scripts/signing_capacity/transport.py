"""Synthetic signing transport measurements. Never consumes wallet data."""

from dataclasses import dataclass

REQUESTS = ("vv-round-request", "vv-pq-request")
RESPONSES = ("vv-round-response", "vv-pq-response")
WIDE, MOBILE = 600, 300
BODY, PARTS, UNIQUE, SEQUENCE = 131072, 256, 512, 1024
ATTEMPTS, TEXT, INTERVAL_MS = 1024, 1572864, 167
DATA_LIMIT, FRAME_LIMIT = 1536, 4096
COARSE_LIMIT = 128
COARSE = (200, 100)


def ceil_div(n, d):
    return (n + d - 1) // d


def width(x):
    if type(x) is not int or not 0 <= x <= 0xffffffff:
        raise ValueError("u32")
    return 1 if x < 24 else 2 if x < 256 else 3 if x < 65536 else 5


def density(family, narrow):
    if family in REQUESTS:
        return MOBILE if narrow else WIDE
    if family in RESPONSES:
        return WIDE
    raise ValueError("outside signing profile")


def fits(size, piece):
    return 0 < size <= BODY and ceil_div(size, piece) <= PARTS


def check_header(size, count, chunk, sequence):
    """Multipart framing only. Sender density is checked separately."""
    if not 1 <= sequence <= SEQUENCE:
        raise ValueError("sequence")
    if not 1 <= count <= PARTS:
        raise ValueError("source parts")
    if not 1 <= size <= BODY:
        raise ValueError("body")
    if not 1 <= chunk <= DATA_LIMIT:
        raise ValueError("data")
    if not (count - 1) * chunk < size <= count * chunk:
        raise ValueError("padding")


class Intake:
    """One simulated scan. Duplicate callbacks still cost attempts and text."""

    def __init__(self, family):
        density(family, False)
        self.family = family
        self.seen = set()
        self.attempts = self.text = 0

    def charge(self, family, geometry, sequence, text):
        if family != self.family:
            raise ValueError("family")
        if not 1 <= sequence <= SEQUENCE:
            raise ValueError("sequence")
        if not 1 <= text <= FRAME_LIMIT:
            raise ValueError("frame")
        if self.attempts >= ATTEMPTS:
            raise ValueError("attempts")
        if self.text + text > TEXT:
            raise ValueError("text")
        identity = (geometry, sequence)
        if len(self.seen) == UNIQUE and identity not in self.seen:
            raise ValueError("unique")
        self.attempts += 1
        self.text += text
        self.seen.add(identity)


def text_bound(family, size, count, sequence=SEQUENCE, crc=0xffffffff):
    """UR ASCII length, exact with actual sequence and CRC, otherwise a bound."""
    if count == 1:
        return len("ur:/") + len(family) + 2 * (size + 4)
    chunk = ceil_div(size, count)
    overhead = 1 + sum(map(width, (sequence, count, size, crc, chunk)))
    return len(f"ur:{family}/{sequence}-{count}/") + 2 * (overhead + chunk + 4)


def request_slots(k):
    return 1 if k == 1 else k + min(k, UNIQUE - k)


@dataclass(frozen=True)
class Schedule:
    k: int
    coarse: tuple
    interval: int
    groups: int
    raw: int

    @property
    def slots(self):
        return self.k + sum(self.coarse) + self.interval * self.groups

    @property
    def unique(self):
        return self.slots - self.groups

    def sample(self):
        return dict(k=self.k, c=sum(self.coarse), m=self.interval, g=self.groups,
                    total=self.slots, unique=self.unique, raw=self.raw)

    def frames(self):
        """Stress sparse sequence IDs up to 1024. No fountain degree simulation."""
        for seq in range(1, self.k + 1):
            yield self.k, seq
        repair = SEQUENCE
        for group in range(self.groups):
            yield self.k, group % self.k + 1
            for _ in range(self.interval - 1):
                yield self.k, repair
                repair -= 1
        for count in self.coarse:
            for seq in range(1, count + 1):
                yield count, seq


def response_schedule(size):
    if not fits(size, WIDE):
        raise ValueError("response")
    k = ceil_div(size, WIDE)
    coarse = []
    previous = k
    for piece in COARSE:
        count = ceil_div(size, piece)
        if count > COARSE_LIMIT:
            break
        if count > previous:
            coarse.append(count)
            previous = count
    base = k + sum(coarse)
    m = max(2, (2 * k + 7) // 14)
    raw_groups = min(UNIQUE - base, SEQUENCE - k) // (m - 1) if k > 1 else 0
    groups = min(raw_groups, (ATTEMPTS // 2 - base) // m)
    if groups < 0:
        raise ValueError("base cycles exceed budget")
    return Schedule(k, tuple(coarse), m, groups, base + raw_groups * m)


def sweep():
    """Check every admitted length. Enumerate each distinct schedule once."""
    checked = set()
    unsafe = max_raw = max_slots = max_text = 0
    requests = {}
    for piece in (WIDE, MOBILE):
        limit = min(BODY, PARTS * piece)
        for size in range(1, limit + 1):
            k = ceil_div(size, piece)
            slots = request_slots(k)
            frame = text_bound(REQUESTS[0], size, k)
            check_header(size, k, ceil_div(size, k), slots)
            if (slots > UNIQUE or 2 * slots > ATTEMPTS or frame > FRAME_LIMIT
                    or 2 * slots * frame > TEXT):
                raise AssertionError((piece, size))
        requests[piece] = dict(lengths=limit, originals=k, slots=slots,
                               primaryMs=k * INTERVAL_MS)
    for size in range(1, BODY + 1):
        s = response_schedule(size)
        unsafe += 2 * s.raw > ATTEMPTS
        max_raw = max(max_raw, s.raw)
        max_slots = max(max_slots, s.slots)
        bound = 0
        for count in (s.k, *s.coarse):
            check_header(size, count, ceil_div(size, count), SEQUENCE)
            bound = max(bound, text_bound(RESPONSES[0], size, count))
        max_text = max(max_text, 2 * s.slots * bound)
        if bound > FRAME_LIMIT or 2 * s.slots * bound > TEXT:
            raise AssertionError(size)
        if s in checked:
            continue
        checked.add(s)
        frames = list(s.frames())
        if (len(frames) != s.slots or len(set(frames)) != s.unique
                or s.unique > UNIQUE or 2 * s.slots > ATTEMPTS
                or any(not 1 <= seq <= SEQUENCE for _, seq in frames)):
            raise AssertionError(size)
        if (s.k > 1 and s.unique + s.interval - 1 <= UNIQUE
                and s.k + (s.groups + 1) * (s.interval - 1) <= SEQUENCE
                and 2 * (s.slots + s.interval) <= ATTEMPTS):
            raise AssertionError(("incomplete group allocation", size))
    return dict(requests=requests, lengths=BODY, schedules=len(checked),
                unsafeLengths=unsafe, maxUnsafeSlots=max_raw,
                maxSlots=max_slots, maxTwoLoopTextBound=max_text)
