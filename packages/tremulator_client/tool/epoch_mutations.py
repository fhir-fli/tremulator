#!/usr/bin/env python3
"""Removes each part of the D9 epoch fixes and of the D22 key changes from lib/src/client.dart in turn
and runs the whole client suite, to show every part has a test that fails
without it (docs/DECISIONS.md D9). Restores client.dart afterwards, even on
failure. Writes one result line per mutation to OUT/summary.txt as it goes,
and each run's output to OUT/<name>.out.

    python3 tool/epoch_mutations.py OUT_DIR [NAME ...]

With names, only those mutations run. A suite that runs past 600 s counts
as failing (a test that hangs without the part is a test that fails).

Run from packages/tremulator_client. Every line of summary.txt should name at
least one failing test.
"""
import pathlib
import subprocess
import sys

MUTATIONS = ["nodeliverlock", "norefreshlock", "norefreshlock_lockedcatchup",
             "rejoindirect", "removebeforereoffer", "nocatchupfirst",
             "lookupfirst", "nounofferedcheck", "noreoffer", "nomissing",
             "notag", "nochecked", "nonewercheck", "noreseal",
             "noconfirmoffer", "noapplyown",
             "applyownnotag", "nodiscard", "openwelcomefirst",
             "nodrainwalk", "nodrainoffer", "nowelcomeretry",
             "notakenskip", "notakenremove", "nodrainpages",
             "nodeferapply", "nodrainzero", "nopagedoubling", "nopagerefresh",
             "shortpageend", "nocrowded", "nocrowdedrepeat",
             "nowriteorder",
             "nocollectorder",
             # D22 key changes, and the catch-up that stops at a message's
             # own epoch (found by them).
             "nokeycount", "nocountonce", "nochatonly", "nosendcheck",
             "nocollectcheck", "nodueagain", "noagelimit", "nosendstaken", "nocountcatch", "noupto",
             # F01 step 3: received messages kept before their key is used
             # up (F01-STEP3-PLAN.md, "A crash loses no message").
             "nokeeprow", "notakencheck", "nohandedcheck", "nofreshcheck",
             "nopastdue", "noclamp", "nohiding", "handonfirst", "takenafter",
             # F01 step 3: the outbox and statuses kept in sent rows.
             "samesecond", "nofinishsend", "nofirsttime", "phonefallback",
             "noresenddeliver", "noagecheck", "noprepareheld",
             "nodeliveringskip", "nocollectresend", "norowtick"]

# Each mutation: exact text replacements in client.dart. rep() asserts the
# text occurs once, so a mutation that no longer applies fails loudly.
CHAIN = r"""
NOLOCK='  Future<T> _noLock<T>(String k, Future<T> Function() b) => b();\n'
if m=='nodeliverlock':
    rep('    await _locked(k, () async {\n      var c = _conversations[k] ?? keys.conversation(o.conversation);','    await _noLock(k, () async {\n      var c = _conversations[k] ?? keys.conversation(o.conversation);')
    rep('  Future<void> deliver(Outgoing o) async {',NOLOCK+'  Future<void> deliver(Outgoing o) async {')
if m=='norefreshlock':
    rep('''    return _locked(k, () async {
      var conversation = given;
      await _catchUpNow(conversation);''','''    return _noLock(k, () async {
      var conversation = given;
      await _catchUpNow(conversation);''')
    rep('  Future<void> deliver(Outgoing o) async {',NOLOCK+'  Future<void> deliver(Outgoing o) async {')
if m=='norefreshlock_lockedcatchup':
    rep('''    return _locked(k, () async {
      var conversation = given;
      await _catchUpNow(conversation);''','''    return _noLock(k, () async {
      var conversation = given;
      await _catchUp(conversation);''')
    rep('  Future<void> deliver(Outgoing o) async {',NOLOCK+'  Future<void> deliver(Outgoing o) async {')
if m=='rejoindirect':
    rep('''    final accepted = await _offer(
      c,
      Change(commit: rejoined.commit, snapshot: await c.snapshot()),
      epoch: await c.epoch(),
    );''','''    final accepted = await mailbox.sendCommit(
      to: await _others(c),
      conversation: c.id,
      epoch: await c.epoch(),
      commit: rejoined.commit,
      groupInfo: (await c.snapshot()).groupInfo,
    );''')
if m=='removebeforereoffer':
    rep('''    if (unoffered != null) {
      final accepted''','''    if (unoffered != null) {
      _unoffered.remove(k);
      final accepted''')
if m=='nocatchupfirst': rep('      await _catchUpNow(conversation);\n      String? reason;','      String? reason;')
if m=='lookupfirst': rep('''        epoch: await conversation.epoch() + BigInt.one,
      );
      report({
        'event': 'refreshed-keys',''','''        epoch: await conversation.epoch() + BigInt.one,
        to: await _others(conversation),
      );
      report({
        'event': 'refreshed-keys',''')
if m=='nounofferedcheck': rep('          _unoffered.containsKey(k) ||\n','')
if m=='noreoffer': rep('    if (unoffered != null) {','    if (false && unoffered != null) {')
if m=='nomissing': rep('      if (mine == null) {','      if (false && mine == null) {')
if m=='notag': rep('      if (epoch != o.epoch || !_sameBytes(await c.confirmationTag(), o._tag)) {','      if (epoch != o.epoch) {')
if m=='nochecked': rep('      if (!_checked.contains(k) ||','      if (')
if m=='nonewercheck': rep('''          _unoffered.containsKey(k) ||
          await mailbox.commitAfter(c.id, await c.epoch()) != null) {''','''          _unoffered.containsKey(k)) {''')
if m=='noconfirmoffer': rep('''        await _drain(c);
        await c.confirm();
      } on MailboxError''','''        await _drain(c);
      } on MailboxError''')
if m=='noapplyown': rep('        if (await _applyOwn(c, next)) {','        if (false) {')
if m=='applyownnotag': rep('    return _sameBytes(await c.confirmationTag(), theirs);','    return theirs.isNotEmpty;')
if m=='nodiscard': rep('          await c.discard();\n','')
if m=='openwelcomefirst':
    rep('''    final conversation = await keys.start();
    final change = await conversation.add([kp]);''','''    final conversation = await keys.start();
    final change = await conversation.add([kp]);
    await mailbox.send(to: peer, label: Label.welcome, bytes: change.welcome!);''')
    rep('''    try {
      await _sendWelcome(k);
    } on MailboxError''','''    try {
      _unwelcomed.remove(k);
    } on MailboxError''')
if m=='nodrainwalk': rep('''      await _drain(c);
      try {
        await c.receive(next.bytes);''','''      try {
        await c.receive(next.bytes);''')
if m=='nodrainoffer': rep('''      try {
        await _drain(c);
        await c.confirm();''','''      try {
        await c.confirm();''')
if m=='nowelcomeretry': rep('''    if (_unwelcomed.containsKey(k)) {
      await _sendWelcome(k);
    }
''','')
if m=='notakenskip': rep('''        if (!_taken.add(e.id)) {
          await mailbox.acknowledge(e.id);
          continue;
        }''','''        _taken.add(e.id);''')
if m=='notakenremove': rep('          _taken.remove(e.id);\n','')
if m=='nodrainpages': rep('''      if (!page.more) {
        break;
      }
      if (fresh.isEmpty) {''','''      break;
      if (fresh.isEmpty) {''')
if m=='shortpageend': rep('''      if (!page.more) {
        break;
      }
      if (fresh.isEmpty) {''','''      if (got.length < count) {
        break;
      }
      if (fresh.isEmpty) {''')
if m=='nocrowdedrepeat': rep('''          found = true;
        }
      }
    }''','''          found = false;
        }
      }
    }''')
if m=='nocrowded': rep('''    for (final at in crowded) {
      await _readCrowded(at, seen, waiting);
    }''','')
if m=='nowriteorder': rep('    return _inWriteOrder(waiting);','    return waiting;')
if m=='nocollectorder': rep('''      for (final e in await _readWaiting()) {
        // Handled already''','''      for (final e in _inWriteOrder(await mailbox.collect())) {
        // Handled already''')
if m=='nodeferapply': rep('''      try {
        await _drain(c);
        await c.confirm();
      } on MailboxError catch (e) {''','''      try {
        await _drain(c);
        await c.confirm();
      } on StateError catch (e) {''')
if m=='nodrainzero': rep('''    if (epoch == BigInt.zero) {
      // A conversation being started''','''    if (false) {
      // A conversation being started''')
if m=='nopagedoubling': rep('''          count *= 2;
          continue;''','''          continue;''')
if m=='nopagerefresh': rep('''      if (fresh.isEmpty) {
        if (got.length == count) {''','''      if (false) {
        if (got.length == count) {''')
if m=='nokeycount': rep('      await sealedIn.countSent();\n','')
if m=='nocountonce': rep('    if (o._chat && !o._counted) {','    if (o._chat) {')
if m=='nochatonly': rep('    if (o._chat && !o._counted) {','    if (!o._counted) {')
if m=='nosendcheck': rep('      _keyChangeIfDue(sealedIn);\n','')
if m=='nocollectcheck': rep('      _conversations.values.toList().forEach(_keyChangeIfDue);\n','')
if m=='nodueagain': rep('''        reason = await _dueReason(conversation);
        if (reason == null) {
          return;
        }''','''        reason = 'forced';''')
if m=='noagelimit': rep('''    if (!keys.now().isBefore(age.since.add(keyChangeAfter))) {
      return 'age';
    }''',"")
if m=='nosendstaken': rep('''    _unoffered[k] = (change: change, epoch: epoch);
    await _sendsTaken(k);
''','''    _unoffered[k] = (change: change, epoch: epoch);
''')
if m=='nocountcatch': rep('''      try {
        await sealedIn.countSent();
      } on KeysError catch (e) {''','''      try {
        await sealedIn.countSent();
      } on StateError catch (e) {''')
if m=='noupto': rep('      if (upTo != null && epoch >= upTo) {','      if (false) {')
if m=='nokeeprow': rep('''        final fresh = await history.keep(
          conversation: c.id,
          id: mid,
          time: time,
          due: due,
          record: kept.record,
        );''','''        const fresh = true;''')
if m=='notakencheck': rep('        if (history.marked(MarkKind.taken, blob)) {','        if (false) {')
if m=='nohandedcheck': rep('    if (_handed.contains(key) || history.marked(MarkKind.handed, handed)) {','    if (_handed.contains(key)) {')
if m=='nofreshcheck': rep('        if (!fresh) {\n          // Kept before','        if (false) {\n          // Kept before')
if m=='nopastdue': rep('        if (!due.isAfter(date)) {','        if (false) {')
if m=='noclamp': rep('final time = stored == null || !stored.isBefore(latest) ? date : stored;','final time = stored ?? date;')
if m=='nohiding': rep('      dueAfter: clock.hiding,\n','')
if m=='handonfirst': rep('            handOn = await _keep(c, e, seen, date);','            handOn = await _keep(c, e, seen, date);\n            handOn?.call();\n            handOn = null;')
if m=='takenafter': rep('''        await history.mark(MarkKind.taken, blob, date.add(limit));
        final r = await c.receive(e.bytes);''','''        final r = await c.receive(e.bytes);
        await history.mark(MarkKind.taken, blob, date.add(limit));''')
if m=='samesecond': rep('        final latest = date.add(const Duration(seconds: 1));','        final latest = date;')
if m=='nofinishsend': rep('    await history.finishSend(row);\n','')
if m=='nofirsttime': rep('      await _tookFirst(o, a.stored ?? a.date);','      await _tookFirst(o, null);')
if m=='phonefallback': rep('      await _tookFirst(o, a.stored ?? a.date);','      await _tookFirst(o, a.stored ?? mailbox.phoneClock());')
if m=='noresenddeliver': rep('''        await deliver(o);
        report({'event': 'resent', 'message-id': hexOf(q.id)});''','''        report({'event': 'resent', 'message-id': hexOf(q.id)});''')
if m=='noagecheck': rep('      if (q.due == null && !clock.mayResend(q, limit)) {','      if (false) {')
if m=='noprepareheld': rep('    _delivering.add(o._row!);\n','')
if m=='nodeliveringskip': rep('      if (_closed || _delivering.contains(q.row)) {','      if (_closed) {')
if m=='nocollectresend': rep('      unawaited(resendOutbox());\n','')
if m=='norowtick': rep("        if (m['out'] == true) {","        if (false) {")
if m=='noreseal': rep('      if (epoch != o.epoch || !_sameBytes(await c.confirmationTag(), o._tag)) {','      if (false) {')
"""


def mutate(m, s):
    ns = {"m": m, "s": s}

    def rep(o, n):
        assert ns["s"].count(o) == 1, (m, o)
        ns["s"] = ns["s"].replace(o, n)

    ns["rep"] = rep
    exec(CHAIN, ns)
    return ns["s"]


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    path = pathlib.Path("lib/src/client.dart")
    # The baseline must be the committed file. A run that died before its
    # finally left a mutation in place, and the next run read that as good:
    # every result stacked on a stale mutation (2026-12-16).
    if subprocess.run(["git", "diff", "--quiet", "--", str(path)]).returncode:
        sys.exit(f"{path} differs from git; restore it before a run")
    good = path.read_text()
    with open(out / "summary.txt", "a") as summary:
        try:
            for m in sys.argv[2:] or MUTATIONS:
                mutated = mutate(m, good)
                assert mutated != good, m
                path.write_text(mutated)
                # One test file at a time: under the load of parallel files a
                # timing-dependent test once decided a line (review 2026-12-13).
                try:
                    r = subprocess.run(["dart", "test", "-j", "1"],
                                       capture_output=True,
                                       text=True, timeout=600)
                except subprocess.TimeoutExpired as e:
                    text = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
                    (out / f"{m}.out").write_text(text)
                    print(f"{m}: timed out after 600 s (counts as failing)",
                          file=summary, flush=True)
                    continue
                (out / f"{m}.out").write_text(r.stdout + r.stderr)
                failing = sorted({l.split(": ", 1)[-1].replace(" [E]", "")
                                  for l in r.stdout.splitlines()
                                  if l.endswith("[E]")})
                print(f"{m}: {len(failing)} failing: {' | '.join(failing)}",
                      file=summary, flush=True)
        finally:
            path.write_text(good)


if __name__ == "__main__":
    main()
