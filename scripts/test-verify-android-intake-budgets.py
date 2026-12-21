#!/usr/bin/env python3
"""Bounded verifier regressions; no platform/toolchain process is launched."""
import json
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest

V = runpy.run_path(str(Path(__file__).with_name('verify-android-intake-budgets.py')))
ROOT = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory() as generated:
    FIXTURE = Path(generated) / "fixture"
    subprocess.run(["cargo", "run", "--locked", "--offline", "-p", "vault-test-host", "--",
                    "intake-budget-fixtures", FIXTURE], cwd=ROOT, check=True,
                   capture_output=True, text=True, timeout=300)
    MANIFEST, FILES = V['verify_fixture'](FIXTURE)
RECOVERY = json.loads(FILES[MANIFEST['recovery']['frames']])
RECOVERY_BYTES = sum(len(RECOVERY['fragments'][index].encode('ascii')) for index in RECOVERY['schedule'])

def evidence():
    cases=[]
    for index,spec in enumerate(MANIFEST['failureCases']):
        for recovery in (False,True):
            count=105 if recovery else spec['deliveredAttempts']
            cases.append({
                'id':spec['id']+('-recovery' if recovery else ''),
                'ownerHandle':f'{index*2+int(recovery)+1:064x}',
                'nativeResponses':count,'acceptedAttempts':105 if recovery else spec['acceptedAttempts'],
                'acceptedCumulativeBytes':RECOVERY_BYTES if recovery else spec['acceptedCumulativeBytes'],
                'uniqueBeforeTerminal':104 if recovery else spec['uniqueBeforeRejection'],
                'nativeTerminal':'preflightComplete' if recovery else 'native' if spec['id']=='conflicting-shard' else 'resource_limit',
                'nativeResponsesValidated':True,
                'nativeLengthProbe':not recovery and spec['id']=='decoded-ascii-limit',
                'resourceLimitCopyObserved':not recovery and spec['id']!='conflicting-shard','reviewMatchedExpected':recovery,
                'authenticationEvents':0,
                'runtime':dict(requestOwnersAfter=0,cameraOwnersAfter=0,reviewProtectedReads=0,
                    signProtectedReads=0,finishCalls=0,renderCalls=0,cameraStarts=1,cameraStops=1,
                    deliveredFrames=count,reviewNativeCalls=int(recovery),responseRetained=False,
                    frameRetained=False,cleanupFault=False),
            })
    return dict(schema='vault.android-intake-budget.v1',syntheticCustodyOnly=True,
        decodedFramesInjected=True,requestSha256=V['INTAKE_REQUEST_SHA256'],
        expectedReviewSha256=V['INTAKE_REVIEW_SHA256'],
        decodedAsciiBoundary='direct-native-jni-length-guard',cases=cases)

class VerifierTests(unittest.TestCase):
    def reject(self,value):
        with self.assertRaises(RuntimeError): V['verify_evidence'](value,MANIFEST)
    def test_no_response_or_frame_can_survive_any_case(self):
        for index in range(len(evidence()["cases"])):
            for field in ("responseRetained", "frameRetained"):
                with self.subTest(index=index, field=field):
                    value = evidence()
                    value["cases"][index]["runtime"][field] = True
                    self.reject(value)

    def test_accepts_complete_boundary_and_recovery_evidence(self):
        self.assertEqual(V['verify_evidence'](evidence(),MANIFEST),evidence())
    def test_rejects_missing_or_reused_recovery_owner(self):
        value=evidence();value['cases'].pop();self.reject(value)
        value=evidence();value['cases'][1]['ownerHandle']=value['cases'][0]['ownerHandle'];self.reject(value)
    def test_rejects_read_sign_render_and_cleanup_on_rejected_input(self):
        for key in ('reviewProtectedReads','signProtectedReads','finishCalls','renderCalls','requestOwnersAfter'):
            value=evidence();value['cases'][0]['runtime'][key]=1;self.reject(value)
        value=evidence();value['cases'][0]['runtime']['cleanupFault']=True;self.reject(value)
    def test_rejects_early_rejection_wrong_cause_counts_or_hidden_copy(self):
        for key,new in [('nativeResponses',512),('acceptedCumulativeBytes',230911),
            ('uniqueBeforeTerminal',3),('nativeTerminal','native'),('resourceLimitCopyObserved',False)]:
            value=evidence();value['cases'][0][key]=new;self.reject(value)
    def test_rejects_bool_counter_or_unverified_recovery(self):
        value=evidence();value['cases'][0]['runtime']['cameraStops']=True;self.reject(value)
        value=evidence();value['cases'][1]['reviewMatchedExpected']=False;self.reject(value)
        value=evidence();value['cases'][1]['acceptedCumulativeBytes']-=1;self.reject(value)
    def test_rejects_details_or_raw_fragments_in_evidence(self):
        value=evidence();value['cases'][0]['frames']=['private'];self.reject(value)
        value=evidence();value['cases'][0]['runtime']['seed']='private';self.reject(value)
    def test_rejects_nonfrozen_fixture_manifest_before_reading_carriers(self):
        with tempfile.TemporaryDirectory() as temp:
            Path(temp,'manifest.json').write_text(json.dumps({'schema':'unexpected'}))
            with self.assertRaises(RuntimeError):V['verify_fixture'](Path(temp))

if __name__=='__main__': unittest.main()
