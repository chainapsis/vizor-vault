#!/usr/bin/env python3
"""Verify byte-case evidence rejection without launching a platform process."""
import json
from pathlib import Path
import runpy
import tempfile
import unittest

V = runpy.run_path(str(Path(__file__).with_name('verify-android-byte-boundaries.py')))

def spec(name, count, review=False, terminal='resource_limit'):
    return dict(id=name,deliveredAttempts=count,acceptedAttempts=count if review else count-1,
        acceptedCumulativeBytes=(count if review else count-1)*200,
        expectedPacketCategory='review' if review else terminal,
        expectedTerminal='preflightComplete' if review else terminal,
        expectedReviewSha256='a'*64 if review else None)

MANIFEST = dict(cases=[spec('pczt-at-limit',65,True),spec('pczt-over-limit',65),
    spec('envelope-at-limit',71,terminal='invalid_input'),spec('envelope-over-limit',71)],
    recovery=spec('recovery-request',104,True))

def evidence():
    cases=[]
    specs={x['id']:x for x in MANIFEST['cases']}
    for index,name in enumerate(V['SEQUENCE']):
        item=MANIFEST['recovery'] if name.endswith('-recovery') else specs[name]
        review=item['expectedPacketCategory']=='review'
        cases.append(dict(id=name,ownerHandle=f'{index+1:064x}',nativeResponses=item['deliveredAttempts'],
            acceptedAttempts=item['acceptedAttempts'],acceptedCumulativeBytes=item['acceptedCumulativeBytes'],
            nativeTerminal='native' if item['expectedTerminal']=='invalid_input' else item['expectedTerminal'],nativeResponsesValidated=True,errorCopyObserved=not review,
            reviewMatchedExpected=review,expectedReviewSha256=item['expectedReviewSha256'],authenticationEvents=2 if review else 0,
            runtime=dict(requestOwnersAfter=0,cameraOwnersAfter=0,reviewProtectedReads=int(review),signProtectedReads=0,
                finishCalls=0,renderCalls=0,cameraStarts=1,cameraStops=1,deliveredFrames=item['deliveredAttempts'],
                reviewNativeCalls=int(review),responseRetained=False,frameRetained=False,cleanupFault=False)))
    return dict(schema='seal.android-byte-boundaries.v1',syntheticCustodyOnly=True,decodedFramesInjected=True,
        sourceRequestSha256=V['REQUEST_SHA256'],fixtureManifestSha256=V['MANIFEST_SHA256'],cases=cases)

class VerifierTests(unittest.TestCase):
    def reject(self,value):
        with self.assertRaises(RuntimeError):V['verify_evidence'](value,MANIFEST)
    def test_accepts_positive_and_three_rejection_recovery_pairs(self):
        self.assertEqual(V['verify_evidence'](evidence(),MANIFEST),evidence())
    def test_rejects_missing_case_or_reused_owner(self):
        value=evidence();value['cases'].pop();self.reject(value)
        value=evidence();value['cases'][2]['ownerHandle']=value['cases'][0]['ownerHandle'];self.reject(value)
    def test_rejects_mislabeled_semantic_or_resource_failure(self):
        value=evidence();value['cases'][3]['nativeTerminal']='resource_limit';self.reject(value)
        value=evidence();value['cases'][3]['nativeTerminal']='invalid_input';self.reject(value)
        value=evidence();value['cases'][1]['nativeTerminal']='native';self.reject(value)
    def test_rejects_premature_terminal_or_incorrect_bytes(self):
        for field in ('nativeResponses','acceptedAttempts','acceptedCumulativeBytes'):
            value=evidence();value['cases'][1][field]-=1;self.reject(value)
    def test_rejects_protected_access_signing_render_or_leaked_owner_on_rejection(self):
        for field in ('requestOwnersAfter','cameraOwnersAfter','reviewProtectedReads','signProtectedReads','finishCalls','renderCalls'):
            value=evidence();value['cases'][1]['runtime'][field]=1;self.reject(value)
        value=evidence();value['cases'][1]['runtime']['cleanupFault']=True;self.reject(value)
    def test_rejects_false_review_or_wrong_hash_and_hidden_copy(self):
        value=evidence();value['cases'][0]['reviewMatchedExpected']=False;self.reject(value)
        value=evidence();value['cases'][2]['expectedReviewSha256']='b'*64;self.reject(value)
        value=evidence();value['cases'][1]['errorCopyObserved']=False;self.reject(value)
    def test_rejects_bool_counter_and_private_evidence_fields(self):
        value=evidence();value['cases'][0]['nativeResponses']=True;self.reject(value)
        value=evidence();value['cases'][0]['frames']=['private'];self.reject(value)
    def test_rejects_changed_fixture_before_reading_payloads(self):
        with tempfile.TemporaryDirectory() as temp:
            Path(temp,'manifest.json').write_text(json.dumps({'schema':'changed'}))
            with self.assertRaises(RuntimeError):V['verify_fixture'](Path(temp))

if __name__=='__main__':unittest.main()
