"""Independent deterministic CBOR length oracle for public synthetic shapes.

All fixed fields, transaction bodies and signature slots are inert placeholders.
Only lengths leave this module. No wallet, keys, QR encoder or file inputs.
"""

import random
import struct

from sizing import Child


def _head(major, value):
    if 0 <= value < 24:
        return bytes([major << 5 | value])
    for code, fmt in enumerate(("B", "H", "I"), start=24):
        if 0 <= value < 1 << (8 * struct.calcsize(fmt)):
            return bytes([major << 5 | code]) + struct.pack(">" + fmt, value)
    raise ValueError("unsupported integer")


def _encode(value):
    if type(value) is int:
        return _head(0, value)
    if isinstance(value, bytes):
        return _head(2, len(value)) + value
    if isinstance(value, list):
        return _head(4, len(value)) + b"".join(map(_encode, value))
    if isinstance(value, dict):
        return _head(5, len(value)) + b"".join(
            _encode(k) + _encode(value[k]) for k in sorted(value)
        )
    raise TypeError("unsupported CBOR type")


def ordinary_lengths(children, extra=None):
    # Permit one-past controls, but bound fixture allocations independently.
    if (len(children) > 1684 or sum(c.size for c in children) > 64 * 65536
            or sum(len(c.actions) for c in children) > 4096):
        raise ValueError("fixture size")
    members, signatures = [], []
    scopes = set()
    for i, child in enumerate(children):
        members.append({1: i, 2: (i + 1).to_bytes(32, "big"), 3: bytes(child.size),
                        4: (i + 1 + len(children)).to_bytes(32, "big")})
        signatures.append([[p, index, bytes(64)] for p, index in child.actions])
        scopes.update(child.scopes)
    request = {2: bytes(32), 3: 2, 4: bytes(32), 9: members}
    response = {2: bytes(32), 3: 2, 4: bytes(32), 7: bytes(32), 8: bytes(32),
                10: signatures}
    if scopes:
        response[11] = [[scope, bytes(64)] for scope in sorted(scopes)]
    if extra is not None:
        if not 0 <= extra <= 1024:
            raise ValueError("information size")
        request[21] = bytes(extra)
        response[21] = bytes(extra)
    return len(_encode(request)), len(_encode(response))


def pq_lengths(pczt, parents, inputs, move=False):
    if pczt > 8193 or len(parents) > 17 or max(parents, default=0) > 57345 or inputs > 21:
        raise ValueError("fixture size")
    request = {2: bytes(32), 3: 2, 4: bytes(32), 5: bytes(pczt),
               6: [bytes([i]) * size for i, size in enumerate(parents)]}
    response = {2: bytes(32), 3: bytes(32)}
    if move:
        response[5] = [[1, i, bytes(64)] for i in range(inputs)]
    else:
        response[4] = [[i, bytes(7812)] for i in range(inputs)]
    return len(_encode(request)), len(_encode(response))


def frame_length(family, size, count, sequence, crc):
    """Count minimal bytewords from an encoded fountain part, including CRC."""
    if not 1 <= size <= 131072 or not 1 <= count <= 256:
        raise ValueError("fixture size")
    if count == 1:
        return len(f"ur:{family}/") + 2 * (size + 4)
    data = bytes(-(-size // count))
    part = _encode([sequence, count, size, crc, data])
    return len(f"ur:{family}/{sequence}-{count}/") + 2 * (len(part) + 4)


def exhaustive(children, narrow, eligible):
    """Every cut mask for a small, structurally valid operation.

    Evaluate each interval once by serialization, retaining only booleans.
    Masks use the most significant bit for the earliest possible cut.
    """
    n = len(children)
    if not 1 <= n <= 12:
        raise ValueError("oracle count")
    allowed = set()
    for start in range(n):
        for end in range(start + 1, n + 1):
            request, response = ordinary_lengths(children[start:end])
            if (request <= (76800 if narrow else 131072) and response <= 131072
                    and eligible(start, end)):
                allowed.add((start, end))
    best = None
    for mask in range(1 << (n - 1)):
        ends = tuple(i for i in range(1, n) if mask & (1 << (n - 1 - i))) + (n,)
        if all(edge in allowed for edge in zip((0,) + ends, ends)):
            if best is None or len(ends) < len(best):
                best = ends
    return best


def packed_signatures(count):
    """Fill three non-Sapling pools with low indices, 64 per full member."""
    coordinates = tuple((p, i) for p in (1, 3, 4) for i in range(24))
    return tuple(Child(1, coordinates[:min(64, count - start)])
                 for start in range(0, count, 64))


def cases():
    # Explicit skew, tie, graph with a hole, and disconnected start.
    for sizes, denied in (
            ((45000, 45000, 15000, 15000), set()),
            ((30000,) * 3, set()),
            ((1,) * 4, {(0, 4), (0, 2), (0, 1)}),
            ((1,) * 4, {(0, i) for i in range(1, 5)})):
        yield tuple(Child(size) for size in sizes), True, denied
    rng = random.Random(20261214)
    for n in range(1, 13):
        for narrow in (False, True):
            for variant in range(4):
                children = []
                for _ in range(n):
                    size = rng.choice((1, 23, 24, 255, 256, 11000, 32000, 65535, 65536))
                    actions = ((1, 23), (2, 24), (3, 65536), (4, 0xffffffff))
                    children.append(Child(size, actions, (rng.randrange(2),)))
                refused = {(i, j) for i in range(n) for j in range(i + 1, n + 1)
                           if variant and rng.randrange(5) == 0}
                yield tuple(children), narrow, refused
