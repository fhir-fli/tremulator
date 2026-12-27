"""Writes the photo status sketches in docs/photo-status-examples (PHOTO-STATUS-STORAGE.md).

Usage: python3 -I tool/make_photo_status_examples.py docs/photo-status-examples docs/photo-status-examples/Consent-objection.json
Re-running is idempotent. Hand-written inputs: Media-restricted.json, Provenance-cosign.json,
and Consent-objection.json's data reference and eight nested permits (the tool adds the PCF fields).
"""
import json, sys, copy
out = sys.argv[1]
OURS = 'https://tremulator.fhirfli.dev/CodeSystem/photo-review'
AR = 'http://terminology.hl7.org/CodeSystem/v3-ActReason'
def w(name, r):
    with open(f'{out}/{name}.json', 'w') as f:
        json.dump(r, f, indent=1); f.write('\n')
    print(name, flush=True)
def cc(system, code, display=None):
    c = {'system': system, 'code': code}
    if display: c['display'] = display
    return {'coding': [c]}
base_task = {
 'resourceType': 'Task', 'intent': 'order',
 'code': cc(OURS, 'cosign-photo', 'Co-sign clinical photo'),
 'focus': {'reference': 'Media/p1'}, 'for': {'reference': 'Patient/pat1'},
 'authoredOn': '2026-12-26T10:00:00Z',
 'requester': {'reference': 'Practitioner/res1'},
 'owner': {'reference': 'Practitioner/att1'},
 'restriction': {'period': {'end': '2026-12-27T10:00:00Z'}},
}
# 8: co-sign request
t = dict(copy.deepcopy(base_task), id='cs-req', status='requested'); w('Task-cosign-requested', t)
# 9: co-signed
t = dict(copy.deepcopy(base_task), id='cs-done', status='completed',
  businessStatus={'text': 'co-signed'},
  output=[{'type': cc(OURS, 'cosign', 'Co-sign'), 'valueReference': {'reference': 'Provenance/cs1'}}])
w('Task-cosign-completed', t)
# 10: declined
t = dict(copy.deepcopy(base_task), id='cs-decl', status='completed',
  businessStatus={'text': 'declined'},
  output=[{'type': cc(OURS, 'decline-reason', 'Reason for declining'), 'valueString': 'Image includes the face; not needed for the wound.'}])
w('Task-cosign-declined', t)
# 11: misrouted, rejected; and the new Task
t = dict(copy.deepcopy(base_task), id='cs-misr', status='rejected', statusReason={'text': 'misrouted'})
w('Task-cosign-misrouted', t)
t = dict(copy.deepcopy(base_task), id='cs-rerouted', status='requested', owner={'reference': 'Practitioner/att2'},
  input=[{'type': cc(OURS, 'rerouted-from', 'Rerouted from'), 'valueReference': {'reference': 'Task/cs-misr'}}])
w('Task-cosign-rerouted', t)
# 12: supervisor unavailable
t = dict(copy.deepcopy(base_task), id='cs-cancel', status='cancelled',
  businessStatus={'text': 'not co-signed, supervisor unavailable'})
w('Task-cosign-cancelled', t)
# 14: review of a decline
t = {'resourceType': 'Task', 'id': 'rev1', 'status': 'in-progress', 'intent': 'order',
  'code': cc(OURS, 'review-decline', 'Review declined photo co-sign'),
  'focus': {'reference': 'Media/p1'},
  'input': [{'type': cc(OURS, 'reviews-decline', 'Declined co-sign under review'), 'valueReference': {'reference': 'Task/cs-decl'}}],
  'for': {'reference': 'Patient/pat1'}, 'authoredOn': '2026-12-26T12:00:00Z',
  'owner': {'reference': 'Practitioner/rev1'}, 'businessStatus': {'text': 'under review'}}
w('Task-review', t)
# PCF 1.1.0 profiles make performer, organization, source[x] and policy.uri required (1..1);
# its examples carry no policyRule.
POLICY = 'https://tremulator.fhirfli.dev/policy/clinical-photos'
def pcf(c, performer='Patient/pat1'):
    c.pop('policyRule', None)
    out = {}
    for k, v in c.items():
        out[k] = v
        if k == 'dateTime':
            out['performer'] = [{'reference': performer}]
            out['organization'] = [{'reference': 'Organization/org1'}]
            out['sourceReference'] = {'reference': 'DocumentReference/note1'}
            out['policy'] = [{'uri': POLICY}]
    return out
def version(c, v):
    c = {k: x for k, x in c.items() if k != 'meta'}
    return {'resourceType': c.pop('resourceType'), 'id': c.pop('id'), 'meta': {'versionId': v}, **c}
obj = version(pcf(json.load(open(sys.argv[2]))), '1')
w('Consent-objection', obj)
# 3: quarantine = version 2 of the same objection Consent, nested permits narrowed.
# The BTG permit names who may break the glass (actor role IRCP), as PCF's
# ex-dissent-intermediate-break-glass does; the Group is ours.
c = version(copy.deepcopy(obj), '2')
c['provision']['provision'] = [{'type': 'permit', 'purpose': [{'system': AR, 'code': p}]} for p in ('HLEGAL', 'RECORDMGT', 'HCOMPL')]
c['provision']['provision'].append({'type': 'permit',
  'actor': [{'role': cc('http://terminology.hl7.org/CodeSystem/v3-ParticipationType', 'IRCP'),
             'reference': {'reference': 'Group/emergency-access'}}],
  'purpose': [{'system': AR, 'code': 'BTG'}]})
w('Consent-objection-quarantined', c)
# Media labels narrowed to match (item 3): purposes HLEGAL RECORDMGT HCOMPL BTG.
m = json.load(open(f'{out}/Media-restricted.json'))
m['id'] = 'p1'
keep = []
for lab in m['meta']['security']:
    if lab['system'] == AR and lab['code'] in ('TREAT', 'HPAYMT', 'PATRQT', 'PATSFTY', 'PUBHLTH'):
        if lab['code'] == 'TREAT':
            btg = copy.deepcopy(lab); btg['code'] = 'BTG'; keep.append(btg)
        continue
    keep.append(lab)
m['meta']['security'] = keep
w('Media-quarantined', m)
# 6: lifting: version 3, inactive, plus a Provenance shaped as PCF's
# ex-provenance2-consent-basic-treat (performer, entity revision, occurred time).
c2 = version(copy.deepcopy(c), '3'); c2['status'] = 'inactive'; w('Consent-objection-lifted', c2)
p = {'resourceType': 'Provenance', 'id': 'lift1', 'target': [{'reference': 'Consent/obj1/_history/3'}],
  'occurredDateTime': '2026-12-28T09:00:00Z', 'recorded': '2026-12-28T09:00:00Z',
  'activity': cc('http://terminology.hl7.org/CodeSystem/v3-DataOperation', 'UPDATE'),
  'reason': [cc(AR, 'PATRQT')],
  'agent': [{'type': cc('http://terminology.hl7.org/CodeSystem/provenance-participant-type', 'performer'),
             'who': {'reference': 'Practitioner/priv1'}}],
  'entity': [{'role': 'revision', 'what': {'reference': 'Consent/obj1/_history/2'}}]}
w('Provenance-lift', p)
# 7: teaching Consent (permit)
t = {'resourceType': 'Consent', 'id': 'teach1', 'status': 'active',
  'scope': cc('http://terminology.hl7.org/CodeSystem/consentscope', 'patient-privacy'),
  'category': [cc('http://loinc.org', '59284-0')], 'patient': {'reference': 'Patient/pat1'},
  'dateTime': '2026-12-26T10:00:00Z',
  'provision': {'type': 'permit', 'purpose': [{'system': AR, 'code': 'TRAIN'}],
    'data': [{'meaning': 'instance', 'reference': {'reference': 'Media/p1'}}]}}
w('Consent-teaching', pcf(t))
