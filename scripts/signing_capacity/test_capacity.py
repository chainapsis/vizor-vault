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
        for piece, limit, primary in ((420, 107520, 256), (882, 131072, 149)):
            schedule = qr.request_schedule(limit, piece)
            self.assertEqual(schedule.primary, primary)
            self.assertEqual(schedule.slots, 2 * primary)
            for invalid in (0, limit + 1):
                with self.assertRaises(ValueError):
                    qr.request_schedule(invalid, piece)
        for invalid in (0, 131073):
            with self.assertRaises(ValueError):
                qr.response_schedule(invalid)

    def test_multipart(self):
        qr.check_header(131072, 256, 512, 511)
        qr.check_header(3072, 2, 1536, 1)
        qr.check_header(601, 2, 302, 0)
        qr.check_header(601, 2, 604, 2)
        for label, values in (
                ("row", (600, 2, 300, 4)), ("row", (600, 2, 300, -1)),
                ("row", (600, 2, 600, 1)), ("row", (7, 1, 8, 1)),
                ("row", (600, 4, 300, 1)), ("row", (600, 3, 400, 0)),
                ("row", (600, 4, 600, 0)),
                ("source parts", (76801, 257, 300, 1)),
                ("source parts", (2, 2, 2, 0)), ("body", (131073, 219, 600, 1)),
                ("data", (3074, 2, 1537, 1)), ("padding", (601, 2, 301, 1))):
            with self.assertRaisesRegex(ValueError, label):
                qr.check_header(*values)

    def test_independent_receive_counters(self):
        for family in (qr.REQUEST, qr.RESPONSE):
            intake = qr.Intake(family, 256)
            for i in range(512):
                intake.charge(family, i, 1, 600)
            self.assertEqual((intake.unique, intake.progress), (512, 256))
            intake = qr.Intake(family, 2)
            for _ in range(1024):
                intake.charge(family, 0, 1, 100)
            self.assertEqual(intake.unique, 1)
            with self.assertRaisesRegex(ValueError, "attempts"):
                intake.charge(family, 0, 1, 100)
            for overflow in (0, 1):
                intake = qr.Intake(family, 2)
                # 512 pairs cost exactly 1,572,864 units over 1,024 scans.
                for _ in range(511):
                    intake.charge(family, 0, 1, 766)
                    intake.charge(family, 0, 1, 767)
                intake.charge(family, 0, 1, 766)
                if overflow:
                    with self.assertRaisesRegex(ValueError, "cost"):
                        intake.charge(family, 0, 1, 768)
                else:
                    intake.charge(family, 0, 1, 767)
                    self.assertEqual(intake.cost, 1572864)
            with self.assertRaisesRegex(ValueError, "frame"):
                qr.Intake(family, 2).charge(family, 0, 1, 1569)
            with self.assertRaisesRegex(ValueError, "family"):
                qr.Intake(family, 2).charge(1, 0, 1, 100)

    def test_schedule(self):
        for size, count, slots, coarse in (
                (142, 1, 1, 4), (882, 1, 1, 4), (883, 2, 4, 8),
                (56448, 64, 128, 256), (56449, 65, 130, 0),
                (57570, 66, 132, 0), (125218, 142, 284, 0),
                (131072, 149, 298, 0)):
            s = qr.response_schedule(size)
            self.assertEqual((s.primary, s.slots), (count, slots))
            self.assertEqual(s.coarse.slots if s.coarse else 0, coarse)
            frames = list(s.frames())
            if count > 1:
                self.assertEqual(frames[count], (s.k, s.packing))
            receiver = qr.Intake(qr.RESPONSE, s.k)
            for first, packing in (frames[17:] + frames[:17]) * 2:
                raw = qr.frame_size(size, s.k, packing, first)
                receiver.charge(qr.RESPONSE, first, packing, raw)
            self.assertEqual(receiver.unique, slots)
            self.assertEqual(receiver.attempts, 2 * slots)
            self.assertEqual(receiver.progress, s.k)
        for piece in (qr.WIDE, qr.MOBILE):
            self.assertIsNone(qr.request_schedule(piece, piece).coarse)
            self.assertEqual(qr.request_schedule(128 * piece, piece).coarse.primary, 256)
            self.assertIsNone(qr.request_schedule(128 * piece + 1, piece).coarse)

    def test_all_lengths(self):
        result = qr.sweep()
        self.assertEqual(result["responseLengths"], 131070)
        self.assertEqual(result["maxSlots"], 512)
        self.assertLessEqual(result["maxFrameBytes"], 997)
        self.assertLessEqual(result["maxTwoLoopCostBound"], 1572864)

    def test_frame_lengths_against_independent_serializer(self):
        for kind in (qr.REQUEST, qr.RESPONSE):
            for size, k in ((1, 1), (127, 1), (128, 1), (16383, 64), (16384, 64),
                            (65535, 128), (65536, 128), (107520, 256), (131072, 149)):
                for packing in (1, 2) if k > 1 and k % 2 == 0 else (1,):
                    for first in range(0, 2 * k if k > 1 else 1, packing):
                        self.assertEqual(qr.frame_size(size, k, packing, first),
                                         vectors.frame_length(kind, size, k, packing, first))

    def test_density_change_preserves_progress_and_charges_duplicates(self):
        for family, schedule in ((qr.REQUEST, qr.request_schedule(1600, 420)),
                                 (qr.RESPONSE, qr.response_schedule(3000))):
            self.assertEqual(schedule.k, schedule.coarse.k)
            receiver = qr.Intake(family, schedule.k)
            receiver.charge(family, 0, 2, 900)
            receiver.charge(family, 1, 1, 450)
            self.assertEqual((receiver.attempts, receiver.unique, receiver.progress), (2, 1, 2))
            for i in range(schedule.k, 2 * schedule.k - 2):
                receiver.charge(family, i, 1, 450)
            self.assertEqual(receiver.progress, schedule.k)
            self.assertEqual(receiver.cost, qr.frame_cost(900) + qr.frame_cost(450) * (schedule.k - 1))


class Ordinary(unittest.TestCase):
    def compare(self, children):
        sizes = vectors.wire_lengths(children)
        self.assertEqual(model.wire_sizes(children), sizes)
        return sizes

    def test_width_transitions(self):
        for value in (-1, True, 1 << 32):
            with self.assertRaises(ValueError):
                qr.varint(value)
        for value, width in ((0, 1), (127, 1), (128, 2), (16383, 2),
                             (16384, 3), (0xffffffff, 5)):
            self.assertEqual(qr.varint(value), width)
            self.compare([model.Child(min(value + 1, 65536), ((4, value),))])
        for n in (1, 23, 24, 25, 40, 41, 64, 65, 255, 256, 257):
            self.compare([model.Child(1)] * n)
        for length in (1, 127, 128, 16383, 16384, 65535, 65536):
            self.compare([model.Child(length)])

    def test_structural_children(self):
        for n, size in ((64, 4868), (65, 4943)):
            members = [model.Child(1)] * n
            self.assertEqual(self.compare(members)[0], size)
            for narrow in (False, True):
                self.assertEqual(model.ordinary_fits(members, narrow), n <= 64)

    def test_pczt_aggregate_and_wire_limits(self):
        # On desktop the aggregate compact limit is reached five bytes
        # before the Protobuf envelope limit. Mobile fills 256 * 420.
        for narrow, first, second, limit in (
                (False, 65535, 65308, 131067), (True, 53648, 53648, 107520)):
            for over in (0, 1):
                members = [model.Child(first), model.Child(second + over)]
                self.assertEqual(self.compare(members)[0], limit + over)
                self.assertEqual(model.ordinary_fits(members, narrow), not over)
        # A third child pushes the envelope past the bound before the
        # aggregate compact limit. Exercise both sides of that boundary.
        for over in (0, 1):
            members = [model.Child(50000), model.Child(50000), model.Child(30770 + over)]
            self.assertEqual(self.compare(members)[0], qr.BODY + over)
            self.assertEqual(model.ordinary_fits(members), not over)
        self.assertTrue(model.ordinary_fits([model.Child(65536)]))
        for length in (0, 65537):
            with self.assertRaisesRegex(ValueError, "compact child"):
                plan([model.Child(length)])

    def test_signature_boundaries(self):
        for n in (64, 96, 97, 817, 818):
            members = vectors.packed_signatures(n)
            response = self.compare(members)[1]
            self.assertEqual(model.ordinary_fits(members, True), n <= 817)
            if n in (817, 818):
                self.assertEqual(response, {817: 55785, 818: 55853}[n])
            if n == 817:
                self.assertEqual(plan(members, True), (13,))

    def test_widest_ordinary_profile_and_independent_byte_ceiling(self):
        # Maximize the two-byte member length prefixes. Every real action
        # index is below 64 and therefore uses a single byte.
        counts = [13] * 49 + [12] * 15
        self.assertEqual(sum(counts), model.SIGNATURES)
        members = [model.Child(1, tuple((2, i) for i in range(n)), (0, 1))
                   for n in counts]
        self.assertEqual(self.compare(members)[1], 56280)
        self.assertEqual(qr.response_schedule(56280).primary, 64)
        self.assertTrue(model.ordinary_fits(members))
        # Structural u32 coordinates can exceed the product range. Widen
        # exactly 645 indices by two bytes, then one more by a single byte.
        for over in (0, 1):
            wide = []
            remaining = 645
            for count in counts:
                n = min(count, remaining)
                medium = int(over and 0 < remaining < count)
                remaining -= n
                indices = [*range(count - n - medium), *range(128, 128 + medium),
                           *range(16384, 16384 + n)]
                wide.append(model.Child(1, tuple((2, i) for i in indices), (0, 1)))
            self.assertEqual(self.compare(wide)[1], model.ORDINARY_RESPONSE + over)
            self.assertEqual(model.ordinary_fits(wide), not over)
        self.assertEqual(qr.response_schedule(model.ORDINARY_RESPONSE).primary, 66)

    def test_scopes_and_coordinates(self):
        for scopes, addition in (((), 0), ((0,), 68), ((1,), 70), ((0, 1), 138)):
            pool = 2 if scopes else 3
            member = model.Child(23, ((pool, 0), (pool, 1)), scopes)
            self.assertTrue(model.ordinary_fits([member, member]))
            self.assertEqual(self.compare([member, member])[1], 138 + 2 * 7 + 4 * 68 + addition)
        for member in (
                model.Child(1, ()), model.Child(1, ((1, 1), (1, 1))),
                model.Child(1, ((3, 1), (1, 1))), model.Child(1, ((6, 0),)),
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
        caps = dict(facts=5120, core=2787347, member_json=276480,
                    mobile_json=551994, metadata=4096)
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
        # The longest admissible prefix leaves a second complete round.
        skew = [model.Child(n * 1000) for n in (60, 60, 20, 20)]
        self.assertEqual(plan(skew, True), (1, 4))
        self.assertEqual(plan([model.Child(40000)] * 3, True), (2, 3))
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
        for move, maximum in ((False, 16), (True, 20)):
            for n in range(1, maximum + 1):
                children = [model.coin_child(model.COIN_PCZT, n, move)]
                sizes = vectors.wire_lengths(children)
                self.assertEqual(model.wire_sizes(children), sizes)
                member = 4 + (68 if move else 7817) * n
                self.assertEqual(sizes[1], 138 + 1 + qr.varint(member) + member)
                self.assertTrue(model.ordinary_fits(children, narrow=True))
            with self.assertRaises(ValueError):
                model.coin_child(model.COIN_PCZT, maximum + 1, move)
        full = model.coin_child(model.COIN_PCZT, 16)
        linked = [full, model.coin_child(model.COIN_PCZT, 1, move=True)]
        self.assertEqual(vectors.wire_lengths(linked), (17116, 125292))
        self.assertEqual(qr.response_schedule(model.wire_sizes(linked)[1]).primary, 143)
        self.assertTrue(model.ordinary_fits(linked))
        self.assertFalse(model.ordinary_fits([full, model.coin_child(1, 1)]))

    def test_count_and_index_before_transport(self):
        model.check_indices(range(16))
        model.check_indices(range(20), move=True)
        for error, indices in (("count", range(17)), ("index", (16,)),
                               ("order", (0, 0)), ("order", (1, 0))):
            with self.assertRaisesRegex(ValueError, error):
                model.check_indices(indices)
        for pczt in (0, model.COIN_PCZT + 1):
            with self.assertRaises(ValueError):
                model.coin_child(pczt, 16)


if __name__ == "__main__":
    unittest.main()
