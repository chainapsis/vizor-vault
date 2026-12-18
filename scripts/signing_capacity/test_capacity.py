"""Run with python3 -B scripts/signing_capacity/test_capacity.py -v."""

import unittest

import sizing as model
import transport as qr
import vectors


def plan(children, narrow=False, refused=(), state=0):
    return model.minimum_partition(children, narrow, state_bytes=state,
                                   eligible=lambda i, j: (i, j) not in refused)


class Transport(unittest.TestCase):
    def test_direction_and_limits(self):
        for family in qr.REQUESTS + qr.RESPONSES:
            for narrow in (False, True):
                piece = qr.density(family, narrow)
                mobile = narrow and family.endswith("-request")
                self.assertEqual(piece, 300 if mobile else 600)
                limit = 76800 if mobile else 131072
                self.assertTrue(qr.fits(limit, piece))
                self.assertFalse(qr.fits(limit + 1, piece))
                self.assertFalse(qr.fits(0, piece))
                k = qr.ceil_div(limit, piece)
                self.assertEqual(k, 256 if mobile else 219)
                self.assertEqual(k * qr.INTERVAL_MS, 42752 if mobile else 36573)
        for other in ("vv-account", "vv-pairing", "vv-sign-request"):
            with self.assertRaises(ValueError):
                qr.density(other, False)

    def test_multipart(self):
        # Deliberately use 512-byte chunks for a legal 256-source Wide control.
        qr.check_header(131072, 256, 512, 1024)
        qr.check_header(3072, 2, 1536, 1)
        qr.check_header(131072, 219, 599, 219)
        for label, values in (
                ("sequence", (600, 2, 300, 1025)), ("sequence", (600, 2, 300, 0)),
                ("source parts", (76801, 257, 300, 1)), ("body", (131073, 219, 599, 1)),
                ("data", (3074, 2, 1537, 1)), ("padding", (300, 2, 300, 1)),
                ("padding", (601, 2, 300, 1))):
            with self.assertRaisesRegex(ValueError, label):
                qr.check_header(*values)

    def test_independent_receive_counters(self):
        for family in qr.REQUESTS + qr.RESPONSES:
            intake = qr.Intake(family)
            for i in range(1, 513):
                intake.charge(family, 256, i, 600)
            with self.assertRaisesRegex(ValueError, "unique"):
                intake.charge(family, 256, 513, 600)
            intake = qr.Intake(family)
            for _ in range(1024):
                intake.charge(family, 2, 1, 100)
            self.assertEqual(len(intake.seen), 1)
            with self.assertRaisesRegex(ValueError, "attempts"):
                intake.charge(family, 2, 1, 100)
            for overflow in (0, 1):
                intake = qr.Intake(family)
                for _ in range(383):
                    intake.charge(family, 2, 1, 4096)
                intake.charge(family, 2, 1, 2048)
                if overflow:
                    with self.assertRaisesRegex(ValueError, "text"):
                        intake.charge(family, 2, 1, 2049)
                else:
                    intake.charge(family, 2, 1, 2048)
                    self.assertEqual(intake.text, 1572864)
            with self.assertRaisesRegex(ValueError, "frame"):
                qr.Intake(family).charge(family, 2, 1, 4097)
            with self.assertRaisesRegex(ValueError, "family"):
                qr.Intake(family).charge("vv-account", 2, 1, 100)

    def test_schedule(self):
        for size, expected in (
                (142, (2,)), (600, (3, 6)), (601, (4, 7)), (12800, (64, 128)),
                (12801, (65,)), (25600, (128,)), (25601, ())):
            self.assertEqual(qr.response_schedule(size).coarse, expected)
        for size, k, g, slots, unique in (
                (601, 2, 249, 511, 262), (12800, 22, 99, 511, 412),
                (125145, 209, 10, 509, 499), (131072, 219, 9, 498, 489)):
            s = qr.response_schedule(size)
            self.assertEqual((s.k, s.groups, s.slots, s.unique), (k, g, slots, unique))
            frames = list(s.frames())
            self.assertEqual(frames[k:k + 2], [(k, 1), (k, 1024)])
            receiver = qr.Intake("vv-pq-response")
            for count, seq in (frames[17:] + frames[:17]) * 2:
                receiver.charge(receiver.family, count, seq,
                                qr.text_bound(receiver.family, size, count, seq))
            self.assertEqual(len(receiver.seen), unique)
            self.assertEqual(receiver.attempts, 2 * slots)
        self.assertEqual(qr.request_slots(256), 512)
        self.assertEqual(qr.request_slots(219), 438)
        self.assertEqual(qr.request_slots(1), 1)
        self.assertEqual(qr.response_schedule(601).raw, 1011)
        self.assertEqual(qr.text_bound("vv-pq-response", 125145, 209) * 1018, 1293878)
        self.assertEqual(qr.text_bound("vv-round-response", 76800, 256), 678)

    def test_all_lengths(self):
        result = qr.sweep()
        self.assertEqual(result["lengths"], 131072)
        self.assertEqual(result["unsafeLengths"], 109200)
        self.assertEqual(result["maxUnsafeSlots"], 1011)
        self.assertEqual(result["maxSlots"], 512)
        self.assertLessEqual(result["maxTwoLoopTextBound"], 1308672)

    def test_ur_lengths_against_cbor(self):
        for family in qr.REQUESTS + qr.RESPONSES:
            for size, count in ((1, 1), (600, 1), (601, 2), (65535, 110), (65536, 110),
                                (76800, 256), (125145, 209), (131072, 219)):
                for seq in (1, 23, 24, 255, 256, 1024) if count > 1 else (1,):
                    for crc in (0, 256, 0xffffffff):
                        self.assertEqual(qr.text_bound(family, size, count, seq, crc),
                                         vectors.frame_length(family, size, count, seq, crc))

    def test_duplicate_headroom(self):
        for family, k, slots, spare in (("vv-pq-response", 209, 509, 6),
                                         ("vv-round-request", 256, 512, 0)):
            receiver = qr.Intake(family)
            if family in qr.RESPONSES:
                frames = list(qr.response_schedule(125145).frames())
            else:
                frames = [(k, seq) for seq in range(1, slots + 1)]
            for count, seq in frames * 2 + frames[:spare]:
                receiver.charge(family, count, seq, 1278)
            self.assertEqual(receiver.attempts, 1024)
            with self.assertRaisesRegex(ValueError, "attempts"):
                receiver.charge(family, k, 1, 1278)


class Ordinary(unittest.TestCase):
    def compare(self, children):
        sizes = vectors.ordinary_lengths(children)
        self.assertEqual(model.ordinary_sizes(children), sizes)
        return sizes

    def test_width_transitions(self):
        for value, width in ((0, 1), (23, 1), (24, 2), (255, 2), (256, 3),
                             (65535, 3), (65536, 5), (0xffffffff, 5)):
            self.assertEqual(qr.width(value), width)
            self.compare([model.Child(min(value + 1, 65536), ((4, value),))])
        for value in (-1, True, 1 << 32):
            with self.assertRaises(ValueError):
                qr.width(value)
        for n in (1, 23, 24, 25, 40, 41, 64, 65, 255, 256, 257):
            self.compare([model.Child(1)] * n)
        for length in (1, 23, 24, 255, 256, 65535, 65536):
            self.compare([model.Child(length)])

    def test_structural_children(self):
        for n, size in ((64, 4980), (65, 5057)):
            members = [model.Child(1)] * n
            self.assertEqual(self.compare(members)[0], size)
            for narrow in (False, True):
                self.assertEqual(model.ordinary_fits(members, narrow), n <= 64)

    def test_pczt_aggregate_and_info(self):
        for narrow, first, second, limit in (
                (False, 65535, 65308, 131072), (True, 38285, 38286, 76800)):
            for over in (0, 1):
                members = [model.Child(first), model.Child(second + over)]
                self.assertEqual(self.compare(members)[0], limit + over)
                self.assertEqual(model.ordinary_fits(members, narrow), not over)
            members = [model.Child(first), model.Child(second - 2)]
            for extra in (0, 1):
                req, _ = vectors.ordinary_lengths(members, extra)
                self.assertEqual(req, limit + extra)
                self.assertEqual(qr.fits(req, 300 if narrow else 600), not extra)
        self.assertTrue(model.ordinary_fits([model.Child(model.PCZT)]))
        for length in (0, model.PCZT + 1):
            with self.assertRaisesRegex(ValueError, "compact child"):
                plan([model.Child(length)])

    def test_signature_boundaries(self):
        for n in (64, 96, 97, 817, 818):
            members = vectors.packed_signatures(n)
            response = self.compare(members)[1]
            self.assertEqual(model.ordinary_fits(members, True), n <= 817)
            if n in (817, 818):
                self.assertEqual(response, {817: 56544, 818: 56613}[n])
            if n == 817:
                self.assertEqual(plan(members, True), (13,))

    def test_widest_response_fills_the_ordinary_ceiling(self):
        # Two-byte indices below 64, 32 two-byte counts and both Sapling keys.
        counts = [24] * 32 + [1] * 32
        rest = model.SIGNATURES - sum(counts)
        for i in reversed(range(64)):
            add = min(rest, (64 if i < 32 else 23) - counts[i])
            counts[i] += add
            rest -= add
        members = [model.Child(1, tuple(((2, 3)[j // 40], 24 + j % 40) for j in range(c)),
                               (0, 1) if c > 1 else (0,)) for c in counts]
        self.assertEqual(self.compare(members)[1], model.ORDINARY_RESPONSE)
        self.assertEqual(qr.ceil_div(model.ORDINARY_RESPONSE, qr.WIDE), 96)
        self.assertTrue(model.ordinary_fits(members))
        # The protocol admits any u32 index; a wider encoding forces a split.
        members[0] = model.Child(1, tuple((p, i + 65536) for p, i in members[0].actions),
                                 members[0].scopes)
        self.assertFalse(model.ordinary_fits(members))

    def test_scopes_and_coordinates(self):
        for scopes, addition in (((), 0), ((0,), 70), ((1,), 70), ((0, 1), 138)):
            pool = 2 if scopes else 3
            member = model.Child(23, ((pool, 0), (pool, 1)), scopes)
            self.assertTrue(model.ordinary_fits([member, member]))
            self.assertEqual(self.compare([member, member])[1], 145 + 2 + 4 * 69 + addition)
        for member in (
                model.Child(1, ()), model.Child(1, ((1, 1), (1, 1))),
                model.Child(1, ((3, 1), (1, 1))), model.Child(1, ((5, 0),)),
                model.Child(1, ((2, 0),)), model.Child(1, ((1, 0),), (0,)),
                model.Child(1, ((2, 0), (2, 1)), (1, 0)),
                model.Child(1, tuple((1, i) for i in range(65)))):
            with self.assertRaises(ValueError):
                plan([model.Child(1), member])

    def test_operation_and_resource_limits(self):
        for n in (40, 41, 64):
            self.assertEqual(plan([model.Child(1)] * n, state=8388608), (n,))
        for n, state in ((0, 0), (65, 0), (1, 8388609)):
            with self.assertRaisesRegex(ValueError, "operation"):
                plan([model.Child(1)] * n, state=state)
        caps = dict(facts=5120, core=2787347, member_json=262144,
                    mobile_json=524288, metadata=4096)
        self.assertTrue(model.resources_fit(**caps))
        for key in caps:
            self.assertFalse(model.resources_fit(**dict(caps, **{key: caps[key] + 1})))

    def test_response_forces_split_independent_of_operation(self):
        children = vectors.packed_signatures(818)
        self.assertEqual(plan(children, True), (12, 13))
        self.assertEqual(plan(children, False), (12, 13))
        self.assertEqual(plan(vectors.packed_signatures(4096), True), (12, 24, 36, 48, 60, 64))
        self.assertEqual(plan([model.Child(65536)] * 64), tuple(range(1, 65)))
        self.assertEqual(plan([model.Child(1)] * 64), (64,))
        with self.assertRaisesRegex(ValueError, "oracle count"):
            vectors.exhaustive([model.Child(1)] * 13, True, lambda i, j: True)

    def test_nonlinear_and_ties(self):
        # Halving 45+45 | 15+15 takes three narrow requests. Cut after 45.
        skew = [model.Child(n * 1000) for n in (45, 45, 15, 15)]
        self.assertEqual(plan(skew, True), (1, 4))
        self.assertEqual(plan([model.Child(30000)] * 3, True), (2, 3))
        small = [model.Child(1)] * 4
        self.assertEqual(plan(small, refused={(0, 4), (0, 2), (0, 1)}), (3, 4))
        self.assertIsNone(plan(small, refused={(0, i) for i in range(1, 5)}))
        # Voting-shaped action zero and a separate context eligibility gate.
        voting = [model.Child(24, ((4, 0),))] * 3
        self.assertEqual(plan(voting, refused={(0, 3), (1, 3)}), (2, 3))

    def test_against_exhaustive_cut_masks(self):
        for children, narrow, refused in vectors.cases():
            oracle = vectors.exhaustive(children, narrow, lambda i, j: (i, j) not in refused)
            self.assertEqual(plan(children, narrow, refused), oracle)


class PostQuantum(unittest.TestCase):
    def test_payment_and_move(self):
        for n in range(1, 18):
            for parents in ((1024,), (1024,) * n):
                sizes = vectors.pq_lengths(8192, parents, n)
                self.assertEqual(model.pq_sizes(8192, parents, n), sizes)
                self.assertEqual(sizes[1], 73 + 7817 * n)
                for narrow in (True, False):
                    self.assertEqual(model.pq_fits(8192, parents, n, narrow), n <= 16)
        self.assertEqual(vectors.pq_lengths(8192, (1024,) * 16, 16), (24703, 125145))
        self.assertEqual(vectors.pq_lengths(8192, (57344,) * 16, 16)[0], 925823)
        for n in range(1, 22):
            self.assertEqual(model.pq_sizes(1, (), n, True), vectors.pq_lengths(1, (), n, True))
            self.assertEqual(model.pq_fits(1, (), n, move=True), n <= 20)
        self.assertFalse(model.pq_fits(1, (1,), 1, move=True))
        self.assertEqual(vectors.pq_lengths(1, (), 20, True)[1], 1453)
        # Only a hypothetical 300-byte response would stop at nine.
        for n in (9, 10, 16):
            response = vectors.pq_lengths(8192, (1024,), n)[1]
            self.assertEqual(qr.fits(response, 300), n == 9)
            self.assertTrue(qr.fits(response, qr.density("vv-pq-response", True)))

    def test_count_and_index_before_transport(self):
        model.check_indices(range(16))
        model.check_indices(range(20), move=True)
        for error, indices in (("count", range(17)), ("index", (16,)),
                               ("order", (0, 0)), ("order", (1, 0))):
            with self.assertRaisesRegex(ValueError, error):
                model.check_indices(indices)
        for pczt, parents in ((0, (1,)), (8193, (1,)), (1, (0,)), (1, (57345,)),
                              (1, (1,) * 17), (1, ()), (1, (57344,) * 16)):
            self.assertFalse(model.pq_fits(pczt, parents, 16))
        self.assertTrue(model.pq_fits(8192, (57344,), 16, True))

    def test_parent_headers_and_exact_totals(self):
        for p in (1, 23, 24, 255, 256, 8192):
            parents = (1, 23, 24, 255, 256, 57344)
            self.assertEqual(model.pq_sizes(p, parents, 16), vectors.pq_lengths(p, parents, 16))
        for narrow, total, limit in ((True, 68481, 76800), (False, 122753, 131072)):
            for delta in (0, 1):
                size, remainder = divmod(total + delta, 16)
                parents = (size,) * 15 + (size + remainder,)
                self.assertEqual(vectors.pq_lengths(8192, parents, 16)[0], limit + delta)
                self.assertEqual(model.pq_fits(8192, parents, 16, narrow), not delta)


if __name__ == "__main__":
    unittest.main()
