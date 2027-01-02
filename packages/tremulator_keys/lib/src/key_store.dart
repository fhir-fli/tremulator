import 'dart:math';
import 'dart:typed_data';

import 'package:openmls/openmls.dart';
import 'package:openmls/openmls.dart' as openmls show keyPackageLifetime;

import 'package:tremulator_keys/src/age_store.dart';
import 'package:tremulator_keys/src/age_store_io.dart'
    if (dart.library.js_interop) 'package:tremulator_keys/src/age_store_web.dart';
import 'package:tremulator_keys/src/conversation.dart';
import 'package:tremulator_keys/src/errors.dart';
import 'package:tremulator_keys/src/identity.dart';
import 'package:tremulator_keys/src/mls_message.dart';

/// How long a key package is good for. RFC 9420 section 7.2 has the
/// application define the longest lifetime it accepts; 90 days is a
/// derived choice, not a measured one, chosen so a stock refilled monthly
/// never runs stale.
const Duration keyPackageLifetime = Duration(days: 90);

/// The capabilities every key package and leaf advertises: only the one cipher
/// suite. The library otherwise lists ten experimental post-quantum suites
/// (openmls 3.2.1 README, "What your peers see", read 2026-10-06). Versions,
/// proposals, extensions and credentials are left empty, which the library
/// maps to its defaults (`rust/src/api/types.rs`, `capabilities_to_native`).
/// RFC 9420 section 7.2, read verbatim from rfc9420.txt (rfc-editor.org,
/// 2026-10-06): the default proposal and extension types "are considered
/// "default" and MUST NOT be listed".
final MlsCapabilities ourCapabilities = MlsCapabilities(
  versions: Uint16List(0),
  ciphersuites: Uint16List.fromList([suiteValue]),
  extensions: Uint16List(0),
  proposals: Uint16List(0),
  credentials: Uint16List(0),
);

/// What rejoining produced: the conversation, now in step, and the commit
/// everyone else must receive.
class Rejoined {
  /// Bundles both.
  const Rejoined({required this.conversation, required this.commit});

  /// The conversation, at the new epoch.
  final Conversation conversation;

  /// Send to every member through the server.
  final Uint8List commit;
}

/// One phone's whole key state: an encrypted database on disk, opened with a
/// key the app keeps in secure storage, and the phone's [Identity].
class KeyStore {
  KeyStore._(this._engine, this.identity, this._ages, this.now);

  final MlsEngine _engine;

  /// How old this phone's own key is in each conversation (see
  /// [Conversation.keyAge]).
  final AgeStore _ages;

  /// The clock the key ages are kept by, in UTC. A test can give its own.
  final DateTime Function() now;

  /// Who this phone signs as.
  final Identity identity;

  /// Opens (or creates) the database at [dbPath] with the 32-byte
  /// [storageKey]. Use `:memory:` for tests. Beside it, `<dbPath>.ages`
  /// holds how old this phone's own key is in each conversation, encrypted
  /// under the same [storageKey] (DECISIONS.md D22). [now] is the clock
  /// those ages are kept by; by default the phone's, in UTC.
  static Future<KeyStore> open({
    required String dbPath,
    required Uint8List storageKey,
    required Identity identity,
    DateTime Function()? now,
  }) async {
    if (storageKey.length != 32) {
      throw const KeysError('storageKey must be 32 bytes');
    }
    final clock = now ?? () => DateTime.now().toUtc();
    final ages = openAgeStore(dbPath: dbPath, storageKey: storageKey);
    MlsEngine? engine;
    try {
      await Openmls.init();
      final created = await guarded(
        () => MlsEngine.create(dbPath: dbPath, encryptionKey: storageKey),
      );
      engine = created;
      // A key package unused past its lifetime is refused by anyone who
      // takes it (RFC 9420 section 10.1, by the lifetime check of section
      // 7.3), so its age is no longer needed.
      ages.forgetPackagesBefore(clock().subtract(keyPackageLifetime));
      // The list and openmls's database are two files, written one after
      // the other: a kill between them can leave a conversation listed
      // that openmls does not hold (a destroy cut short, or a join or
      // start cut short after the list noted it). Such a one is dropped
      // from the list (nineteenth fresh review 2026-12-28, measured: it
      // failed every catch-up for good).
      for (final id in ages.conversations()) {
        try {
          await created.groupEpoch(groupIdBytes: id);
        } on Object catch (e) {
          // Any other failure is that conversation's alone, and stays for
          // its catch-up to report: one unreadable group must not stop the
          // store opening (twentieth fresh review 2026-12-28).
          if (isNoGroup(e)) {
            ages.forget(id);
          }
        }
      }
      return KeyStore._(created, identity, ages, clock);
    } on Object {
      // Nothing opened here outlives a failed open.
      ages.close();
      if (engine != null) {
        await guarded(engine.close);
      }
      rethrow;
    }
  }

  /// Whether [close] has been called.
  bool get isClosed => _engine.isClosed();

  /// Releases the database and wipes the key from memory. Call on lock or
  /// background; [open] again on unlock.
  Future<void> close() async {
    _ages.close();
    await guarded(_engine.close);
  }

  /// A fresh key package to publish, as an MLSMessage of kind
  /// mls_key_package (RFC 9420 section 6). Single use, unless [lastResort],
  /// which the server hands out only when the stock is empty.
  Future<Uint8List> makeKeyPackage({bool lastResort = false}) =>
      guarded(() async {
        final r = await _engine.createKeyPackageWithOptions(
          ciphersuite: suite,
          signerBytes: identity.secret,
          credentialIdentity: identity.credentialIdentity,
          signerPublicKey: identity.publicKey,
          options: KeyPackageOptions(
            lifetimeSeconds: BigInt.from(keyPackageLifetime.inSeconds),
            lastResort: lastResort,
            capabilities: ourCapabilities,
          ),
        );
        // Its leaf key becomes this phone's key in the conversation it
        // joins with it, so that key's age starts now (Conversation.keyAge).
        _ages.notePackage(leafKeyOfPackage(r.keyPackageBytes), now());
        return wrapKeyPackage(r.keyPackageBytes);
      });

  /// Whether [keyPackage], one waiting on the server for others to take, is
  /// this store's own and has a third of its [keyPackageLifetime] left: one
  /// with less is replaced before anybody is refused it. Nor one made later
  /// than now, by a phone clock since put back: it is not valid yet (K2,
  /// forty-sixth fresh review 2027-01-01, measured).
  Future<bool> packageFresh(Uint8List keyPackage) async {
    final DateTime? made;
    try {
      made = _ages.packageMade(leafKeyOfPackage(unwrapKeyPackage(keyPackage)));
    } on BytesRefused {
      return false;
    }
    return made != null &&
        !made.isAfter(now()) &&
        now().difference(made) < keyPackageLifetime * (2 / 3);
  }

  /// Whether [keyPackage] can be added: the library reads its lifetime only
  /// out of one that passes its checks, its signatures and the lifetime
  /// itself, by this phone's clock, among them (openmls 3.3.0,
  /// `keyPackageLifetime`; RFC 9420 section 10.1). Writes nothing.
  bool packageStands(Uint8List keyPackage) {
    try {
      openmls.keyPackageLifetime(keyPackageBytes: unwrapKeyPackage(keyPackage));
      return true;
    } on Object {
      // The library throws plain strings; whatever it says, [Conversation.add]
      // would say the same.
      return false;
    }
  }

  /// Starts a conversation with only this phone in it. Add others with
  /// [Conversation.add].
  Future<Conversation> start({Uint8List? id}) =>
      _oneAtATime(() => _start(id: id));

  /// [start], [join] and [drop] one at a time: each lists and writes in
  /// two steps, and a drop between the two steps of a start of the same
  /// id left a group nothing lists (K1, thirty-seventh fresh review
  /// 2026-12-30, measured: 20 rounds of 20).
  Future<void> _last = Future<void>.value();
  Future<T> _oneAtATime<T>(Future<T> Function() step) {
    final done = _last.then((_) => step());
    _last = done.then<void>((_) {}, onError: (Object _) {});
    return done;
  }

  Future<Conversation> _start({Uint8List? id}) => guarded(() async {
    // Listed before openmls writes the group, so a kill between the two
    // leaves a listed id with no group, which [open] drops, never a group
    // nothing lists (nineteenth fresh review 2026-12-28). 16 random bytes,
    // as openmls makes one when given none.
    final groupId = id ?? _randomId();
    // openmls replaces a group already held under the id without a word
    // (twentieth fresh review 2026-12-28, measured).
    if (_ages.conversations().any((x) => _same(x, groupId)) ||
        await holds(groupId)) {
      throw const KeysError('a conversation with that id is already held');
    }
    _ages.noteConversation(groupId);
    try {
      await _engine.createGroupWithBuilder(
        config: _config(),
        signerBytes: identity.secret,
        credentialIdentity: identity.credentialIdentity,
        signerPublicKey: identity.publicKey,
        groupId: groupId,
        capabilities: ourCapabilities,
      );
    } on Object {
      _ages.forget(groupId);
      rethrow;
    }
    final c = conversation(groupId);
    await c.keyAge();
    return c;
  });

  /// Whether openmls holds conversation [groupId]. The list
  /// ([conversations]) can name one it does not: a destroy whose second
  /// step failed leaves it listed until the store is next opened.
  Future<bool> holds(Uint8List groupId) => guarded(() async {
    try {
      await _engine.groupEpoch(groupIdBytes: groupId);
      return true;
    } on Object catch (e) {
      if (isNoGroup(e)) {
        return false;
      }
      rethrow;
    }
  });

  /// Destroys whatever is held or listed under [id], and does nothing if
  /// nothing is. Safe to repeat: a [Conversation.destroy] that failed
  /// between its two steps left the id listed with no group, and [start]
  /// then refused the id until the store was next opened (thirty-sixth
  /// fresh review 2026-12-30: with ids worked out from the two phones,
  /// that id is the one the next open needs).
  Future<void> drop(Uint8List id) => _oneAtATime(
    () => guarded(() async {
      if (await holds(id)) {
        await _engine.deleteGroup(groupIdBytes: id);
      }
      _ages.forget(id);
    }),
  );

  /// The id of the conversation a [welcome] invites this phone into, read
  /// without joining: nothing is written and no key package is spent
  /// (openmls inspectWelcome).
  /// Throws [WelcomeUnmatched] for a welcome to no key package this phone
  /// holds.
  Future<Uint8List> inspect(Uint8List welcome) =>
      guardedBytes(refusedWelcome, () async {
        try {
          return (await _engine.inspectWelcome(
            config: _config(),
            welcomeBytes: welcome,
          )).groupId;
        } on Object catch (e) {
          if (_unmatched(e)) {
            throw WelcomeUnmatched('$e');
          }
          rethrow;
        }
      });

  static Uint8List _randomId() {
    final r = Random.secure();
    return Uint8List.fromList([for (var i = 0; i < 16; i++) r.nextInt(256)]);
  }

  /// A member's key is not refused for its lifetime when this phone joins.
  /// RFC 9420 section 7.3 (read 2027-01-01) has whoever adds a key check it,
  /// which [Conversation.add] does; for the tree of a group being joined it
  /// recommends the check and says it is not mandatory, since a key may run
  /// out between the sending and the receiving. Checked there, by this
  /// phone's clock, an honest invitation was deleted with nothing shown on a
  /// phone two hours wrong, or back after 90 days (C1, L1, fifty-fifth fresh
  /// review 2027-01-01, measured).
  static const _anyLifetime = true;

  /// Joins the conversation a [welcome] invites this phone into.
  /// Throws [WelcomeUnmatched] for a welcome to no key package this phone
  /// holds.
  /// Throws [WelcomeForHeld] for a welcome into a conversation it holds.
  Future<Conversation> join(Uint8List welcome) =>
      _oneAtATime(() => _join(welcome));

  Future<Conversation> _join(Uint8List welcome) =>
      guardedBytes(refusedWelcome, () async {
        // Listed before openmls joins, as in [start]: a kill after the join
        // and before the list lost the conversation for good, its key package
        // spent (nineteenth fresh review 2026-12-28, measured). The welcome
        // read first for the id writes nothing (openmls inspectWelcome).
        final Uint8List groupId;
        try {
          groupId = (await _engine.inspectWelcome(
            config: _config(),
            welcomeBytes: welcome,
          )).groupId;
        } on Object catch (e) {
          if (_unmatched(e)) {
            throw WelcomeUnmatched('$e');
          }
          rethrow;
        }
        if (await holds(groupId)) {
          throw WelcomeForHeld(
            'a welcome into a conversation this phone already holds',
            id: groupId,
          );
        }
        final listed = _ages.conversations().any((x) => _same(x, groupId));
        if (!listed) {
          _ages.noteConversation(groupId);
        }
        final JoinGroupResult r;
        try {
          r = await _engine.joinGroupFromWelcomeWithOptions(
            config: _config(),
            welcomeBytes: welcome,
            signerBytes: identity.secret,
            skipLifetimeValidation: _anyLifetime,
          );
        } on Object catch (e) {
          if (!listed) {
            _ages.forget(groupId);
          }
          if (_unmatched(e)) {
            throw WelcomeUnmatched('$e');
          }
          rethrow;
        }
        final c = conversation(r.groupId);
        await c.keyAge();
        return c;
      });

  /// openmls's text for WelcomeError::NoMatchingKeyPackage; pinned by
  /// key_store_test.dart ("a welcome used twice").
  static bool _unmatched(Object e) => '$e'.contains('No matching key package');

  static bool _same(Uint8List a, Uint8List b) {
    if (a.length != b.length) {
      return false;
    }
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) {
        return false;
      }
    }
    return true;
  }

  /// Rejoins a conversation this phone has fallen out of step with, from the
  /// newest [Snapshot] another member published (RFC 9420 section 12.4.3.2,
  /// external commit). Destroy the stale local state first with
  /// [Conversation.destroy].
  ///
  /// [trusted] holds the signature keys of the members the stale state
  /// held: the snapshot must be signed by one of them (RFC 9420 section
  /// 12.4.3: the signer is the leaf at index `signer`), or [RejoinRefused]
  /// is thrown before anything is written.
  Future<Rejoined> rejoin(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
  }) => guardedBytes(refusedGroupInfo, () async {
    checkSnapshot(snapshot, id: id, trusted: trusted);
    // Listed before openmls writes, as in [start] (nineteenth fresh
    // review 2026-12-28).
    _ages.noteConversation(id);
    final ExternalJoinResult r;
    try {
      r = await _engine.joinGroupExternalCommitV2(
        config: _config(),
        groupInfoBytes: snapshot.groupInfo,
        signerBytes: identity.secret,
        credentialIdentity: identity.credentialIdentity,
        signerPublicKey: identity.publicKey,
        skipLifetimeValidation: _anyLifetime,
      );
    } on Object {
      _ages.forget(id);
      rethrow;
    }
    final c = conversation(id);
    await c.keyAge();
    return Rejoined(conversation: c, commit: r.commit);
  });

  /// Throws unless [snapshot] can be rejoined from in place of conversation
  /// [id], whose members' signature keys are [trusted]: it is of [id]
  /// (twentieth fresh review 2026-12-28: a snapshot of another one
  /// replaced that one) and signed by one of them ([RejoinRefused];
  /// twenty-third: one anybody posted moved the conversation into their
  /// group). Writes nothing: called before the stale state is destroyed,
  /// a refusal leaves it as it was.
  ///
  /// With [epoch], the snapshot must also be of that epoch: the one the
  /// commit beside it leads to. A member's old snapshot, posted again
  /// beside a later commit, passed, and every member rejoined into an
  /// epoch the server could not take (twenty-fourth fresh review
  /// 2026-12-28, measured: messages stopped for good).
  void checkSnapshot(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
    BigInt? epoch,
  }) {
    if (!_same(groupIdOf(snapshot.groupInfo), id)) {
      throw const BytesRefused('the snapshot is of another conversation');
    }
    if (epoch != null && epochOf(snapshot.groupInfo) != epoch) {
      throw const RejoinRefused(
        'the snapshot is of another epoch than its commit',
      );
    }
    final signer = signerKeyOf(snapshot.groupInfo);
    if (!trusted.any((t) => _same(t, signer))) {
      throw const RejoinRefused(
        'the snapshot is signed by no member this phone knew',
      );
    }
  }

  /// [checkSnapshot], then whether openmls itself would rejoin from
  /// [snapshot]: an external join is tried in a throwaway in-memory engine,
  /// which verifies the GroupInfo's signature with the signer's leaf key
  /// and the ratchet tree it carries (RFC 9420 section 12.4.3: "Verify the
  /// signature on the GroupInfo object"), and writes nothing of this
  /// phone's. Call it before destroying a stale conversation: checks on
  /// the snapshot's fields alone pass a member's real snapshot with a field
  /// changed and its signature broken, and the conversation was then
  /// destroyed on every phone before openmls refused it (thirty-first
  /// fresh review 2026-12-28, measured). A snapshot that fails is
  /// [RejoinRefused].
  Future<void> verifySnapshot(
    Snapshot snapshot, {
    required Uint8List id,
    required List<Uint8List> trusted,
    BigInt? epoch,
  }) async {
    checkSnapshot(snapshot, id: id, trusted: trusted, epoch: epoch);
    final rng = Random.secure();
    final trial = await MlsEngine.create(
      dbPath: ':memory:',
      encryptionKey: Uint8List.fromList(
        List.generate(32, (_) => rng.nextInt(256)),
      ),
    );
    try {
      await trial.joinGroupExternalCommitV2(
        config: _config(),
        groupInfoBytes: snapshot.groupInfo,
        signerBytes: identity.secret,
        credentialIdentity: identity.credentialIdentity,
        signerPublicKey: identity.publicKey,
        skipLifetimeValidation: _anyLifetime,
      );
    } on Object catch (e) {
      throw RejoinRefused('the snapshot does not verify: $e');
    } finally {
      await trial.close();
    }
  }

  /// Every conversation this phone has started, joined or rejoined and not
  /// destroyed, oldest id first.
  List<Conversation> conversations() => [
    for (final id in _ages.conversations()) conversation(id),
  ];

  /// A handle on a conversation already in the database.
  Conversation conversation(Uint8List id) => Conversation.internal(
    engine: _engine,
    identity: identity,
    id: id,
    ages: _ages,
    now: now,
  );

  static const _maxForward = 25000;

  /// openmls's defaults, but for how far behind the newest message read
  /// from a sender an older one may be: 5 by default, so a message the
  /// link held while six later ones went was refused ("Generation is too
  /// old") and lost for good (O1, forty-first fresh review 2026-12-31,
  /// measured). As far back as openmls will skip forward (its
  /// `maximum_forward_distance`, 1000): whatever was skipped can be read
  /// when it comes. RFC 9750 section 7 leaves the number to the
  /// application; libsignal keeps 2000 (consts.rs, MAX_MESSAGE_KEYS, read
  /// 2026-12-31). The cost: the key of a message that has not come is kept
  /// until the epoch ends; a used one is deleted at once, as before.
  ///
  /// How far ahead of the newest read one may be: 25,000, as libsignal
  /// (consts.rs, MAX_FORWARD_JUMPS, read 2027-01-02), 1000 by default. Each
  /// key a sender used for what never arrived counts: a phone whose sends
  /// went on failing passed 1000, and nothing it then sent could be read
  /// (G1, sixty-ninth fresh review 2027-01-02, measured). Only a member can
  /// have a phone work out so many keys.
  MlsGroupConfig _config() {
    final d = MlsGroupConfig.defaultConfig(ciphersuite: suite);
    return MlsGroupConfig(
      ciphersuite: d.ciphersuite,
      wireFormatPolicy: d.wireFormatPolicy,
      useRatchetTreeExtension: d.useRatchetTreeExtension,
      maxPastEpochs: d.maxPastEpochs,
      paddingSize: d.paddingSize,
      senderRatchetMaxOutOfOrder: d.senderRatchetMaxForwardDistance,
      senderRatchetMaxForwardDistance: _maxForward,
      numberOfResumptionPsks: d.numberOfResumptionPsks,
    );
  }
}
