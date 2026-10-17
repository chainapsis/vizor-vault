#!/usr/bin/env python3
"""Bounded verifier regressions; no platform/toolchain process is launched."""
import copy
import json
from pathlib import Path
import runpy
import tempfile
import unittest

V = runpy.run_path(str(Path(__file__).with_name('verify-android-intake-budgets.py')))
MANIFEST = {'failureCases': [
    {'id': name, 'deliveredAttempts': delivered, 'acceptedAttempts': accepted,
     'acceptedCumulativeBytes': size, 'uniqueBeforeRejection': unique}
    for name, delivered, accepted, size, unique in [
        ('ingest-attempt-limit',513,512,230912,2),
        ('cumulative-byte-limit',259,258,523740,2),
        ('unique-fragment-limit',257,256,116396,256),
        ('decoded-ascii-limit',1,0,0,0),
    ]
]}

def evidence():
    cases=[]
    for index,spec in enumerate(MANIFEST['failureCases']):
        for recovery in (False,True):
            count=104 if recovery else spec['deliveredAttempts']
            cases.append({
                'id':spec['id']+('-recovery' if recovery else ''),
                'ownerHandle':f'{index*2+int(recovery)+1:064x}',
                'nativeResponses':count,'acceptedAttempts':104 if recovery else spec['acceptedAttempts'],
                'acceptedCumulativeBytes':47166 if recovery else spec['acceptedCumulativeBytes'],
                'uniqueBeforeTerminal':103 if recovery else spec['uniqueBeforeRejection'],
                'nativeTerminal':'preflightComplete' if recovery else 'resource_limit',
                'nativeResponsesValidated':True,
                'nativeLengthProbe':not recovery and spec['id']=='decoded-ascii-limit',
                'resourceLimitCopyObserved':not recovery,'reviewMatchedExpected':recovery,
                'authenticationEvents':2 if recovery else 0,
                'runtime':dict(requestOwnersAfter=0,cameraOwnersAfter=0,reviewProtectedReads=int(recovery),
                    signProtectedReads=0,finishCalls=0,renderCalls=0,cameraStarts=1,cameraStops=1,
                    deliveredFrames=count,reviewNativeCalls=int(recovery),responseRetained=False,
                    frameRetained=False,cleanupFault=False),
            })
    return dict(schema='seal.android-intake-budget.v1',syntheticCustodyOnly=True,
        decodedFramesInjected=True,requestSha256=V['REQUEST_SHA256'],
        expectedReviewSha256=V['REVIEW_SHA256'],decodedAsciiBoundary='direct-native-jni-length-guard',cases=cases)

class VerifierTests(unittest.TestCase):
    def reject(self,value):
        with self.assertRaises(RuntimeError): V['verify_evidence'](value,MANIFEST)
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
