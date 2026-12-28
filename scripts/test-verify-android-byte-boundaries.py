#!/usr/bin/env python3
"""Verify byte-case evidence rejection without launching a platform process."""
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

V = runpy.run_path(str(Path(__file__).with_name('verify-android-byte-boundaries.py')))
ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as generated:
    FIXTURE = Path(generated) / "fixture"
    subprocess.run(["cargo", "run", "--locked", "--offline", "-p", "vizor-vault-test-host", "--",
                    "byte-boundary-fixtures", FIXTURE], cwd=ROOT, check=True,
                   capture_output=True, text=True, timeout=300)
    MANIFEST, _ = V['verify_fixture'](FIXTURE)

def evidence():
    cases=[]
    specs={x['id']:x for x in MANIFEST['cases']}
    for index,name in enumerate(V['SEQUENCE']):
        item=MANIFEST['recovery'] if name.endswith('-recovery') else specs[name]
        review=item['expectedPacketCategory']=='review'
        cases.append(dict(id=name,ownerHandle=f'{index+1:064x}',nativeResponses=item['deliveredAttempts'],
            acceptedAttempts=item['acceptedAttempts'],acceptedCumulativeCost=item['acceptedCumulativeCost'],
            nativeTerminal='native' if item['expectedTerminal']=='invalid_input' else item['expectedTerminal'],nativeResponsesValidated=True,errorCopyObserved=not review,
            reviewMatchedExpected=review,expectedReviewSha256=item['expectedReviewSha256'],authenticationEvents=0,
            runtime=dict(requestOwnersAfter=0,cameraOwnersAfter=0,reviewProtectedReads=0,signProtectedReads=0,
                finishCalls=0,renderCalls=0,cameraStarts=1,cameraStops=1,deliveredFrames=item['deliveredAttempts'],
                reviewNativeCalls=int(review),responseRetained=False,frameRetained=False,cleanupFault=False)))
    return dict(schema='vault.android-byte-boundaries.v1',syntheticCustodyOnly=True,decodedFramesInjected=True,
        sourceRequestSha256=V['SOURCE_REQUEST_SHA256'],fixtureManifestSha256=V['MANIFEST_SHA256'],cases=cases)

class VerifierTests(unittest.TestCase):
    def reject(self,value):
        with self.assertRaises(RuntimeError):V['verify_evidence'](value,MANIFEST)
    def test_no_response_or_frame_can_survive_any_case(self):
        for index in range(len(evidence()["cases"])):
            for field in ("responseRetained", "frameRetained"):
                with self.subTest(index=index, field=field):
                    value = evidence()
                    value["cases"][index]["runtime"][field] = True
                    self.reject(value)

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
        for field in ('nativeResponses','acceptedAttempts','acceptedCumulativeCost'):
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
