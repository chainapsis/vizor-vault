"""Count wire shapes without allocating their contents. No spending authority."""

from dataclasses import dataclass

from transport import MOBILE, WIDE, fits, width

OPERATION = 64
STATE = 8388608
# Members and signatures equal the measured device maxima. The ordinary
# response ceiling is the widest response those counts admit.
CHILDREN, PCZT, SIGNATURES = 64, 65536, 817
ORDINARY_RESPONSE = 57570
PER_CHILD = 64
PQ_INPUTS, MOVE_INPUTS = 16, 20
COIN_PCZT = 8192
RESOURCE_LIMITS = dict(facts=5120, core=2787347, member_json=276480,
                       mobile_json=551994, metadata=4096)


@dataclass(frozen=True)
class Child:
    size: int
    actions: tuple = ((1, 0),)
    scopes: tuple = ()

    def validate(self):
        if not 1 <= self.size <= PCZT:
            raise ValueError("compact child")
        if not 1 <= len(self.actions) <= PER_CHILD:
            raise ValueError("child signatures")
        previous = (0, 0)
        sapling = 0
        for pool, index in self.actions:
            width(index)
            if pool not in (1, 2, 3, 4, 5) or previous >= (pool, index):
                raise ValueError("coordinate")
            previous = (pool, index)
            sapling += pool == 2
        if (self.scopes not in ((), (0,), (1,), (0, 1))
                or bool(sapling) != bool(self.scopes) or len(self.scopes) > sapling):
            raise ValueError("scopes")


def ordinary_sizes(children):
    """Raw lengths, including oversize controls. Ordinals restart in each slice."""
    header = width(len(children))
    request = 74 + header
    response = 144 + header
    scopes = set()
    for i, child in enumerate(children):
        request += 73 + width(i) + width(child.size) + child.size
        response += width(len(child.actions))
        response += sum((7817 if pool == 5 else 68) + width(index) for pool, index in child.actions)
        scopes.update(child.scopes)
    if scopes:
        response += 2 + 68 * len(scopes)
    return request, response


def ordinary_fits(children, narrow=False):
    if not 1 <= len(children) <= CHILDREN:
        return False
    for child in children:
        child.validate()
    if sum(len(c.actions) for c in children) > SIGNATURES:
        return False
    coins = sum(pool == 5 for c in children for pool, _ in c.actions)
    request, response = ordinary_sizes(children)
    return (fits(request, MOBILE if narrow else WIDE)
            and coins <= PQ_INPUTS and (coins or response <= ORDINARY_RESPONSE)
            and fits(response, WIDE))


def coin_child(pczt, inputs, move=False):
    if not 1 <= pczt <= COIN_PCZT:
        raise ValueError("coin PCZT")
    check_indices(range(inputs), move)
    return Child(pczt, tuple((1 if move else 5, i) for i in range(inputs)))


def check_indices(indices, move=False):
    limit = MOVE_INPUTS if move else PQ_INPUTS
    if not 1 <= len(indices) <= limit:
        raise ValueError("input count")
    for i, index in enumerate(indices):
        if not 0 <= index < limit:
            raise ValueError("input index")
        if index != i:
            raise ValueError("input order")


def resources_fit(*, facts, core, member_json, mobile_json, metadata):
    # Inputs are measured totals for a particular interval, not per-child maxima
    # multiplied by member count. Only check independent numerical ceilings.
    totals = dict(facts=facts, core=core, member_json=member_json,
                  mobile_json=mobile_json, metadata=metadata)
    return all(0 <= totals[key] <= limit for key, limit in RESOURCE_LIMITS.items())


def minimum_partition(children, narrow=False, *, state_bytes, eligible):
    """Shortest suffix path. eligible(i,j) supplies graph and review feasibility.

    A malformed child invalidates the operation before considering any cuts.
    Return exclusive ends, or None if no complete partition exists.
    """
    n = len(children)
    if not 1 <= n <= OPERATION or not 0 <= state_bytes <= STATE:
        raise ValueError("operation")
    for child in children:
        child.validate()
    distance = [n + 1] * n + [0]
    successor = [None] * n
    for start in reversed(range(n)):
        # Longest first means an equal-cost path never replaces the winner.
        for end in range(n, start, -1):
            if distance[end] + 1 >= distance[start]:
                continue
            if ordinary_fits(children[start:end], narrow) and eligible(start, end):
                distance[start] = distance[end] + 1
                successor[start] = end
    if successor[0] is None:
        return None
    ends = []
    start = 0
    while start < n:
        start = successor[start]
        ends.append(start)
    return tuple(ends)
