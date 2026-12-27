"""Writes the photo status sketches in docs/photo-status-examples (PHOTO-STATUS-STORAGE.md).

Usage: python3 -I tool/make_photo_status_examples.py docs/photo-status-examples docs/photo-status-examples/Consent-objection.json
Re-running is idempotent. Hand-written inputs: Media-restricted.json, Provenance-cosign.json,
and Consent-objection.json's data reference and eight nested permits (the tool adds the PCF fields).
"""
import json, sys, copy, hashlib, base64
def fakehash(photo):
    return base64.b64encode(hashlib.sha256(photo.encode()).digest()).decode()
out = sys.argv[1]
OURS = 'https://tremulator.fhirfli.dev/CodeSystem/photo-review'
AR = 'http://terminology.hl7.org/CodeSystem/v3-ActReason'
WRITTEN = {}
def w(name, r):
    WRITTEN[name] = r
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
  'owner': {'reference': 'PractitionerRole/rev1-role'}, 'businessStatus': {'text': 'under review'}}
t = {'resourceType': 'Task', 'id': 'rev1', 'meta': {'versionId': '2'}, **{k: v for k, v in t.items() if k not in ('resourceType', 'id')}}
w('Task-review', t)
# version 3: closed; the decision's status after; output the findings (16).
t3 = copy.deepcopy(t); t3['meta'] = {'versionId': '3'}; t3['status'] = 'completed'
t3['businessStatus'] = {'text': 'closed, appropriate'}
t3['lastModified'] = '2026-12-27T16:05:00Z'
t3['output'] = [{'type': cc(OURS, 'review-findings', 'Review findings'), 'valueReference': {'reference': 'QuestionnaireResponse/rev1-findings'}}]
w('Task-review-closed', t3)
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
m = {'resourceType': 'Media', 'id': 'p1', 'meta': {**m.get('meta', {}), 'versionId': '2'}, **{k: v for k, v in m.items() if k not in ('resourceType', 'id', 'meta')}}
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

# 16: the review's findings: a Questionnaire (lift ruling 10's fields, ours) and the
# reviewer's QuestionnaireResponse, linked from the review Task's output (item 14).
QURL = 'https://tremulator.fhirfli.dev/Questionnaire/photo-review'
REFRES = 'http://hl7.org/fhir/StructureDefinition/questionnaire-referenceResource'
def item(link, text, typ, req=False, rep=False, refs=None, **kw):
    d = {'linkId': link, 'text': text, 'type': typ}
    if refs: d['extension'] = [{'url': REFRES, 'valueCode': r} for r in refs]
    if req: d['required'] = True
    if rep: d['repeats'] = True
    d.update(kw); return d
R = dict(req=True)
groups = [
 ('image', 'The image', [item('image.id', 'Image', 'reference', refs=['Media'], **R),
   item('image.hash', 'File hash (SHA-256)', 'string', **R), item('image.captured', 'Capture time', 'dateTime', **R),
   item('image.photographer', 'Photographer and role', 'reference', refs=['PractitionerRole'], **R),
   item('image.device', 'Device', 'string', **R), item('image.site', 'Body area', 'string', **R),
   item('image.sensitive', 'Sensitive image', 'boolean', **R), item('image.minor', 'Patient is a minor', 'boolean', **R)]),
 ('why', 'Why it was taken', [item('why.purpose', 'Care purpose', 'text', **R),
   item('why.incapacity', 'Why the patient could not decide, and who judged it', 'text', **R),
   item('why.attempts', 'Attempts to reach a decision-maker', 'text', **R),
   item('why.refusal', 'Known earlier refusal', 'text', **R)]),
 ('requests', 'Co-sign requests', [item('requests.task', 'Every co-sign request, misrouted ones included (each Task holds recipient, response, reason and time)', 'reference', rep=True, refs=['Task'], **R)]),
 ('reviewer', 'Reviewer', [item('reviewer.who', 'Reviewer name and role', 'reference', refs=['PractitionerRole'], **R),
   item('reviewer.independent', 'I am neither the photographer nor the attending', 'boolean', **R)]),
 ('checks', 'Checks, each with evidence', [item('checks.identity', 'Right patient', 'text', **R),
   item('checks.purpose', 'Care purpose', 'text', **R), item('checks.exposure', 'Exposure in proportion', 'text', **R),
   item('checks.told', 'Patient told', 'text', **R), item('checks.left', 'Whether the image left the care team', 'text', **R)]),
 ('patient', "The patient's position", [item('patient.told', 'When told, by whom, in what language', 'text'),
   item('patient.response', 'Their response', 'text'), item('patient.retry', 'If not told: why, and when it will be tried again', 'text')]),
 ('second', 'Privacy officer or second approver (when a trigger applies)', [item('second.trigger', 'Trigger', 'text'),
   item('second.opinion', 'Opinion', 'text'), item('second.date', 'Date', 'date'), item('second.disagreement', 'Any disagreement', 'text')]),
 ('decision', 'Decision (status before and after: the review Task versions this signature covers)', [
   item('decision.grounds', 'Grounds', 'text', **R), item('decision.policy', 'Policy version', 'string', **R),
   item('decision.country', 'Country rule applied', 'string', **R),
   item('decision.outcome', 'Outcome (sets the review Task\'s closing status)', 'choice', answerOption=[
     {'valueCoding': {'system': OURS, 'code': c, 'display': d}} for c, d in
     (('closed-appropriate', 'closed, appropriate'), ('closed-upheld', 'closed, concern upheld'))], **R),
   item('decision.erase', 'Erase the image (an upheld legal request or court order; decline ruling 2)', 'boolean'),
   item('decision.use', 'Permitted use unchanged: care and legal only', 'display')]),
 ('followup', 'Follow-up', [item('followup.incident', 'Incident or safeguarding reference', 'string'),
   item('followup.chart', 'Wrong-chart correction', 'text'), item('followup.notices', 'Notices', 'text'),
   item('followup.appeal', 'How to appeal', 'text', **R)]),
]
q = {'resourceType': 'Questionnaire', 'id': 'photo-review', 'url': QURL, 'version': '1', 'status': 'draft',
  'title': 'Review of a declined photo co-sign', 'subjectType': ['Patient'],
  'item': [item(g, t, 'group', req=True, item=its) for g, t, its in groups]}
for grp in q['item']:
    if grp['linkId'] in ('patient', 'second', 'followup') and not any(x.get('required') for x in grp['item']):
        grp.pop('required')
w('Questionnaire-photo-review', q)
def ans(link, kind, v): return {'linkId': link, 'answer': [{kind: v}]}
def txt(link, v): return ans(link, 'valueString', v)
qr = {'resourceType': 'QuestionnaireResponse', 'id': 'rev1-findings', 'meta': {'versionId': '1'},
  'questionnaire': QURL + '|1', 'status': 'completed', 'subject': {'reference': 'Patient/pat1'},
  'authored': '2026-12-27T15:00:00Z', 'author': {'reference': 'PractitionerRole/rev1-role'},
  'item': [
   {'linkId': 'image', 'item': [ans('image.id', 'valueReference', {'reference': 'Media/p1'}),
     txt('image.hash', fakehash('Media/p1')),
     ans('image.captured', 'valueDateTime', '2026-12-26T09:40:00Z'),
     ans('image.photographer', 'valueReference', {'reference': 'PractitionerRole/res1-role'}),
     txt('image.device', 'Ward phone 4'), txt('image.site', 'Left lower leg'),
     ans('image.sensitive', 'valueBoolean', False), ans('image.minor', 'valueBoolean', False)]},
   {'linkId': 'why', 'item': [txt('why.purpose', 'Wound documentation for care.'),
     txt('why.incapacity', 'Sedated in ICU; judged by the treating consultant.'),
     txt('why.attempts', 'Daughter phoned twice, no answer.'), txt('why.refusal', 'None known.')]},
   {'linkId': 'requests', 'item': [{'linkId': 'requests.task', 'answer': [
     {'valueReference': {'reference': 'Task/cs-misr'}}, {'valueReference': {'reference': 'Task/cs-decl'}}]}]},
   {'linkId': 'reviewer', 'item': [ans('reviewer.who', 'valueReference', {'reference': 'PractitionerRole/rev1-role'}),
     ans('reviewer.independent', 'valueBoolean', True)]},
   {'linkId': 'checks', 'item': [txt('checks.identity', 'Wristband in frame matches.'),
     txt('checks.purpose', 'Wound care.'), txt('checks.exposure', 'Leg only; face not shown.'),
     txt('checks.told', 'Not yet: sedated.'), txt('checks.left', 'Yes: sent to the on-call plastic surgeon, outside the care team.')]},
   {'linkId': 'patient', 'item': [txt('patient.retry', 'Sedated; to be told when awake, checked daily.')]},
   {'linkId': 'second', 'item': [txt('second.trigger', 'The image left the care team.'),
     txt('second.opinion', 'Agree: care purpose, proportionate.'), ans('second.date', 'valueDate', '2026-12-27')]},
   {'linkId': 'decision', 'item': [txt('decision.grounds', 'Right patient, care purpose, exposure in proportion.'),
     txt('decision.policy', 'Clinical photos policy 1'), txt('decision.country', 'US'),
     ans('decision.outcome', 'valueCoding', {'system': OURS, 'code': 'closed-appropriate', 'display': 'closed, appropriate'}), {'linkId': 'decision.use'}]},
   {'linkId': 'followup', 'item': [txt('followup.appeal', 'Patient may appeal to the privacy officer.')]}]}
w('QuestionnaireResponse-review-findings', qr)
# 17: signatures. Each Provenance covers the findings version and the review Task version
# that holds the status the decision set (the status lives on the Task only, item 15).
def sign(pid, targets, who, sigcodes, ptype, when, reason=None, entity=None, activity=None):
    p = {'resourceType': 'Provenance', 'id': pid, 'target': [{'reference': t} for t in targets], 'recorded': when}
    if activity: p['activity'] = activity
    if reason: p['reason'] = [reason]
    p['agent'] = [{'type': cc('http://terminology.hl7.org/CodeSystem/provenance-participant-type', ptype),
                   'who': {'reference': who}}]
    if entity: p['entity'] = entity
    p['signature'] = [{'type': [{'system': 'urn:iso-astm:E1762-95:2013', 'code': c} for c in sigcodes], 'when': when,
                       'who': {'reference': who}, 'sigFormat': 'application/jose', 'data': 'ZXhhbXBsZQ=='}]
    return p
SIGNED = ['QuestionnaireResponse/rev1-findings/_history/1', 'Task/rev1/_history/2']
w('Provenance-review-author', sign('rs1', SIGNED, 'PractitionerRole/rev1-role', ['1.2.840.10065.1.12.1.1'], 'author', '2026-12-27T15:05:00Z'))
w('Provenance-review-coauthor', sign('rs2', SIGNED, 'PractitionerRole/priv1-role', ['1.2.840.10065.1.12.1.2'], 'attester', '2026-12-27T16:00:00Z'))
# A correction: version 2, status amended, a changed answer, signed as addendum; the
# Provenance points at version 1 (entity role revision), as ASTM .15 asks.
qr2 = copy.deepcopy(qr); qr2['meta'] = {'versionId': '2'}; qr2['status'] = 'amended'
qr2['authored'] = '2026-12-28T08:00:00Z'
for g in qr2['item']:
    if g['linkId'] == 'checks':
        for x in g['item']:
            if x['linkId'] == 'checks.told': x['answer'] = [{'valueString': 'Yes, 2026-12-28.'}]
    if g['linkId'] == 'patient':
        g['item'] = [txt('patient.told', '2026-12-28, by the reviewer, in Spanish.'), txt('patient.response', 'No objection.')]
w('QuestionnaireResponse-review-findings-amended', qr2)
w('Provenance-review-addendum', sign('rs3', ['QuestionnaireResponse/rev1-findings/_history/2'], 'PractitionerRole/rev1-role',
  ['1.2.840.10065.1.12.1.15'], 'author', '2026-12-28T08:05:00Z',
  entity=[{'role': 'revision', 'what': {'reference': 'QuestionnaireResponse/rev1-findings/_history/1'}}]))
# 18: wrong patient: every resource on the wrong chart (Media, Tasks, findings, Consents)
# gets a corrected version; one Provenance marks all the past versions: ASTM .17 with the
# addendum sub-type .15 it requires, by the records lead as performer.
def on_chart(r):
    return json.dumps(r).count('"Patient/pat1"') > 0
chart = sorted({f"{r['resourceType']}/{r['id']}/_history/{r.get('meta', {}).get('versionId', '1')}"
                for r in list(WRITTEN.values()) + [json.load(open(f'{out}/Media-restricted.json'))]
                if r['resourceType'] != 'Provenance' and on_chart(r)})
w('Provenance-wrong-chart', sign('wc1', chart,
  'PractitionerRole/rec1-role', ['1.2.840.10065.1.12.1.17', '1.2.840.10065.1.12.1.15'], 'performer',
  '2026-12-29T09:00:00Z', reason=cc(AR, 'RECORDMGT'),
  activity=cc('http://terminology.hl7.org/CodeSystem/v3-DataOperation', 'UPDATE')))
# 19: erasure. Two paths, each on its own photo and patient (the photo above was moved to
# another chart in 18, so these do not reuse it):
#  A, a declined photo: the review's signed findings decide erasure (decision.erase) on an
#    upheld legal request; inputs are the findings and the order.
#  B, a consented photo with no review (lift ruling 12): the patient's erasure request;
#    the records lead decides it.
# Each delete is an AuditEvent per resource (Media and its Binary) on each store, as IHE
# BALP 1.1.4 IHE.BasicAudit.PatientDelete. The permanent entry is the erasure Task (who:
# owner; what: focus and the image hash; when: executionPeriod; why: reasonCode and inputs),
# signed by the records lead as its author; a clinical record, not swept with AuditEvents.
def audit(aid, what, patient, when, reason):
    return {'resourceType': 'AuditEvent', 'id': aid,
      'meta': {'profile': ['https://profiles.ihe.net/ITI/BALP/StructureDefinition/IHE.BasicAudit.PatientDelete']},
      'type': {'system': 'http://terminology.hl7.org/CodeSystem/audit-event-type', 'code': 'rest'},
      'subtype': [{'system': 'http://hl7.org/fhir/restful-interaction', 'code': 'delete'}],
      'action': 'D', 'recorded': when, 'outcome': '0',
      'agent': [
       {'type': cc('http://dicom.nema.org/resources/ontology/DCM', '110150'), 'who': {'reference': 'Device/scarab-ward-4'},
        'requestor': False, 'network': {'address': '10.0.0.24', 'type': '2'}},
       {'type': cc('http://terminology.hl7.org/CodeSystem/provenance-participant-type', 'custodian'),
        'who': {'reference': 'Device/main-server'}, 'requestor': False, 'network': {'address': 'https://main.example/fhir', 'type': '5'}},
       {'type': cc('http://terminology.hl7.org/CodeSystem/v3-ParticipationType', 'AUT'),
        'who': {'reference': 'PractitionerRole/rec1-role'}, 'requestor': True, 'purposeOfUse': [cc(AR, reason)]}],
      'source': {'observer': {'reference': 'Device/main-server'},
                 'type': [{'system': 'http://terminology.hl7.org/CodeSystem/security-source-type', 'code': '4'}]},
      'entity': [
       {'what': {'reference': what}, 'type': {'system': 'http://terminology.hl7.org/CodeSystem/audit-entity-type', 'code': '2'},
        'role': {'system': 'http://terminology.hl7.org/CodeSystem/object-role', 'code': '4'}},
       {'what': {'reference': patient}, 'type': {'system': 'http://terminology.hl7.org/CodeSystem/audit-entity-type', 'code': '1'},
        'role': {'system': 'http://terminology.hl7.org/CodeSystem/object-role', 'code': '1'}}]}
def erasure(tid, media, binary, patient, reason, inputs, when_start, when_end, tag):
    a1, a2 = f'del-{tag}-media', f'del-{tag}-binary'
    w(f'AuditEvent-erasure-{tag}-media', audit(a1, media, patient, when_start, reason))
    w(f'AuditEvent-erasure-{tag}-binary', audit(a2, binary, patient, when_start, reason))
    t = {'resourceType': 'Task', 'id': tid, 'status': 'completed', 'intent': 'order',
      'code': cc(OURS, 'erase-photo', 'Erase clinical photo'), 'focus': {'reference': media},
      'for': {'reference': patient}, 'authoredOn': when_start,
      'executionPeriod': {'start': when_start, 'end': when_end},
      'owner': {'reference': 'PractitionerRole/rec1-role'}, 'reasonCode': cc(AR, reason),
      'input': inputs + [{'type': cc(OURS, 'image-hash', 'SHA-256 of the erased image'),
                          'valueString': fakehash(media)}],
      'output': [{'type': cc(OURS, 'erasure-audit', 'Deletion audit record'), 'valueReference': {'reference': f'AuditEvent/{a}'}} for a in (a1, a2)]}
    w(f'Task-erasure-{tag}', t)
    w(f'Provenance-erasure-{tag}', sign(f'{tid}-sig', [f'Task/{tid}/_history/1'], 'PractitionerRole/rec1-role',
      ['1.2.840.10065.1.12.1.1'], 'author', when_end))
# Path A: a review that upheld a court order and decided erasure: its own findings,
# signed by reviewer and privacy officer, and its review Task.
qa = json.loads(json.dumps(qr).replace('Patient/pat1', 'Patient/pat9').replace('Media/p1', 'Media/p9'))
qa['id'] = 'rev9-findings'; qa['meta'] = {'versionId': '1'}; qa['authored'] = '2027-01-08T11:00:00Z'
def setans(q, link, a):
    for g in q['item']:
        for x in g.get('item', []):
            if x['linkId'] == link: x['answer'] = a; return
    raise KeyError(link)
setans(qa, 'image.hash', [{'valueString': fakehash('Media/p9')}])
setans(qa, 'image.captured', [{'valueDateTime': '2027-01-02T14:10:00Z'}])
setans(qa, 'requests.task', [{'valueReference': {'reference': 'Task/cs9-decl'}}])
setans(qa, 'second.opinion', [{'valueString': 'Agree: the court order requires erasure.'}])
setans(qa, 'second.date', [{'valueDate': '2027-01-08'}])
setans(qa, 'decision.outcome', [{'valueCoding': {'system': OURS, 'code': 'closed-upheld', 'display': 'closed, concern upheld'}}])
setans(qa, 'decision.grounds', [{'valueString': 'Court order upheld: the image is to be erased.'}])
for g in qa['item']:
    if g['linkId'] == 'decision':
        i = [x['linkId'] for x in g['item']].index('decision.use')
        g['item'].insert(i, {'linkId': 'decision.erase', 'answer': [{'valueBoolean': True}]})
w('QuestionnaireResponse-review-erase', qa)
r9 = {'resourceType': 'Task', 'id': 'rev9', 'meta': {'versionId': '2'}, 'status': 'in-progress', 'intent': 'order',
  'code': cc(OURS, 'review-decline', 'Review declined photo co-sign'), 'focus': {'reference': 'Media/p9'},
  'input': [{'type': cc(OURS, 'reviews-decline', 'Declined co-sign under review'), 'valueReference': {'reference': 'Task/cs9-decl'}}],
  'for': {'reference': 'Patient/pat9'}, 'authoredOn': '2027-01-03T09:00:00Z',
  'owner': {'reference': 'PractitionerRole/rev1-role'}, 'businessStatus': {'text': 'under review'}}
w('Task-review-erase', r9)
S9 = ['QuestionnaireResponse/rev9-findings/_history/1', 'Task/rev9/_history/2']
w('Provenance-review-erase-author', sign('rs9a', S9, 'PractitionerRole/rev1-role', ['1.2.840.10065.1.12.1.1'], 'author', '2027-01-08T11:05:00Z'))
w('Provenance-review-erase-coauthor', sign('rs9b', S9, 'PractitionerRole/priv1-role', ['1.2.840.10065.1.12.1.2'], 'attester', '2027-01-08T12:00:00Z'))
erasure('erase-a', 'Media/p9', 'Binary/b9', 'Patient/pat9', 'HLEGAL', [
  {'type': cc(OURS, 'erasure-order', 'Legal request or court order'), 'valueReference': {'reference': 'DocumentReference/court-order9'}},
  {'type': cc(OURS, 'erasure-review', 'Review findings that decided the erasure'), 'valueReference': {'reference': 'QuestionnaireResponse/rev9-findings/_history/1'}}],
  '2027-01-10T09:00:00Z', '2027-01-10T09:05:00Z', 'a')
# Path B: a consented photo; the patient's own request, upheld in writing by the privacy
# officer or legal review (decline ruling 2: "an upheld legal request"; in Uganda formal
# legal review, decline ruling 5).
erasure('erase-b', 'Media/p8', 'Binary/b8', 'Patient/pat8', 'PATRQT', [
  {'type': cc(OURS, 'erasure-request', "Patient's erasure request"), 'valueReference': {'reference': 'DocumentReference/erasure-request8'}},
  {'type': cc(OURS, 'erasure-decision', 'Written decision upholding the request (privacy officer or legal review)'), 'valueReference': {'reference': 'DocumentReference/erasure-decision8'}}],
  '2027-02-03T10:00:00Z', '2027-02-03T10:04:00Z', 'b')
