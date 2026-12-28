#!/usr/bin/env python3
"""Removes each part of the D9 epoch fixes and of the D22 key changes from lib/src/client.dart in turn
and runs the whole client suite, to show every part has a test that fails
without it (docs/DECISIONS.md D9). Restores client.dart afterwards, even on
failure. Writes one result line per mutation to OUT/summary.txt as it goes,
and each run's output to OUT/<name>.out.

    python3 tool/epoch_mutations.py OUT_DIR [NAME ...]

With names, only those mutations run. A suite that runs past 2400 s is
stopped: the tests that failed before then are listed, and with none the
line says "inconclusive" (on a loaded machine the suite alone ran past the
old 600 s limit, measured 2026-12-28 at load 34, so a timeout proves
nothing by itself).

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
             "nodeliveringskip", "nocollectresend", "norowtick",
             # Fresh review 2026-12-27: store failures, the delivered tick
             # first, state kept across restarts, outbox rows held per send.
             "nostoreerror", "tickinhandon", "noloadstate", "nosaveticks",
             "nosaveready", "nosavewelcomes", "nosaveunoffered",
             "nosaveearly", "nodiscardcheck", "nodeliverwait",
             "noresendrecheck", "nohandlelock",
             # Second fresh review 2026-12-27.
             "nodrainrelease", "earlyforgotfirst", "noloadedearly",
             "nodiscardhold", "flushclearsfirst", "nostatewrap",
             "nofirstkept",
             # Third fresh review 2026-12-27.
             "earlyoverwrites", "nomergechain", "loadedearlythrows",
             "discardsavethrows",
             # Fourth fresh review 2026-12-27.
             "tickbeforekeep", "handeduntilcollect", "welcomeafteroffer",
             "welcomebeforetaken", "resendfiled", "filethrows",
             "unsentshowsfiled",
             # Fifth fresh review 2026-12-27.
             "closenowait", "messagebeforewelcome", "nounfiled",
             # Sixth fresh review 2026-12-27.
             "noretryhandon", "lasttickbeforesave", "unfiledhidden",
             "unmatchedwelcome",
             # Seventh fresh review 2026-12-27.
             "partialticks", "moveduplicate",
             # Eighth fresh review 2026-12-28.
             "collectnolock", "clockthrows", "notimeronkeep",
             # Tenth fresh review 2026-12-28.
             "nodatingonreading", "datingskipsonclose",
             # Eleventh fresh review 2026-12-28.
             "nobrokeoffretry", "nostatusmark", "flushnoagain",
             "startneedsserver",
             # Proof tests 2026-12-28.
             "sealbeforequeue", "nowake",
             # Twelfth fresh review 2026-12-28.
             "registeronlyincollect",
             # Thirteenth fresh review 2026-12-28.
             "registerbeforesave", "statusbyvalue", "noregisterreoffer",
             # Fourteenth fresh review 2026-12-28.
             "noregisterdrain", "earlytickaftermark",
             # Fifteenth fresh review 2026-12-28.
             "noearlyrevert", "deliveredafterread", "gatherbyvalue",
             # Sixteenth fresh review 2026-12-28.
             "nounnotedcheck", "unnotedremovedfirst", "rowbranchregather",
             "unnotednotkept",
             # Seventeenth fresh review 2026-12-28.
             "nothrownretry", "noorphandrop", "noopenaddguard",
             # Eighteenth fresh review 2026-12-28.
             "norelisten",
             # Nineteenth fresh review 2026-12-28.
             "listenatonce", "noresumerelisten", "nodropend",
             # Twenty-second fresh review 2026-12-28.
             "noforgecheck", "openalwaysdestroys", "startkeepshook",
             # Twenty-third fresh review 2026-12-28.
             "nosnapshotcheck", "anywelcomeepoch", "opendoubles",
             # Twenty-fourth fresh review 2026-12-28.
             "nosnapshotepoch", "noextraguard", "noopening",
             # Twenty-fifth fresh review 2026-12-28.
             "mergebeforecompare", "openingnorestore"]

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
      // Offered as this Device''','''    if (unoffered != null) {
      _unoffered.remove(k);
      // Offered as this Device''')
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
if m=='notag': rep('      } else if (epoch != o.epoch ||\n          !_sameBytes(await c.confirmationTag(), o._tag)) {','      } else if (epoch != o.epoch) {')
if m=='nochecked': rep('      if (!_checked.contains(k) ||','      if (')
if m=='nonewercheck': rep('''          _unoffered.containsKey(k) ||
          await mailbox.commitAfter(c.id, await c.epoch()) != null) {''','''          _unoffered.containsKey(k)) {''')
if m=='noconfirmoffer': rep('''        await _drain(c);
        await c.confirm();
        _offeredCommits.remove(k);
      } on MailboxError''','''        await _drain(c);
        _offeredCommits.remove(k);
      } on MailboxError''')
if m=='noapplyown': rep('        if (await _applyOwn(c, next)) {','        if (false) {')
if m=='applyownnotag': rep('    return _sameBytes(await c.confirmationTag(), theirs);','    return theirs.isNotEmpty;')
if m=='nodiscard': rep('          await c.discard();\n','')
if m=='openwelcomefirst':
    rep('''      change = await conversation.add([kp]);
      epoch = await conversation.epoch() + BigInt.one;''','''      change = await conversation.add([kp]);
      await mailbox.send(to: peer, label: Label.welcome, bytes: change.welcome!);
      epoch = await conversation.epoch() + BigInt.one;''')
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
if m=='notakenskip': rep('''    if (!_taken.add(e.id)) {
      await mailbox.acknowledge(e.id);
      return 0;
    }''','''    _taken.add(e.id);''')
if m=='notakenremove': rep('''      // The server went away mid-blob: leave it there for next time.
      _taken.remove(e.id);\n''','''      // The server went away mid-blob: leave it there for next time.\n''')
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
        // A message is claimed''','''      for (final e in _inWriteOrder(await mailbox.collect())) {
        // A message is claimed''')
if m=='collectnolock': rep('''            : await _locked(k, () => _collectOne(e, locked: true));''','''            : await _collectOne(e);''')
if m=='nodeferapply': rep('''      try {
        await _drain(c);
        await c.confirm();
        _offeredCommits.remove(k);
      } on MailboxError catch (e) {''','''      try {
        await _drain(c);
        await c.confirm();
        _offeredCommits.remove(k);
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
if m=='nosendstaken': rep('''    await _register();
    await _sendsTaken(k);
''','''    await _register();
''')
if m=='nocountcatch': rep('''      try {
        await sealedIn.countSent();
      } on KeysError catch (e) {''','''      try {
        await sealedIn.countSent();
      } on StateError catch (e) {''')
if m=='noupto': rep('      if (upTo != null && epoch >= upTo) {','      if (false) {')
if m=='nokeeprow': rep('''        final fresh = await _stored(
          () => history.keep(
            conversation: c.id,
            id: mid,
            time: time,
            due: due,
            record: kept.record,
          ),
        );''','''        const fresh = true;''')
if m=='notakencheck': rep('    if (await _stored(() => history.marked(MarkKind.taken, blob))) {','    if (false) {')
if m=='nohandedcheck': rep('''        (_handed.contains(key) ||
            await _stored(() => history.marked(MarkKind.handed, handed)))) {''','''        _handed.contains(key)) {''')
if m=='nofreshcheck': rep('        if (!handOn) {\n          // Kept before','        if (false) {\n          // Kept before')
if m=='nopastdue': rep('        if (!due.isAfter(date)) {','        if (false) {')
if m=='noclamp': rep('final time = stored == null || !stored.isBefore(latest) ? date : stored;','final time = stored ?? date;')
if m=='nohiding': rep('      dueAfter: clock.hiding,\n','')
if m=='handonfirst': rep('        handOn = await _keep(c, e, seen, date);','        handOn = await _keep(c, e, seen, date);\n        handOn?.call();\n        handOn = null;')
if m=='takenafter': rep('''    await _stored(
      () => history.mark(MarkKind.taken, blob, date.add(limit)),
    );
    final r = await c.receive(e.bytes);''','''    final r = await c.receive(e.bytes);
    await _stored(
      () => history.mark(MarkKind.taken, blob, date.add(limit)),
    );''')
if m=='samesecond': rep('        final latest = date.add(const Duration(seconds: 1));','        final latest = date;')
if m=='nofinishsend': rep('      await _stored(() => history.finishSend(row, id));\n','')
if m=='nofirsttime': rep('      _tookFirst(o, a.stored ?? a.date);','      _tookFirst(o, null);')
if m=='phonefallback': rep('      _tookFirst(o, a.stored ?? a.date);','      _tookFirst(o, a.stored ?? mailbox.phoneClock());')
if m=='noresenddeliver': rep('''        await _deliverRow(q.row, o);
        report({'event': 'resent', 'message-id': hexOf(q.id)});''','''        report({'event': 'resent', 'message-id': hexOf(q.id)});''')
if m=='noagecheck': rep('      if (!clock.mayResend(q, limit)) {','      if (false) {')
if m=='noprepareheld': rep('    _prepared.add(hexOf(o.messageId));\n','')
if m=='nodeliveringskip': rep('''      if (_closed || _delivering.containsKey(id) || _prepared.contains(id)) {''','''      if (_closed) {''')
if m=='nocollectresend': rep('      unawaited(resendOutbox());\n','')
if m=='norowtick': rep("        if (m['out'] == true) {","        if (false) {")
if m=='nostoreerror': rep('''    } on KeysError catch (e) {
      throw StoreError(e.message);
    }
  }

  /// A blob this phone''','''    } on KeysError {
      rethrow;
    }
  }

  /// A blob this phone''')
if m=='tickinhandon':
    rep('''        if (!seen) {
          await _stored(
            () => _queueTicks(c, [
              (messageId: mid, status: Status.delivered.code),
            ]),
          );
        }
''','')
    rep('''              inReplyTo: content.inReplyTo,
            ),
          );
        };''','''              inReplyTo: content.inReplyTo,
            ),
          );
          _queueTicks(c, [(messageId: mid, status: Status.delivered.code)]);
        };''')
if m=='noloadstate': rep('    client._loadState();\n','')
if m=='nosaveticks': rep('''      'ticks': {
        for (final MapEntry(:key, :value) in _pendingTicks.entries)''','''      'ticks': {
        for (final MapEntry(:key, :value) in const <String, List<PerMessageStatus>>{}.entries)''')
if m=='nosaveready': rep('''        for (final MapEntry(:key, :value) in _readyReports.entries)
          key: {''','''        for (final MapEntry(:key, :value) in _readyReports.entries)
          if (false) key: {''')
if m=='nosavewelcomes': rep('''        for (final MapEntry(:key, :value) in _unwelcomed.entries)
          key:''','''        for (final MapEntry(:key, :value) in _unwelcomed.entries)
          if (false) key:''')
if m=='nosaveunoffered': rep('''        for (final MapEntry(:key, :value) in _unoffered.entries)
          key: {''','''        for (final MapEntry(:key, :value) in _unoffered.entries)
          if (false) key: {''')
if m=='nosaveearly': rep("      'early': _earlyTicks,\n","")
if m=='nodiscardcheck': rep('''    if (_delivering.containsKey(id) ||
        _prepared.contains(id) ||''','''    if (false ||''')
if m=='nodeliverwait': rep('''      await running.then((_) {}, onError: (_) {});''','''      break;''')
if m=='noresendrecheck': rep('''      // Discarded meanwhile, or sent by another path.
      if (!history.outbox().any(''','''      // Discarded meanwhile, or sent by another path.
      if (false && !history.outbox().any(''')
if m=='nohandlelock': rep('await _locked(conversationKey(id), () => _handleMessage(e, id));','await _handleMessage(e, id);')
if m=='nodrainrelease': rep('''        _taken.remove(e.id);
        rethrow;
      } on KeysError catch (err) {''','''        rethrow;
      } on KeysError catch (err) {''')
if m=='earlyforgotfirst':
    rep('''    final early = _earlyTicks[hex];
    if (early == null) {''','''    final early = _earlyTicks.remove(hex);
    _saveState();
    if (early == null) {''')
if m=='noloadedearly': rep('    await client._writeLoadedEarly();\n','')
if m=='nodiscardhold': rep('''    final done = Completer<void>();
    _delivering[id] = done.future;
    try {
      await history.dropQueued''','''    final done = Completer<void>();
    try {
      await history.dropQueued''')
if m=='flushclearsfirst':
    rep('''          final entries = List.of(_pendingTicks[k]!);
          ready = (''','''          final entries = List.of(_pendingTicks[k]!);
          _pendingTicks[k]!.clear();
          _saveState();
          ready = (''')
    rep('''          queued.removeRange(0, min(entries.length, queued.length));''','''          queued.removeRange(0, min(0, queued.length));''')
if m=='nostatewrap': rep('''    } on KeysError catch (e) {
      throw StoreError(e.message);
    }
  }

  /// Reads what''','''    } on StoreError {
      rethrow;
    }
  }

  /// Reads what''')
if m=='nofirstkept': rep('''            .._sentAt = _firstTimes[hexOf(q.id)]''','''            .._sentAt = null''')
if m=='earlyoverwrites': rep('(now) => {...early, ...now}','(now) => {...now, ...early}')
if m=='nomergechain': rep('''    final next = _tickWrites.then((_) async {
      final row = history.findId(id);
      if (row == null) {''','''    final next = Future.value().then((_) async {
      final row = history.findId(id);
      if (row == null) {''')
if m=='loadedearlythrows': rep('''      } on MailboxError catch (e) {
        // The store: kept, and tried at the next start.''','''      } on StateError catch (e) {
        // The store: kept, and tried at the next start.''')
if m=='discardsavethrows': rep('''        } on MailboxError catch (e) {
          // The message is gone;''','''        } on StateError catch (e) {
          // The message is gone;''')
if m=='tickbeforekeep':
    rep('''        if (!seen) {
          await _stored(
            () => _queueTicks(c, [
              (messageId: mid, status: Status.delivered.code),
            ]),
          );
        }
        // Kept a further limit''','''        // Kept a further limit''')
    rep('''        final fresh = await _stored(
          () => history.keep(
            conversation: c.id,''','''        await _stored(
          () => _queueTicks(c, [
            (messageId: mid, status: Status.delivered.code),
          ]),
        );
        final fresh = await _stored(
          () => history.keep(
            conversation: c.id,''')
if m=='handeduntilcollect': rep('history.mark(MarkKind.handed, handed, due.add(limit))','history.mark(MarkKind.handed, handed, until)')
if m=='welcomeafteroffer':
    rep('''    _unwelcomed[k] = (peer: peer, welcome: change.welcome!);
    final bool accepted;''','''    final bool accepted;''')
    rep('''    _conversations[k] = conversation;
    // Kept until it goes:''','''    _conversations[k] = conversation;
    _unwelcomed[k] = (peer: peer, welcome: change.welcome!);
    _saveState();
    // Kept until it goes:''')
if m=='welcomebeforetaken': rep('''    if (w == null || _unoffered.containsKey(k)) {''','''    if (w == null) {''')
if m=='resendfiled': rep('''      if (_sentToAll(q)) {
        await _fileSent(q.row, q.id, q.time ?? _unfiled[id]!);
        continue;
      }''','''      if (_sentToAll(q)) {}''')
if m=='filethrows': rep('''    } on MailboxError catch (e) {
      // Noted in the client's state too''','''    } on StateError catch (e) {
      // Noted in the client's state too''')
if m=='unsentshowsfiled': rep('''      if (_sameBytes(q.conversation, conversation) && !_sentToAll(q))''','''      if (_sameBytes(q.conversation, conversation))''')
if m=='closenowait': rep('''    for (final s in sends) {
      await s.then((_) {}, onError: (_) {});
    }''','''    for (final s in sends) {
      s.ignore();
    }''')
if m=='messagebeforewelcome': rep('''      if (_unwelcomed.containsKey(k)) {
        await _sendWelcome(k);
      }
      if (_unwelcomed.containsKey(k)) {
        throw MailboxError('the welcome for $k has not gone yet');
      }''','')
if m=='nounfiled': rep('''      _unfiled[hex] = time;
      try {''','''      try {''')
if m=='noretryhandon': rep('''        final handOn = fresh || _keptToHandOn.contains(key);''','''        final handOn = fresh;''')
if m=='lasttickbeforesave': rep('''      if (_lastTick[tk] == t.status || (!_lastTick.containsKey(tk) && last)) {
        continue;
      }''','''      if (_lastTick[tk] == t.status || (!_lastTick.containsKey(tk) && last)) {
        continue;
      }
      _lastTick[tk] = t.status;''')
if m=='unfiledhidden': rep('''    if (waiting.isEmpty) {''','''    if (waiting.isEmpty || true) {''')
if m=='unmatchedwelcome': rep('''        } on WelcomeUnmatched catch (err) {''','''        } on StateError catch (err) {''')
if m=='partialticks': rep('''        final changed = _ticksToHandOn[key] ??= [];
        await _stored(
          () => _recordTicks(c, who, entries, changed, date, key),
        );''','''        final changed = _ticksToHandOn[key] ??= [];
        final part = <PerMessageStatus>[];
        await _stored(
          () => _recordTicks(c, who, entries, part, date, key),
        );
        changed.addAll(part);''')
if m=='moveduplicate': rep('''            _sentToAll(q) &&
            history.findId(q.id) == null)''','''            _sentToAll(q))''')
if m=='clockthrows': rep('''    } on KeysError catch (e) {
      // Taken, but not saved''','''    } on StateError catch (e) {
      // Taken, but not saved''')
if m=='notimeronkeep': rep('''          // 2026-12-27: set only on a reading, which came before it).
          _setPurgeTimer();''','''          // 2026-12-27: set only on a reading, which came before it).''')
if m=='nodatingonreading': rep('''            await history.dateQueued(row, id, written);''','''            row + id.length + written.second;''')
if m=='datingskipsonclose': rep('''        .then((_) async {
          // Runs even if close() has begun''','''        .then((_) async {
          if (_closed) {
            return;
          }
          // Runs even if close() has begun''')
if m=='nobrokeoffretry':
    rep('''          if (_brokeOff) {
            _retryCollect();
          }''','')
    rep('''          _again = false;
          _retryCollect();
          return handled;''','''          _again = false;
          return handled;''')
if m=='nostatusmark': rep('''      if (_lastTick[tk] == t.status || (!_lastTick.containsKey(tk) && last)) {''','''      if (_lastTick[tk] == t.status) {''')
if m=='flushnoagain': rep('''      if (!ok || ticksWaiting == 0 || _closed || _refused) {
        return ok && ticksWaiting == 0;
      }''','''      return ok;''')
if m=='startneedsserver': rep('''    } on MailboxError catch (e) {
      client.report({'event': 'register-deferred', 'error': e.message});
    }''','''    }''')
if m=='sealbeforequeue': rep('''      textType,
      Uint8List.fromList(utf8.encode(text)),
      seal: false,
    );''','''      textType,
      Uint8List.fromList(utf8.encode(text)),
    );''')
if m=='nowake': rep('''  Future<void> wake() => _purgeIfDue();''','''  Future<void> wake() async {}''')
if m=='registeronlyincollect':
    rep('''  Future<void> _listenNow() async {
    if (_closed) {
      return;
    }
    await _register();''','''  Future<void> _listenNow() async {
    if (_closed) {
      return;
    }''')
    rep('''  Future<void> _deliverNow(Outgoing o) async {
    await _register();''','''  Future<void> _deliverNow(Outgoing o) async {''')
if m=='registerbeforesave':
    rep('''    final k = conversationKey(c.id);
    _unoffered[k] = (change: change, epoch: epoch);
    _offeredCommits[k] = change.commit;
    _saveState();''','''    await _register();
    final k = conversationKey(c.id);
    _unoffered[k] = (change: change, epoch: epoch);
    _offeredCommits[k] = change.commit;
    _saveState();''')
if m=='statusbyvalue':
    rep('''      final last =
          n > 0 &&''','''      final last =
          history.marked(MarkKind.status, markOf('=${t.status}')) ||''')
    rep('''      await history.mark(MarkKind.status, markOf('#$n=${t.status}'), until);''','''      await history.mark(MarkKind.status, markOf('#$n=${t.status}'), until);
      await history.mark(MarkKind.status, markOf('=${t.status}'), until);''')
if m=='noregisterreoffer':
    rep('''      // "register() first" on the next refreshKeys).
      await _register();''','''      // "register() first" on the next refreshKeys).''')
if m=='noregisterdrain': rep('''    // measured: "register() first" after an offline start).
    await _register();''','''    // measured: "register() first" after an offline start).''')
if m=='earlytickaftermark': rep('''        // measured: ticks gave [1], not [1, 2]).
        if (gathered.add(i)) {''','''        // measured: ticks gave [1], not [1, 2]).
        if (false && gathered.add(i)) {''')
if m=='noearlyrevert': rep('''          if (had == null) {
            _earlyTicks[hex]!.remove(name);''','''          if (false) {
            _earlyTicks[hex]!.remove(name);''')
if m=='deliveredafterread': rep('''        if (!seen) {''','''        if (!seen || true) {''')
if m=='gatherbyvalue': rep('''    final gathered = _ticksGathered[key] ??= {};
    for (final (i, t) in entries.indexed) {''','''    final gathered = <String>{};
    for (final (_, t) in entries.indexed) {
      final i = '${hexOf(t.messageId)}:${t.status}';''')
if m=='nounnotedcheck': rep('''            _readUnnoted.containsKey(hexOf(mid)) ||''','')
if m=='unnotedremovedfirst': rep('''    for (final id in messageIds) {
      _readUnnoted[hexOf(id)] = k;
    }''','''    for (final id in messageIds) {
      _readUnnoted.remove(hexOf(id));
    }''')
if m=='rowbranchregather': rep('''          if (gathered.contains(i) || ticks[name] == t.status) {''','''          if (ticks[name] == t.status) {''')
if m=='unnotednotkept': rep('''      'read': _readUnnoted,''','''      'read': <String, String>{},''')
if m=='nothrownretry': rep('''      if (_again) {
        _again = false;
        _brokeOff = true;
        _retryCollect();
      }
      rethrow;''','''      rethrow;''')
if m=='noorphandrop': rep('''          if (epoch == BigInt.zero) {
            // An open() the app died in''','''          if (false) {
            // An open() the app died in''')
if m=='noopenaddguard': rep('''      // failure here left a conversation of one in the key store).
      await conversation.destroy();''','''      // failure here left a conversation of one in the key store).''')
if m=='norelisten': rep('''        unawaited(mailbox.endWakeups(w));
        _relisten();''','''        unawaited(mailbox.endWakeups(w));''')
if m=='listenatonce': rep('''    final next = _listening.then((_) => _listenNow());''','''    final next = _listenNow();''')
if m=='noresumerelisten': rep('''    if (_wantWakeups && _wakeup == null) {
      _relisten();
    }''','')
if m=='nodropend': rep('''        unawaited(mailbox.endWakeups(w));
        _relisten();''','''        _relisten();''')
if m=='noforgecheck': rep('''          forged = await _differsFromServer(c);''','''          forged = null;''')
if m=='openalwaysdestroys': rep('''      if (!posted) {
        // Failed before''','''      if (true) {
        // Failed before''')
if m=='startkeepshook': rep('''      mailbox.onReading = before;
      client''','''      client''')
if m=='nosnapshotcheck': rep('''      keys.checkSnapshot(
        snapshot,
        id: stale.id,
        trusted: trusted,
        epoch: epoch,
      );''','''      if (trusted.isEmpty) {
        throw const KeysError('never');
      }''')
if m=='anywelcomeepoch': rep('''    if (epoch > BigInt.one) {''','''    if (false) {''')
if m=='opendoubles': rep('''      if (value != peer) {
        continue;
      }''','''      if (value.isNotEmpty) {
        continue;
      }''')
if m=='nosnapshotepoch': rep('''        trusted: trusted,
        epoch: epoch,
      );''','''        trusted: trusted,
        epoch: null,
      );''')
if m=='noextraguard': rep('''      if (newest.extra.isEmpty) {''','''      if (newest.extra.isEmpty && newest.extra.length > 1) {''')
if m=='noopening': rep('''      _opening[k] = peer;''','''''')
if m=='mergebeforecompare': rep('''    if (mine == null || !_sameBytes(mine, held.bytes)) {''','''    if (mine == null) {''')
if m=='openingnorestore': rep('''    } on Object {
      _opening[key] = peer;
      rethrow;
    }''','''    } on Object {
      rethrow;
    }''')
if m=='noreseal': rep('      } else if (epoch != o.epoch ||\n          !_sameBytes(await c.confirmationTag(), o._tag)) {','      } else if (false) {')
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
                                       text=True, timeout=2400)
                except subprocess.TimeoutExpired as e:
                    text = e.stdout.decode() if isinstance(e.stdout, bytes) else (e.stdout or "")
                    (out / f"{m}.out").write_text(text)
                    failing = sorted({l.split(": ", 1)[-1].replace(" [E]", "")
                                      for l in text.splitlines()
                                      if l.endswith("[E]")})
                    if failing:
                        print(f"{m}: {len(failing)} failing (then timed out "
                              f"after 2400 s): {' | '.join(failing)}",
                              file=summary, flush=True)
                    else:
                        print(f"{m}: inconclusive: timed out after 2400 s "
                              "with no test failed yet",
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
