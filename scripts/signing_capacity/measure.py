"""Run with python3 -B scripts/signing_capacity/measure.py > measurements.json.

Host-only measurements of a structural model. Does not load wallet inputs,
build QR images, sign, simulate camera completion or exercise native code.
"""

import json
import platform
import time
import tracemalloc

import sizing as model
import transport as qr
import vectors


def measure(call):
    start = time.perf_counter_ns()
    result = call()
    elapsed = time.perf_counter_ns() - start
    tracemalloc.start()
    try:
        repeat = call()
        _, peak = tracemalloc.get_traced_memory()
    finally:
        tracemalloc.stop()
    if result != repeat:
        raise AssertionError("unstable result")
    return dict(result=result, elapsedNs=elapsed, pythonPeakBytes=peak)


def ordinary(children):
    sizes = vectors.ordinary_lengths(children)
    if sizes != model.ordinary_sizes(children):
        raise AssertionError("ordinary CBOR")
    return dict(members=len(children), compactBytes=sum(c.size for c in children),
                signatures=sum(len(c.actions) for c in children),
                request=sizes[0], response=sizes[1],
                narrow=model.ordinary_fits(children, True), wide=model.ordinary_fits(children))


def ordinary_cases():
    for n in (40, 41, 64, 65, 987, 988, 1683, 1684):
        yield f"members{n}", [model.Child(1)] * n
    for n in (96, 97, 1110, 1111, 1896, 1897):
        yield f"signatures{n}", vectors.packed_signatures(n)
    for n in (76571, 76572, 130843, 130844):
        yield f"compact{n}", [model.Child(n // 2), model.Child(n - n // 2)]


def payment(n, parents):
    request, response = vectors.pq_lengths(model.PQ_PCZT, parents, n)
    if (request, response) != model.pq_sizes(model.PQ_PCZT, parents, n):
        raise AssertionError("PQ CBOR")
    row = dict(inputs=n, parents=len(parents), parentBytes=sum(parents),
               request=request, response=response,
               narrow=model.pq_fits(model.PQ_PCZT, parents, n, True),
               wide=model.pq_fits(model.PQ_PCZT, parents, n))
    if row["wide"]:
        s = qr.response_schedule(response)
        row.update(wideParts=qr.ceil_div(request, qr.WIDE), responseParts=s.k,
                   primaryMs=s.k * qr.INTERVAL_MS, slots=s.slots, unique=s.unique,
                   attempts=2 * s.slots, spareAttempts=qr.ATTEMPTS - 2 * s.slots,
                   twoLoopTextBound=2 * s.slots * qr.text_bound("vv-pq-response", response, s.k))
        if row["narrow"]:
            row["narrowParts"] = qr.ceil_div(request, qr.MOBILE)
    return row


def compare_partitions():
    cases = masks = impossible = split = 0
    for children, narrow, refused in vectors.cases():
        def eligible(start, end):
            return (start, end) not in refused

        best = vectors.exhaustive(children, narrow, eligible)
        actual = model.minimum_partition(children, narrow, state_bytes=0, eligible=eligible)
        if best != actual:
            raise AssertionError(("partition", cases, best, actual))
        cases += 1
        masks += 1 << (len(children) - 1)
        impossible += best is None
        split += best is not None and len(best) > 1
    return dict(cases=cases, masks=masks, impossible=impossible, split=split,
                single=cases - impossible - split)


def worst_intervals():
    # Deliberately reject all multi-member ranges after sizing. Keeps every
    # suffix reachable and forces every interval through the eligibility gate.
    calls = 0

    def singleton(i, j):
        nonlocal calls
        calls += 1
        return j == i + 1

    ends = model.minimum_partition([model.Child(1)] * 64, True, state_bytes=model.STATE,
                                   eligible=singleton)
    if calls != 2080 or ends != tuple(range(1, 65)):
        raise AssertionError("operation work")
    return dict(intervals=calls, approvals=len(ends))


def main():
    started = time.perf_counter_ns()
    report = {
        "scope": "synthetic wire lengths, cut masks and slot arithmetic only",
        "python": platform.python_version(),
        "transport": dict(bytes=qr.BODY, parts=qr.PARTS, unique=qr.UNIQUE,
                          attempts=qr.ATTEMPTS, text=qr.TEXT, sequence=qr.SEQUENCE,
                          intervalMs=qr.INTERVAL_MS, dataGuard=qr.DATA_LIMIT,
                          frameGuard=qr.FRAME_LIMIT, coarse=qr.COARSE, coarseLimit=qr.COARSE_LIMIT),
        "ordinary": {name: measure(lambda: ordinary(children))
                     for name, children in ordinary_cases()},
        "payments": [payment(n, (1024,) * n) for n in range(1, 18)],
        "sharedParent": payment(16, (1024,)),
        "maxParents": payment(16, (model.PARENT,) * 16),
        "payment16": measure(lambda: payment(16, (1024,) * 16)),
        "partition": compare_partitions(),
        "operation64": measure(worst_intervals),
        "sweep": qr.sweep(),
        "samples": {size: qr.response_schedule(size).sample()
                    for size in (601, 12800, 23524, 24000, 76800, 125145, 131072)},
    }
    report["elapsedNs"] = time.perf_counter_ns() - started
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
