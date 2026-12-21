"""Independent Protobuf length oracle for public synthetic shapes.

All fixed fields, transaction bodies and signature slots are inert placeholders.
Only lengths leave this module. No wallet, keys, QR encoder or file inputs.
"""

import random
import struct

from sizing import Child


def _varint(value):
    output = bytearray()
    while value >= 128:
        output.append(128 | (value & 127))
        value >>= 7
    output.append(value)
    return bytes(output)


def _bytes(field, data):
    return _varint(field * 8 + 2) + _varint(len(data)) + data


def _uint(field, value):
    return _varint(field * 8) + _varint(value) if value else b""


def wire_lengths(children):
    if (len(children) > 257 or sum(c.size for c in children) > 64 * 65536
            or sum(len(c.actions) for c in children) > 4096):
        raise ValueError("fixture size")
    base = _bytes(2, bytes(32)) + _uint(3, 2) + _bytes(4, bytes(32))
    request = bytearray(base)
    response = bytearray(base + _bytes(7, bytes(32)) + _bytes(8, bytes(32)))
    scopes = set()
    for i, child in enumerate(children):
        tx = (_uint(1, i) + _bytes(2, bytes(32))
              + _bytes(3, bytes(child.size)) + _bytes(4, bytes(32)))
        request.extend(_bytes(9, tx))
        pools = b"".join(_varint(p) for p, _ in child.actions)
        indices = b"".join(_varint(i) for _, i in child.actions)
        signatures = b"".join(_bytes(3, bytes(7812 if p == 5 else 64))
                               for p, _ in child.actions)
        response.extend(_bytes(10, _bytes(1, pools) + _bytes(2, indices) + signatures))
        scopes.update(child.scopes)
    for scope in sorted(scopes):
        response.extend(_bytes(11, _uint(1, scope) + _bytes(2, bytes(64))))
    return len(request), len(response)


def frame_length(kind, size, k, packing, first):
    """Serialize all required fields, including zero index and fixed32 CRCs."""
    import zlib
    if not 1 <= size <= 131072 or not 1 <= k <= 256 or not 1 <= packing <= k:
        raise ValueError("fixture size")
    payload = bytes(2 * ((size + 2 * k - 1) // (2 * k)) * packing)
    frame = (_uint(1, 1) + _uint(2, kind) + _uint(3, size)
             + bytes([37]) + struct.pack("<I", zlib.crc32(bytes(size)))
             + _uint(5, k) + bytes([48]) + _varint(first) + _bytes(7, payload))
    return len(frame + bytes([69]) + struct.pack("<I", zlib.crc32(frame)))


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
            group = children[start:end]
            request, response = wire_lengths(group)
            actions = [p for child in group for p, _ in child.actions]
            coins = actions.count(5)
            if (sum(c.size for c in group) <= 130843 and len(actions) <= 817
                    and coins <= 16 and response <= (131072 if coins else 57570)
                    and request <= (107520 if narrow else 131072)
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
            ((60000, 60000, 20000, 20000), set()),
            ((40000,) * 3, set()),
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
