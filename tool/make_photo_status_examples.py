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

# 16: the review's findings: a Questionnaire (lift ruling 10's fields, ours) and the
# reviewer's QuestionnaireResponse, linked from the review Task's output.
QURL = 'https://tremulator.fhirfli.dev/Questionnaire/photo-review'
def item(link, text, typ, **kw):
    d = {'linkId': link, 'text': text, 'type': typ}; d.update(kw); return d
groups = [
 ('image', 'The image', [('image.id', 'Image', 'reference'), ('image.hash', 'File hash (SHA-256)', 'string'),
   ('image.captured', 'Capture time', 'dateTime'), ('image.photographer', 'Photographer and role', 'reference'),
   ('image.device', 'Device', 'string'), ('image.site', 'Body area', 'string'),
   ('image.sensitive', 'Sensitive image', 'boolean'), ('image.minor', 'Patient is a minor', 'boolean')]),
 ('why', 'Why it was taken', [('why.purpose', 'Care purpose', 'text'),
   ('why.incapacity', 'Why the patient could not decide, and who judged it', 'text'),
   ('why.attempts', 'Attempts to reach a decision-maker', 'text'), ('why.refusal', 'Known earlier refusal', 'text')]),
 ('requests', 'Co-sign requests', [('requests.task', 'Co-sign request, recipient, response, reason and time (misrouted included)', 'reference')]),
 ('reviewer', 'Reviewer', [('reviewer.who', 'Reviewer name and role', 'reference'),
   ('reviewer.independent', 'I am neither the photographer nor the attending', 'boolean')]),
 ('checks', 'Checks, each with evidence', [('checks.identity', 'Right patient', 'text'), ('checks.purpose', 'Care purpose', 'text'),
   ('checks.exposure', 'Exposure in proportion', 'text'), ('checks.told', 'Patient told', 'text'),
   ('checks.left', 'Whether the image left the care team', 'text')]),
 ('patient', "The patient's position", [('patient.told', 'When told, by whom, in what language', 'text'),
   ('patient.response', 'Their response', 'text'), ('patient.retry', 'If not told: why, and when it will be tried again', 'text')]),
 ('second', 'Privacy officer or second approver', [('second.trigger', 'Trigger', 'text'), ('second.opinion', 'Opinion', 'text'),
   ('second.date', 'Date', 'date'), ('second.disagreement', 'Any disagreement', 'text')]),
 ('decision', 'Decision', [('decision.before', 'Status before', 'string'), ('decision.after', 'Status after', 'string'),
   ('decision.grounds', 'Grounds', 'text'), ('decision.policy', 'Policy version', 'string'),
   ('decision.country', 'Country rule applied', 'string'),
   ('decision.use', 'Permitted use unchanged: care and legal only', 'display')]),
 ('followup', 'Follow-up', [('followup.incident', 'Incident or safeguarding reference', 'string'),
   ('followup.chart', 'Wrong-chart correction', 'text'), ('followup.notices', 'Notices', 'text'),
   ('followup.appeal', 'How to appeal', 'text')]),
]
q = {'resourceType': 'Questionnaire', 'id': 'photo-review', 'url': QURL, 'version': '1', 'status': 'draft',
  'title': 'Review of a declined photo co-sign', 'subjectType': ['Patient'],
  'item': [item(g, t, 'group', item=[item(l, x, ty) for l, x, ty in its]) for g, t, its in groups]}
w('Questionnaire-photo-review', q)
qr = {'resourceType': 'QuestionnaireResponse', 'id': 'rev1-findings', 'questionnaire': QURL + '|1',
  'status': 'completed', 'subject': {'reference': 'Patient/pat1'}, 'authored': '2026-12-27T15:00:00Z',
  'author': {'reference': 'Practitioner/rev1'},
  'item': [
   {'linkId': 'image', 'item': [{'linkId': 'image.id', 'answer': [{'valueReference': {'reference': 'Media/p1'}}]},
     {'linkId': 'image.sensitive', 'answer': [{'valueBoolean': False}]}]},
   {'linkId': 'reviewer', 'item': [{'linkId': 'reviewer.who', 'answer': [{'valueReference': {'reference': 'Practitioner/rev1'}}]},
     {'linkId': 'reviewer.independent', 'answer': [{'valueBoolean': True}]}]},
   {'linkId': 'decision', 'item': [{'linkId': 'decision.before', 'answer': [{'valueString': 'declined, under review'}]},
     {'linkId': 'decision.after', 'answer': [{'valueString': 'closed, appropriate'}]},
     {'linkId': 'decision.grounds', 'answer': [{'valueString': 'Right patient; wound care; face cropped out.'}]},
     {'linkId': 'decision.use'}]}]}
w('QuestionnaireResponse-review-findings', qr)
# 17: the reviewer signs the findings (author); a privacy officer or second approver
# co-signs (coauthor); a correction is a new version, status amended, signed as addendum.
def sign(pid, target, who, sigcode, ptype='author', when='2026-12-27T15:05:00Z', reason=None):
    p = {'resourceType': 'Provenance', 'id': pid, 'target': [{'reference': target}], 'recorded': when,
      'agent': [{'type': cc('http://terminology.hl7.org/CodeSystem/provenance-participant-type', ptype),
                 'who': {'reference': who}}],
      'signature': [{'type': [{'system': 'urn:iso-astm:E1762-95:2013', 'code': sigcode}], 'when': when,
                     'who': {'reference': who}, 'sigFormat': 'application/jose', 'data': 'ZXhhbXBsZQ=='}]}
    if reason: p['reason'] = [reason]
    return p
w('Provenance-review-author', sign('rs1', 'QuestionnaireResponse/rev1-findings/_history/1', 'Practitioner/rev1', '1.2.840.10065.1.12.1.1'))
w('Provenance-review-coauthor', sign('rs2', 'QuestionnaireResponse/rev1-findings/_history/1', 'Practitioner/priv1', '1.2.840.10065.1.12.1.2'))
qr2 = dict(copy.deepcopy(qr), status='amended', meta={'versionId': '2'})
w('QuestionnaireResponse-review-findings-amended', qr2)
w('Provenance-review-addendum', sign('rs3', 'QuestionnaireResponse/rev1-findings/_history/2', 'Practitioner/rev1', '1.2.840.10065.1.12.1.15', when='2026-12-28T08:00:00Z'))
# 18: wrong patient: the Media moves to the right chart (a new version); the past version
# is marked placed in the wrong chart (ASTM .17), as R4B says for a past version in error.
w('Provenance-wrong-chart', sign('wc1', 'Media/p1/_history/1', 'Practitioner/rec1', '1.2.840.10065.1.12.1.17',
  when='2026-12-27T09:00:00Z', reason=cc(AR, 'RECORDMGT')))
# 19: erasure after an upheld legal request or court order: the permanent entry.
e = sign('del1', 'Media/p1/_history/3', 'Practitioner/rec1', '1.2.840.10065.1.12.1.1', when='2027-01-10T09:00:00Z',
  reason=cc(AR, 'HLEGAL'))
e['activity'] = cc('http://terminology.hl7.org/CodeSystem/v3-DataOperation', 'DELETE')
e['entity'] = [{'role': 'source', 'what': {'reference': 'DocumentReference/court-order1'}}]
w('Provenance-erasure', e)
