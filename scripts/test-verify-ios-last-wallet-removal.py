#!/usr/bin/env python3
"""The retained real-Keychain journey rejects reset/profile/partial witnesses."""
import copy
from pathlib import Path
import runpy
import unittest

M = runpy.run_path(str(Path(__file__).with_name('verify-ios-last-wallet-removal.py')))

class LastWalletJourneyTest(unittest.TestCase):
    def rows(self):
        locked = {'version': 1, 'state': 'locked', 'recoveryEligible': True, 'profile': M['PROFILE']}
        key = {'systemSecurityFramework': True, 'queryOrAttributesRewritten': False,
               'rootBytesRetainedByHarness': False, 'latestAttributes': {
                   'serviceMatches': True, 'accountMatches': True, 'accessibleMatches': True},
               'deletions': 0, 'additions': 0, 'fixturePreparation': None, 'protectedReads': 1}
        rows = []
        for i, flags in enumerate([(False, False), (True, False), (False, True)]):
            row = {'schema': 'vault.ios-system-keychain.inventory.v2', 'runId': 'public-run',
                   'pid': i + 1, 'retainedRootProtectionProfile': M['PROFILE'],
                   'resumingAfterLastRemoval': flags[0], 'resumingStoredWallet': flags[1],
                   'keychain': copy.deepcopy(key), 'inventory': locked,
                   'history': [{'inventory': locked}]}
            if i == 0: row['keychain']['additions'] = 1
            if i == 1: row['history'].insert(0, {'inventory': M['EMPTY']})
            rows.append(row)
        return rows

    def test_each_process_must_belong_to_the_same_run(self):
        for index in range(3):
            rows = self.rows()
            rows[index]["runId"] = "previous-run"
            with self.subTest(index=index), self.assertRaises(ValueError):
                M["validate_journey"](rows, "public-run")

    def test_full_journey_with_retained_real_root_is_admitted(self):
        M['validate_journey'](self.rows(), 'public-run')

    def test_missing_cold_welcome_or_unrestored_wallet_is_rejected(self):
        for index, history in [(1, [{'inventory': self.rows()[1]['inventory']}]),
                               (1, [{'inventory': M['EMPTY']}]),
                               (2, [{'inventory': M['EMPTY']}, {'inventory': self.rows()[2]['inventory']}])]:
            rows = self.rows(); rows[index]['history'] = history
            with self.subTest(index=index), self.assertRaises(ValueError):
                M['validate_journey'](rows, 'public-run')

    def test_reset_fake_store_changed_profile_or_noninteractive_root_contract_is_rejected(self):
        variants = []
        for field, value in [('additions', 1), ('deletions', 1), ('queryOrAttributesRewritten', True),
                             ('rootBytesRetainedByHarness', True), ('systemSecurityFramework', False),
                             ('fixturePreparation', {}), ('protectedReads', 0)]:
            rows = self.rows(); rows[2]['keychain'][field] = value; variants.append(rows)
        for field, value in [('retainedRootProtectionProfile', 'other'), ('pid', True),
                             ('resumingAfterLastRemoval', 0)]:
            rows = self.rows(); rows[2][field] = value; variants.append(rows)
        rows = self.rows(); rows[2]['keychain']['latestAttributes']['accessibleMatches'] = False; variants.append(rows)
        rows = self.rows(); rows[1]['history'][-1] = {'inventory': dict(rows[1]['inventory'], profile='other')}; variants.append(rows)
        for rows in variants:
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                M['validate_journey'](rows, 'public-run')

    def test_exactly_three_distinct_processes_required(self):
        duplicate = self.rows(); duplicate[2]['pid'] = duplicate[1]['pid']
        for rows in [self.rows()[:2], duplicate]:
            with self.assertRaises(ValueError): M['validate_journey'](rows, 'public-run')

if __name__ == '__main__': unittest.main()
