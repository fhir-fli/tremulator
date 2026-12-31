import 'dart:typed_data';

import 'package:openmls/openmls.dart';

import 'package:tremulator_keys/src/age_store.dart';
import 'package:tremulator_keys/src/errors.dart';
import 'package:tremulator_keys/src/identity.dart';
import 'package:tremulator_keys/src/mls_message.dart';

/// One member of a conversation, as the key tree sees them.
class Member {
  /// A row of the member list.
  const Member({
    required this.index,
    required this.name,
    required this.publicKey,
  });

  /// The member's position in the key tree. Needed to remove them.
  final int index;

  /// The device id bound into their credential.
  final String name;

  /// Their public signing key, to compare against the roster.
  final Uint8List publicKey;
}

/// A change to a conversation, made but not yet applied: this phone stays
/// in its current epoch until [Conversation.confirm].
///
/// RFC 9420 section 14, read verbatim from rfc9420.txt (rfc-editor.org,
/// 2026-12-13): "The generation of Commit messages MUST NOT modify a
/// client's state, since the client doesn't know at that time whether the
/// changes implied by the Commit message will conflict with another Commit
/// or not. Similarly, the Welcome message corresponding to a Commit MUST
/// NOT be delivered to a new joiner until it's clear that the Commit has
/// been accepted." So offer [commit] to the server; once it takes it, call
/// [Conversation.confirm], and only then send [welcome]. If another
/// member's change for the same epoch got there first, applying theirs
/// with [Conversation.receive] drops this one (openmls 0.9.2
/// `merge_staged_commit` clears the pending commit). While it waits, this
/// phone still reads and writes in its current epoch, the one the others
/// are in. The library keeps it across a restart (openmls 0.9.2
/// `stage_commit` writes the group state; tried 2026-12-13); the bytes
/// here it does not keep.
///
/// Made with openmls_dart 3.3.0 `flexibleCommit` and
/// `FlexibleCommitOptions.keepPending` (`rust/src/api/engine.rs`, read
/// 2026-12-13); its `addMembers`, `removeMembers` and `selfUpdate` apply
/// the change at once and are not used.
class Change {
  /// Bundles what a change produced.
  const Change({required this.commit, required this.snapshot, this.welcome});

  /// Send to every member through the server.
  final Uint8List commit;

  /// Send to the member being added, if the change added one.
  final Uint8List? welcome;

  /// The epoch the commit leads to, published beside it so an out-of-step
  /// member can rejoin.
  final Snapshot snapshot;
}

/// What a member needs to rejoin a conversation it has fallen out of step
/// with: the signed group description for the current epoch, which holds
/// the key tree.
///
/// RFC 9420 section 12.4.3.2, read verbatim from rfc9420.txt
/// (rfc-editor.org, 2026-10-06): "a member of the group can enable new
/// clients to join by making a GroupInfo object available to them ... each
/// GroupInfo object can be used for one external join".
class Snapshot {
  /// Wraps a GroupInfo.
  const Snapshot({required this.groupInfo});

  /// The signed group description, an MLSMessage of kind mls_group_info. It
  /// carries the external public key, the full key tree (the ratchet_tree
  /// extension, RFC 9420 section 12.4.3.3, which the library writes) and the
  /// confirmation tag, all under the committer's signature.
  final Uint8List groupInfo;

  /// The epoch's confirmation tag, read from [groupInfo]. A phone whose own
  /// tag for the same epoch differs has applied a different commit and is
  /// out of step. RFC 9420 section 6.1, read verbatim from rfc9420.txt
  /// (rfc-editor.org, 2026-10-06): "The confirmation tag value confirms
  /// that the members of the group have arrived at the same state of the
  /// group." Throws [KeysError] if [groupInfo] is not well formed.
  Uint8List get confirmationTag => confirmationTagOf(groupInfo);

  /// The epoch this is a snapshot of, read from [groupInfo]. Throws
  /// [BytesRefused] if [groupInfo] is not well formed.
  BigInt get epoch => epochOf(groupInfo);
}

/// What came out of [Conversation.receive].
sealed class Received {
  const Received({required this.epoch});

  /// The epoch the blob was written in.
  final BigInt epoch;
}

/// A decrypted application message.
class ReceivedMessage extends Received {
  /// A decrypted message from [senderIndex].
  const ReceivedMessage({
    required super.epoch,
    required this.bytes,
    required this.senderIndex,
  });

  /// The plaintext.
  final Uint8List bytes;

  /// The sender's position in the key tree, or null if unknown.
  final int? senderIndex;
}

/// A change to the conversation, now applied.
class ReceivedChange extends Received {
  /// A change from [senderIndex], applied; [stillMember] false means this
  /// phone was removed by it.
  const ReceivedChange({
    required super.epoch,
    required this.senderIndex,
    required this.stillMember,
  });

  /// Who made the change.
  final int? senderIndex;

  /// False when the change removed this phone.
  final bool stillMember;
}

/// A proposed change, not yet committed.
class ReceivedProposal extends Received {
  /// A proposal of [kind] from [senderIndex].
  const ReceivedProposal({
    required super.epoch,
    required this.senderIndex,
    required this.kind,
  });

  /// Who proposed it.
  final int? senderIndex;

  /// What was proposed.
  final MlsProposalType? kind;
}

/// How long this phone has held its own key in a conversation, and how much
/// it has sent under it (see [Conversation.keyAge]).
class KeyAge {
  /// The age of the key in use.
  const KeyAge({required this.since, required this.sent});

  /// When the key was made, in UTC.
  final DateTime since;

  /// Chat messages sent under it, as counted by [Conversation.countSent].
  final int sent;
}

/// One conversation this phone is a member of.
///
/// Every method goes through the engine the [KeyStore] opened; nothing is
/// cached here, so two [Conversation] objects for the same id are
/// interchangeable.
class Conversation {
  /// Internal: made by [KeyStore].
  Conversation.internal({
    required MlsEngine engine,
    required Identity identity,
    required this.id,
    required AgeStore ages,
    required DateTime Function() now,
  }) : _engine = engine,
       _identity = identity,
       _ages = ages,
       _now = now;

  final MlsEngine _engine;
  final Identity _identity;
  final AgeStore _ages;
  final DateTime Function() _now;

  /// The conversation's id, as the library assigned or as given at start.
  final Uint8List id;

  /// The current epoch. Every change advances it by one.
  Future<BigInt> epoch() => guarded(() => _engine.groupEpoch(groupIdBytes: id));

  /// Whether this phone is still a member.
  Future<bool> isMember() =>
      guarded(() => _engine.groupIsActive(groupIdBytes: id));

  /// Everyone in the conversation, in key-tree order.
  Future<List<Member>> members() => guarded(() async {
    final rows = await _engine.groupMembers(groupIdBytes: id);
    return [
      for (final m in rows)
        Member(
          index: m.index,
          name: nameFromCredential(m.credential),
          publicKey: m.signatureKey,
        ),
    ];
  });

  /// This phone's position in the key tree.
  Future<int> ownIndex() =>
      guarded(() => _engine.groupOwnIndex(groupIdBytes: id));

  /// Adds the phones whose [keyPackages] these are (each an MLSMessage, as
  /// [KeyStore.makeKeyPackage] makes them). Returns the commit for everyone
  /// and one welcome for the newcomers, held until [confirm] (see [Change]).
  Future<Change> add(List<Uint8List> keyPackages) => _held(
    addKeyPackages: [for (final k in keyPackages) unwrapKeyPackage(k)],
  );

  /// Removes the members at [indices] (from [members]), held until
  /// [confirm] (see [Change]).
  Future<Change> remove(List<int> indices) =>
      _held(removeIndices: Uint32List.fromList(indices));

  /// Rotates this phone's keys, held until [confirm] (see [Change]). Once
  /// confirmed everyone derives a new epoch key, so a copy of the old state
  /// cannot read what follows.
  Future<Change> refreshKeys() => _held(forceSelfUpdate: true);

  /// Applies the change made last, once the server has taken it. Does
  /// nothing if none is held. A change of this phone's own carries a new
  /// key for it, so its [keyAge] starts again.
  Future<void> confirm() async {
    await guarded(() => _engine.mergePendingCommit(groupIdBytes: id));
    if (await isMember()) {
      await keyAge();
    }
  }

  /// How long this phone has held its own key in this conversation, and how
  /// many chat messages it has sent under it.
  ///
  /// The key is the leaf's encryption key (RFC 9420 section 7.2). Section
  /// 16.6, read verbatim from rfc9420.txt (rfc-editor.org): "Post-compromise
  /// security is provided between epochs by members regularly updating
  /// their leaf key in the ratchet tree." So the age is read from the leaf
  /// itself: whenever the leaf key differs from the one on record, by
  /// whatever route (a key change of this phone's own, a commit of its own
  /// that carried a path, a rejoin), the record starts again. It then
  /// counts from the moment the new key is first seen, except for the key
  /// a conversation was joined with, which counts from when its key package
  /// was made ([KeyStore.makeKeyPackage]); a key package this store did not
  /// make (one made before the store kept ages) counts from the join.
  Future<KeyAge> keyAge() => guarded(() async {
    final leaf = opaqueValue(
      (await _engine.groupOwnLeafNode(groupIdBytes: id)).encryptionKey,
    );
    final row = _ages.row(id);
    if (row != null && _same(row.leafKey, leaf)) {
      return KeyAge(since: row.since, sent: row.sent);
    }
    final since = _ages.takePackage(leaf) ?? _now();
    _ages.put(id, AgeRow(leafKey: leaf, since: since, sent: 0));
    return KeyAge(since: since, sent: 0);
  });

  /// Adds one to the chat messages sent under this phone's current key
  /// ([keyAge]).
  Future<void> countSent() async {
    await keyAge();
    _ages.countSent(id);
  }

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

  /// Drops the change made last, which the server never took. Does nothing
  /// if none is held.
  Future<void> discard() =>
      guarded(() => _engine.clearPendingCommit(groupIdBytes: id));

  Future<Change> _held({
    List<Uint8List> addKeyPackages = const [],
    Uint32List? removeIndices,
    bool forceSelfUpdate = false,
  }) => guarded(() async {
    final r = await _engine.flexibleCommit(
      groupIdBytes: id,
      signerBytes: _identity.secret,
      options: FlexibleCommitOptions(
        addKeyPackages: addKeyPackages,
        removeIndices: removeIndices ?? Uint32List(0),
        forceSelfUpdate: forceSelfUpdate,
        consumePendingProposals: false,
        createGroupInfo: true,
        useRatchetTreeExtension: true,
        keepPending: true,
      ),
    );
    final groupInfo = r.groupInfo;
    if (groupInfo == null) {
      throw const KeysError('the library made a change without a GroupInfo');
    }
    return Change(
      commit: r.commit,
      welcome: r.welcome,
      snapshot: Snapshot(groupInfo: groupInfo),
    );
  });

  /// The current [Snapshot], signed by this phone.
  Future<Snapshot> snapshot() => guarded(
    () async => Snapshot(
      groupInfo: await _engine.exportGroupInfo(
        groupIdBytes: id,
        signerBytes: _identity.secret,
      ),
    ),
  );

  /// This phone's confirmation tag for the current epoch (see
  /// [Snapshot.confirmationTag]).
  Future<Uint8List> confirmationTag() => guarded(
    () async => macValue(await _engine.groupConfirmationTag(groupIdBytes: id)),
  );

  /// Encrypts [plaintext] for every current member. [authenticated] is
  /// the message's `authenticated_data`, sent in the clear and bound to
  /// the message (RFC 9420 section 6.3.1: "It is up to the application to
  /// decide what authenticated_data to provide"); empty if not given.
  Future<Uint8List> encrypt(Uint8List plaintext, {Uint8List? authenticated}) =>
      guarded(() async {
        final r = await _engine.createMessage(
          groupIdBytes: id,
          signerBytes: _identity.secret,
          message: plaintext,
          // Always given: whether the library keeps the last one for the
          // next message was not read.
          aad: authenticated ?? Uint8List(0),
        );
        return r.ciphertext;
      });

  /// Decrypts an application message without using up its key: the same
  /// bytes can be given to [receive] afterwards. openmls_dart 3.3.0
  /// `inspect_message` (rust/src/api/engine.rs, read 2026-12-27): "decrypted
  /// without being consumed: its key stays in storage and the same bytes can
  /// be processed (or inspected) again". So a client can save what it
  /// decrypted before the key is gone (F01-STEP3-PLAN.md, "A crash loses no
  /// message"). Returns null for a change or a proposal, which nothing needs
  /// saved first: give those to [receive] directly. Throws [BytesRefused]
  /// for a blob MLS refuses; any other [KeysError] is the store's own
  /// failure.
  Future<ReceivedMessage?> inspect(Uint8List blob) =>
      guardedBytes(refusedMessage, () async {
        final r = await _engine.inspectMessage(
          groupIdBytes: id,
          messageBytes: blob,
        );
        if (r.messageType != ProcessedMessageType.application) {
          return null;
        }
        return ReceivedMessage(
          epoch: r.epoch,
          bytes: r.applicationMessage ?? Uint8List(0),
          senderIndex: r.senderIndex,
        );
      });

  /// Decrypts or applies one blob collected from the server. Blobs must be
  /// handed in the order the server holds them. Throws [BytesRefused] for
  /// a blob MLS refuses; any other [KeysError] is the store's own failure.
  Future<Received> receive(Uint8List blob) =>
      guardedBytes(refusedMessage, () async {
        final r = await _engine.processMessageWithInspect(
          groupIdBytes: id,
          messageBytes: blob,
        );
        switch (r.messageType) {
          case ProcessedMessageType.application:
            return ReceivedMessage(
              epoch: r.epoch,
              bytes: r.applicationMessage ?? Uint8List(0),
              senderIndex: r.senderIndex,
            );
          case ProcessedMessageType.stagedCommit:
            return ReceivedChange(
              epoch: r.epoch,
              senderIndex: r.senderIndex,
              stillMember: await isMember(),
            );
          case ProcessedMessageType.proposal:
            return ReceivedProposal(
              epoch: r.epoch,
              senderIndex: r.senderIndex,
              kind: r.proposalType,
            );
        }
      });

  /// Destroys this phone's state for the conversation, keys included, so
  /// anything still stored cannot be read (DECISIONS.md D8 addendum).
  Future<void> destroy() async {
    await guarded(() => _engine.deleteGroup(groupIdBytes: id));
    _ages.forget(id);
  }
}
