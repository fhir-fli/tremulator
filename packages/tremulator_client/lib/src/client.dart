import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:tremulator_client/src/chat_message.dart';
import 'package:tremulator_client/src/content.dart';
import 'package:tremulator_client/src/server_clock.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

/// What the client reports as it goes. Every event is one line in the log.
typedef Report = void Function(Map<String, Object?> event);

/// A decrypted message handed to the caller.
class Incoming {
  /// From [conversation], sent by Device [from].
  const Incoming({
    required this.conversation,
    required this.from,
    required this.text,
    this.label = Label.message,
    this.messageId,
    this.senderName,
    this.contentType,
    this.replaces,
    this.inReplyTo,
    this.age,
  });

  /// For call setup: how long before it was handed on the server stored
  /// it, by the server's time (its meta.lastUpdated against the time the
  /// server's answers give), so the phone's clock plays no part. Null if
  /// the server gave no stored time; FHIR R4B Meta.lastUpdated comment
  /// (hl7.fhir.r4b.core StructureDefinition-Meta.json, verbatim): "This
  /// value is always populated except when the resource is first being
  /// created", so a stored blob without one is the server's fault. Null
  /// for chat, whose age decides when it is deleted instead.
  final Duration? age;

  /// The conversation id.
  final Uint8List conversation;

  /// The sender's Device id, if the envelope said.
  final String? from;

  /// The plaintext.
  final String text;

  /// [Label.message] for chat, [Label.call] for call setup. The label is
  /// outside the encryption (the server files blobs by it); the call setup
  /// itself is inside.
  final Label label;

  /// A chat message's MIMI message id (draft-ietf-mimi-content-10 section
  /// 3.3), the one its delivered and seen ticks name; null for call setup.
  final Uint8List? messageId;

  /// The device name in the sender's MLS credential: who the encryption
  /// says sent it, unlike [from], which the server says.
  final String? senderName;

  /// The body's media type: [textType] or [markdownType]; null for call
  /// setup.
  final String? contentType;

  /// The message this one edits or deletes (MIMI content field {1}), if any.
  final Uint8List? replaces;

  /// The message this one replies to (field {4}), if any.
  final Uint8List? inReplyTo;
}

/// A delivered or seen tick (D9) from another member, as a MIMI message
/// status report entry (draft-mahy-mimi-message-status-02).
class Tick {
  /// [status] for [messageId] in [conversation], reported by the member
  /// whose credential names [senderName].
  const Tick({
    required this.conversation,
    required this.senderName,
    required this.messageId,
    required this.status,
  });

  /// The conversation id.
  final Uint8List conversation;

  /// Who reported it, from their MLS credential.
  final String senderName;

  /// The message it is about.
  final Uint8List messageId;

  /// The status code: 1 delivered, 2 read ([Status]); others are carried.
  final int status;
}

/// The server holds no commit for the epoch this phone is in, and holds
/// earlier ones.
class _Unanswered extends MailboxError {
  const _Unanswered()
    : super("the server gave no commit for this phone's own epoch");
}

/// A collected blob that cannot be read yet, left on the server for one
/// more look. What comes after it is handled meanwhile.
class _LeftOnce extends MailboxError {
  const _LeftOnce(super.message);
}

/// The phone's own store failed while a collected blob was being handled.
/// A [MailboxError], so every caller treats it as the link failing: the
/// blob stays on the server and the next collect tries again.
class StoreError extends MailboxError {
  /// Wraps [message].
  const StoreError(super.message);
}

/// A chat message (or a tick report) ready to deliver, as many times as it
/// takes. Within one epoch every delivery sends the same blob under the same
/// upload key, so the server keeps one copy (Mailbox.send uploadKey). If the
/// conversation's epoch has moved by the time it goes, [Client.deliver]
/// encrypts the same MIMI content again, under the same message id, since
/// the others keep no keys for an epoch they have left (openmls default
/// max_past_epochs 0).
class Outgoing {
  Outgoing._({
    required this.conversation,
    required this.messageId,
    required this.plain,
  });

  /// The conversation id.
  final Uint8List conversation;

  /// Its MIMI message id, which ticks will name.
  final Uint8List messageId;

  /// The MIMI content before encryption, kept so the same message can be
  /// encrypted again for a newer epoch under the same id.
  final Uint8List plain;

  /// The epoch [blob] was encrypted in.
  BigInt get epoch => _epoch;
  late BigInt _epoch;

  /// The confirmation tag of the group state [blob] was encrypted in: two
  /// states can share an epoch number (a phone's own change that never
  /// reached the server, then its rejoin), never a tag.
  late Uint8List _tag;

  /// The encrypted message, as last encrypted.
  Uint8List get blob => _blob;
  late Uint8List _blob;

  /// The Device ids it goes to: the other members' when it was prepared
  /// or last delivered. Asked for again at each delivery.
  List<String> get recipients => _recipients;
  List<String> _recipients = const [];

  /// SHA-256 of [blob], hex: the server can work it out itself, so it says
  /// nothing the blob does not.
  String get uploadKey => _uploadKey;
  late String _uploadKey;

  /// Times [blob] was encrypted again because the epoch moved.
  int get resealed => _resealed;
  int _resealed = 0;

  /// Whether it is a chat message, counted toward the key change once the
  /// server has taken it ([Client.keyChangeAfterMessages]); tick reports
  /// are not.
  late bool _chat;
  bool _counted = false;

  /// Its outbox row, for a chat message, until it is moved into history
  /// (F01-STEP3-PLAN.md, "What the client gains", the outbox).
  int? _row;

  /// Its outbox row was gone when [Client.deliver] came to it: sent by
  /// another path, or given up on ([Client.discard]).
  bool _settled = false;

  /// The time the server stored its first copy, once it has. Recorded in
  /// the outbox only once every recipient has it: a row with its due time
  /// set is one being moved into history (History.sentQueued).
  DateTime? _sentAt;

  /// Rebuilt from what was kept (after a restart): encrypted at the first
  /// [Client.deliver], under the conversation's lock.
  bool _needsSeal = false;

  /// Key changes that got in front of nothing ([Client._crossed]).
  final Set<String> _past = {};
}

/// The id of the one conversation between the phones whose signing keys
/// are [a] and [b] (hex), in either order: the first 16 bytes (the length
/// of the random ids before it) of the SHA-256 of a label, the two keys
/// in order, each after its length, and [slot]. Both phones reach the
/// same id with no word from the server. [slot] is 0 unless someone else
/// took that id first (see [Client.open]).
///
/// By the signing keys, not the Device ids as at first: a Device id is
/// the server's, and a phone whose Device the server no longer held
/// registered again under a new one, worked out another id, and the two
/// people had two chats (V2, V3, V4, thirty-ninth fresh review
/// 2026-12-30, measured). The key is the phone's own (DECISIONS.md D7:
/// phones trust the signature, not the server).
Uint8List pairChatId(Uint8List a, Uint8List b, int slot) =>
    oneToOneId(hexOf(a), hexOf(b), slot);

/// [pairChatId] of two names: the hash itself.
Uint8List oneToOneId(String a, String b, int slot) {
  final ids = [utf8.encode(a), utf8.encode(b)]
    ..sort((x, y) {
      for (var i = 0; i < x.length && i < y.length; i++) {
        if (x[i] != y[i]) {
          return x[i] - y[i];
        }
      }
      return x.length - y.length;
    });
  final bytes = BytesBuilder()..add(utf8.encode('tremulator one-to-one 1'));
  for (final id in ids) {
    bytes
      ..add((ByteData(4)..setUint32(0, id.length)).buffer.asUint8List())
      ..add(id);
  }
  bytes.add((ByteData(4)..setUint32(0, slot)).buffer.asUint8List());
  return Uint8List.fromList(
    sha256.convert(bytes.takeBytes()).bytes.sublist(0, 16),
  );
}

/// One phone's worth of behaviour, with no screen.
///
/// Composition only: every cryptographic call is in `tremulator_keys`, every
/// server call in `tremulator_mailbox`. This class decides the order.
class Client {
  Client._({
    required this.keys,
    required this.history,
    required this.mailbox,
    required this.report,
    required this.collectRetry,
    required this.inviteWait,
    required this.drainPage,
    required this.keyChangeAfterMessages,
    required this.keyChangeAfter,
    required this.limit,
    required this.deviceCheck,
    required int? Function() bootCount,
  }) : clock = ServerClock(
         history: history,
         // The same time since boot the mailbox times answers on. bootCount
         // is Android's Settings.Global.BOOT_COUNT; without it a reading
         // confirms only this run of the app.
         uptime: mailbox.uptime,
         bootCount: bootCount,
         phone: mailbox.phoneClock,
       );

  /// How often a listening client asks whether its Device is still on the
  /// server, beside each collect's asking: nothing can wake a phone whose
  /// Device was removed (C6, forty-fourth fresh review 2026-12-31,
  /// measured). Our choice.
  final Duration deviceCheck;

  /// The key store.
  final KeyStore keys;

  /// Messages, the outbox and the client's own state, kept on the phone
  /// (F01-STEP3-PLAN.md). The client closes it with itself.
  final History history;

  /// The server's time as this phone knows it; purges run on its
  /// confirmed time only.
  final ServerClock clock;

  /// How long a message is kept: SPEC.md, "deleted 10 days after sending".
  /// The group's own number comes with groups (F19 on); the lab sets a
  /// shorter one to exercise it.
  final Duration limit;

  /// The server connection.
  final Mailbox mailbox;

  /// Where events go.
  final Report report;

  /// How long after a failed collect a listening client tries again. A
  /// wake-up arrives once per message, so a collect that fails (the link is
  /// down) would otherwise leave what is waiting until the next message
  /// (calls11 P4-blocked: the call's answer reached the server, Alice's one
  /// collect failed in the outage, and she never fetched it). The value is a
  /// choice, unmeasured: a failed request costs one more request.
  final Duration collectRetry;

  /// How long [open] waits for the invitation into a chat the peer made
  /// first (the two opened to each other at once) before it throws; the
  /// next open looks again. The peer sends the invitation as soon as the
  /// server has kept its commit. The value is a choice, unmeasured.
  final Duration inviteWait;

  /// How many waiting blobs one read asks for (see [_readWaiting]); a
  /// collect and a drain read page after page until the server's last.
  final int drainPage;

  /// This phone changes its own key in a conversation once it has sent this
  /// many chat messages under the current one, or once the key is
  /// [keyChangeAfter] old, whichever comes first (Grey, 2026-12-15;
  /// DECISIONS.md D22). The lab sets shorter limits to exercise it.
  final int keyChangeAfterMessages;

  /// See [keyChangeAfterMessages].
  final Duration keyChangeAfter;

  /// Conversations this client is in, by hex id.
  final Map<String, Conversation> _conversations = {};

  /// Decrypted messages, as they arrive.
  Stream<Incoming> get incoming => _incoming.stream;
  final StreamController<Incoming> _incoming = StreamController.broadcast();

  /// The row that stands in place of messages this phone could not read,
  /// each time one is made or its count changes ([ChatMessage.unreadable]):
  /// it grows with each blob that cannot be read, and falls, to zero when
  /// the row is to be taken down ([ChatMessage.emptied]), when one of them
  /// turns out to be a message read since ([_takeDown]).
  ///
  /// A message written in an epoch this phone has left cannot be read: the
  /// keys are gone (RFC 9750 section 6.6, rfc-editor.org text read
  /// 2026-12-28, of a member that rejoins: it "does not provide the member
  /// with access to group messages exchanged during the state loss
  /// window", and "Applications may choose various configurations for
  /// providing lost messages"). It is deleted from the server as before,
  /// and a row is kept in its place so the person can ask for it again
  /// (Grey 2026-12-28). One row for each conversation and epoch, due as a
  /// message stored then would be. Nothing in the blob that can be read
  /// without its keys is proof of who wrote it, so the row names nobody.
  Stream<ChatMessage> get unreadable => _unreadableRows.stream;
  final StreamController<ChatMessage> _unreadableRows =
      StreamController.broadcast();

  /// Delivered and seen ticks from the other members, as they arrive.
  Stream<Tick> get ticks => _ticks.stream;

  /// This phone's messages whose place changed: the server has taken one
  /// that was unsent, whoever sent it again (M1, fiftieth fresh review
  /// 2027-01-01, measured: the app went on showing it unsent), or its time
  /// did, the recipient's phone having told when it has it
  /// ([Content.times]), or a tick that came before that is now shown.
  Stream<({Uint8List conversation, Uint8List messageId})> get moved =>
      _moved.stream;
  final StreamController<({Uint8List conversation, Uint8List messageId})>
  _moved = StreamController.broadcast();
  final StreamController<Tick> _ticks = StreamController.broadcast();

  /// Ids (hex) of chat messages and tick reports already handed on, so a
  /// second copy of one (text24a: a resend after a lost answer) is dropped.
  /// Each is also marked handed in [history], which a restarted client
  /// reads (see [_keep]).
  final Set<String> _handed = {};

  /// The status last handed on per conversation, sender and message, for
  /// messages with no row in history (see [_recordTicks]; a sent message's
  /// row holds its own). In memory: forgotten on restart, and never
  /// trimmed (one entry per such message ticked; growth unmeasured).
  final Map<String, int> _lastTick = {};

  /// Ticks waiting to be sent, by conversation (hex): kept until the
  /// server takes them, so a tick that meets an outage goes later.
  final Map<String, List<PerMessageStatus>> _pendingTicks = {};
  final Map<String, Conversation> _tickConversations = {};

  /// A report per conversation, encrypted and not yet taken by the server.
  final Map<String, ({List<PerMessageStatus> entries, Outgoing outgoing})>
  _readyReports = {};
  final Map<String, int> _tickKeyFailures = {};
  Timer? _tickRetry;

  /// Conversations (hex) whose ticks did not go: how often they were
  /// tried, and when next on [_since]. Each its own: one person's dead
  /// Device slowed every other's (U1, forty-eighth fresh review 2027-01-01,
  /// measured: 5.2 s at 200 ms).
  final Map<String, ({int tries, Duration due})> _tickAgain = {};
  Future<bool>? _flushing;

  /// Whether the flush running now leaves out what is not due yet.
  bool _flushingDue = false;

  Wakeup? _wakeup;
  bool _collecting = false;
  bool _again = false;
  Future<int>? _inFlight;
  Timer? _retry;
  bool _closed = false;

  /// Set once the token source refused (signed out, refused, deactivated at
  /// the main server): no more retries, since none can succeed until the
  /// person is let in again. Reported once as `sign-in-refused`; cleared by
  /// [resume].
  bool _refused = false;

  /// Whether the client has stopped on a sign-in refusal.
  bool get signInRefused => _refused;

  /// Starts again after a sign-in refusal, once the person is let in again
  /// (signed back in, approved, reactivated): collects, and sends the ticks
  /// that waited.
  Future<void> resume() async {
    if (!_refused) {
      return;
    }
    _refused = false;
    _relistens = 0;
    _drops = 0;
    report({'event': 'resumed'});
    _collectOrRetry();
    unawaited(flushTicks());
    // Wake-ups the refusal stopped come back too (nineteenth fresh review
    // 2026-12-28, measured: they never did). Also when one was being put in
    // another's place as the refusal came: the old one is still here, and
    // hears nothing (A1, A2, fifty-ninth fresh review 2027-01-01, measured).
    if (_wantWakeups && (_wakeup == null || _deaf)) {
      _relisten();
    }
  }

  /// True, and retries stopped, when [e] is a sign-in refusal.
  bool _stopIfRefused(Object e) {
    if (e is! MailboxSignInError) {
      return false;
    }
    if (!_refused) {
      _refused = true;
      _retry?.cancel();
      _retry = null;
      _tickRetry?.cancel();
      _tickRetry = null;
      _tickAgain.clear();
      _sendRetry?.cancel();
      _sendRetry = null;
      _sendAgain.clear();
      _lookAgain?.cancel();
      _lookAgain = null;
      _relistenTimer?.cancel();
      _relistenTimer = null;
      report({'event': 'sign-in-refused', 'error': e.message});
    }
    return true;
  }

  /// Opens the keys, registers the Device and tops the key package stock up
  /// to [stock].
  static Future<Client> start({
    required KeyStore keys,
    required Mailbox mailbox,
    int stock = 5,
    Report? report,
    Duration collectRetry = const Duration(seconds: 2),
    Duration inviteWait = const Duration(seconds: 10),
    int drainPage = 200,
    int keyChangeAfterMessages = 50,
    Duration keyChangeAfter = const Duration(days: 7),
    required History history,
    int? Function()? bootCount,
    Duration limit = const Duration(days: 10),
    Duration deviceCheck = const Duration(hours: 1),
  }) async {
    final client = Client._(
      keys: keys,
      history: history,
      mailbox: mailbox,
      report: report ?? (_) {},
      collectRetry: collectRetry,
      inviteWait: inviteWait,
      drainPage: drainPage,
      keyChangeAfterMessages: keyChangeAfterMessages,
      keyChangeAfter: keyChangeAfter,
      limit: limit,
      deviceCheck: deviceCheck,
      bootCount: bootCount ?? () => null,
    );
    final before = mailbox.onReading;
    mailbox.onReading = (r) {
      before?.call(r);
      client._onReading(r);
    };
    try {
      return await client._startUp(stock, keys);
    } on Object {
      // A start that fails leaves nothing running: no client exists to
      // close, and the mailbox's readings drove its clock and purges
      // (twenty-second fresh review 2026-12-28, measured).
      mailbox.onReading = before;
      client
        .._closed = true
        .._purgeTimer?.cancel()
        .._retry?.cancel()
        .._tickRetry?.cancel()
        .._sendRetry?.cancel()
        .._relistenTimer?.cancel();
      rethrow;
    }
  }

  Future<Client> _startUp(int stock, KeyStore keys) async {
    final client = this;
    // Every conversation the store holds: one with no new traffic is still
    // caught up and still changes its key after 7 days (D22).
    for (final c in keys.conversations()) {
      client._conversations[conversationKey(c.id)] = c;
    }
    client._loadState();
    await client._finishGivingUp();
    // Not this client's until settled ([_unsettled]).
    client._unsettled.keys.forEach(client._conversations.remove);
    await client._writeLoadedEarly();
    // Messages that fell due while the app was closed, if the time is
    // confirmed (a reading from this boot), before anything is shown.
    await client._purgeIfDue();
    // Starts without the server: history is read on the phone, so a phone
    // with no link still shows its messages, hidden only by the plan's
    // unconfirmed-time rule; the first collect registers (eleventh fresh
    // review 2026-12-28: start threw offline, so none of the plan's
    // offline sign-in behaviour could happen). A refused sign-in still
    // throws, as before.
    client._stock = stock;
    try {
      await client._register();
    } on MailboxSignInError {
      rethrow;
    } on MailboxError catch (e) {
      client.report({'event': 'register-deferred', 'error': e.message});
    }
    // What a run before this one left unsent, and its ticks.
    client._resendOnItsOwn();
    if (client.ticksWaiting > 0) {
      unawaited(client.flushTicks());
    }
    return client;
  }

  /// This phone's Device id on the server.
  String get device => mailbox.device;

  /// Whether the Device is registered and its key packages published.
  bool get registered => _registered;
  bool _registered = false;
  int _stock = 0;

  /// Registers the Device and tops the key package stock up, once: called
  /// before anything that names this Device to the server (a start without
  /// the server left it undone; twelfth fresh review 2026-12-28: only a
  /// collect did it, so a send, an open, a tick or listen failed with
  /// "register() first" once the link was back). Calls at once share one
  /// attempt.
  Future<void> _register() {
    if (_registered) {
      return Future.value();
    }
    return _registering ??= _registerNow().whenComplete(() {
      _registering = null;
    });
  }

  Future<void>? _registering;

  /// Every Device id this phone has had ([Mailbox.formerDevices]).
  final Set<String> _myDevices = {};

  /// Ids of other Devices of this phone's name and key, found beside its
  /// own, the last found at the end: what is sent to one is this phone's too.
  final Set<String> _copies = {};

  /// The most [_copies] kept. Ours: each goes in the address of every
  /// collect, and 200 somebody posted made one longer than a server need take
  /// (RFC 9110 section 4.1, 8000 octets; A3, sixty-second fresh review
  /// 2027-01-01, measured).
  static const _mostCopies = 32;

  /// Adds [own], an id this phone registered under, to [_myDevices] and the
  /// [there] found on the server to [_copies], and has what waits for them
  /// collected. Whether any was new.
  ///
  /// Past [_mostCopies], those on the server now stay, the oldest first
  /// (others write to the oldest), then those found last: with the places
  /// kept for good, no copy was noted after 32 had come and gone (D2,
  /// sixty-third fresh review 2027-01-01, measured).
  ///
  /// As many of its own, the last it registered under: 200 copies taken away
  /// one at a time, the oldest first, each made it register again under the
  /// next, and 156 went in every address (D1, sixty-fourth, measured).
  bool _keepDevices(Iterable<String> there, {String? own}) {
    final mine = [
      for (final id in _myDevices)
        if (id != own) id,
      ?own,
    ];
    final ids = mine.skip(max(0, mine.length - _mostCopies)).toSet();
    final now = there.where((id) => !ids.contains(id)).take(_mostCopies);
    final before = [
      for (final id in _copies)
        if (!ids.contains(id) && !now.contains(id)) id,
    ];
    final room = _mostCopies - now.length;
    final copies = {
      ...before.skip(max(0, before.length - room)),
      ...now,
    };
    final found = {...ids, ...copies}.difference({..._myDevices, ..._copies});
    if (found.isNotEmpty ||
        copies.length != _copies.length ||
        ids.length != _myDevices.length) {
      final had = ({..._myDevices}, {..._copies});
      _myDevices
        ..clear()
        ..addAll(ids);
      _copies
        ..clear()
        ..addAll(copies);
      // Saved before anything is collected: what waits for an id this
      // phone had is looked for after a restart too.
      try {
        _saveState();
      } on Object {
        _myDevices
          ..clear()
          ..addAll(had.$1);
        _copies
          ..clear()
          ..addAll(had.$2);
        rethrow;
      }
    }
    mailbox.formerDevices
      ..clear()
      ..addAll(_myDevices)
      ..addAll(_copies)
      ..remove(mailbox.device);
    if (found.isNotEmpty && _wakeup != null) {
      // The Subscription listened by names only the ids before: what waited
      // for the new one came with the next message to another (A1,
      // sixty-second fresh review 2027-01-01, measured: unread at 25 s).
      _relisten();
    }
    return found.isNotEmpty;
  }

  Future<void> _registerNow() async {
    final deviceId = await mailbox.register(
      deviceName: keys.identity.name,
      publicKey: keys.identity.publicKey,
    );
    // With the copies of its Device found there (J3, sixtieth fresh review
    // 2027-01-01, measured: one removed later, what waited for it was never
    // read).
    _keepDevices([
      for (final id in mailbox.formerDevices)
        if (!_copies.contains(id)) id,
    ], own: deviceId);
    report({'event': 'registered', 'device': deviceId});
    try {
      await _topUp();
    } on MailboxSignInError {
      rethrow;
    } on MailboxError catch (e) {
      if (!_answered(e)) {
        rethrow;
      }
      // The server answers, and will not take or list key packages: nobody
      // new can start a chat with this phone, and the rest goes on. Thrown,
      // nothing was ever collected (K1, ours, after the fifty-ninth fresh
      // review 2027-01-01). Tried again by [_look].
      report({'event': 'key-packages-refused', 'error': e.message});
    }
    _registered = true;
    if (_stockTaken) {
      _look();
    }
    if (_wakeup != null) {
      // The wake-ups asked for are for the id that is gone.
      _relisten();
    }
  }

  /// Brings the key packages waiting on the server to [_stock]: those near
  /// the end of their lifetime, or not of this key store, are taken away
  /// and made anew. Made at every start with none counted, ten starts left
  /// fifty, and the old ones were handed out after their lifetime (S3, S4,
  /// forty-fifth fresh review 2026-12-31, measured).
  Future<void> _topUp() async {
    // Cleared first: a chat joined while this runs is counted by the next
    // (K1, forty-sixth fresh review 2027-01-01, measured: 2 of 5 left for
    // an hour).
    _stockTaken = false;
    try {
      await _countStock();
    } on Object {
      _stockTaken = true;
      rethrow;
    }
  }

  Future<void> _countStock() async {
    final stale = <String>[];
    var fresh = 0;
    for (final p in await mailbox.ownKeyPackages()) {
      final bool good;
      try {
        good = await keys.packageFresh(p.bytes);
      } on KeysError catch (e) {
        throw MailboxError('key packages not counted: ${e.message}');
      }
      if (good) {
        fresh++;
      } else {
        stale.add(p.id);
      }
    }
    if (fresh < _stock && !_closed) {
      await _publish(_stock - fresh);
    }
    // After the new ones are there, so that one can be taken all along.
    for (final id in stale) {
      await _acknowledge(id);
    }
    _stockLooked = _since.elapsed;
  }

  /// When [_topUp] last ran, on [_since].
  Duration _stockLooked = Duration.zero;

  /// Key packages made that the server refused, to be offered again: made
  /// anew at each try, they filled the key store (K2, sixtieth fresh review
  /// 2027-01-01, measured: 170 in 20 s). Never one it may have taken: put
  /// there twice, it could be used twice.
  final List<Uint8List> _refusedPackages = [];

  /// Puts [count] key packages on the server, each made as it goes.
  Future<void> _publish(int count) async {
    for (var i = 0; i < count; i++) {
      Uint8List? package;
      try {
        while (package == null && _refusedPackages.isNotEmpty) {
          final kept = _refusedPackages.removeLast();
          if (await keys.packageFresh(kept)) {
            package = kept;
          }
        }
        package ??= await keys.makeKeyPackage();
      } on KeysError catch (e) {
        // Reported as registration not finished, the server step it stops:
        // a KeysError from a send means "cannot encrypt to the conversation",
        // which drops a tick report after five (D9), and this is not that
        // (thirteenth fresh review 2026-12-28, traced).
        throw MailboxError('registration not finished: ${e.message}');
      }
      try {
        await mailbox.publishKeyPackages([package]);
      } on MailboxError catch (e) {
        // Refused outright. Not after a 408 or a fault of the server's own,
        // which say nothing of whether it was stored.
        if (_refusedForGood(e) || (e is AnswerError && e.status == 429)) {
          _refusedPackages.add(package);
        }
        rethrow;
      }
    }
    report({'event': 'key-packages-published', 'count': count});
  }

  /// Whether key packages may have been taken since the last count.
  bool _stockTaken = false;
  Future<void>? _looking;
  Timer? _lookTimer;

  /// Looks in a row at which the server did not know this Device.
  int _goneRounds = 0;

  /// Beside a collect, and every [deviceCheck] while listening: whether the
  /// server still holds this phone's Device, and enough of its key packages.
  ///
  /// Nothing waits for it. A phone whose Device was removed while its app
  /// ran was told nothing and could not be written to (L1, forty-third fresh
  /// review 2026-12-31, measured); asked inside the collect, one answer that
  /// hung held new messages back (C3, forty-fourth, measured).
  void _look() {
    if (_closed || _refused || !_registered) {
      return;
    }
    if (_looking != null) {
      _lookOnceMore = true;
      return;
    }
    _lookOnceMore = false;
    _lookAgain?.cancel();
    _lookAgain = null;
    _looking = _lookNow()
        .then(
          (_) {
            _lookFailures = 0;
          },
          onError: (Object e) {
            if (_stopIfRefused(e)) {
              return;
            }
            report({'event': 'look-failed', 'error': '$e'});
            // Nobody new can wake a phone that has no key packages out, so
            // the next collect may be an hour off (S2, forty-fifth fresh
            // review 2026-12-31, measured).
            if (!_closed) {
              _lookAgain = Timer(_backOff(_lookFailures++), _look);
            }
          },
        )
        .whenComplete(() {
          _looking = null;
          // Asked for meanwhile. After a failure the timer does it.
          if (_lookOnceMore && _lookAgain == null) {
            _look();
          }
        });
  }

  /// Whether a look was asked for while one ran.
  bool _lookOnceMore = false;
  Timer? _lookAgain;
  int _lookFailures = 0;

  /// Completes when the look running now ([_look]), if any, has ended.
  Future<void> get lookSettled => _looking ?? Future.value();

  Future<void> _lookNow() async {
    MailboxError? unread;
    var gone = !await mailbox.deviceHeld();
    if (!gone) {
      try {
        gone = await _otherDeviceFirst();
      } on MailboxError catch (e) {
        unread = e;
      }
    }
    if (gone) {
      if (_closed) {
        return;
      }
      report({'event': 'device-gone', 'device': mailbox.device});
      _registered = false;
      // At once, then further apart: a server that says so of a Device it
      // finds by name was asked without a pause (C2, forty-fourth,
      // measured).
      if (_goneRounds++ == 0) {
        _collectOrRetry();
      } else {
        _retryCollect(after: _backOff(_goneRounds - 2));
      }
      return;
    }
    _goneRounds = 0;
    // A refusal of this read stops nothing else: awaited before the count
    // below, it left nobody new able to start a chat with this phone (S1,
    // fifty-eighth fresh review 2027-01-01, measured). Thrown at the end.
    try {
      await _lookAtWakeup();
    } on MailboxError catch (e) {
      unread = e;
    }
    // Each chat somebody opens takes one (rfc9420.txt section 16.8, read:
    // once used, a key package is to be deleted from the server). Made at
    // registration only, the sixth person could not open a chat (H1,
    // forty-fourth, measured). And every [deviceCheck]: one taken by an open
    // that never ended brings no invitation (S1, forty-fifth, measured).
    if (!_closed &&
        (_stockTaken || _since.elapsed - _stockLooked >= deviceCheck)) {
      await (_publishing = _topUp());
    }
    if (unread != null) {
      throw unread;
    }
  }

  /// Whether others now find this phone by another Device of its name and
  /// key than the one it has: the oldest, and a record saved again is the
  /// newest. Registering again takes that one. Found only at a start, nobody
  /// new could start a chat with this phone, or nothing came until then (J1,
  /// J2, sixtieth fresh review 2027-01-01, measured). Asked at each look
  /// while there are copies, else every [deviceCheck].
  Future<bool> _otherDeviceFirst() async {
    if (!_namesDue &&
        mailbox.deviceCopies == 0 &&
        _since.elapsed - _namesLooked < deviceCheck) {
      return false;
    }
    final mine = await mailbox.devicesNamed(
      keys.identity.name,
      keys.identity.publicKey,
    );
    // A copy found here and removed before this phone next registered had
    // taken a message that was never read, and nothing said so (A1,
    // sixty-first fresh review 2027-01-01, measured).
    final found = _keepDevices(mine);
    _namesDue = false;
    _namesLooked = _since.elapsed;
    if (found) {
      _collectOrRetry();
    }
    return mine.contains(mailbox.device) && mine.first != mailbox.device;
  }

  bool _namesDue = false;
  Duration _namesLooked = Duration.zero;

  /// Listens again if the Subscription this phone listens by wakes nobody:
  /// taken off the server, or turned off there, with the socket left open,
  /// and nothing says so (R3, fifty-seventh fresh review, and S2,
  /// fifty-eighth, 2027-01-01, measured).
  Future<void> _lookAtWakeup() async {
    final w = _wakeup;
    if (!_wakeupDue || w == null) {
      return;
    }
    final works = await mailbox.subscriptionWorks(w.subscriptionId);
    _wakeupDue = false;
    if (!works && !_closed && identical(_wakeup, w)) {
      report({'event': 'wake-up-gone', 'subscription': w.subscriptionId});
      _relisten();
    }
  }

  /// Whether [deviceCheck] has gone since the server was last asked for the
  /// Subscription this phone listens by.
  bool _wakeupDue = false;

  /// Key packages being made: [close] waits, the key store in use.
  Future<void>? _publishing;

  /// One server answer's clock reading: kept, outbox stamps from this boot
  /// dated by it, then a purge if an hour has ended (F01-STEP3-PLAN.md: a
  /// purge is checked at sign-in, at every reading, and on the timer).
  void _onReading(ClockReading r) {
    if (_closed) {
      return;
    }
    try {
      if (!clock.take(r)) {
        return;
      }
    } on KeysError catch (e) {
      // Taken, but not saved: held in memory, and saved with the next
      // reading. It runs inside the server request, so a throw here made
      // an answer the server had stored look like a failed send (eighth
      // fresh review 2026-12-27).
      report({'event': 'clock-unsaved', 'error': e.message});
    }
    // Read in the chain, not here: this runs inside the server request, and
    // a store that fails a read would make a stored send look failed
    // (ninth fresh review 2026-12-28).
    _purges = _purges
        .then((_) async {
          // Runs even if close() has begun: close waits for this chain
          // before closing the history, and a dating queued before close
          // must not be dropped (tenth fresh review 2026-12-28).
          for (final (row, id, written) in clock.datable(history.outbox())) {
            await history.dateQueued(row, id, written);
          }
        })
        .catchError((Object e) {
          report({'event': 'outbox-date-failed', 'error': '$e'});
        });
    unawaited(_purgeIfDue());
  }

  /// Purges, on confirmed time only, if the earliest hour kept has ended;
  /// then sets the timer for the next hour's end. Never throws: a failure
  /// is reported and tried again at the next reading or timer.
  Future<void> _purgeIfDue() {
    if (_closed) {
      return _purges;
    }
    return _purges = _purges
        .then((_) async {
          final now = clock.confirmed;
          if (now == null || _closed) {
            return;
          }
          final kept = _givenUp.length;
          _givenUp.removeWhere((_, g) => !g.written.add(limit).isAfter(now));
          if (_givenUp.length != kept) {
            _saveState();
          }
          final first = history.earliest;
          if (first != null && !hourEnd(first).isAfter(now)) {
            final hours = history.hours.length;
            await history.purge(now);
            report({
              'event': 'purged',
              'hours': hours - history.hours.length,
              'at': now.toIso8601String(),
            });
            // A purge files outbox rows every recipient has: their waiting
            // statuses go to the rows now, not at the next start (sixth
            // fresh review 2026-12-27).
            if (!_closed) {
              await _writeLoadedEarly();
            }
          }
          _setPurgeTimer();
        })
        .catchError((Object e) {
          report({'event': 'purge-failed', 'error': '$e'});
        });
  }

  /// A timer to the end of the earliest hour kept, on confirmed time, so
  /// an open and idle client still purges.
  void _setPurgeTimer() {
    _purgeTimer?.cancel();
    _purgeTimer = null;
    final now = clock.confirmed;
    final int? first;
    try {
      first = history.earliest;
    } on KeysError catch (e) {
      // Looked at again soon, and no failure of whatever set the timer: a
      // send the server had taken and the history filed threw over it
      // (O4, forty-first fresh review 2026-12-31, measured).
      report({'event': 'purge-failed', 'error': e.message});
      if (!_closed) {
        _purgeTimer = Timer(collectRetry, _setPurgeTimer);
      }
      return;
    }
    if (now == null || first == null || _closed) {
      return;
    }
    var wait = hourEnd(first).difference(now);
    if (wait.isNegative) {
      wait = Duration.zero;
    }
    _purgeTimer = Timer(wait, () => unawaited(_purgeIfDue()));
  }

  /// Purges and outbox datings, one after another.
  Future<void> _purges = Future.value();

  /// Completes once every purge and outbox dating started so far is done.
  Future<void> get purgesSettled => _purges;
  Timer? _purgeTimer;

  /// The app calls this when it comes back to the foreground or the phone
  /// wakes: purges, on confirmed time, what fell due while asleep
  /// (F01-STEP3-PLAN.md, "Proof": an 8-hour sleep). The hour's timer may
  /// not have fired: Linux's CLOCK_MONOTONIC does not count time suspended
  /// (clock_gettime(2)); which clock Dart's timers run on is not checked
  /// here, so the app calls this on wake either way.
  Future<void> wake() => _purgeIfDue();

  /// Whether a purge waits on the timer for the earliest hour kept.
  bool get purgeScheduled => _purgeTimer != null;

  /// The one conversation with the phone named [peerName]: returned if it
  /// exists (waiting up to [inviteWait] for its invitation if the peer made
  /// it and this phone has not joined yet), else started here, under the
  /// id both phones work out ([oneToOneId]).
  ///
  /// Starting it: takes one of the peer's
  /// key packages, adds it, offers the commit, and once the server has taken
  /// it applies it and sends the welcome (RFC 9420 section 14: the welcome
  /// "MUST NOT be delivered to a new joiner until it's clear that the
  /// Commit has been accepted"). Returns the conversation. If the offer
  /// fails before it is sent, the conversation is dropped and the error
  /// thrown; if it may have reached the server, the conversation is kept
  /// for its catch-up (`open-unfinished`), and the next open to the same
  /// peer finishes that one instead of starting another. If only the
  /// welcome fails, the conversation stands and the welcome goes again at
  /// its next catch-up (`welcome-failed`, then `welcome-sent`).
  Future<Conversation> open(String peerName) async {
    final String? peer;
    try {
      peer = await mailbox.findDevice(peerName);
    } on MailboxError {
      // The link is down: the chat on the phone is given, if this name
      // was opened before and its chat is held (O11, thirty-sixth fresh
      // review 2026-12-30). By the signing key the server listed for the
      // name then, not by the name a member's credential carries, which
      // nothing checks (the signed roster, F26).
      final held = await _heldAs(peerName);
      if (held == null) {
        rethrow;
      }
      return held;
    }
    if (peer == null) {
      // Its Device is gone from the server, or its phone is to register
      // again: the chat is here all the same (O1, sixty-fifth fresh review
      // 2027-01-02, measured).
      final held = await _heldAs(peerName);
      if (held == null) {
        throw MailboxError('no device named $peerName');
      }
      return held;
    }
    // One at a time for a peer: a second call while the first runs gets
    // the first's answer. Both found no unfinished open and each made its
    // own conversation (thirty-second fresh review 2026-12-28, measured:
    // two opens at once returned two conversation ids). By the peer's
    // Device, not the name asked for: two spellings the server matches to
    // one Device made two (thirty-third, measured).
    return _opens[peer] ??= _open(peerName, peer).whenComplete(() {
      // Not returned: whenComplete waits for a future its callback
      // returns, and remove returns this very future.
      unawaited(_opens.remove(peer));
    });
  }

  /// The chat this phone holds with [peerName], by the signing key the server
  /// last listed for that name.
  Future<Conversation?> _heldAs(String peerName) async {
    final known = _peers[peerName];
    return known == null ? null : _heldWith(bytesOfHex(known));
  }

  /// The opens running now, by the peer's Device id.
  final Map<String, Future<Conversation>> _opens = {};

  Future<Conversation> _open(String peerName, String peer) async {
    // An open to this peer left unfinished (its answer lost) is finished,
    // not doubled: a second open made a second conversation, both caught
    // up and rekeyed for good (twenty-third fresh review 2026-12-28,
    // measured).
    // Kept until the app has it, so one a background collect finished
    // meanwhile is found too (twenty-fourth fresh review 2026-12-28,
    // measured: only one whose commit was still unsent was).
    for (final MapEntry(:key, :value) in _opening.entries.toList()) {
      if (value != peer) {
        continue;
      }
      final held = _conversations[key];
      if (held != null) {
        await _catchUp(held, ifHeld: true);
      }
      if (_conversations[key] != null && !_unoffered.containsKey(key)) {
        _forgetOpening(key, value);
        report({'event': 'opened', 'conversation': key, 'peer': peer});
        return _conversations[key]!;
      }
      if (_conversations[key] == null) {
        // Dropped by its catch-up: the server never took the add.
        _forgetOpening(key, value);
      } else {
        // Still unsent: the link is down; another conversation would be
        // no likelier to reach the server.
        throw MailboxError('the conversation with $peerName is not open yet');
      }
    }
    final Uint8List? listed;
    try {
      // The id is worked out from this phone's Device id: a phone started
      // offline has none yet (R4, review12_order_test: "register() first").
      await _register();
      if (peer == mailbox.device) {
        // Refused before one of this phone's own key packages is taken and
        // a conversation made for it (O12, thirty-sixth fresh review
        // 2026-12-30, measured: a key error "Duplicate signature key").
        throw const MailboxError('this phone cannot open a chat with itself');
      }
      listed = await mailbox.signingKeyOf(peer);
    } on MailboxError {
      // The link went since the name was looked up: as in [open] (O1,
      // fifty-sixth fresh review 2027-01-01, measured; and while this phone
      // registered, O1, fifty-seventh). Or the key listed now cannot be
      // read: the chat held is with the one listed before, as when none is
      // listed (K1, sixty-eighth, 2027-01-02, measured).
      final held = await _heldAs(peerName);
      if (held == null) {
        rethrow;
      }
      return held;
    }
    final peerKey = listed;
    if (peerKey == null) {
      // Gone since the name was looked up, as in [open].
      final held = await _heldAs(peerName);
      if (held == null) {
        throw MailboxError('$peerName lists no signing key');
      }
      return held;
    }
    final pair = [keys.identity.publicKey, peerKey];
    // Written with the next save: a missing entry only costs the chat
    // being given with the link down.
    _peers[peerName] = hexOf(peerKey);
    try {
      await _settleAll();
    } on MailboxError {
      // The link went since: as above (S1, sixty-eighth fresh review
      // 2027-01-02, measured).
      final held = await _heldAs(peerName);
      if (held == null) {
        rethrow;
      }
      return held;
    }
    // The chat this phone already holds with the peer, under whatever id:
    // one made before ids were worked out has a random one (O8), and one
    // made under a later id, an earlier one taken by a third phone, is
    // not found by the walk once that phone's commit is gone (O9). Each
    // time the two then got a second chat (thirty-sixth fresh review
    // 2026-12-30, measured).
    final already = await _heldWith(peerKey);
    if (already != null) {
      report({
        'event': 'opened',
        'conversation': conversationKey(already.id),
        'peer': peer,
      });
      return already;
    }
    String? refused;
    while (true) {
      // One chat for two phones: the id is worked out from the two Device
      // ids, and the phone whose first commit the server keeps has made the
      // chat (F01-STEP3-PLAN.md, "One chat for two phones"; Wire's kalium
      // MLSOneOnOneConversationResolver.kt has the same shape, its server
      // naming the conversation). Under a random id each, two people who
      // both tapped Start chat had two chats (P3, P4, thirty-third fresh
      // review 2026-12-28, measured).
      final slot = await _pairSlot(peer, pair);
      final k = conversationKey(slot.id);
      final held = _conversations[k];
      if (held != null) {
        if (await held.epoch() == BigInt.zero) {
          // This phone's own copy, nothing of it known to be kept: the
          // catch-up offers its add again, or drops the copy if the
          // server holds none or another's. Dropped, the walk is made
          // again: sent to wait for an invitation, an open after a death
          // just after the conversation was made waited 10.3 s and failed
          // with nothing on the server (O7, thirty-sixth fresh review
          // 2026-12-30, measured).
          await _catchUp(held);
          if (!identical(_conversations[k], held)) {
            continue;
          }
        }
        report({'event': 'opened', 'conversation': k, 'peer': peer});
        return held;
      }
      if (slot.first != null) {
        // The peer made the chat: its invitation may still be on its way.
        final existing = await _awaitInvited(k, peerName, pair);
        report({'event': 'opened', 'conversation': k, 'peer': peer});
        return existing;
      }
      // Another step has this id's copy in hand (a leftover being
      // settled, an invitation being joined): looked at again once it is
      // done.
      final busy = _inHand[k];
      if (busy != null) {
        await busy.future;
        continue;
      }
      _inHand[k] = Completer<void>();
      try {
        // Written before the key store makes the conversation, and gone in
        // the save that keeps its add ([_offer]'s): a copy the key store
        // holds between the two is dropped ([_settle]). With nothing
        // written, a key store that failed just after making it, or a
        // death there, left a copy no list of this client's named: the next
        // open threw "already held", and the peer's invitation into that id
        // was refused and deleted (O17, O18, thirty-sixth fresh review
        // 2026-12-30, measured).
        _unsettled[k] = null;
        try {
          _saveState();
        } on Object {
          _unsettled.remove(k);
          rethrow;
        }
        final Conversation conversation;
        final Change change;
        final BigInt epoch;
        try {
          // Signed with the key the peer's Device lists. Added unchecked,
          // one another phone had posted as the peer's let it read what was
          // written to the peer (K1, fifty-third fresh review 2027-01-01,
          // measured). RFC 9420 section 5.3.1 has the application check a
          // credential when a member is added. And whole: each damaged copy
          // of a good one cost a failed tap (K1, fifty-fourth, measured).
          var unfit = false;
          final kp = await mailbox.takeKeyPackage(
            peer,
            isTheirs: (bytes) {
              try {
                if (!_sameBytes(signerKeyOfPackage(bytes), peerKey)) {
                  return false;
                }
                final stands = keys.packageStands(bytes);
                unfit = unfit || !stands;
                return stands;
              } on KeysError {
                return false;
              }
            },
          );
          if (kp == null) {
            throw MailboxError(
              unfit
                  ? "none of $peerName's key packages is good now: they have "
                        "run out, or this phone's clock is wrong"
                  : '$peerName has no key packages left',
            );
          }
          conversation = await keys.start(id: slot.id);
          // Nothing held or sent yet (seventeenth fresh review 2026-12-28: a
          // failure here left a conversation of one in the key store).
          change = await conversation.add([kp]);
          epoch = await conversation.epoch() + BigInt.one;
        } on Object {
          try {
            await _settle(k, mine: true);
          } on Object {
            // Still written down: dropped before the next open or collect.
          }
          rethrow;
        }
        _unsettled.remove(k);
        // Kept with the held change, in the same save: an app that dies
        // between the two would offer the add again after a restart with no
        // welcome to follow, and the peer could never join (fourth fresh
        // review 2026-12-27). Not sent until the server takes the commit
        // ([_sendWelcome]).
        // With no wait between this and _offer's save, which writes both
        // (sixth fresh review 2026-12-27: a save from elsewhere in a gap here
        // could keep the welcome without its held change).
        _unwelcomed[k] = (
          peer: peer,
          name: peerName,
          welcome: change.welcome!,
        );
        // And that this open is not finished, in that save too: kept only
        // once the offer had failed, an app closed or killed during the offer
        // started again knowing nothing of it, and the next open made a second
        // conversation (thirty-third fresh review 2026-12-28, measured; the
        // plan: "unfinished opens are now remembered, in the saved state,
        // until the app has the conversation").
        _opening[k] = peer;
        final bool accepted;
        var posted = false;
        try {
          accepted = await _offer(
            conversation,
            change,
            epoch: epoch,
            to: [peer],
            posting: () => posted = true,
          );
        } on Object catch (e) {
          if (!posted) {
            // Failed before the add was sent (a store or sign-in failure):
            // the server holds nothing, so nothing is left to finish. A kill
            // between the save and the destroy leaves a conversation at epoch
            // 0 that the server holds no add for, which the first catch-up
            // drops.
            _opening.remove(k);
            await _dropCopy(conversation, k);
            rethrow;
          }
          // The server may hold the add (its answer lost). Left as a kill here
          // leaves it, held change and welcome kept: the next catch-up applies
          // the add and sends the welcome if the server holds it, and drops the
          // conversation at epoch 0 if not. Given up here, the add was applied
          // by that catch-up with no welcome left, and the peer never joined
          // (twenty-second fresh review 2026-12-28, measured).
          _conversations[k] = conversation;
          _opening[k] = peer;
          try {
            _saveState();
          } on MailboxError {
            // Kept in memory; the state names the held change and welcome.
          }
          report({
            'event': 'open-unfinished',
            'conversation': k,
            'error': '$e',
          });
          rethrow;
        }
        if (!accepted) {
          // This phone never offered a commit for this new conversation
          // before, so the one the server holds is not its own.
          _opening.remove(k);
          await _dropCopy(conversation, k);
          report({'event': 'open-lost', 'conversation': k, 'peer': peer});
          if (refused == k) {
            // Refused twice under one id, and the walk between found no
            // first commit there: the server's two answers disagree.
            throw MailboxError('the server already holds a commit for $k');
          }
          refused = k;
          // The peer's commit was kept first (or a third phone's, and the
          // walk skips that id): looked at again.
          continue;
        }
        _conversations[k] = conversation;
        // Kept until it goes: a welcome lost on the link goes again at the
        // conversation's next catch-up, after a restart too (client state).
        try {
          await _sendWelcome(k);
        } on MailboxError catch (e) {
          report({
            'event': 'welcome-failed',
            'conversation': k,
            'error': e.message,
          });
        }
        // The app has it now. A save that fails leaves the entry in the saved
        // state: after a restart the next open to this peer returns this
        // conversation.
        _opening.remove(k);
        try {
          _saveState();
        } on MailboxError catch (e) {
          report({'event': 'state-save-failed', 'error': e.message});
        }
        report({
          'event': 'opened',
          'conversation': conversationKey(conversation.id),
          'peer': peer,
          'commit-accepted': accepted,
        });
        return conversation;
      } finally {
        _release(k);
      }
    }
  }

  /// The id of the chat between this phone and Device [peer] as the server
  /// shows it, and the first commit it holds there, if any. Ids are tried
  /// in order of slot number. One whose first commit carries no snapshot
  /// signed by one of the two ([pair]: their public signing keys, as the
  /// server lists them until the signed roster, F26) was taken by someone
  /// else, since anyone can work the id out: it is skipped, by both
  /// phones alike, at one request each.
  Future<({Uint8List id, Envelope? first})> _pairSlot(
    String peer,
    List<Uint8List> pair,
  ) async {
    for (var slot = 0; ; slot++) {
      final id = pairChatId(pair[0], pair[1], slot);
      final first = await mailbox.commitAfter(id, BigInt.zero);
      if (first == null) {
        return (id: id, first: null);
      }
      try {
        if (first.extra.isEmpty) {
          throw const BytesRefused('no snapshot beside the commit');
        }
        await keys.verifySnapshot(
          Snapshot(groupInfo: first.extra[0]),
          id: id,
          trusted: pair,
          epoch: BigInt.one,
        );
        return (id: id, first: first);
      } on BytesRefused catch (err) {
        report({
          'event': 'slot-skipped',
          'conversation': conversationKey(id),
          'slot': slot,
          'error': err.message,
        });
      }
    }
  }

  /// Conversations the key store may hold that are not this client's, by
  /// conversation key, kept with the client's state. Null: a copy to drop
  /// (a conversation being made whose add is not kept yet, or one the
  /// server refused). A Device id: joined from that Device's welcome and
  /// not yet checked as the one chat with it. Written before the key store
  /// is, so that a failure or a death between the key store's step and
  /// this client's leaves the copy named here: it is not taken as a
  /// conversation at start, and is settled ([_settle]) before the next
  /// collect or open.
  final Map<String, String?> _unsettled = {};

  /// The signing key the server listed for each name opened, in hex.
  final Map<String, String> _peers = {};

  /// The conversation keys a step of this run is making, joining, checking
  /// or dropping the copy of, each done when that step is. A copy in hand
  /// is its step's to settle: a collect or another open that came by
  /// while an open was between writing its entry and making the
  /// conversation dropped it as a leftover, and the open went on with a
  /// conversation the key store no longer held, its commit kept by the
  /// server (W2, W4, W6, X1, thirty-seventh fresh review 2026-12-30,
  /// measured). In memory only: after a death nothing is in hand, and
  /// every entry is a leftover.
  final Map<String, Completer<void>> _inHand = {};

  void _release(String k) => _inHand.remove(k)?.complete();

  /// The signing key Device [device] lists, or null if it lists none
  /// that can be used: the server holds no such Device, or its key
  /// cannot be read. Thrown as a failed link, a welcome from a Device
  /// with an unreadable key stopped every collect for good, and an
  /// unchecked join from one every open (N1, N2, thirty-eighth fresh
  /// review 2026-12-30, measured).
  Future<Uint8List?> _keyOf(String device) async {
    try {
      return await mailbox.signingKeyOf(device);
    } on KeyUnreadable {
      return null;
    }
  }

  /// Settles every copy in [_unsettled], and gives those that could not be:
  /// each waits for the next collect or open. Nothing is taken from one
  /// until it is settled, so the other chats go on. Thrown, one Device the
  /// server would not show stopped every collect and every new chat (H1,
  /// sixty-seventh fresh review 2027-01-02, measured).
  Future<List<String>> _settleAll() async {
    final left = <String>[];
    for (final k in _unsettled.keys.toList()) {
      String? failed;
      try {
        await _settle(k);
      } on MailboxError catch (e) {
        if (e is! StoreError && !_answered(e)) {
          // The link, or the sign-in: nothing else would go either.
          rethrow;
        }
        failed = e.message;
      } on KeysError catch (e) {
        failed = e.message;
      }
      if (failed != null) {
        left.add(k);
        report({'event': 'not-settled', 'conversation': k, 'error': failed});
      }
    }
    return left;
  }

  /// Settles the copy under [k], if [_unsettled] names one: one joined
  /// from a welcome is checked as that welcome is ([_notThePairs]) and
  /// taken as a conversation if it passes; any other is dropped.
  ///
  /// [mine]: the caller is the step that has the copy in hand
  /// ([_inHand]); anyone else leaves such a copy to its step.
  Future<void> _settle(String k, {bool mine = false}) async {
    if (!_unsettled.containsKey(k)) {
      return;
    }
    if (mine) {
      return _settleNow(k);
    }
    if (_inHand.containsKey(k)) {
      return;
    }
    _inHand[k] = Completer<void>();
    try {
      await _settleNow(k);
    } finally {
      _release(k);
    }
  }

  Future<void> _settleNow(String k) async {
    if (!_unsettled.containsKey(k)) {
      return;
    }
    final from = _unsettled[k];
    final id = bytesOfHex(k);
    if (from != null && _conversations[k] == null && await keys.holds(id)) {
      final c = keys.conversation(id);
      final fromKey = await _keyOfSender(from, () async => id);
      var forged = fromKey == null ? 'its sender lists no signing key' : null;
      if (fromKey != null) {
        final pair = [keys.identity.publicKey, fromKey];
        forged = await _notThePairs(c, pair, await _pairSlot(from, pair));
      }
      if (forged == null) {
        _takeSettled(k, c);
        report({'event': 'joined', 'conversation': k, 'from': from});
        return;
      }
      report({
        'event': 'welcome-forged',
        'conversation': k,
        'from': from,
        'error': forged,
      });
    }
    if (_conversations[k] == null) {
      await keys.drop(id);
    }
    _forgetUnsettled(k);
  }

  /// Takes [c], checked, as conversation [k]: its [_unsettled] entry goes
  /// in a save that must succeed first, or the entry, still saved, had the
  /// conversation checked again after some later start against a server
  /// that may no longer hold its first commit.
  void _takeSettled(String k, Conversation c) {
    _stockTaken = true;
    final from = _unsettled.remove(k);
    try {
      _saveState();
    } on Object {
      _unsettled[k] = from;
      rethrow;
    }
    _conversations[k] = c;
  }

  /// Forgets the [_unsettled] entry for [k], its copy gone. A save that
  /// fails leaves the entry saved until the next save that succeeds, and
  /// a conversation is taken under [k] only through one ([_takeSettled],
  /// [_offer]).
  void _forgetUnsettled(String k) {
    _unsettled.remove(k);
    try {
      _saveState();
    } on MailboxError {
      // See above.
    }
  }

  /// Drops [c], this phone's own copy of conversation [k] that the server
  /// did not keep the first commit of. Named in [_unsettled] before the
  /// key store is asked: a destroy that failed left the copy held and in
  /// no list, and the invitation into the chat the server did keep was
  /// refused and deleted (O20, thirty-sixth fresh review 2026-12-30,
  /// measured).
  Future<void> _dropCopy(Conversation c, String k) async {
    if (_inHand.containsKey(k)) {
      // The caller's own step has it in hand.
      return _dropCopyNow(c, k);
    }
    _inHand[k] = Completer<void>();
    try {
      await _dropCopyNow(c, k);
    } finally {
      _release(k);
    }
  }

  Future<void> _dropCopyNow(Conversation c, String k) async {
    _unsettled[k] = null;
    _offeredCommits.remove(k);
    _conversations.remove(k);
    _unwelcomed.remove(k);
    _unoffered.remove(k);
    try {
      _saveState();
    } on MailboxError {
      // The store failed: the saved state still names the held change;
      // its conversation goes below, so nothing uses it.
    }
    await c.destroy();
    _forgetUnsettled(k);
  }

  /// How many ids of the chat with one person a chat that cannot be read is
  /// compared with. A later one is used only if others took all before it
  /// ([_pairSlot]). Ours.
  static const _slotsKnown = 16;

  /// The conversation this phone holds with the phone whose signing key
  /// is [peerKey] and nobody else, past its first epoch; null if none.
  Future<Conversation?> _heldWith(Uint8List peerKey) async {
    final me = keys.identity.publicKey;
    for (final MapEntry(key: k, value: c) in _conversations.entries.toList()) {
      final List<Uint8List> who;
      final waiting = _rejoining[k];
      if (waiting != null && waiting.first) {
        if (!waiting.trusted.any((t) => _sameBytes(t, peerKey))) {
          // With someone else: one that cannot be finished must not stop
          // this chat being opened.
          continue;
        }
        // A first join cut short: finished or given up now, or this open
        // would answer with a conversation the key store does not hold.
        await _catchUp(c, ifHeld: true);
        final joined = _conversations[k];
        if (joined != null && _rejoining[k] == null) {
          who = [for (final m in await joined.members()) m.publicKey];
          if (who.length == 2 && who.any((w) => _sameBytes(w, peerKey))) {
            return joined;
          }
        }
        continue;
      }
      final rejoining = _rejoining[k];
      if (rejoining != null) {
        // Not in the key store until its rejoin is finished.
        who = rejoining.trusted;
      } else {
        try {
          if (await c.epoch() == BigInt.zero) {
            continue;
          }
          who = [for (final m in await c.members()) m.publicKey];
        } on NotHeld {
          continue;
        } on KeysError {
          // The key store cannot read this one. With [peerKey] by its id, a
          // second chat must not be made beside it; with anyone else, it
          // stops nothing: thrown for each, one damaged chat kept this phone
          // from starting any other (G1, sixty-seventh fresh review
          // 2027-01-02, measured).
          if ([
            for (var slot = 0; slot < _slotsKnown; slot++)
              conversationKey(pairChatId(me, peerKey, slot)),
          ].contains(k)) {
            rethrow;
          }
          continue;
        }
      }
      if (who.length == 2 &&
          who.any((w) => _sameBytes(w, me)) &&
          who.any((w) => _sameBytes(w, peerKey))) {
        return c;
      }
    }
    return null;
  }

  /// Why [c], joined from a welcome, is not the one chat of this phone and
  /// the welcome's sender ([pair]: their signing keys; [slot]: the id and
  /// first commit the server shows for the two); null if it is.
  ///
  /// A welcome is checked against the commit the server holds for its
  /// epoch, as a catch-up checks a conversation: anyone holding one of
  /// this phone's key packages can make a group under a conversation's
  /// id, seen on the server, and a forgery joined first made the real
  /// welcome a second one, refused, and the first messages unreadable
  /// (twenty-second fresh review 2026-12-28, measured).
  ///
  /// And as the one chat of this phone and its sender: under the id
  /// worked out for the two, with those two and nobody else in it. Ids
  /// can be worked out by anyone, so without this a third phone holding a
  /// key package could put its own group on this phone under two other
  /// people's id.
  Future<String?> _notThePairs(
    Conversation c,
    List<Uint8List> pair,
    ({Uint8List id, Envelope? first}) slot,
  ) async {
    if (!_sameBytes(c.id, slot.id)) {
      return 'not the conversation id of this phone and its sender';
    }
    final members = await c.members();
    if (members.length != 2 ||
        !members.every((m) => pair.any((p) => _sameBytes(p, m.publicKey)))) {
      return 'its members are not this phone and its sender';
    }
    return _differsFromServer(c, slot.first);
  }

  /// Joins [welcome], which is into conversation [k], from Device [from].
  /// Named in [_unsettled] first: the key store joins before this client
  /// can check the conversation, and one that failed just after the join,
  /// or an app that died there, kept a third phone's group under two
  /// other people's id; the real invitation was then refused and deleted,
  /// and after a restart `open` gave that group (F1, F2, F3, thirty-sixth
  /// fresh review 2026-12-30, measured: 3 of 5 key store calls, 5 of 15
  /// deaths). Not named while this phone holds a copy of its own under
  /// [k]: the key store then refuses the welcome and joins nothing.
  Future<Conversation> _joinUnsettled(
    Uint8List welcome,
    String k,
    String from,
  ) async {
    if (_conversations[k] != null) {
      return keys.join(welcome);
    }
    _unsettled[k] = from;
    try {
      _saveState();
    } on Object {
      _unsettled.remove(k);
      rethrow;
    }
    try {
      return await keys.join(welcome);
    } on WelcomeUnmatched {
      _forgetUnsettled(k);
      rethrow;
    } on WelcomeForHeld {
      _forgetUnsettled(k);
      rethrow;
    }
  }

  /// The conversation under [k], which the server holds a first commit
  /// for: at once if this phone holds it, else once its invitation has
  /// been collected. Collects now, and again every [collectRetry] for
  /// [inviteWait]; then throws, and the next open looks again.
  Future<Conversation> _awaitInvited(
    String k,
    String peerName,
    List<Uint8List> pair,
  ) async {
    // On [_since], not the phone's clock: set back two minutes during the
    // wait, it held the tap as long (T1, fifty-sixth fresh review
    // 2027-01-01, measured).
    final until = _since.elapsed + inviteWait;
    var fromSnapshot = false;
    while (true) {
      final held = _conversations[k];
      if (held != null) {
        if (await held.epoch() > BigInt.zero) {
          return held;
        }
        // This phone's own copy, its first commit not kept: the catch-up
        // drops it, and the invitation can then be joined.
        await _catchUp(held, ifHeld: true);
        if (identical(_conversations[k], held)) {
          return held;
        }
        continue;
      }
      // One pass of a collect, and no longer than the wait. Not the
      // whole collect: it goes round again for each wake-up folded into
      // it, and awaited to its end, an open with a 3 s wait ended after
      // 16 s of wake-ups (L1, thirty-eighth fresh review 2026-12-30,
      // measured). Not past the wait: a read the link held for 6 s held
      // the open with it, where the plan says it throws and the next
      // open looks again (L2 to L5, thirty-ninth fresh review, measured
      // on 2026-12-31 with the pass awaited to its end: no answer in
      // 30 s). The pass left behind goes on and its error is its own.
      final began = _since.elapsed;
      final left = until - began;
      if (left > Duration.zero) {
        await Future.any<void>([
          // One already running is waited for, not folded into: its end
          // is looked for below. Its error is its own caller's.
          if (_collecting)
            _pass.future.then((_) {}, onError: (_) {})
          else
            _collectOnePass(),
          Future<void>.delayed(left),
        ]);
      }
      if (_conversations[k] != null) {
        continue;
      }
      final now = _since.elapsed;
      // Kept back from the wait for one more collect: three times what the
      // last took, so that one that finds the link a little slower still
      // ends in time.
      final took = (now - began) * 3;
      final reserve = took > _leastReserve ? took : _leastReserve;
      final rest = until - now - reserve;
      if (!_closed && rest <= Duration.zero && !fromSnapshot) {
        // The invitation has not come and no time is left for another
        // collect: it may never come. Joined from the snapshot only if the
        // server, asked now, holds none for this phone: a phone that joins
        // so cannot read what the peer wrote before it joined, which an
        // invitation still waiting would have let it read. Asked now, and
        // not taken from what the last collect found: that one can have
        // been held by the link (B2, fortieth fresh review 2026-12-31,
        // measured), or have read what waits long ago and then caught up
        // every other chat over a slow link (M1, forty-first, measured);
        // and on a phone woken all the time the next is always running
        // already (M2, forty-first, measured). No answer within the wait
        // is no word on it.
        bool? waits;
        await Future.any<void>([
          _invitationWaits(k).then((w) => waits = w, onError: (_) {}),
          Future<void>.delayed(until - _since.elapsed),
        ]);
        if (waits ?? false) {
          continue;
        }
        if (waits == false) {
          fromSnapshot = true;
          await _joinFromSnapshot(k, pair);
          if (_conversations[k] != null) {
            continue;
          }
        }
      }
      if (_closed || _since.elapsed >= until) {
        throw MailboxError(
          'the conversation with $peerName exists and its invitation has '
          'not arrived',
        );
      }
      // The last look falls near the end of the wait, whatever the retry.
      final pause = rest > Duration.zero && rest < collectRetry
          ? rest
          : collectRetry;
      final still = until - _since.elapsed;
      await Future<void>.delayed(pause < still ? pause : still);
    }
  }

  /// Whether an invitation into [k] waits on the server for this phone,
  /// one being joined now included: it is acknowledged after the join.
  Future<bool> _invitationWaits(String k) async {
    final reading = _Reading();
    while (!reading.ended) {
      for (final e in await _readWaiting(reading)) {
        if (e.label != Label.welcome) {
          continue;
        }
        try {
          if (conversationKey(await keys.inspect(e.bytes)) == k) {
            return true;
          }
        } on WelcomeUnmatched {
          // For no key package of this phone's.
        } on BytesRefused {
          // No invitation.
        }
      }
    }
    return false;
  }

  /// The least time [_awaitInvited] keeps back for its last collect.
  static const _leastReserve = Duration(milliseconds: 500);

  /// Joins conversation [k], which the peer made and whose invitation has
  /// not come, from the snapshot beside the newest commit the server holds
  /// for it (RFC 9420 section 12.4.3.2, an external commit, as a rejoin
  /// is). The snapshot must be signed by one of [pair], this phone's and
  /// the peer's signing keys, and the conversation joined must hold those
  /// two and nobody else, or it is dropped. Does nothing if the server
  /// holds no such snapshot.
  ///
  /// An invitation is sent to a Device, once. One sent to a Device the
  /// server no longer holds, or refused and deleted because its sender's
  /// Device was gone when it was collected, never comes, and every open
  /// then failed for good while the peer held a chat this phone was never
  /// in (V2, V3, V4, thirty-ninth fresh review 2026-12-30, measured).
  ///
  /// Written down as a rejoin before the key store is touched, so a
  /// failure or a death part way is finished by the next catch-up.
  Future<void> _joinFromSnapshot(String k, List<Uint8List> pair) async {
    for (var busy = _inHand[k]; busy != null; busy = _inHand[k]) {
      await busy.future;
    }
    if (_conversations[k] != null || _unsettled.containsKey(k)) {
      return;
    }
    _inHand[k] = Completer<void>();
    try {
      final id = bytesOfHex(k);
      final first = await mailbox.commitAfter(id, BigInt.zero);
      if (first == null || first.extra.isEmpty) {
        return;
      }
      // The note and the join under one hold of the lock: a catch-up
      // between them would finish the join, or give it up, first.
      await _locked(k, () async {
        _rejoining[k] = (
          snapshot: Snapshot(groupInfo: first.extra[0]),
          trusted: pair,
          first: true,
        );
        _conversations[k] = keys.conversation(id);
        try {
          _saveState();
        } on Object {
          _rejoining.remove(k);
          _conversations.remove(k);
          rethrow;
        }
        if (!await _rejoinFromServer(k)) {
          // No snapshot there that one of the two signed.
          _giveUpFirstJoin(k);
        }
      });
      if (_conversations[k] == null) {
        return;
      }
      report({'event': 'joined-from-snapshot', 'conversation': k});
    } finally {
      _release(k);
    }
  }

  /// Forgets the first join of [k] noted in [_rejoining], of which the key
  /// store holds nothing: the next open looks at the server again.
  void _giveUpFirstJoin(String k) {
    _rejoining.remove(k);
    _conversations.remove(k);
    _saveState();
  }

  /// Gives up the first join of [k] noted in [_rejoining] and not taken by
  /// the server, whatever the key store holds of it: the invitation into
  /// the chat has come, and a phone that joins by it can read what the
  /// peer wrote before. Refused as one into a chat being rejoined, it was
  /// deleted, the messages were lost, and with a third phone's commits in
  /// the way the chat could never be opened (N3, forty-first fresh review
  /// 2026-12-31, measured).
  ///
  /// Not if the server holds the join's commit: the others may have
  /// followed it, and the invitation is then into an epoch they have left.
  /// Asked of the server, not taken from what this phone noted: noted as
  /// not taken, a good copy was thrown away (A4, forty-second fresh review
  /// 2026-12-31, measured); offered again to find out, the join was taken
  /// then, and the messages were lost (A3, measured).
  Future<void> _dropFirstJoin(String k) async {
    if (!(_rejoining[k]?.first ?? false)) {
      return;
    }
    final c = _conversations[k] ?? keys.conversation(bytesOfHex(k));
    if (!await keys.holds(c.id)) {
      _giveUpFirstJoin(k);
      return;
    }
    if (await _serverHoldsEpochOf(c)) {
      return;
    }
    _rejoining.remove(k);
    await _dropCopy(c, k);
  }

  /// Whether the commit the server holds into [c]'s epoch is the one this
  /// phone is there by: their confirmation tags are the same.
  ///
  /// None is asked for once more: believed at once, one wrong empty answer
  /// had a good copy dropped, and a message in it was lost (A2,
  /// sixty-eighth fresh review 2027-01-02, measured).
  Future<bool> _serverHoldsEpochOf(Conversation c) async {
    final before = await c.epoch() - BigInt.one;
    final theirs =
        await mailbox.commitAfter(c.id, before) ??
        await mailbox.commitAfter(c.id, before);
    if (theirs == null || theirs.extra.isEmpty) {
      return false;
    }
    try {
      return _sameBytes(
        Snapshot(groupInfo: theirs.extra[0]).confirmationTag,
        await c.confirmationTag(),
      );
    } on BytesRefused {
      return false;
    }
  }

  /// Whether [c], joined for the first time from a snapshot, holds [pair]
  /// and nobody else; if not it is dropped, nothing of it offered.
  Future<bool> _holdsOnly(Conversation c, List<Uint8List> pair) async {
    final members = await c.members();
    if (members.length == 2 &&
        members.every((m) => pair.any((p) => _sameBytes(p, m.publicKey)))) {
      return true;
    }
    final k = conversationKey(c.id);
    _rejoining.remove(k);
    await _dropCopy(c, k);
    report({
      'event': 'snapshot-join-dropped',
      'conversation': k,
      'error': 'its members are not this phone and its peer',
    });
    return false;
  }

  /// Sends chat [text] to every other member of [conversation] and returns
  /// its message id. The message is in the outbox first ([prepare]): after
  /// a failure, [deliver] sends it again, and so does [resendOutbox], after
  /// a restart too.
  Future<Uint8List> send(Conversation conversation, String text) async {
    final o = await _prepareRow(conversation, text);
    await deliver(o);
    return o.messageId;
  }

  /// Wraps chat [text] as MIMI content (draft-ietf-mimi-content-10), with
  /// its id, encrypts it once, and puts it in the outbox, stamped with the
  /// time on the server's clock (or, before the first reading of this
  /// boot, the time since boot): it stays there, shown as not sent, until
  /// the server has taken it for every recipient.
  Future<Outgoing> prepare(Conversation conversation, String text) async {
    final o = await _prepareRow(conversation, text);
    try {
      o._recipients = await _others(conversation, all: true);
    } on Object catch (e) {
      // In the outbox, and given to nobody to deliver: [resendOutbox]'s.
      _prepared.remove(hexOf(o.messageId));
      _retrySends(conversationKey(conversation.id));
      if (e is KeysError) {
        throw _notSentYet(e);
      }
      rethrow;
    }
    return o;
  }

  /// [prepare] without looking the recipients up: [_deliverNow] does.
  Future<Outgoing> _prepareRow(Conversation conversation, String text) async {
    // Kept before anything that needs the server: preparing looks the
    // recipients' Devices up, and a phone started offline knows none yet,
    // so the message was lost before it reached the outbox (measured
    // 2026-12-28, proof_test: two messages written offline after a
    // restart, outbox 0).
    final o = await _prepare(
      conversation,
      textType,
      Uint8List.fromList(utf8.encode(text)),
      seal: false,
    );
    final s = clock.stamp();
    try {
      o._row = await history.queue(
        conversation: o.conversation,
        id: o.messageId,
        record: _outRecord(o.plain, text),
        written: s.written,
        boot: s.boot,
        uptime: s.uptime,
        floor: s.floor,
      );
      _queuedAt[hexOf(o.messageId)] = mailbox.uptime();
    } on KeysError catch (e) {
      // Written, and failed after: in the outbox all the same, and sent
      // from there.
      if (history.outbox().any((q) => _sameBytes(q.id, o.messageId))) {
        _retrySends(conversationKey(conversation.id));
        throw _notSentYet(e);
      }
      rethrow;
    }
    // Not sealed: left in the outbox for [resendOutbox], which seals it
    // again once the server answers.
    try {
      await _finishWaitingRejoin(conversationKey(conversation.id));
    } on MailboxError {
      _retrySends(conversationKey(conversation.id));
      rethrow;
    } on KeysError catch (e) {
      _retrySends(conversationKey(conversation.id));
      // In the outbox, and not sent: the app is told so, as when the link
      // is down.
      throw MailboxError('not sent yet: rejoining (${e.message})');
    }
    try {
      await _seal(o, conversation);
    } on KeysError catch (e) {
      _retrySends(conversationKey(conversation.id));
      // In the outbox, and not sent, as on a dead link: [resendOutbox]
      // seals it again. Thrown as the key store's own error, an app that
      // took that for "failed" and let the person send again delivered
      // the message twice (K15, thirty-fifth fresh review 2026-12-29).
      throw _notSentYet(e);
    }
    // Its sender's until [deliver] ends: not resent by [resendOutbox]
    // meanwhile.
    _prepared.add(hexOf(o.messageId));
    return o;
  }

  /// A failure of the phone's own store over a message that is in the
  /// outbox, for the app: not sent yet, and sent from there. As the
  /// store's own error, an app that took it for "failed" and let the
  /// person send again delivered the message twice (K15, thirty-fifth
  /// fresh review 2026-12-29; O2, forty-first 2026-12-31: eight more
  /// places).
  static MailboxError _notSentYet(KeysError e) =>
      MailboxError('not sent yet: the key store (${e.message})');

  /// A sent message's record: what history shows for it, and its MIMI
  /// content, kept so it can be encrypted again after a restart.
  Uint8List _outRecord(Uint8List plain, String text) {
    final shown =
        jsonDecode(
              utf8.decode(
                ChatMessage(
                  conversation: Uint8List(0),
                  id: Uint8List(0),
                  time: DateTime.utc(0),
                  due: DateTime.utc(0),
                  outgoing: true,
                  senderName: keys.identity.name,
                  contentType: textType,
                  text: text,
                ).record,
              ),
            )
            as Map<String, Object?>;
    return Uint8List.fromList(
      utf8.encode(jsonEncode({...shown, 'plain': hexOf(plain)})),
    );
  }

  /// Sends [o] to each of its recipients. Safe to call again after a
  /// failure: the server keeps one copy per recipient.
  ///
  /// First brings the conversation up to date with the server (see the
  /// comment in the body for when that costs more than one read). Then, if
  /// its group state is no longer the one [o] was encrypted in, encrypts
  /// the same content again (same message id) for the members now in it.
  /// Without this a message written before this phone saw another member's
  /// key refresh is unreadable to everyone (D9, found 2026-12-13). This
  /// phone's own commits wait until the server has taken the message
  /// ([_sendsTaken]). Another member's commit that lands after the check
  /// and before the server takes the message still loses it: that window
  /// is open (D9).
  Future<void> deliver(Outgoing o) async {
    if (o._settled) {
      // Taken for a message that never had a row, one given up on was sent
      // at the second try (J1, J2, forty-third fresh review 2026-12-31,
      // measured).
      return;
    }
    final row = o._row;
    if (row == null) {
      return _deliverNow(o);
    }
    // One send of an outbox message at a time: a second waits for the
    // first, then goes only if it is still unsent.
    final id = hexOf(o.messageId);
    for (
      var running = _delivering[id];
      running != null;
      running = _delivering[id]
    ) {
      await running.then((_) {}, onError: (_) {});
    }
    final List<Queued> waiting;
    try {
      waiting = history.outbox();
    } on KeysError catch (e) {
      // [resendOutbox]'s from here. Kept as its sender's, it was never
      // sent again in that run, nor could it be discarded (D1,
      // forty-second fresh review 2026-12-31, measured).
      _prepared.remove(id);
      _retrySends(conversationKey(o.conversation));
      throw _notSentYet(e);
    }
    if (!waiting.any(
      (q) => q.row == row && _sameBytes(q.id, o.messageId) && !_sentToAll(q),
    )) {
      o
        .._row = null
        .._settled = true;
      _prepared.remove(id);
      return;
    }
    try {
      await _deliverRow(row, o);
    } on MailboxError catch (e) {
      // The phone's to send from here. Nothing else did on a quiet chat:
      // it waited for the next collect (K1, forty-third fresh review
      // 2026-12-31, measured).
      if (!_stopIfRefused(e)) {
        _retrySends(conversationKey(o.conversation));
      }
      rethrow;
    } on KeysError catch (e) {
      _retrySends(conversationKey(o.conversation));
      throw _notSentYet(e);
    }
  }

  /// Sends outbox row [row] as [o], holding it from [resendOutbox] and
  /// [discard] while it runs.
  ///
  /// Held by message id, not row: a row number freed by this send can be
  /// taken by a message prepared before this send's end (fourth fresh
  /// review 2026-12-27).
  Future<void> _deliverRow(int row, Outgoing o) async {
    final id = hexOf(o.messageId);
    final done = Completer<void>();
    _delivering[id] = done.future;
    try {
      await _deliverNow(o);
    } on TooLarge {
      _wasRefused.add(id);
      _saveState();
      rethrow;
    } finally {
      // Its own future, completed just below: removed, not awaited.
      _delivering.remove(id)?.ignore();
      _prepared.remove(id);
      done.complete();
    }
  }

  /// Runs what goes before a message. Too large for the server, that is no
  /// reason to hold the message back for its size: a failure like any other,
  /// tried again (L2, fiftieth fresh review 2027-01-01, measured: the
  /// message stayed after the server took the invitation again).
  Future<void> _before(Future<void> Function() call) async {
    try {
      await call();
    } on TooLarge catch (e) {
      throw MailboxError('not sent yet: ${e.message}');
    }
  }

  Future<void> _deliverNow(Outgoing o) async {
    await _before(_register);
    final k = conversationKey(o.conversation);
    late Conversation sealedIn;
    for (var tries = 1; ; tries++) {
      // Check and encrypt under the conversation's lock, so this phone's own
      // key refresh cannot land between them and leave the message in an
      // epoch the server does not hold (found in review 2026-12-13). The
      // sending itself is outside it: a slow link must not hold a collect.
      Future<void> seal() => _locked(k, () async {
        var c = _conversations[k] ?? keys.conversation(o.conversation);
        // One read when nothing moved (the usual case). The full catch-up
        // when the server holds a commit beyond this phone's epoch, when a
        // change of this phone's own has not reached the server, and once
        // per conversation after start (a change lost before a restart: its
        // self-check finds it).
        c = await _inStep(c);
        o._past.addAll([?_notFollowed[k]]);
        final epoch = await c.epoch();
        // The link failed before the first copy could be asked about, and
        // this phone has followed a change since. Not for one it could not
        // follow: that got in front of nothing (O2, O4, forty-eighth fresh
        // review 2027-01-01, measured).
        final first = _firstTimes[hexOf(o.messageId)];
        if (first != null &&
            first.epoch != epoch &&
            await _crossed(c, first.epoch, first.time, {})) {
          _forgetFirst(o);
        }
        if (o._needsSeal) {
          await _seal(o, c);
          o._needsSeal = false;
        } else if (epoch != o.epoch ||
            !_sameBytes(await c.confirmationTag(), o._tag)) {
          final from = o.epoch;
          await _seal(o, c);
          o._resealed++;
          report({
            'event': 'resealed',
            'conversation': k,
            'message-id': hexOf(o.messageId),
            'from-epoch': '$from',
            'epoch': '$epoch',
          });
        }
        // The peer can read nothing before the welcome: it goes first, and
        // if it cannot the message waits (fifth fresh review 2026-12-27:
        // sent ahead, it was lost).
        if (_unwelcomed.containsKey(k)) {
          await _sendWelcome(k);
        }
        if (_unwelcomed.containsKey(k)) {
          throw MailboxError('the welcome for $k has not gone yet');
        }
        sealedIn = c;
      });
      await _before(seal);
      final sending = _sendToAll(o, sealedIn);
      final bool taken;
      final inFlight = _sending.putIfAbsent(k, () => {})..add(sending);
      try {
        taken = await sending;
      } finally {
        inFlight.remove(sending);
        if (inFlight.isEmpty && identical(_sending[k], inFlight)) {
          _sending.remove(k);
        }
      }
      if (taken) {
        break;
      }
      // Encrypted again and sent again, until no key change gets in first:
      // the same message id, so a member who did read a copy drops the
      // other. Not under the lock while it goes, so again a change can.
      report({
        'event': 'crossed-key-change',
        'conversation': k,
        'message-id': hexOf(o.messageId),
      });
      if (tries == _rejoinTries) {
        throw MailboxError('key changes in $k kept getting in first');
      }
    }
    // Counted once the server holds it for everyone, and once only,
    // however many times it was delivered.
    if (o._chat && !o._counted) {
      o._counted = true;
      try {
        await sealedIn.countSent();
      } on KeysError catch (e) {
        // The message went; this send must not say it failed, or it would
        // be sent again. The count is one short, so the change comes one
        // message later.
        report({
          'event': 'count-failed',
          'conversation': k,
          'message-id': hexOf(o.messageId),
          'error': e.message,
        });
        return;
      }
      _keyChangeIfDue(sealedIn);
    }
  }

  /// Conversations (hex) whose last rejoin the server refused, another
  /// commit having taken its epoch: this phone is in an epoch nobody else
  /// is in until it has rejoined again. In memory only: after a start the
  /// first use checks the epoch anyway ([_checked]).
  final Set<String> _refusedRejoin = {};

  /// [c] brought up to date with the server if anything says it is not,
  /// before something is encrypted in it. The caller holds its lock.
  ///
  /// Again while the rejoin a catch-up made was refused: a message sealed
  /// after such a one was in an epoch the server had refused, and was
  /// filed as sent where nobody could read it (C3, fortieth fresh review
  /// 2026-12-31, measured). Given up after [_rejoinTries], the message
  /// not sent, rather than for as long as others keep getting in first.
  Future<Conversation> _inStep(Conversation given) async {
    final k = conversationKey(given.id);
    var c = given;
    if (!_conversations.containsKey(k) &&
        !_rejoining.containsKey(k) &&
        !await keys.holds(c.id)) {
      // Given up already, by an earlier call (E1, forty-fourth).
      throw MailboxError('$k is not joined yet');
    }
    // Asked first, whatever else is to be caught up on: a junk commit not
    // noted here had everything sent twice after a start (J1, forty-eighth
    // fresh review 2027-01-01, measured).
    final looked = _rejoining.containsKey(k)
        ? (behind: false, lost: false)
        : await _changeAfter(c, k);
    final must =
        looked.behind ||
        !_checked.contains(k) ||
        _rejoining.containsKey(k) ||
        _unoffered.containsKey(k) ||
        _belowUnseen.contains(k) ||
        _refusedRejoin.contains(k);
    if (must || looked.lost) {
      await _catchUpNow(c);
      for (var i = 1; _refusedRejoin.contains(k) && i < _rejoinTries; i++) {
        await _catchUpNow(_conversations[k] ?? c);
      }
      if (_refusedRejoin.contains(k)) {
        throw MailboxError('not in step with the others in $k yet');
      }
      final now = _conversations[k];
      if (now == null && !await keys.holds(c.id)) {
        // Given up for the invitation that waits. Handed back, the dead
        // copy gave the app "No group found" (E1, forty-third fresh review
        // 2026-12-31, measured).
        throw MailboxError('$k is not joined yet');
      }
      c = now ?? c;
    }
    return c;
  }

  /// Whether the server has a change beyond [c]'s epoch, or no longer has
  /// the one this phone is in by. A server put back from a backup took
  /// messages in an epoch it held no change to, and the other phone could
  /// not read them (P2, P4, fifty-first fresh review 2027-01-01, measured).
  /// One read for both.
  Future<({bool behind, bool lost})> _changeAfter(
    Conversation c,
    String k,
  ) async {
    final epoch = await c.epoch();
    final ids = await mailbox.commitIds(c.id, epoch);
    _seenInto(k, epoch, ids.into);
    final after = ids.after;
    return (
      behind: after != null,
      lost: epoch > BigInt.zero && _cameBy[k] != (epoch: epoch, id: ids.into),
    );
  }

  /// The last epoch another member was heard from in, by conversation (hex),
  /// and who was (places in the key tree): it made the change into it, or
  /// wrote something in it this phone could decrypt.
  final Map<String, ({BigInt epoch, Set<int> from})> _peerIn = {};

  /// Notes that the member at [index] is in [epoch] of [k].
  void _heard(String k, BigInt epoch, int? index) {
    if (index == null) {
      return;
    }
    // It is in the chat: its invitation is done with.
    final invited = _invited.remove(k) != null;
    final now = _peerIn[k];
    if (!invited &&
        (now != null &&
            (now.epoch > epoch ||
                (now.epoch == epoch && now.from.contains(index))))) {
      return;
    }
    if (now == null || now.epoch <= epoch) {
      _peerIn[k] = (
        epoch: epoch,
        from: {if (now?.epoch == epoch) ...now!.from, index},
      );
    }
    _trySave();
  }

  /// Whether every other member was heard from in [epoch] of [c]: with one
  /// of them not, what this phone writes there may be unreadable to it and
  /// stand as sent (G3, fifty-fourth fresh review 2027-01-01, measured).
  Future<bool> _allIn(Conversation c, BigInt epoch) async {
    final heard = _peerIn[conversationKey(c.id)];
    if (heard == null || heard.epoch != epoch) {
      return false;
    }
    final me = await c.ownIndex();
    return (await c.members()).every(
      (m) => m.index == me || heard.from.contains(m.index),
    );
  }

  /// The place of whoever made the commit [e] in [c], now in the epoch it
  /// led to, by the snapshot beside it. Null if that cannot be said, or it
  /// was this phone.
  Future<int?> _madeBy(Conversation c, Envelope e) async {
    if (e.extra.isEmpty) {
      return null;
    }
    try {
      final key = signerKeyOf(e.extra[0]);
      if (_sameBytes(key, keys.identity.publicKey)) {
        return null;
      }
      for (final m in await c.members()) {
        if (_sameBytes(m.publicKey, key)) {
          return m.index;
        }
      }
    } on KeysError {
      // Nobody is noted.
    }
    return null;
  }

  /// The commit each conversation (hex) came to its epoch by, by the
  /// server's id; a null id for an epoch the server holds none for and this
  /// phone cannot give it ([_putBack]). Looked up once in each epoch.
  final Map<String, ({BigInt epoch, String? id})> _cameBy = {};

  /// Notes that the server now has the commit [k] came to [epoch] by as [id].
  ///
  /// Under another id than before, or none: the server was put back, and the
  /// other phone may have given the commit back first. This phone then misses
  /// nothing, but a key package it used is handed out again there, so they
  /// are counted (K1, K2, fifty-seventh fresh review 2027-01-01, measured).
  void _seenInto(String k, BigInt epoch, String? id) {
    final was = _cameBy[k];
    if (was != null && was.epoch == epoch && was.id != id) {
      _stockTaken = true;
    }
  }

  /// The change beyond this phone's epoch that a catch-up could not follow,
  /// by conversation (hex): each send takes its own note of it ([_crossed]).
  /// Not one only seen there: with one wrong empty answer the catch-up never
  /// had it, and a message or a call it got in front of stood as sent and
  /// could not be read (G3, G5, sixty-second fresh review 2027-01-01,
  /// measured).
  final Map<String, String> _notFollowed = {};

  static const _rejoinTries = 5;

  /// Whether another member's key change that leaves epoch [epoch] of [c]
  /// reached the server before a blob encrypted in that epoch did, stored
  /// at [stored]. The others then may have moved on before they collected
  /// it, and keep no keys for an epoch they have left: it was lost, with
  /// this phone showing it sent (DECISIONS.md, 2026-12-13, left open there;
  /// E3, forty-sixth fresh review 2027-01-01, measured). One stored before
  /// the change is read: a phone reads what waits once the server has the
  /// change and before it moves ([_drain]).
  ///
  /// Not one in [past]: changes the catch-up before this send encrypted
  /// could not follow. One it has been sent again for is not among them: if
  /// the catch-up missed that again, it got in front again (N5, sixty-third
  /// fresh review 2027-01-01, measured). A junk commit, which anyone can
  /// post and nobody can follow, stays beyond the phone's epoch and gets in
  /// front of nothing (the whole suite of 2027-01-01, measured: every send
  /// after one failed).
  Future<bool> _crossed(
    Conversation c,
    BigInt epoch,
    DateTime? stored,
    Set<String> past,
  ) async {
    // None is asked for once more: believed at once, one wrong empty answer
    // had a message stand as sent that nobody could read (W1, sixty-seventh
    // fresh review 2027-01-02, measured). One more short read for each send,
    // after the server has the message.
    final change =
        await mailbox.commitAfter(c.id, epoch) ??
        await mailbox.commitAfter(c.id, epoch);
    if (change == null || past.contains(change.id)) {
      return false;
    }
    final at = DateTime.tryParse(change.stored ?? '');
    if (at != null && stored != null && at.isAfter(stored)) {
      return false;
    }
    return true;
  }

  /// False if a key change got in first ([_crossed]): not filed as sent, to
  /// be encrypted and sent again.
  Future<bool> _sendToAll(Outgoing o, Conversation c) async {
    // At each delivery, a retry too: sent to the Devices remembered from
    // the first try, a message or a read tick went to one its member had
    // left meanwhile, was filed as sent and reached nobody (C2, fortieth
    // fresh review 2026-12-31, measured). Here and not under the
    // conversation's lock: a lookup the link held there held every collect
    // with it (kept_test, "ticks being sealed stay in the kept state",
    // 2026-12-31, measured). This phone's own key change waits for it, as
    // for the sending ([_sendsTaken]).
    o._recipients = await _others(c, all: true);
    _begun.add(hexOf(o.messageId));
    if (_wasRefused.remove(hexOf(o.messageId))) {
      // Saved before it goes: it may arrive this time, and the app die
      // (G1, fifty-first fresh review 2027-01-01, measured: given up after
      // that, it did not come back though he had read it).
      try {
        _saveState();
      } on MailboxError {
        _wasRefused.add(hexOf(o.messageId));
        rethrow;
      }
    }
    DateTime? last;
    var dated = true;
    for (final to in o.recipients) {
      final a = await mailbox.sendAnswer(
        to: to,
        label: o._chat ? Label.message : Label.status,
        bytes: o.blob,
        uploadKey: o.uploadKey,
      );
      // Due the limit after the server stored the first copy; with no
      // stored time in the answer, its Date (F01-STEP3-PLAN.md, "Sent").
      if (a.stored == null) {
        report({
          'event': 'no-stored-time',
          'message-id': hexOf(o.messageId),
          'date': '${a.date}',
        });
      }
      final at = a.stored;
      if (at == null) {
        dated = false;
      } else if (last == null || at.isAfter(last)) {
        last = at;
      }
      final date = a.date;
      _tookFirst(
        o,
        date == null ? a.stored : _notAfter(a.stored, date),
      );
    }
    if (o.recipients.isNotEmpty &&
        await _crossed(c, o.epoch, dated ? last : null, o._past)) {
      _forgetFirst(o);
      return false;
    }
    final row = o._row;
    if (row == null) {
      return true;
    }
    // Every recipient has it. With no recipient (alone in the
    // conversation) the server took nothing: the time is the server's as
    // this phone knows it, and with none confirmed the row waits.
    final time = o._sentAt ?? clock.confirmed;
    if (time == null) {
      report({'event': 'sent-undated', 'message-id': hexOf(o.messageId)});
      return true;
    }
    o._row = null;
    await _fileSent(o.conversation, row, o.messageId, time);
    return true;
  }

  /// Moves a message every recipient has from the outbox to history, with
  /// the statuses that came meanwhile. Never throws: the server has the
  /// message, so the send must not say it failed and be sent again (fourth
  /// fresh review 2026-12-27). If the store fails, the row is left; once
  /// its due time is written ([History.sentQueued]) a resend or the next
  /// start files it without sending.
  Future<void> _fileSent(
    Uint8List conversation,
    int row,
    Uint8List id,
    DateTime time,
  ) async {
    final hex = hexOf(id);
    try {
      await _stored(() => history.sentQueued(row, id, time, time.add(limit)));
      await _stored(() => history.finishSend(row, id));
      _setPurgeTimer();
      if (_unfiled.remove(hex) != null) {
        _saveState();
      }
      report({'event': 'sent-kept', 'message-id': hex});
      try {
        await _applyEarlyTicks(id, time);
      } finally {
        if (!_moved.isClosed) {
          _moved.add((conversation: conversation, messageId: id));
        }
      }
    } on MailboxError catch (e) {
      // Noted in the client's state too, for a failure before the due time
      // reached the row: until filed the message is not shown unsent, not
      // offered for discard, and not sent again (fifth fresh review
      // 2026-12-27). Lost only if that save fails as well; the message is
      // then resent while younger than the limit, and the receiver drops
      // the copy as a repeat.
      _unfiled[hex] = time;
      try {
        _saveState();
      } on MailboxError {
        // As above.
      }
      report({'event': 'sent-unfiled', 'message-id': hex, 'error': e.message});
      _retrySends();
    }
  }

  /// Outbox messages every recipient has whose filing failed, by message
  /// id (hex), with the time they are shown at ([_fileSent]).
  final Map<String, DateTime> _unfiled = {};

  /// Whether outbox row [q] is a message every recipient has already.
  bool _sentToAll(Queued q) =>
      q.due != null || _unfiled.containsKey(hexOf(q.id));

  /// Notes the time the server stored [o]'s first copy: in memory, and in
  /// the client's state so a resend after a restart keeps it (the due time
  /// is the first copy's, F01-STEP3-PLAN.md, "When a message is due").
  void _tookFirst(Outgoing o, DateTime? stored) {
    if (o._row == null || o._sentAt != null || stored == null) {
      return;
    }
    o._sentAt = stored.toUtc();
    _firstTimes[hexOf(o.messageId)] = (time: o._sentAt!, epoch: o.epoch);
    try {
      _saveState();
    } on MailboxError catch (e) {
      // The copy went: the send must not fail over this. The time is
      // kept in memory; a restart before the next save loses it.
      report({'event': 'state-save-failed', 'error': e.message});
    }
  }

  /// Forgets the stored time of [o]'s first copy: nobody can read that one,
  /// so the time both phones show is the next one's (X3, X4, forty-seventh
  /// fresh review 2027-01-01, measured: a question stood before the other's
  /// message on one phone and after it on the other).
  void _forgetFirst(Outgoing o) {
    o._sentAt = null;
    _firstTimes.remove(hexOf(o.messageId));
  }

  /// The first copy's stored time, and the epoch it was encrypted in, of
  /// outbox messages some recipients have, by message id ([_tookFirst]).
  final Map<String, ({DateTime time, BigInt epoch})> _firstTimes = {};

  /// Sends again, on their own, outbox messages a failure or a restart
  /// left, on confirmed time and while younger than [limit]
  /// (F01-STEP3-PLAN.md, the outbox). Older ones stay in the outbox, shown
  /// as not sent ([unsent]). A message every recipient has already (its
  /// filing failed) is filed, not sent. Runs after sign-in and after each
  /// collect; one run at a time, and a message being sent meanwhile is
  /// left to its sender. Asked for while one runs, it goes round again: the
  /// run may be past a message that can go now.
  ///
  /// Each conversation's messages in their order, and the conversations
  /// beside each other: one long message on a link that lets only small
  /// ones through held everybody else's (P1, forty-eighth fresh review
  /// 2027-01-01, measured: 66 s at a limit of 1 s).
  Future<void> resendOutbox() async {
    final before = _sendAgain[''];
    final waiting = {
      for (final q in history.outbox()) conversationKey(q.conversation),
    };
    if (waiting.isNotEmpty && clock.confirmed == null && !await _askTime()) {
      return;
    }
    await Future.wait(waiting.map(_resendIn));
    // A store that failed as a message was filed left what its tick said
    // for the next start (T2, forty-ninth fresh review 2027-01-01,
    // measured).
    if (!_closed && !await _writeLoadedEarly()) {
      _retrySends();
      _armSends();
      return;
    }
    // What was waited for and did not fail again is done; what failed
    // beside this run has an entry of its own by now.
    if (_sendAgain[''] == before) {
      _sendAgain.remove('');
    }
    _sendAgain.removeWhere(
      (k, _) =>
          k.isNotEmpty &&
          !waiting.contains(k) &&
          !history.outbox().any((q) => conversationKey(q.conversation) == k),
    );
    _armSends();
  }

  /// Asks the server for the time; false if it did not answer. After the
  /// phone itself restarted no message's age is known until the server
  /// answers something, and with none sent nothing asked (A1, forty-fourth
  /// fresh review 2026-12-31, measured).
  Future<bool> _askTime() => _asking ??=
      () async {
        try {
          await (_registered ? mailbox.deviceHeld() : _register());
          return true;
        } on MailboxError catch (e) {
          report({'event': 'resend-failed', 'error': e.message});
          if (!_stopIfRefused(e)) {
            _retrySends();
          }
          return false;
        }
      }().whenComplete(() {
        _asking = null;
      });

  Future<bool>? _asking;

  /// The resends running, by conversation (hex), and those asked for again
  /// meanwhile.
  final Map<String, Future<void>> _resending = {};
  final Set<String> _resendAgain = {};

  Future<void> _resendIn(String k) {
    final running = _resending[k];
    if (running != null) {
      _resendAgain.add(k);
      return running;
    }
    return _resending[k] =
        () async {
          do {
            _resendAgain.remove(k);
            await _resendNow(k);
          } while (_resendAgain.contains(k) && !_closed && !_refused);
        }().whenComplete(() {
          _resending.remove(k)?.ignore();
        });
  }

  /// The resend a start or a collect begins and nobody waits for. Its
  /// failure is reported, not thrown: nothing would catch it (thirty-third
  /// fresh review 2026-12-28, measured: an outbox that could not be read
  /// during a collect left a KeysError uncaught). The messages stay in
  /// the outbox for the next one.
  void _resendOnItsOwn() {
    unawaited(
      resendOutbox().then(
        (_) {},
        onError: (Object e) {
          report({
            'event': 'resend-failed',
            'error': switch (e) {
              MailboxError(:final message) => message,
              KeysError(:final message) => message,
              _ => '${e.runtimeType}: $e',
            },
          });
          if (!_stopIfRefused(e)) {
            _retrySends();
          }
        },
      ),
    );
  }

  /// Outbox messages being sent or discarded now, by message id (hex),
  /// each until that ends.
  final Map<String, Future<void>> _delivering = {};

  /// Outbox messages [prepare] made in this run whose [deliver] has not
  /// ended, by message id (hex): their sender's to send.
  final Set<String> _prepared = {};

  Timer? _sendRetry;
  final Stopwatch _since = Stopwatch()..start();

  /// Conversations (hex) with a message to send again: how often it was
  /// tried, and when next on [_since]. Under '' what is not one
  /// conversation's: the outbox unread, a filing that failed. Each its own,
  /// or a message to one person waited as long as another's dead chat (A4,
  /// forty-fourth fresh review 2026-12-31, measured).
  final Map<String, ({int tries, Duration due})> _sendAgain = {};

  /// Sends what waits in the outbox again, after [_backOff] for [k].
  void _retrySends([String k = '']) {
    if (_closed || _refused) {
      return;
    }
    final tries = _sendAgain[k]?.tries ?? 0;
    _sendAgain[k] = (tries: tries + 1, due: _since.elapsed + _backOff(tries));
    _armSends();
  }

  void _armSends() {
    _sendRetry?.cancel();
    _sendRetry = null;
    if (_closed || _refused || _sendAgain.isEmpty) {
      return;
    }
    final next = _sendAgain.values
        .map((a) => a.due)
        .reduce((a, b) => a < b ? a : b);
    final wait = next - _since.elapsed;
    _sendRetry = Timer(wait.isNegative ? Duration.zero : wait, () {
      _sendRetry = null;
      // Put off now, whatever the run does: one that ends early leaves none
      // of them due at once again.
      _sendAgain.updateAll(
        (_, a) => a.due > _since.elapsed
            ? a
            : (tries: a.tries, due: _since.elapsed + _backOff(a.tries)),
      );
      _armSends();
      _resendOnItsOwn();
    });
  }

  /// Outbox messages written in this run, by message id (hex): when, on
  /// [Mailbox.uptime].
  final Map<String, Duration> _queuedAt = {};

  /// Outbox messages the server will not take for their size, by id (hex).
  final Set<String> _refusedSize = {};

  /// Outbox messages whose last send the server refused for their size, by
  /// id (hex), kept over a restart: none of them arrived ([discard]).
  final Set<String> _wasRefused = {};

  /// Messages a send of which began in this run, by id (hex).
  final Set<String> _begun = {};

  /// The wait before try [n] (from 0) of something that may go on failing:
  /// [collectRetry], doubled each time up to 32 times that. Signal doubles
  /// its jobs' waits too (Signal-Android, jobmanager/impl/BackoffUtil.java,
  /// read 2026-12-31); the cap is ours.
  Duration _backOff(int n) => collectRetry * (1 << (n < 5 ? n : 5));

  /// Outbox messages tried again in this run and not taken yet, as last
  /// encrypted, by id (hex). Encrypted anew at each try, a message used a key
  /// each time, and a reader refuses one too many keys on (RFC 9420 section
  /// 15.3; [KeyStore]'s config): after some 1,000 tries, a server with its
  /// disk full over a weekend, it and the 49 after it could not be read
  /// (G1, G2, sixty-ninth fresh review 2027-01-02, measured).
  final Map<String, Outgoing> _tried = {};

  Future<void> _resendNow(String k) async {
    if (_tried.isNotEmpty) {
      // Given up on, or sent by another path.
      final there = {for (final q in history.outbox()) hexOf(q.id)};
      _tried.removeWhere((id, _) => !there.contains(id));
    }
    final before = _sendAgain[k];
    final waiting = history.outbox().where(
      (q) => conversationKey(q.conversation) == k,
    );
    // Ended at the first that does not go: what was written after it waits
    // behind it.
    var failed = false;
    for (final q in waiting) {
      final id = hexOf(q.id);
      if (failed) {
        break;
      }
      if (_closed || _delivering.containsKey(id) || _prepared.contains(id)) {
        continue;
      }
      // Discarded meanwhile, or sent by another path.
      if (!history.outbox().any(
        (r) => r.row == q.row && _sameBytes(r.id, q.id),
      )) {
        continue;
      }
      // Every recipient has it already (its due time is written only
      // then): filed, not sent again (fourth fresh review 2026-12-27).
      if (_sentToAll(q)) {
        await _fileSent(
          q.conversation,
          q.row,
          q.id,
          q.time ?? _unfiled[id]!,
        );
        continue;
      }
      if (_refusedSize.contains(id)) {
        continue;
      }
      // One written in this run is as old as the time since boot says,
      // whatever the server's clock does: one that jumped ahead for 3 s
      // ended the tries (C1, forty-fifth fresh review 2026-12-31, measured),
      // and one that had been an hour ahead let a message go after its limit
      // (Q1, forty-sixth, measured).
      final queued = _queuedAt[id];
      final young = queued == null
          ? clock.mayResend(q, limit)
          : clock.confirmed != null && mailbox.uptime() - queued < limit;
      if (!young) {
        continue;
      }
      final String hex;
      try {
        hex = _recordOf(q.record)['plain']! as String;
      } on Object catch (e) {
        report({'event': 'outbox-unreadable', 'row': q.row, 'error': '$e'});
        continue;
      }
      final o =
          Outgoing._(
              conversation: q.conversation,
              messageId: q.id,
              plain: bytesOfHex(hex),
            )
            .._chat = true
            .._row = q.row
            .._sentAt = _firstTimes[hexOf(q.id)]?.time
            .._needsSeal = true;
      final last = _tried[id];
      if (last != null && !last._needsSeal) {
        // As it was encrypted last, if the chat has not moved on: then
        // [_deliverNow] encrypts it again.
        o
          .._epoch = last._epoch
          .._tag = last._tag
          .._blob = last._blob
          .._uploadKey = last._uploadKey
          .._needsSeal = false;
      }
      _tried[id] = o;
      try {
        await _deliverRow(q.row, o);
        _tried.remove(id);
        report({'event': 'resent', 'message-id': hexOf(q.id)});
      } on TooLarge catch (e) {
        // Refused again however often it is sent: it stays, shown not sent,
        // and what was written after it goes (O1, forty-fifth fresh review
        // 2026-12-31, measured). Tried once more after a restart.
        report({
          'event': 'resend-refused',
          'message-id': id,
          'error': e.message,
        });
        _refusedSize.add(id);
      } on MailboxError catch (e) {
        report({'event': 'resend-failed', 'error': e.message});
        if (_stopIfRefused(e)) {
          return;
        }
        failed = true;
      } on KeysError catch (e) {
        report({
          'event': 'resend-failed',
          'message-id': hexOf(q.id),
          'error': e.message,
        });
        failed = true;
      }
    }
    if (failed) {
      _retrySends(k);
    } else if (_sendAgain[k] == before) {
      _sendAgain.remove(k);
    }
    _armSends();
  }

  /// Messages of [conversation] in the outbox, not yet taken by the server
  /// for every recipient, oldest first.
  List<UnsentMessage> unsent(Uint8List conversation) => [
    for (final q in history.outbox())
      if (_sameBytes(q.conversation, conversation) && !_sentToAll(q))
        UnsentMessage(
          row: q.row,
          conversation: q.conversation,
          id: q.id,
          text: _recordOf(q.record)['text']! as String,
          written: clock.writtenOf(q),
        ),
  ];

  static Map<String, Object?> _recordOf(Uint8List record) =>
      jsonDecode(utf8.decode(record)) as Map<String, Object?>;

  /// Removes what the person had given up on when the app died before it
  /// was gone ([discard]). In the outbox and given up at once, its resend
  /// held the conversation's lock while the tick for it, read under that
  /// lock, waited for the resend: no collect ended (G1, forty-ninth fresh
  /// review 2027-01-01, measured).
  Future<void> _finishGivingUp() async {
    for (final q in history.outbox()) {
      final hex = hexOf(q.id);
      if (!_givenUp.containsKey(hex)) {
        continue;
      }
      if (_sentToAll(q)) {
        // Coming back already ([_comeBack]): filed like any other.
        _givenUp.remove(hex);
        continue;
      }
      try {
        await _stored(() => history.dropQueued(q.row, q.id));
      } on MailboxError catch (e) {
        // Still there: unsent, for the person to give up on again.
        _givenUp.remove(hex);
        report({
          'event': 'not-given-up',
          'message-id': hex,
          'error': e.message,
        });
      }
    }
  }

  /// Removes an unsent message from the outbox: the person gave up on it.
  /// False, with nothing removed, while it is being sent. Holds the row
  /// until it is gone, so no send starts meanwhile (second fresh review
  /// 2026-12-27: a resend reached it while the removal waited its turn).
  Future<bool> discard(UnsentMessage m) async {
    final id = hexOf(m.id);
    if (_delivering.containsKey(id) ||
        _prepared.contains(id) ||
        // Gone from the outbox (sent since [m] was listed: L3, forty-second
        // fresh review 2026-12-31, measured), or sent to everyone already
        // and waiting to be filed.
        !history.outbox().any(
          (q) => q.row == m.row && _sameBytes(q.id, m.id) && !_sentToAll(q),
        )) {
      return false;
    }
    final done = Completer<void>();
    _delivering[id] = done.future;
    try {
      if (await _wentAlready(m)) {
        return false;
      }
      // Unless it was written in this run and no send of it began, it may
      // have arrived all the same: kept aside until its limit, to come back
      // if its recipient's tick does ([_comeBack]).
      // Not one the server refused for its size: that never arrived, and
      // 17 MB kept here was written again at every save (G7, forty-sixth
      // fresh review 2027-01-01, measured).
      if (!_wasRefused.contains(id) &&
          (_begun.contains(id) || !_queuedAt.containsKey(id))) {
        final q = _queuedAs(m);
        if (q != null) {
          _givenUp[id] = (
            conversation: q.conversation,
            record: q.record,
            written: clock.writtenOf(q) ?? clock.hiding,
            shown: _shownOf(q),
          );
          _saveState();
        }
      }
      try {
        await history.dropQueued(m.row, m.id);
      } on KeysError {
        // Removed, and failed after: removed all the same.
        if (_queuedAs(m) != null) {
          rethrow;
        }
      }
      _queuedAt.remove(id);
      _begun.remove(id);
      _refusedSize.remove(id);
      _wasRefused.remove(id);
      final hadFirst = _firstTimes.remove(id) != null;
      final hadEarly =
          (_shownBy.remove(id) != null) | (_earlyTicks.remove(id) != null);
      if (hadFirst || hadEarly) {
        try {
          _saveState();
        } on MailboxError catch (e) {
          // The message is gone; what is left in the saved state names a
          // row that no longer exists, and the next start drops it.
          report({'event': 'state-save-failed', 'error': e.message});
        }
      }
    } on Object catch (e) {
      // Not removed, so it is still to be sent (G1, forty-fifth fresh
      // review 2026-12-31, measured: it was not tried again).
      _givenUp.remove(id);
      // A copy still being taken back would be the one sent next.
      await _takingBack[id];
      _retrySends(conversationKey(m.conversation));
      if (e is KeysError) {
        throw MailboxError('not removed: the key store (${e.message})');
      }
      rethrow;
    } finally {
      _takingBack.remove(id)?.ignore();
      _delivering.remove(id)?.ignore();
      done.complete();
    }
    return true;
  }

  /// Copies of a message being given up on that are being deleted from the
  /// server, by message id (hex). Never fails.
  final Map<String, Future<void>> _takingBack = {};

  Queued? _queuedAs(UnsentMessage m) => history
      .outbox()
      .where((q) => q.row == m.row && _sameBytes(q.id, m.id))
      .firstOrNull;

  /// Messages given up on that may have arrived, by id (hex), until they
  /// are older than the limit ([discard]).
  final Map<
    String,
    ({
      Uint8List conversation,
      Uint8List record,
      DateTime written,
      DateTime shown,
    })
  >
  _givenUp = {};

  /// When a message written at [written] is shown, the time the server
  /// stored it being unknown. Our reading of the server's clock is its Date,
  /// cut to the second, so up to a second early: without that second it
  /// stood before one sent just ahead of it (G1b, forty-sixth fresh review
  /// 2027-01-01, measured).
  static DateTime _shownAt(DateTime written) =>
      written.add(const Duration(seconds: 1));

  /// When outbox message [q], which turns out to have arrived, is shown: the
  /// time the server stored it if it said, else [_shownAt]. By the writing
  /// alone, one written with no link stood hours too early (X8,
  /// forty-seventh fresh review 2027-01-01, measured).
  DateTime _shownOf(Queued q) =>
      _firstTimes[hexOf(q.id)]?.time ??
      _shownAt(clock.writtenOf(q) ?? clock.hiding);

  /// Files given-up message [hex] as sent: a tick for it has come, so it
  /// was. Ruled 2026-12-31 (G8, forty-fifth fresh review): until the tick
  /// nobody can know, and the person may not be held to a message they gave
  /// up on; after it, the message stands for both.
  Future<void> _comeBack(String hex) async {
    // Until its removal has ended: filed before that, it was removed after
    // (G3b, forty-sixth fresh review 2027-01-01, measured).
    await _delivering[hex];
    final g = _givenUp[hex];
    if (g == null) {
      // Not removed after all.
      return;
    }
    final id = bytesOfHex(hex);
    // Noted first: taken by everyone, so that no resend takes it up.
    _unfiled[hex] = g.shown;
    // Saved before its row is: a death between the two had it sent again,
    // and shown after what was written after it (G1, forty-eighth fresh
    // review 2027-01-01, measured).
    _saveState();
    Queued? row() =>
        history.outbox().where((q) => _sameBytes(q.id, id)).firstOrNull;
    if (row() == null && history.findId(id) == null) {
      await _stored(
        () => history.queue(
          conversation: g.conversation,
          id: id,
          record: g.record,
          written: g.written,
        ),
      );
    }
    final q = row();
    if (q != null) {
      await _fileSent(q.conversation, q.row, q.id, g.shown);
    } else {
      _unfiled.remove(hex);
    }
    _givenUp.remove(hex);
    _saveState();
    report({'event': 'given-up-had-gone', 'message-id': hex});
  }

  /// Whether unsent [m] reached the server after all, its answer lost. Its
  /// recipient has ticked it: it is filed as sent, since a resend may no
  /// longer be able to (too old, or the recipient's Device gone: G2, G3,
  /// forty-fifth fresh review 2026-12-31, measured). Or copies wait there,
  /// known by the franking tag every copy carries ([_frankAad]): they are
  /// taken back. Given up on as unsent, it was gone from this phone and
  /// read on the other (G2, forty-fourth, measured). No answer within
  /// [_askFor] is taken as not sent ([_comeBack] mends that if it was).
  Future<bool> _wentAlready(UnsentMessage m) async {
    final hex = hexOf(m.id);
    Future<bool> ticked() async {
      if (_earlyTicks[hex]?.isEmpty ?? true) {
        return false;
      }
      final q = _queuedAs(m);
      if (q != null) {
        await _fileSent(q.conversation, q.row, q.id, _shownOf(q));
      }
      return true;
    }

    if (await ticked()) {
      return true;
    }
    final String tag;
    try {
      final plain = bytesOfHex(
        _recordOf(_queuedAs(m)!.record)['plain']! as String,
      );
      tag = hexOf(frankingTag(Content.decode(plain).salt, plain));
    } on Object {
      // A record that cannot be read is never sent either ([_resendNow]).
      return false;
    }
    // Past [_askFor] nothing more is taken back: the message may be on its
    // way again by then, and its new copy was deleted, shown as sent (G5,
    // forty-sixth fresh review 2027-01-01, measured).
    var over = false;
    try {
      await () async {
        await _register();
        for (final e in await mailbox.uncollected()) {
          if (over) {
            return;
          }
          if (_frankOf(e.bytes) == tag) {
            final taking = mailbox.acknowledge(e.id);
            _takingBack[hex] = taking.then((_) {}, onError: (_) {});
            await taking;
          }
        }
        // Collected already: its tick then waits here. Again if the collect
        // broke off, a store's failure among the causes (G1, forty-fifth,
        // measured).
        for (var i = 0; i < 3 && !over; i++) {
          try {
            await collect();
            await _inFlight;
            if (!_brokeOff) {
              break;
            }
          } on MailboxSignInError {
            rethrow;
          } on Object catch (e) {
            report({'event': 'collect-failed', 'error': '$e'});
          }
          if (_earlyTicks[hex]?.isNotEmpty ?? false) {
            break;
          }
        }
      }().timeout(_askFor);
    } on Object catch (e) {
      report({'event': 'discard-unasked', 'message-id': hex, 'error': '$e'});
    }
    over = true;
    return ticked();
  }

  static const _askFor = Duration(seconds: 5);

  /// Message sends past their check and not yet taken by the server for
  /// every recipient, by conversation (hex).
  final Map<String, Set<Future<void>>> _sending = {};

  /// Waits until the server has taken, or a send has given up on, every
  /// message of [k] that was sealed before now. A commit of this phone's
  /// own must not reach the server before them: a member who read the
  /// commit first would be in the next epoch and could not read them (D9,
  /// found in review 2026-12-16). Called under the conversation's lock,
  /// which no new send can pass meanwhile; the sends waited for hold no
  /// lock. Only the first offer of a change waits: no message passes the
  /// check while a change waits to be offered again, as the check offers
  /// it first.
  Future<void> _sendsTaken(String k) async {
    final inFlight = _sending[k];
    if (inFlight == null) {
      return;
    }
    await Future.wait([
      // How a send ended is its caller's to report; here only that it did.
      for (final f in inFlight.toList()) f.then((_) {}, onError: (_) {}),
    ]);
  }

  /// Tells the other members of [conversation] that the person read the
  /// messages [messageIds] (status 2, read). The app calls it when they are
  /// shown. True if every queued tick has gone; false if some wait for the
  /// link, and will go on their own (after a sign-in refusal, once
  /// [resume] is called).
  ///
  /// Throws if this phone could not save them. They go all the same, if it
  /// runs on: with nothing else to send them, they stayed (M1, fifty-ninth
  /// fresh review 2027-01-01, measured).
  Future<bool> markSeen(
    Conversation conversation,
    List<Uint8List> messageIds,
  ) async {
    // Read before the tick is queued, and kept, with the queue, until the
    // read is noted in its row: a copy of the message kept meanwhile, or
    // after a restart, must not queue delivered behind the read, which the
    // sender would hand on as a change back (D9; fifteenth and sixteenth
    // fresh reviews 2026-12-28, measured: [1, 2, 1] with the note held,
    // refused, or not yet written).
    final k = conversationKey(conversation.id);
    // A row that stands for unreadable messages is no message: nobody is
    // told it was read.
    final read = [
      for (final id in messageIds)
        if (!_isUnreadableRow(id)) id,
    ];
    for (final id in read) {
      _readUnnoted[hexOf(id)] = k;
    }
    try {
      _queueTicks(conversation, [
        for (final id in read) (messageId: id, status: Status.read.code),
      ]);
    } on Object {
      _noteReads();
      unawaited(flushTicks());
      rethrow;
    }
    _noteReads();
    return flushTicks();
  }

  bool _isUnreadableRow(Uint8List id) {
    final row = history.findId(id);
    return row != null && _recordOf(row.record)['unreadable'] != null;
  }

  /// Messages read here whose row does not say so yet, by message id
  /// (hex), with their conversation: kept with the outbox state.
  final Map<String, String> _readUnnoted = {};

  /// Notes each read in [_readUnnoted] in its row, in order with the rows'
  /// other writes. A store that refuses one leaves it for the next call
  /// (each markSeen, and at start).
  void _noteReads() {
    final next = _tickWrites.then((_) async {
      for (final e in List.of(_readUnnoted.entries)) {
        final hex = e.key;
        final k = e.value;
        final row = history.findId(bytesOfHex(hex));
        if (row != null && conversationKey(row.conversation) == k) {
          final m = _recordOf(row.record);
          if (m['seen'] != true) {
            await history.update(
              row,
              Uint8List.fromList(
                utf8.encode(jsonEncode({...m, 'seen': true})),
              ),
            );
          }
        }
        // Noted, or no row to note (purged): nothing to guard.
        _readUnnoted.remove(hex);
        _saveState();
      }
    });
    _tickWrites = next.then(
      (_) {},
      onError: (Object e) {
        report({'event': 'seen-unsaved', 'error': '$e'});
      },
    );
  }

  Future<Outgoing> _prepare(
    Conversation conversation,
    String contentType,
    Uint8List body, {
    bool seal = true,
    List<DateTime?>? times,
  }) async {
    final room = roomUri(conversation.id);
    final sender = senderUri(keys.identity.name);
    final content = Content.create(
      contentType: contentType,
      content: body,
      senderUri: sender,
      roomUri: room,
      times: times,
    );
    final plain = content.encode();
    final id = messageId(
      sender: sender,
      room: room,
      message: plain,
      salt: content.salt,
    );
    final o = Outgoing._(
      conversation: conversation.id,
      messageId: id,
      plain: plain,
    ).._chat = contentType != statusType;
    if (seal) {
      await _seal(o, conversation);
    }
    return o;
  }

  /// Encrypts [o]'s MIMI content for the members now in [conversation], in
  /// its current epoch. All of [o] or nothing of it is changed: the
  /// recipients looked up in between, one failed lookup left a new blob
  /// under the old one's upload key, and the server answered the next try
  /// with the old copy (C1, fortieth fresh review 2026-12-31, measured).
  Future<void> _seal(Outgoing o, Conversation conversation) async {
    // The epoch first: encrypting does not move it, so the blob is in it.
    final epoch = await conversation.epoch();
    final tag = await conversation.confirmationTag();
    final blob = await conversation.encrypt(
      o.plain,
      authenticated: _frankAad(o.plain),
    );
    o
      .._epoch = epoch
      .._tag = tag
      .._blob = blob
      .._uploadKey = sha256.convert(blob).toString();
  }

  /// The authenticated data a message of MIMI content [plain] goes with:
  /// its franking tag, as [frankingTag] cites. The room has no
  /// franking_agent and no server franks anything here; the tag is sent
  /// so that a copy of the message this phone has to encrypt again can be
  /// known for the same message by a phone that could not read the first
  /// ([_takeDown]). Not announced in the GroupContext (the safe_aad
  /// component of draft-ietf-mls-extensions-08 section 4.9): openmls_dart
  /// 3.3.0 has no app_data_dictionary extension.
  static Uint8List _frankAad(Uint8List plain) => safeAad({
    frankAadComponent: frankingTag(Content.decode(plain).salt, plain),
  });

  /// The franking tag (hex) [blob] carries in the clear, or null if it
  /// carries none this phone can read.
  static String? _frankOf(Uint8List blob) {
    try {
      final tag = safeAadItems(peekAuthenticatedData(blob))[frankAadComponent];
      return tag != null && tag.length == 32 ? hexOf(tag) : null;
    } on KeysError {
      return null;
    }
  }

  /// What a franking tag (hex) is marked under ([MarkKind.frank]) when a
  /// blob of [conversation] carrying it is counted as unreadable.
  static Uint8List _frankMark(Uint8List conversation, String tag) =>
      Uint8List.fromList(
        sha256.convert([
          ...utf8.encode('tremulator frank:'),
          ...conversation,
          ...bytesOfHex(tag),
        ]).bytes,
      );

  /// A message of [conversation] whose content gives the franking tag
  /// [tag] has just been kept: every blob counted as unreadable that
  /// carried that tag was this message, sent before in a state this phone
  /// could not read (U11, thirty-fourth fresh review 2026-12-28: the
  /// message was shown and a row beside it still said one could not be
  /// read). Each is taken out of its row; a row left counting none is
  /// emptied. The app is told of each row changed.
  ///
  /// Only a message that was read does this, and only for blobs whose tag
  /// its own content and salt give: a blob with a copied tag is taken down
  /// when the message it was copied from is read, and had said nothing.
  Future<void> _takeDown(Uint8List conversation, Uint8List tag) async {
    final hex = hexOf(tag);
    if (!await _stored(
      () => history.marked(MarkKind.frank, _frankMark(conversation, hex)),
    )) {
      return;
    }
    final k = conversationKey(conversation);
    await _locked(
      'unreadable:$k',
      () => _stored(() async {
        // Rows are few; found by reading the conversation's history, which
        // only happens for a tag that was counted.
        Place? after;
        while (true) {
          final page = history.messages(
            conversation,
            olderThan: after,
            limit: 200,
          );
          for (final kept in page) {
            final m = _recordOf(kept.record);
            final rowHex = hexOf(kept.id);
            final untold = _emptiedUntold.contains(rowHex);
            if ((!m.containsKey('franks') && !untold) || _leftBehind(kept)) {
              continue;
            }
            final row = ChatMessage.fromKept(kept);
            final gone = {
              for (final e in row.franks.entries)
                if (e.value == hex) e.key,
            };
            if (gone.isEmpty) {
              if (untold) {
                // Taken down in this run by a history that then failed.
                report({
                  'event': 'unreadable-row',
                  'conversation': k,
                  'count': row.unreadable,
                });
                _unreadableRows.add(row);
                _emptiedUntold.remove(rowHex);
              }
              continue;
            }
            final lost = [
              for (final b in row.lost)
                if (!gone.contains(b)) b,
            ];
            final now = ChatMessage(
              place: row.place,
              conversation: row.conversation,
              id: row.id,
              time: row.time,
              due: row.due,
              outgoing: false,
              senderName: '',
              contentType: '',
              text: '',
              unreadable: lost.length,
              lost: lost,
              franks: {
                for (final e in row.franks.entries)
                  if (!gone.contains(e.key)) e.key: e.value,
              },
              emptied: lost.isEmpty,
            );
            _emptiedUntold.add(rowHex);
            await history.update(kept, now.record);
            report({
              'event': 'unreadable-row',
              'conversation': k,
              'count': now.unreadable,
              'read-since': gone.length,
            });
            _unreadableRows.add(now);
            _emptiedUntold.remove(rowHex);
          }
          if (page.length < 200) {
            return;
          }
          after = page.last.place;
        }
      }),
    );
  }

  void _queueTicks(Conversation c, List<PerMessageStatus> entries) {
    final k = conversationKey(c.id);
    _tickConversations[k] = c;
    (_pendingTicks[k] ??= []).addAll(entries);
    _saveState();
  }

  /// Sends every queued tick, one report per conversation (the draft's
  /// reason for batching, section 1), until none is left, including any
  /// queued while it runs. True only if every queued tick went: false if
  /// some wait for the link (and will go on their own) or were dropped.
  /// One flush runs at a time and every caller shares it; a failed one
  /// keeps the ticks and tries again after [collectRetry]. It never throws.
  Future<bool> flushTicks() => _flush();

  Future<bool> _flush({bool dueOnly = false}) async {
    if (_refused) {
      // Nothing can go until [resume]: one token request per conversation
      // would only be refused again.
      return false;
    }
    while (true) {
      if (_flushing == null) {
        _flushingDue = dueOnly;
      }
      final f = _flushing ??= _flushNow(dueOnly: dueOnly).whenComplete(() {
        _flushing = null;
      });
      final partial = _flushingDue && !dueOnly;
      final ok = await f;
      if (!ok && partial && !_closed && !_refused) {
        // It left out what was not due yet; this one leaves out nothing.
        if (identical(_flushing, f)) {
          _flushing = null;
        }
        continue;
      }
      // A flush shared after it had finished but before it was cleared
      // never saw ticks queued since: go again for them (eleventh fresh
      // review 2026-12-28: markSeen answered true with its tick unsent).
      if (!ok || ticksWaiting == 0 || _closed || _refused) {
        return ok && ticksWaiting == 0;
      }
      if (identical(_flushing, f)) {
        _flushing = null;
      }
    }
  }

  /// Ticks not yet taken by the server: queued, or in a report that failed.
  int get ticksWaiting =>
      _pendingTicks.values.fold(0, (n, l) => n + l.length) +
      _readyReports.values.fold(0, (n, r) => n + r.entries.length);

  /// The flush running now, if any; null when none is.
  Future<bool>? get flushInFlight => _flushing;

  void _armTicks() {
    _tickRetry?.cancel();
    _tickRetry = null;
    _tickAgain.removeWhere(
      (k, _) =>
          !_readyReports.containsKey(k) && (_pendingTicks[k]?.isEmpty ?? true),
    );
    if (_closed || _refused || _tickAgain.isEmpty) {
      return;
    }
    final next = _tickAgain.values
        .map((a) => a.due)
        .reduce((a, b) => a < b ? a : b);
    final wait = next - _since.elapsed;
    _tickRetry = Timer(wait.isNegative ? Duration.zero : wait, () {
      _tickRetry = null;
      unawaited(_flush(dueOnly: true));
    });
  }

  Future<bool> _flushNow({required bool dueOnly}) async {
    // Conversations that failed this pass, or wait for their turn; tried
    // again by the timer.
    final failed = <String>{
      if (dueOnly)
        for (final MapEntry(:key, :value) in _tickAgain.entries)
          if (value.due > _since.elapsed) key,
    };
    final waiting = {...failed};
    var allWent = true;
    while (true) {
      final k =
          _readyReports.keys.where((k) => !failed.contains(k)).firstOrNull ??
          _pendingTicks.entries
              .where((e) => e.value.isNotEmpty && !failed.contains(e.key))
              .map((e) => e.key)
              .firstOrNull;
      if (k == null) {
        // Each wait twice the last while nothing goes: to a phone the
        // server no longer knows a tick never will (U2, forty-seventh
        // fresh review 2027-01-01, measured: 95 requests in 10 s).
        for (final k in failed.difference(waiting)) {
          final tries = _tickAgain[k]?.tries ?? 0;
          _tickAgain[k] = (
            tries: tries + 1,
            due: _since.elapsed + _backOff(tries),
          );
        }
        _armTicks();
        return allWent && failed.isEmpty;
      }
      final c = _tickConversations[k]!;
      try {
        // A report already encrypted and tried goes again as itself: the
        // same blob in the same epoch, so a send whose answer was lost
        // leaves one copy; the same content and id encrypted again if the
        // epoch moved (deliver), so a member who reads both copies drops
        // the second as a duplicate (_content) and a rewrite is never
        // mistaken for a status changing back. Ticks queued since go in a
        // report of their own.
        await _finishWaitingRejoin(k);
        var ready = _readyReports[k];
        if (ready == null) {
          // Left in the queue until the report holds them, so a state
          // saved meanwhile (another conversation's tick) still has them
          // (second fresh review 2026-12-27). Ticks queued meanwhile go
          // after them.
          final entries = _pendingTicks[k]!
              .take(_tickMost[k] ?? _pendingTicks[k]!.length)
              .toList();
          ready = (
            entries: entries,
            outgoing: await _prepare(
              c,
              statusType,
              encodeStatus(entries),
              // The store's failure, not this phone unable to encrypt,
              // which is counted below (S1, fiftieth fresh review
              // 2027-01-01, measured: dropped after five).
              times: await _stored(
                () => [
                  for (final e in entries) history.findId(e.messageId)?.time,
                ],
              ),
            ),
          );
          // These ones, wherever they are by now: others queued in front of
          // them meanwhile ([_queueAgain]) were taken out instead, and
          // never sent (T1, T4, fifty-fourth fresh review 2027-01-01,
          // measured).
          entries.forEach(_pendingTicks[k]!.remove);
          _readyReports[k] = ready;
          _saveState();
        }
        try {
          await deliver(ready.outgoing);
        } on TooLarge {
          final n = ready.entries.length;
          if (n < 2) {
            rethrow;
          }
          // In halves until it is taken. Sent again whole, it and every
          // tick after it waited for good (L1, fiftieth fresh review
          // 2027-01-01, measured: 51 of 402 came).
          _tickMost[k] = n ~/ 2;
          _readyReports.remove(k);
          // Each message's last status only: the report may have been taken
          // and its answer lost, and the first half then set what the
          // second had changed back (H1, fifty-first fresh review
          // 2027-01-01, measured).
          final last = <String, PerMessageStatus>{};
          for (final e in ready.entries) {
            final id = hexOf(e.messageId);
            last
              ..remove(id)
              ..[id] = e;
          }
          (_pendingTicks[k] ??= []).insertAll(0, last.values);
          report({'event': 'ticks-split', 'conversation': k, 'count': n});
          _saveState();
          continue;
        }
        _tickAgain.remove(k);
        _readyReports.remove(k);
        final joined = _joined[k];
        final lost = joined != null && ready.outgoing.epoch < joined;
        if (lost) {
          // Encrypted before the other joined again.
          _queueAgain(c, k, ready.entries);
        }
        final told = _told[k] ??= {};
        for (final e in lost ? const <PerMessageStatus>[] : ready.entries) {
          final id = hexOf(e.messageId);
          told
            ..remove(id)
            ..[id] = e.status;
        }
        while (told.length > _toldMost) {
          told.remove(told.keys.first);
        }
        _saveState();
        _tickKeyFailures.remove(k);
        report({
          'event': 'ticks-sent',
          'conversation': k,
          'ticks': [
            for (final e in ready.entries)
              {'message-id': hexOf(e.messageId), 'status': e.status},
          ],
        });
      } on KeysError catch (e) {
        // This phone cannot encrypt to the conversation now. Usually a
        // moment (a rejoin destroys the old state just before it joins
        // again); after [_tickKeyTries] in a row it is gone for good
        // (removed from the conversation), and the ticks with it.
        // A rejoin that waits to be finished is the moment itself, however
        // long it lasts: not counted (D9: "a moment's failure, such as
        // during a rejoin, is retried").
        final n = _rejoining.containsKey(k)
            ? 0
            : _tickKeyFailures[k] = (_tickKeyFailures[k] ?? 0) + 1;
        if (n < _tickKeyTries) {
          report({
            'event': 'ticks-send-failed',
            'conversation': k,
            'error': e.message,
          });
          failed.add(k);
        } else {
          final dropped = _readyReports.remove(k)?.entries ?? const [];
          report({
            'event': 'ticks-dropped',
            'conversation': k,
            'count': dropped.length + (_pendingTicks.remove(k)?.length ?? 0),
            'error': e.message,
          });
          _tickKeyFailures.remove(k);
          try {
            _saveState();
          } on MailboxError catch (e) {
            // flushTicks never throws; the next save writes it.
            report({'event': 'state-save-failed', 'error': e.message});
          }
          allWent = false;
        }
      } on Object catch (e) {
        _tickKeyFailures.remove(k);
        if (_stopIfRefused(e)) {
          failed.add(k);
          continue;
        }
        // A dead link (MailboxError), or an answer that was not what a
        // server sends (a captive portal's page: FormatException). Kept,
        // and tried again for as long as it lasts: an outage has no end we
        // can know. A programming error lands here too, logged with its
        // type; nothing here may escape, since collect does not wait for
        // the flush.
        report({
          'event': 'ticks-send-failed',
          'conversation': k,
          'error': e is MailboxError ? e.message : '${e.runtimeType}: $e',
        });
        failed.add(k);
      }
    }
  }

  /// The last status sent for each message of conversation (hex), by message
  /// id (hex), since the other last showed it was in step: those a phone
  /// that joins again can no longer read, and nothing told anybody they were
  /// lost (T1, fifty-second fresh review 2027-01-01, measured: no tick ever
  /// came).
  final Map<String, Map<String, int>> _told = {};

  /// Ours: far more than are sent between two key changes of one person.
  static const _toldMost = 500;

  /// The epoch a member joining again leads conversation (hex) to, kept
  /// before it is applied or offered: an app that died just after was in
  /// that epoch and did not know it had ticks to send again (T2, T3,
  /// fifty-third fresh review 2027-01-01, measured). Looked at once the
  /// phone is known to be in step ([_catchUpWalk]).
  final Map<String, BigInt> _joining = {};

  /// The epoch a member last joined again into, by conversation (hex): a
  /// report on its way then, encrypted before it, is lost too.
  final Map<String, BigInt> _joined = {};

  /// Queues again what [_told] holds for [c], a member having joined again
  /// into [epoch].
  void _tellAgain(Conversation c, String k, BigInt epoch) {
    _joined[k] = epoch;
    _queueAgain(c, k, [
      for (final MapEntry(:key, :value) in (_told[k] ?? {}).entries)
        (messageId: bytesOfHex(key), status: value),
    ]);
    // Queued on disk before they are forgotten: the two are in two files
    // ([_saveState]), and an app killed between the writes had neither (T2,
    // fifty-third, measured). Not kept, they are queued again later.
    if (_trySave()) {
      _joining.remove(k);
      _told.remove(k);
      _trySave();
    }
    // Once the step that holds the lock is done.
    unawaited(_locked(k, () async {}).then((_) => flushTicks()));
  }

  /// Queues [entries] of [c] in front of what waits. Not one with a later
  /// status waiting: sent after it, a read message went back to delivered
  /// (T1, T5, fifty-third fresh review 2027-01-01, measured). Nor one for a
  /// message this phone no longer keeps: the other was told again of one
  /// deleted on both (T4, measured).
  void _queueAgain(Conversation c, String k, List<PerMessageStatus> entries) {
    final later = {
      for (final e in [
        ...?_readyReports[k]?.entries,
        ...?_pendingTicks[k],
      ])
        hexOf(e.messageId),
    };
    final again = [
      for (final e in entries)
        if (!later.contains(hexOf(e.messageId)) && _stillKept(e.messageId)) e,
    ];
    if (again.isEmpty) {
      return;
    }
    _tickConversations[k] = c;
    (_pendingTicks[k] ??= []).insertAll(0, again);
  }

  /// Whether message [id] is in the history, or the store cannot say.
  bool _stillKept(Uint8List id) {
    try {
      return history.findId(id) != null;
    } on KeysError {
      return true;
    }
  }

  /// The most ticks in one report, by conversation (hex), once the server
  /// has refused a larger one in this run.
  final Map<String, int> _tickMost = {};

  /// Key failures in a row before a conversation's ticks are dropped.
  static const _tickKeyTries = 5;

  /// Encrypts call setup [text] and sends it to every other member of
  /// [conversation], labelled [Label.call] so the receiver hands it to the
  /// call code and not to the chat. Two at once can arrive in either order:
  /// the call code knows an offer whose hang-up came first (`Calls`).
  Future<void> sendCall(Conversation conversation, String text) =>
      _sendAs(Label.call, conversation, text);

  Future<void> _sendAs(
    Label label,
    Conversation conversation,
    String text,
  ) async {
    await _register();
    final k = conversationKey(conversation.id);
    late Conversation c;
    late Uint8List blob;
    late BigInt epoch;
    final past = <String>{};
    // As a chat message is ([_deliverNow]): under the conversation's lock,
    // caught up first, so it is written in the epoch the others are in,
    // and after the welcome, which goes first or the setup waits. Sent
    // without either, a call after the other phone's key change, or after
    // a welcome that failed, could not be read and nothing rang
    // (twenty-sixth fresh review 2026-12-28, measured).
    for (var tries = 1; ; tries++) {
      await _locked(k, () async {
        c = _conversations[k] ?? conversation;
        c = await _inStep(c);
        past.addAll([?_notFollowed[k]]);
        if (_unwelcomed.containsKey(k)) {
          await _sendWelcome(k);
        }
        if (_unwelcomed.containsKey(k)) {
          throw MailboxError('the welcome for $k has not gone yet');
        }
        epoch = await c.epoch();
        blob = await c.encrypt(Uint8List.fromList(utf8.encode(text)));
      });
      DateTime? last;
      var dated = true;
      var any = false;
      for (final to in await _others(c, all: true)) {
        any = true;
        final a = await mailbox.sendAnswer(to: to, label: label, bytes: blob);
        final at = a.stored;
        if (at == null) {
          dated = false;
        } else if (last == null || at.isAfter(last)) {
          last = at;
        }
      }
      // As a message is: lost otherwise, and nothing rings.
      if (!any || !await _crossed(c, epoch, dated ? last : null, past)) {
        return;
      }
      report({'event': 'crossed-key-change', 'conversation': k});
      if (tries == _rejoinTries) {
        throw MailboxError('key changes in $k kept getting in first');
      }
    }
  }

  /// Rotates this phone's keys in [conversation] and offers the commit. The
  /// change is held until the server takes it (see [Change]): until then
  /// this phone stays in the epoch the others are in, reads what they send
  /// and writes so they can read it. If the offer fails it is kept and
  /// offered again at the next catch-up. If another phone's commit for the
  /// same epoch got there first, this phone applies that one instead and
  /// drops its own.
  ///
  /// Catches up first, so a change of this phone's own that has not
  /// reached the server goes before this one (else the server would hold
  /// the epochs either side of it and not it, and no member could follow;
  /// found in review 2026-12-13), and so a change lost before a restart is
  /// found. A catch-up that fails stops the refresh before anything
  /// changes. Holds the conversation's lock throughout: between the local
  /// change and its offer the server holds no commit for this phone's
  /// epoch, and a catch-up then would take that for a lost change.
  Future<void> refreshKeys(Conversation conversation) =>
      _refresh(conversation, onlyIfDue: false);

  Future<void> _refresh(Conversation given, {required bool onlyIfDue}) async {
    final k = conversationKey(given.id);
    for (var i = 1; ; i++) {
      // Waited for here, not with the conversation's lock held: a collect
      // waits for that, and one long message to one person held what
      // everybody else had sent (P1, forty-ninth fresh review 2027-01-01,
      // measured). Again if another began before the lock was had.
      await _sendsTaken(k);
      final done = await _locked(k, () async {
        if (i < _rejoinTries && (_sending[k]?.isNotEmpty ?? false)) {
          return false;
        }
        await _refreshNow(given, k, onlyIfDue: onlyIfDue);
        return true;
      });
      if (done) {
        return;
      }
    }
  }

  Future<void> _refreshNow(
    Conversation given,
    String k, {
    required bool onlyIfDue,
  }) async {
    // Not from an epoch the server refused: a change made there was
    // taken, and the message after it nobody could read (B1, forty-third
    // fresh review 2026-12-31, measured).
    if (!onlyIfDue) {
      // Asked for: offered now, whatever the last try came to.
      _offerAgain.remove(k);
    }
    var conversation = await _inStep(given);
    await _catchUpNow(conversation);
    conversation = await _inStep(_conversations[k] ?? conversation);
    if (_unoffered.containsKey(k)) {
      // One at a time.
      throw MailboxError('the key change held in $k has not gone yet');
    }
    String? reason;
    if (onlyIfDue) {
      // The catch-up may have applied a change of this phone's own that
      // was waiting (offered again, or taken with its answer lost), or
      // rejoined: either gave it a new key, and none is due.
      conversation = _conversations[k] ?? conversation;
      reason = await _dueReason(conversation);
      if (reason == null) {
        return;
      }
    }
    // Read before the change: failing after it, the change stood with no
    // offer and every later one was refused (F1, F2, forty-fourth fresh
    // review 2026-12-31, measured).
    final epoch = await conversation.epoch() + BigInt.one;
    final change = await conversation.refreshKeys();
    final accepted = await _offer(conversation, change, epoch: epoch);
    report({
      'event': 'refreshed-keys',
      'conversation': k,
      'commit-accepted': accepted,
      'reason': ?reason,
    });
    if (!accepted) {
      await _catchUpNow(conversation);
    }
  }

  /// Why this phone's own key in [c] is due for a change: 'messages' or
  /// 'age' ([keyChangeAfterMessages]); null if it is not.
  Future<String?> _dueReason(Conversation c) async {
    final age = await c.keyAge();
    if (age.sent >= keyChangeAfterMessages) {
      return 'messages';
    }
    // Made later than now, by a phone clock since put back: its age is not
    // known, so it is changed (K1, forty-seventh fresh review 2027-01-01,
    // measured). A day's grace: a clock set right by a little is no reason.
    final now = keys.now();
    if (!now.isBefore(age.since.add(keyChangeAfter)) ||
        age.since.isAfter(now.add(const Duration(days: 1)))) {
      return 'age';
    }
    return null;
  }

  /// Starts a change of this phone's own key in [c], beside whatever
  /// called it, if one is due ([keyChangeAfterMessages]) and none is
  /// running there already. The change goes the way [refreshKeys] does:
  /// held until the server takes it, and offered again at the next
  /// catch-up if the link is down, so the limits are a floor, not a
  /// deadline. Never throws: a failure is reported, and the next send or
  /// collect tries again.
  void _keyChangeIfDue(Conversation c) {
    final k = conversationKey(c.id);
    if (_closed || _keyChanges.containsKey(k)) {
      return;
    }
    final running = _keyChangeNow(c, k);
    _keyChanges[k] = running;
    unawaited(
      running.whenComplete(() {
        if (identical(_keyChanges[k], running)) {
          // Complete already: removed, not awaited.
          _keyChanges.remove(k)?.ignore();
        }
      }),
    );
  }

  Future<void> _keyChangeNow(Conversation c, String k) async {
    final refused = _changeRefused[k];
    if (refused != null && _since.elapsed - refused < deviceCheck) {
      return;
    }
    if (_unoffered.containsKey(k)) {
      // One is held already: the next send or collect offers it.
      return;
    }
    try {
      if (await _dueReason(c) != null) {
        await _refresh(c, onlyIfDue: true);
      }
    } on Object catch (e) {
      report({
        'event': 'key-change-failed',
        'conversation': k,
        'error': e is MailboxError
            ? e.message
            : e is KeysError
            ? e.message
            : '${e.runtimeType}: $e',
      });
    }
  }

  /// When the server last refused a key change as too large, on [_since], by
  /// conversation (hex): one that is due is not tried again for
  /// [deviceCheck].
  final Map<String, Duration> _changeRefused = {};

  /// Key changes started by [_keyChangeIfDue] and still running, by
  /// conversation (hex).
  final Map<String, Future<void>> _keyChanges = {};

  /// Completes when every key change running now has finished (each is
  /// reported, never thrown).
  Future<void> get keyChangesSettled =>
      Future.wait(_keyChanges.values.toList());

  /// Collects everything waiting on the server, in order: welcomes join,
  /// messages decrypt to [incoming], and each is acknowledged once handled.
  /// Then walks every conversation forward through newer commits. A call
  /// while one runs returns 0 at once and makes the running one go round
  /// again when it finishes, so nothing that arrived meanwhile waits for the
  /// next wake-up (run4 P2: two messages waited 74 s for the final sweep).
  Future<int> collect() {
    if (_collecting) {
      _again = true;
      return Future.value(0);
    }
    _collecting = true;
    return _inFlight = _collectNow();
  }

  /// Starts a collect and completes when its first pass has ended, with
  /// that pass's error if it threw; the rounds it then goes for wake-ups
  /// folded into it are not waited for. With a collect already running,
  /// makes it go round again and completes at once, as [collect] does.
  Future<void> _collectOnePass() {
    if (_collecting) {
      _again = true;
      return Future.value();
    }
    // What a later round throws is the retry timer's to mend (the catch
    // in [_collectNow]); nobody waits on it here.
    collect().ignore();
    return _pass.future;
  }

  /// Completes when the pass of [_collectNow] running now ends.
  late Completer<void> _pass;

  /// [folded]: a round for a wake-up that came during the one before, whose
  /// caller has gone: a failure is the retry timer's (B1, forty-fourth fresh
  /// review 2026-12-31, measured: nothing tried again).
  Future<int> _collectNow({bool folded = false}) async {
    _brokeOff = false;
    final pass = _pass = Completer<void>();
    // Mostly nobody listens.
    pass.future.ignore();
    try {
      // A start without the server left this undone.
      await _register();
      final unsettled = await _settleAll();
      var handled = 0;
      // Every page first, then in write order: a millisecond split across
      // pages arrives by random id, and handling one page alone made the
      // next page's early messages too old (seventh review: 20 of 120).
      // Conversations a blob could not be handled for in this run. What
      // else waits for one of them is left, in its order, for the retry;
      // the other conversations' blobs are still read. Broken off at the
      // first such blob, one conversation whose catch-up fails every time
      // (a commit the server no longer gives, C1; two commits posted
      // under one epoch, C5) stopped every other conversation's messages
      // for good (thirty-fifth fresh review 2026-12-29, measured). A link
      // that is down costs one failed blob for each conversation waiting.
      final broken = <String>{};
      final stuck = <String>{...unsettled};
      // Of invitations that failed and do not say into which chat: who sent
      // them, null for anyone.
      final uninvitedBy = <String?>{};
      var later = false;
      await for (final e in _inBatches()) {
        // A message is claimed under its conversation's lock, the lock a
        // catch-up's drain holds: claimed outside it, a drain running
        // meanwhile skipped the blob and moved the epoch past it, and a
        // claim the drain made was acknowledged while the drain was still
        // keeping it (eighth fresh review 2026-12-27).
        final k = _lockKeyOf(e);
        if (k != null && broken.contains(k)) {
          continue;
        }
        if (k != null &&
            (uninvitedBy.contains(null) || uninvitedBy.contains(e.from)) &&
            !await _isHeld(k)) {
          // Perhaps into the chat whose invitation failed just now.
          broken.add(k);
          stuck.add(k);
          continue;
        }
        final got = k == null
            ? await _collectOne(e)
            : await _locked(k, () => _collectOne(e, locked: true));
        if (got == null && _leftOnce.remove(e.id)) {
          later = true;
          continue;
        }
        if (got == null) {
          stuck.add(k ?? e.id);
        }
        if (got == null && k != null) {
          broken.add(k);
          continue;
        }
        if (got == null) {
          // An invitation. What is for its conversation waits with it; the
          // other chats are still read. Broken off here, one phone whose
          // Device the server would not show stopped them all (E2, O1,
          // fifty-first fresh review 2027-01-01, measured). And with every
          // chat not held waiting too, a message whose own invitation was
          // gone gave no row for as long as another's failed (N3,
          // sixty-sixth, 2027-01-02, measured).
          try {
            broken.add(conversationKey(await keys.inspect(e.bytes)));
          } on KeysError catch (err) {
            // For a key package not held, any more perhaps: only its
            // sender's can be meant. A store that failed says nothing.
            uninvitedBy.add(_refusal(err) ? e.from : null);
          }
          continue;
        }
        handled += got;
      }
      if (stuck.isNotEmpty) {
        // Whoever started this collect (twelfth fresh review 2026-12-28: a
        // collect the app started broke off with nobody retrying it).
        // Further apart each time: what can never be handled was asked
        // about five times a second for good (I1, fifty-second fresh review
        // 2027-01-01, measured). A wake-up folded into this collect still
        // has its round, now: left for so long a wait, a good message came
        // 5 s late beside one bad invitation (W1, fifty-third, measured).
        _brokeOff = true;
        _retryCollect(after: _waitFor(_stuckTries, stuck));
      } else {
        _stuckTries.clear();
      }
      if (later) {
        _brokeOff = true;
        _retryCollect();
      }
      final failed = <String>{};
      for (final c in _conversations.values.toList()) {
        if (broken.contains(conversationKey(c.id))) {
          // Its blob has just failed: left for the retry.
          continue;
        }
        try {
          handled += await _catchUp(c);
          // A rejoin the server refused, another's commit kept first,
          // leaves this phone where nobody else is: what the peer wrote
          // next was unreadable, with no wake-up to start another collect
          // (R1, forty-first fresh review 2026-12-31, measured).
          final k = conversationKey(c.id);
          for (var i = 1; _refusedRejoin.contains(k) && i < _rejoinTries; i++) {
            handled += await _catchUp(_conversations[k] ?? c);
          }
          if (_unoffered.containsKey(k)) {
            // A key change the link would not carry: offered again.
            failed.add(k);
          }
        } on MailboxError catch (err) {
          failed.add(conversationKey(c.id));
          report({
            'event': 'catch-up-failed',
            'conversation': conversationKey(c.id),
            'error': err.message,
          });
        } on KeysError catch (err) {
          failed.add(conversationKey(c.id));
          report({
            'event': 'catch-up-failed',
            'conversation': conversationKey(c.id),
            'error': err.message,
          });
        }
      }
      // Still where nobody else is, the tries used up or cut short by a
      // request that failed: again on the timer (C1, forty-second fresh
      // review 2026-12-31, measured: nothing tried again).
      // Further apart each time: a chat that can never be rejoined cost
      // some 18,500 requests an hour (B2, forty-third, measured).
      // A catch-up that failed the same: a rejoin's commit whose offer met
      // a dead link waited for the next wake-up, the other's message, which
      // it then could not read (R1, fifty-second, measured).
      failed.addAll(_conversations.keys.where(_refusedRejoin.contains));
      if (failed.isEmpty) {
        _behindTries.clear();
      } else {
        _retryCollect(after: _waitFor(_behindTries, failed));
      }
      // Each conversation's own key, now that the catch-ups have applied
      // whatever was waiting: a change is started beside the collect if
      // one is due (the age limit is found here on a phone that sends
      // nothing).
      _conversations.values.toList().forEach(_keyChangeIfDue);
      // The delivered ticks for what was just handed on, after the catch-up
      // so they are written in the epoch the others are in (a report
      // written in an epoch they have left is unreadable to them). Sent
      // beside the collect, not in it: a tick caught by an outage would
      // otherwise hold the collect for a request timeout. Callers that need
      // them gone wait on [flushTicks].
      //
      // Then this phone's Device and key packages: the ticks go first.
      unawaited(flushTicks().whenComplete(_look));
      _resendOnItsOwn();
      if (_again) {
        _again = false;
        pass.complete();
        return handled + await _collectNow(folded: true);
      }
      return handled;
    } on Object catch (e, at) {
      if (!pass.isCompleted) {
        pass.completeError(e, at);
      }
      // A wake-up folded into this collect got 0 back and waits on it: a
      // collect that throws (an acknowledgement the server refused) goes
      // again on the retry timer, as one that breaks off does. The caller
      // still gets the error (seventeenth fresh review 2026-12-28,
      // measured: the folded message never came).
      if (_again || folded) {
        _again = false;
        _brokeOff = true;
        _retryCollect();
      }
      rethrow;
    } finally {
      if (!pass.isCompleted) {
        pass.complete();
      }
      _collecting = false;
    }
  }

  /// Deletes blob [id], handled or of no use, from the server. One the server
  /// answers it will not delete is reported and left, and asked for again
  /// when it is next read: thrown, it stopped every message behind it, and
  /// every send after a start (A1, A2, fiftieth fresh review 2027-01-01,
  /// measured).
  Future<void> _acknowledge(String id) async {
    try {
      await mailbox.acknowledge(id);
    } on AnswerError catch (e) {
      if (e.status == 401) {
        rethrow;
      }
      report({'event': 'not-deleted', 'id': id, 'error': e.message});
    }
  }

  /// [waiting] with what is for a chat this phone does not hold moved behind
  /// that chat's invitation, if it comes after it: handled first, it brings
  /// the phone in. In the order they came, such a message was given up just
  /// before this phone joined (N6), and a collect that ended between the
  /// two, a delete having failed, was counted as the one look it waits for
  /// (N5, sixty-sixth fresh review 2027-01-02, both measured). Everything
  /// else keeps its place, so what is written in several chats is told in
  /// the order it was written (I2, fifty-second; T1, sixty-seventh).
  ///
  /// An invitation that does not say into which chat may be into any its
  /// sender wrote in; with the key store failing, into any at all.
  Future<List<Envelope>> _invitationsFirst(List<Envelope> waiting) async {
    final held = <String, bool>{};
    // What is for chats not held, by chat, with who wrote it.
    final writers = <String, Set<String?>>{};
    // The place of the last invitation that may be into each.
    final behind = <String, int>{};
    for (final (i, e) in waiting.indexed) {
      if (_lockKeyOf(e) case final String k) {
        if (!(held[k] ??= await _isHeld(k))) {
          (writers[k] ??= {}).add(e.from);
        }
      } else if (e.label == Label.welcome && writers.isNotEmpty) {
        String? into;
        var anyone = false;
        try {
          into = conversationKey(await keys.inspect(e.bytes));
        } on KeysError catch (err) {
          anyone = !_refusal(err);
        }
        for (final MapEntry(key: k, value: from) in writers.entries) {
          if (into == null ? anyone || from.contains(e.from) : into == k) {
            behind[k] = i;
          }
        }
      }
    }
    if (behind.isEmpty) {
      return waiting;
    }
    final moved = <int, List<Envelope>>{};
    final order = <Envelope>[];
    for (final (i, e) in waiting.indexed) {
      final to = behind[_lockKeyOf(e)];
      if (to != null && to > i) {
        (moved[to] ??= []).add(e);
      } else {
        order
          ..add(e)
          ..addAll(moved[i] ?? const []);
      }
    }
    return order;
  }

  /// What waits, in the order to handle it, some [_batch] read at a time, the
  /// next once those are handled. All of it read first, a link that came and
  /// went never got to the end of a long backlog, and began again each time
  /// (K1, seventieth fresh review 2027-01-02, measured: 800 waiting, 49 read
  /// after 77 MB).
  Stream<Envelope> _inBatches() async* {
    final reading = _Reading();
    while (!reading.ended) {
      var batch = await _readWaiting(reading);
      var ordered = await _invitationsFirst(batch);
      if (!reading.ended && await _uninvited(ordered)) {
        // The invitation may be further on.
        reading.whole = true;
        batch = [...batch, ...await _readWaiting(reading)];
        ordered = await _invitationsFirst(batch);
      }
      yield* Stream.fromIterable(ordered);
    }
  }

  /// Whether [ordered] has something for a chat this phone is not in, with
  /// no invitation before it.
  Future<bool> _uninvited(List<Envelope> ordered) async {
    for (final e in ordered) {
      if (e.label == Label.welcome) {
        return false;
      }
      final k = _lockKeyOf(e);
      if (k != null && !await _isHeld(k)) {
        return true;
      }
    }
    return false;
  }

  /// Whether this phone is in conversation [k] (hex).
  ///
  /// Not one whose first join is not finished: nothing can be read in it,
  /// and an invitation may yet bring the phone in. Counted as held, a message
  /// dated before that invitation was deleted, with a row (A1,
  /// sixty-seventh fresh review 2027-01-02, measured).
  Future<bool> _isHeld(String k) async {
    if (_rejoining[k]?.first ?? false) {
      return false;
    }
    if (_conversations.containsKey(k)) {
      return true;
    }
    try {
      return await keys.holds(bytesOfHex(k));
    } on KeysError {
      return false;
    }
  }

  /// The conversation lock a collected blob is claimed under: a message's
  /// or call's conversation, or null for what no drain handles.
  String? _lockKeyOf(Envelope e) {
    if (e.label != Label.message &&
        e.label != Label.status &&
        e.label != Label.call) {
      return null;
    }
    try {
      return conversationKey(peekConversationId(e.bytes));
    } on KeysError {
      return null;
    }
  }

  /// Claims, handles and acknowledges one collected blob: 1 if handled, 0
  /// if it was handled already or is unreadable, null if the server or the
  /// store broke off (the blob stays on the server for the next collect).
  Future<int?> _collectOne(Envelope e, {bool locked = false}) async {
    // Handled already by a catch-up's drain (see [_drain]), which ran to
    // its end under the same lock: only the acknowledgement is left.
    if (!_taken.add(e.id)) {
      await _acknowledge(e.id);
      return 0;
    }
    var handled = 0;
    try {
      try {
        await _handle(e, locked: locked);
        handled = 1;
      } on KeysError catch (err) {
        if (!_refusal(err)) {
          throw _storeFailed(err);
        }
        await _lost(e, err);
      }
    } on MailboxError catch (err) {
      // The server went away mid-blob: leave it there for next time.
      _taken.remove(e.id);
      if (err is _LeftOnce) {
        _leftOnce.add(e.id);
      }
      report({
        'event': 'collect-interrupted',
        'id': e.id,
        'error': err.message,
      });
      // Ticks for what was handed on before the break still go.
      unawaited(flushTicks());
      return null;
    }
    await _acknowledge(e.id);
    return handled;
  }

  /// Holds the wake-up connection open and collects on every ping, and
  /// again every [collectRetry] after a collect that failed until one
  /// succeeds.
  Future<void> listen() {
    // One at a time: two at once each found no socket and the first was
    // never ended, pinging a closed client (nineteenth fresh review
    // 2026-12-28, measured).
    _wantWakeups = true;
    final next = _listening.then((_) => _listenNow());
    _listening = next.then(
      (_) {},
      onError: (Object e) {
        // The caller is told, and it is tried again all the same: the
        // connection there was is gone by now (L1, forty-seventh fresh
        // review 2027-01-01, measured: no wake-up after). Refused for the
        // sign-in, [resume] does it (L2, measured).
        if (!_stopIfRefused(e)) {
          _relisten();
        }
      },
    );
    return next;
  }

  /// The Subscriptions this phone has made and does not know to be gone from
  /// the server. Kept over a restart: an app that is killed removes none,
  /// and each start left one (N1, fiftieth fresh review 2027-01-01,
  /// measured: 40 after 40 starts, and a send took twice as long).
  final Set<String> _subscriptions = {};

  /// Removes [_subscriptions], with none in use.
  Future<void> _endOldSubscriptions() async {
    for (final id in _subscriptions.toList()) {
      if (_closed) {
        return;
      }
      await _endSubscription(id);
    }
  }

  Future<void> _endSubscription(String id) async {
    if (await mailbox.endSubscription(id)) {
      _subscriptions.remove(id);
      _trySave();
    }
  }

  Future<void> _endingOld = Future.value();

  /// [_saveState] for what may be lost: a failure is reported.
  bool _trySave() {
    try {
      _saveState();
      return true;
    } on MailboxError catch (e) {
      report({'event': 'state-save-failed', 'error': e.message});
      return false;
    }
  }

  Future<void> _listening = Future.value();

  /// Whether the app asked for wake-ups ([listen]): kept through a dropped
  /// socket and a sign-in refusal, so they come back.
  bool _wantWakeups = false;

  Future<void> _listenNow() async {
    if (_closed) {
      return;
    }
    await _register();
    final device = mailbox.device;
    final old = _wakeup;
    _wakeup = null;
    if (old != null) {
      // A second listen replaced the first without closing it (eighteenth
      // fresh review 2026-12-28, traced).
      await old.close();
    }
    // Beside the new one: the first wake-up does not wait for them. Each
    // failure is a false, never thrown.
    _endingOld = _endOldSubscriptions();
    // Each id kept before it is bound (W1, fifty-first fresh review
    // 2027-01-01, measured: 11 left after the link went ten times).
    final named = mailbox.formerDevices.toSet();
    final w = await mailbox.wakeups(
      made: (id) {
        _subscriptions.add(id);
        _trySave();
      },
    );
    if (_closed) {
      await mailbox.endWakeups(w);
      return;
    }
    _wakeup = w;
    _relistenTimer?.cancel();
    _relistenTimer = null;
    _relistens = 0;
    _boundAt = _since.elapsed;
    report({'event': 'listening', 'subscription': w.subscriptionId});
    _lookTimer ??= Timer.periodic(deviceCheck, (_) {
      _wakeupDue = true;
      _namesDue = true;
      _look();
    });
    w.pings.listen(
      (_) => _collectOrRetry(),
      onError: (Object e) => report({'event': 'wake-up-error', 'error': '$e'}),
      onDone: () {
        if (_closed || !identical(_wakeup, w)) {
          return;
        }
        // The socket closed under us: reconnect, and collect what came
        // meanwhile (eighteenth fresh review 2026-12-28, measured: wake-ups
        // stopped with nothing reported). Its Subscription is removed, or
        // each drop left one on the server (nineteenth fresh review,
        // measured: 3 after two drops).
        report({'event': 'wake-up-closed', 'subscription': w.subscriptionId});
        _wakeup = null;
        unawaited(mailbox.endWakeups(w));
        _relisten();
      },
    );
    // Whoever asked for this connection: the app's own [listen] took the
    // place of the phone's, and what came meanwhile waited for the next
    // message (W2, W4, forty-eighth fresh review 2027-01-01, measured). And
    // at a run's first: what came before it did too (W1, W2, sixtieth,
    // measured).
    _deaf = false;
    _collectOrRetry();
    if (mailbox.device != device || !named.containsAll(mailbox.formerDevices)) {
      // Registered again meanwhile: these are for the id that is gone (A3,
      // fifty-ninth fresh review 2027-01-01, measured). Or a copy found
      // meanwhile, which they do not name (D1, sixty-third, measured).
      _relisten();
    }
  }

  /// Whether wake-ups were asked for and could not come for a while: what
  /// came meanwhile is collected once they can.
  bool _deaf = false;

  /// Tries in a row to listen again that failed.
  int _relistens = 0;

  /// When the connection last made was made, until it is known lost.
  Duration? _boundAt;

  /// Connections in a row that were lost before they had held
  /// ([_afterDrop]).
  int _drops = 0;

  /// The wait after a connection that [lasted]: doubled each time up to 32
  /// times [collectRetry], and never more than the connection's own length
  /// allows: 8 times the retry after one that lasted one, twice after one of
  /// four, none of it beyond the retry after one of eight. A network may let
  /// each connection be made and cut it at once (W1, sixty-first fresh review
  /// 2027-01-01, measured: 120 requests every 3 s at 100 ms, without end).
  /// By the count alone, or a length that ends it, a phone that had once
  /// waited the longest stayed deaf most of the time on a link whose
  /// connections were shorter than that length (W1, sixty-second, and W1,
  /// sixty-third, measured: 27 to 29, and 43 to 45, messages of 60 late).
  /// The eight is ours.
  Duration _afterDrop(Duration lasted) {
    final held = lasted.inMicroseconds / collectRetry.inMicroseconds;
    if (held >= 8) {
      _drops = 0;
    }
    final wait = _backOff(_drops++);
    final most = held <= 0 ? wait : collectRetry * max(1, 8 / held);
    return wait < most ? wait : most;
  }

  /// Listens again after [_backOff], until it works or the client closes:
  /// a network may let no websocket through at all (W1, forty-eighth fresh
  /// review 2027-01-01, measured: 92 requests in 10 s at 200 ms).
  void _relisten() {
    _deaf = true;
    if (_closed || _refused) {
      return;
    }
    if (_relistenTimer != null) {
      return;
    }
    var wait = _backOff(_relistens++);
    final bound = _boundAt;
    _boundAt = null;
    if (bound != null) {
      wait = _afterDrop(_since.elapsed - bound);
    }
    _relistenTimer = Timer(wait, () async {
      _relistenTimer = null;
      try {
        await listen();
      } on MailboxSignInError catch (e) {
        report({'event': 'relisten-failed', 'error': e.message});
        // Stopped like every other retry; [resume] listens again.
        _stopIfRefused(e);
      } on MailboxError catch (e) {
        report({'event': 'relisten-failed', 'error': e.message});
        _relisten();
      }
    });
  }

  Timer? _relistenTimer;

  void _collectOrRetry() {
    if (_refused || _closed) {
      return;
    }
    unawaited(
      collect().then<void>(
        // One that broke off part way has set its own retry.
        (_) {},
        onError: (Object e) {
          if (_stopIfRefused(e)) {
            return;
          }
          report({'event': 'collect-failed', 'error': '$e'});
          _retryCollect();
        },
      ),
    );
  }

  /// Whether the last collect left a blob on the server after a failure.
  bool _brokeOff = false;

  /// Collects that could not handle an invitation (by its id) or what is for
  /// a conversation (hex), and those since that could.
  final Map<String, ({int tries, int well})> _stuckTries = {};

  /// Collects that left a conversation (hex) not caught up, or its rejoin
  /// refused, and those since that did not.
  final Map<String, ({int tries, int well})> _behindTries = {};

  /// How long to wait before the next try of [now], whose tries so far
  /// [tries] counts: as long as the one tried least has to. Counted in one
  /// for all, one chat that never could be caught up held up the next try of
  /// another, whose next message was then lost (W2, W3, fifty-third fresh
  /// review 2027-01-01, measured).
  ///
  /// One that went well is forgotten once it has as many times in a row as
  /// there are counted: forgotten at the first, two that failed by turns were
  /// tried at full pace for good (W1, fifty-fifth, measured).
  Duration _waitFor(
    Map<String, ({int tries, int well})> tries,
    Set<String> now,
  ) {
    final counted = {...tries.keys, ...now}.length;
    for (final k in tries.keys.toList()) {
      final t = tries[k]!;
      if (!now.contains(k)) {
        if (t.well + 1 >= counted) {
          tries.remove(k);
        } else {
          tries[k] = (tries: t.tries, well: t.well + 1);
        }
      }
    }
    final wait = _backOff(
      [for (final k in now) tries[k]?.tries ?? 0].reduce(min),
    );
    for (final k in now) {
      tries[k] = (tries: (tries[k]?.tries ?? 0) + 1, well: 0);
    }
    return wait;
  }

  /// When [_retry] fires, on [_since].
  Duration _retryDue = Duration.zero;

  void _retryCollect({Duration? after}) {
    if (_closed || _refused) {
      return;
    }
    final wait = after ?? collectRetry;
    final due = _since.elapsed + wait;
    if (_retry != null) {
      if (_retryDue <= due) {
        return;
      }
      // One further off stands, for a chat that cannot be rejoined: what
      // asks now does not wait for it (B2, forty-fourth fresh review
      // 2026-12-31, measured).
      _retry!.cancel();
    }
    _retryDue = due;
    _retry = Timer(wait, () {
      _retry = null;
      _collectOrRetry();
    });
  }

  /// Closes everything, after any collect still running. A collect that
  /// fails meanwhile is reported, not thrown: its failure belongs to
  /// whoever started it (calls10 cut120: the lab app's last collect failed
  /// in the outage and close() threw it again, so the app exited 2).
  Future<void> close() async {
    _closed = true;
    // A slow answer that never falls silent is not waited out (P2,
    // forty-eighth fresh review 2027-01-01, measured: 91 s at a limit of
    // 1 s).
    mailbox.hurry();
    _retry?.cancel();
    _tickRetry?.cancel();
    _sendRetry?.cancel();
    _lookTimer?.cancel();
    _lookAgain?.cancel();
    _relistenTimer?.cancel();
    _purgeTimer?.cancel();
    final wakeup = _wakeup;
    await wakeup?.close();
    // Beside the rest, in the same time limit ([Mailbox.hurry]); left if the
    // link is down, for the next start.
    final ended = wakeup == null
        ? Future<void>.value()
        : _endSubscription(wakeup.subscriptionId);
    try {
      await _inFlight;
    } on Object catch (e) {
      // Whatever it was: a key store's error left everything below open
      // (F1, forty-third fresh review 2026-12-31, measured).
      report({
        'event': 'collect-failed-at-close',
        'error': e is MailboxError ? e.message : '$e',
      });
    }
    try {
      await _flushing;
    } on Object catch (e) {
      report({'event': 'ticks-failed-at-close', 'error': '$e'});
    }
    // Each reports its own failure (see [_keyChangeIfDue]); a change whose
    // offer failed stays held in the key store, and the next start's
    // first catch-up drops it unless the server took it.
    await keyChangesSettled;
    for (final f in [?_asking, ..._resending.values]) {
      try {
        await f;
      } on Object catch (e) {
        report({'event': 'resend-failed-at-close', 'error': '$e'});
      }
    }
    // Sends started before close end first, so one the server takes is
    // filed before history closes (fifth fresh review 2026-12-27: filed
    // against a closed history, it showed unsent after a restart).
    final sends = [
      ..._delivering.values,
      for (final s in _sending.values) ...s,
    ];
    for (final s in sends) {
      await s.then((_) {}, onError: (_) {});
    }
    await _tickWrites;
    // Not for long: on a dead link the app would wait for nothing else, and
    // the next start removes what is left.
    await Future.wait([
      ended,
      _endingOld,
    ]).timeout(const Duration(seconds: 2), onTimeout: () => const []);
    // Ticks still waiting are kept in [history] and go after the next
    // start (lost only with a history kept in memory): counted, so a run
    // can account for them.
    if (ticksWaiting > 0) {
      report({'event': 'ticks-waiting-at-close', 'count': ticksWaiting});
    }
    await _incoming.close();
    await _unreadableRows.close();
    await _moved.close();
    await _ticks.close();
    mailbox.close();
    await _purges;
    await _publishing?.then((_) {}, onError: (_) {});
    try {
      await keys.close();
    } finally {
      // Whatever the key store did (G1, forty-fourth fresh review
      // 2026-12-31, measured).
      await history.close();
    }
  }

  /// Handles one collected blob. [locked]: the caller holds its
  /// conversation's lock already (a catch-up's drain).
  Future<void> _handle(Envelope e, {bool locked = false}) async {
    switch (e.label) {
      case Label.welcome:
        // Looked up before the welcome is joined, so that a link that
        // fails leaves the welcome on the server, its key package unspent,
        // and nothing is checked over the link after.
        final from = e.from;
        final fromKey = from == null
            ? null
            : await _keyOfSender(from, () => keys.inspect(e.bytes));
        if (from == null || fromKey == null) {
          report({
            'event': 'welcome-refused',
            'id': e.id,
            'from': from,
            'error': 'its sender lists no signing key',
          });
          return;
        }
        final pair = [keys.identity.publicKey, fromKey];
        final slot = await _pairSlot(from, pair);
        String? taken;
        try {
          Conversation c;
          try {
            // The id is read first; nothing is written by it.
            final wk = conversationKey(await keys.inspect(e.bytes));
            // An open of this phone's own has a copy under this id in
            // hand, its offer not yet answered: waited for. Joined beside
            // it, the welcome met a copy no list named, was refused and
            // deleted, and the chat the server kept could never be joined
            // (W1, thirty-seventh fresh review 2026-12-30, measured; the
            // plan: such an invitation "is left on the server until it is
            // settled").
            // Looked at again after each wait, so that nothing comes
            // between the last look and taking the id in hand below.
            while (true) {
              final busy = _inHand[wk];
              if (busy != null) {
                await busy.future;
                continue;
              }
              if (_unsettled.containsKey(wk)) {
                await _settle(wk);
                continue;
              }
              break;
            }
            if (_conversations[wk] == null && wk != conversationKey(slot.id)) {
              // Not joined at all, its key package unspent.
              report({
                'event': 'welcome-forged',
                'id': e.id,
                'from': e.from,
                'error': 'not the conversation id of this phone and its sender',
              });
              return;
            }
            _inHand[wk] = Completer<void>();
            taken = wk;
            if (wk == conversationKey(slot.id)) {
              await _locked(wk, () => _dropFirstJoin(wk));
            }
            if (_conversations[wk] != null &&
                !await keys.holds(bytesOfHex(wk))) {
              // A conversation of this phone's whose copy is gone, its
              // rejoin written down: it comes back by the rejoin, from
              // the server's snapshot, never by a welcome. Joined, a
              // third phone's group under the id was this phone's copy
              // until the check destroyed it, and a failure or a death
              // at that destroy left it as the chat: what this phone
              // then wrote went to the third phone (M1, M2,
              // thirty-eighth fresh review 2026-12-30, measured). Not
              // joined at all, its key package unspent.
              report({
                'event': 'welcome-refused',
                'id': e.id,
                'from': e.from,
                'error': 'into a conversation this phone is rejoining',
              });
              return;
            }
            try {
              c = await _joinUnsettled(e.bytes, wk, from);
            } on WelcomeForHeld catch (err) {
              // Into an id this phone holds its own unsettled copy under
              // (it opened to the sender as the sender opened to it): the
              // copy is settled against the server first. If the server
              // kept the sender's commit the copy goes and the welcome is
              // joined. A catch-up that fails leaves the welcome on the
              // server.
              final k = conversationKey(err.id);
              final held = _conversations[k];
              if (held == null) {
                // The key store holds a copy this phone no longer lists:
                // one being dropped now (the list is cleared before the
                // key store's delete). Refused here, the welcome was
                // deleted and the chat could not be opened again (U4,
                // thirty-ninth fresh review, 1 round of 10 on 2026-12-30,
                // measured). Left on the server, and joined at the retry.
                throw const MailboxError(
                  'the copy this welcome met is being dropped',
                );
              }
              final BigInt at;
              try {
                at = await held.epoch();
              } on NotHeld {
                // Dropped since the join was refused, by an open's
                // catch-up that held the lock: the welcome is not one
                // that cannot be read. Left on the server, and joined at
                // the retry.
                throw const MailboxError(
                  'the copy this welcome met has just been dropped',
                );
              }
              if (at > BigInt.zero) {
                rethrow;
              }
              await _catchUp(held, ifHeld: true);
              if (_conversations[k] != null) {
                rethrow;
              }
              c = await _joinUnsettled(e.bytes, wk, from);
            }
          } on WelcomeUnmatched catch (err) {
            // For no key package this phone holds: a second copy of a
            // welcome already used (its sender's answer was lost, and the
            // server took the copy again once the first was collected), or
            // one meant for another phone. It can change nothing here, so it
            // is not reported as undecryptable (sixth fresh review
            // 2026-12-27).
            report({
              'event': 'welcome-unmatched',
              'id': e.id,
              'error': err.message,
            });
            // Or into the sender's chat with this phone, by a key package
            // already used that a restored server handed out again: nothing
            // else will bring this phone into it (S1, fifty-sixth fresh
            // review 2027-01-01, measured: every later message unreadable
            // until the person tapped Start chat). Joined as by that tap,
            // unless an invitation that can be read waits too.
            if (taken != null) {
              _release(taken);
              taken = null;
            }
            final sk = conversationKey(slot.id);
            if (slot.first != null &&
                _conversations[sk] == null &&
                !await _invitationWaits(sk)) {
              await _joinFromSnapshot(sk, pair);
            }
            return;
          } on WelcomeForHeld catch (err) {
            // Would have replaced a conversation this phone holds, sending
            // its replies to whoever made the welcome (twenty-first fresh
            // review 2026-12-28). Set aside like an unmatched one.
            report({
              'event': 'welcome-refused',
              'id': e.id,
              'from': e.from,
              'error': err.message,
            });
            return;
          }
          final joined = conversationKey(c.id);
          final forged = await _notThePairs(c, pair, slot);
          if (forged != null) {
            await c.destroy();
            _forgetUnsettled(joined);
            report({
              'event': 'welcome-forged',
              'id': e.id,
              'from': e.from,
              'error': forged,
            });
            return;
          }
          // Whoever invited this phone is in the chat's epoch.
          final into = await c.epoch();
          final me = await c.ownIndex();
          final others = [
            for (final m in await c.members())
              if (m.index != me) m.index,
          ];
          _takeSettled(joined, c);
          for (final other in others) {
            _heard(joined, into, other);
          }
          report({
            'event': 'joined',
            'conversation': conversationKey(c.id),
            'from': e.from,
          });
        } finally {
          if (taken != null) {
            _release(taken);
          }
        }
      case Label.message:
      case Label.status:
      case Label.call:
        final id = peekConversationId(e.bytes);
        // Under the conversation's lock, from the epoch check to the
        // processing: a send's catch-up must not move the epoch between
        // them, or the message, kept already, would be unreadable (fresh
        // review 2026-12-27, seen in kept_test).
        if (locked) {
          await _handleMessage(e, id);
        } else {
          await _locked(conversationKey(id), () => _handleMessage(e, id));
        }
      case Label.keyPackage:
      case Label.commit:
        report({'event': 'unexpected-label', 'label': e.label.code});
    }
  }

  /// How often a message of an epoch the server gives no change to was left
  /// for the next collect, by blob.
  final Map<String, int> _ahead = {};

  /// Blobs [_collectOne] has just left for their one more look, as against
  /// one the store or the server failed for: that holds up what comes after
  /// it in its chat. Told apart by [_ahead] and [_noChat], where an earlier
  /// look had left its mark, one store failure had the second of two
  /// messages handed on first (N4, sixty-sixth fresh review 2027-01-02,
  /// measured).
  final Set<String> _leftOnce = {};

  /// Blobs left once on the server by [_lost], for a conversation this phone
  /// does not know, and whether it seemed the chat with the sender.
  final Map<String, bool> _noChat = {};

  /// Ours.
  static const _aheadTries = 1;

  Future<void> _handleMessage(Envelope e, Uint8List id) async {
    final tries = _ahead.remove(e.id) ?? 0;
    final blob = Uint8List.fromList(utf8.encode(e.id));
    if (!_callsBegun.contains(e.id) &&
        await _stored(() => history.marked(MarkKind.taken, blob))) {
      await _finishTaken(id, e);
      return;
    }
    // Only a message: a change to the conversation comes with the commits,
    // offered to the server, which keeps one for an epoch, and is applied
    // by the catch-up after what waits in the epoch has been read. One
    // posted to a phone as a message was applied here with neither: the
    // phone left its epoch, what waited behind it was lost, and it then
    // rejoined (S1, thirty-fourth fresh review 2026-12-28, measured; only
    // a member can make one). A proposal is not used by this client and
    // was stored the same way.
    if (peekKind(e.bytes) != BlobKind.message) {
      throw const BytesRefused('not a message: a change or a proposal');
    }
    var c = _conversations[conversationKey(id)];
    if (c == null) {
      // Known to the store (this phone was in it before a restart), or
      // not ours at all: the caller reports the blob as undecryptable.
      // The store failing to answer is not "not ours" (N5, thirty-fourth
      // fresh review 2026-12-28): only [NotHeld] is.
      // One not settled is settled first: taken as it stood, a third
      // phone's group joined and not yet checked became a conversation.
      // One a step of this run has in hand waits on the server for that
      // step: taken here, an open's own copy became a conversation while
      // its offer was still unanswered (W1, thirty-seventh fresh review
      // 2026-12-30, measured).
      if (_inHand.containsKey(conversationKey(id))) {
        throw const MailboxError('this conversation is still being made');
      }
      await _settle(conversationKey(id));
      c = _conversations[conversationKey(id)] ?? keys.conversation(id);
      await c.epoch();
      _conversations[conversationKey(id)] = c;
    }
    // Only a message from a newer epoch needs the commits before it.
    // Checking on every message cost two server requests each (run5).
    // Only up to its own epoch: walking on past it would leave it
    // unreadable, and the drain on the way skips it as taken (found
    // 2026-12-15: the first message of epoch 2, a commit to 3 behind
    // it, was lost).
    final at = peekEpoch(e.bytes);
    if (at > await c.epoch()) {
      try {
        await _catchUpNow(c, upTo: at);
      } on _Unanswered {
        // The same as no change that leads there: thrown, one forged message
        // stopped everything behind it (J2, sixty-third fresh review
        // 2027-01-01, measured).
      }
      c = _conversations[conversationKey(id)] ?? c;
      if (at > await c.epoch() && tries < _aheadTries) {
        // The server gave no change that leads there: one wrong answer, and
        // the message was deleted unread (E4, fifty-first fresh review
        // 2027-01-01, measured). Anyone can write such an epoch on a blob,
        // so once only, and what comes after it is read meanwhile: counted
        // one by one and each holding up the rest, ten forged ones took 31
        // collects (A1, A2, fifty-second, measured).
        _ahead[e.id] = tries + 1;
        throw _LeftOnce('a message of epoch $at, not reached yet');
      }
      final over = at > await c.epoch() ? await _overGap(c, at) : null;
      if (over != null) {
        // This message cannot be read, and what comes next can.
        await _rejoin(c, over, at);
        c = _conversations[conversationKey(id)] ?? c;
      }
    }
    // Saved before the key is used up, in steps that are safe to
    // repeat, so a crash at any point loses nothing and hands nothing
    // on twice (F01-STEP3-PLAN.md, "A crash loses no message"): the
    // row and its handed mark, then the blob's taken mark, then
    // processing; the caller acknowledges last.
    // The server's time only: with no Date on the answer and none
    // confirmed, the blob waits on the server for the next collect.
    final date = _dateOf[e] ?? clock.confirmed;
    if (date == null) {
      throw const MailboxError('no server time to date a message by');
    }
    void Function()? handOn;
    // What the blob holds decides how it is handled, not its label: a
    // report labelled a message, or the other way round, is still kept
    // as what it is.
    if (e.label != Label.call) {
      final seen = await c.inspect(e.bytes);
      if (seen == null) {
        // The header said a message and what was encrypted is not one.
        throw const BytesRefused('not a message: a change or a proposal');
      }
      handOn = await _keep(c, e, seen, date);
    }
    // Before the taken mark: a blob marked taken is never looked at
    // again, and a second copy of it met in a later epoch must not be
    // counted unreadable ([_lost]). Whatever its label: a message read
    // under the status label had no mark, and its bytes sent again
    // under the message label made a row for a message that was read
    // (U15b, thirty-fourth fresh review 2026-12-28, measured); the call
    // label the same (G2, thirty-fifth, measured).
    await _stored(
      () => history.mark(
        MarkKind.blob,
        _blobMark(e.bytes),
        date.add(limit).add(limit),
      ),
    );
    // Noted before the mark: one that was written and then failed left the
    // retry to find the blob taken and hand nothing on (K2, forty-second
    // fresh review 2026-12-31, measured). A call is kept nowhere, so its
    // retry reads it again.
    if (handOn != null) {
      _owedHandOn[e.id] = handOn;
    }
    if (e.label == Label.call) {
      _callsBegun.add(e.id);
    }
    await _stored(
      () => history.mark(MarkKind.taken, blob, date.add(limit)),
    );
    final Received r;
    try {
      r = await c.receive(e.bytes);
    } on KeysError catch (err) {
      if (_refusal(err)) {
        _callsBegun.remove(e.id);
        rethrow;
      }
      // The key store failed with the message kept and the blob marked
      // taken: the blob stays, and the next collect, finding the mark,
      // finishes it without reading it again ([_finishTaken]). What was
      // to be handed on waits for that; without it the message was kept
      // and reported delivered, and the app not told of it in that run
      // (N5 at receive, thirty-fourth fresh review 2026-12-28, measured).
      rethrow;
    }
    _callsBegun.remove(e.id);
    _owedHandOn.remove(e.id);
    if (r is ReceivedMessage) {
      _heard(conversationKey(id), at, r.senderIndex);
      if (e.label == Label.call) {
        // Matrix client-server API v1.13, Call Event Liveness: "the
        // event's age field in the sync response plus the time since it
        // received the event from the homeserver". The answer's Date
        // carried forward by time since boot is exactly that
        // (ServerClock.confirmed); the answer's time in transit is not
        // added, so a slow link does not make a fresh offer look old.
        final stored = _storedAt(e);
        final now = clock.confirmed ?? date;
        final String text;
        try {
          text = utf8.decode(r.bytes);
        } on FormatException catch (err) {
          // Not call signalling (a chat message labelled a call by its
          // sender): it is nothing to hand on. Uncaught, the collect
          // threw and the next message was not read (G1, thirty-fifth
          // fresh review 2026-12-29, measured).
          report({
            'event': 'call-unreadable',
            'id': e.id,
            'from': e.from,
            'error': err.message,
          });
          return;
        }
        _incoming.add(
          Incoming(
            conversation: id,
            from: e.from,
            text: text,
            label: e.label,
            age: stored == null
                ? null
                : (stored.isAfter(now)
                      ? Duration.zero
                      : now.difference(stored)),
          ),
        );
      } else {
        handOn?.call();
      }
    }
  }

  /// Checks this phone is in step, then applies every commit the server
  /// holds beyond its epoch. Out of step means rejoin from the newest
  /// snapshot.
  ///
  /// One at a time per conversation: a send's catch-up and a collect's can
  /// otherwise both read epoch e and both apply the commit after it, and
  /// the second, failing, would rejoin a phone that was in step. A caller
  /// that waited behind another works from the conversation as it left it
  /// (a rejoin replaces it).
  ///
  /// With [upTo], the walk stops once the phone is in that epoch.
  ///
  /// [ifHeld]: for a caller that read [c] from this phone's conversations
  /// and looks afterwards at whether it is still one. If it was dropped
  /// while this catch-up waited its turn, nothing is done. Run on the
  /// handle of the copy that had gone, the key store answered that it
  /// holds no such group, which a welcome's handler took for a welcome
  /// that cannot be read and deleted it, and an open threw to the app
  /// (U1, U3, U5, U6, W12, thirty-ninth fresh review 2026-12-30,
  /// measured: the chat could never be opened again).
  Future<int> _catchUp(Conversation c, {BigInt? upTo, bool ifHeld = false}) {
    final k = conversationKey(c.id);
    return _locked(k, () async {
      final now = _conversations[k];
      if (ifHeld && now == null) {
        return 0;
      }
      return _catchUpNow(now ?? c, upTo: upTo);
    });
  }

  /// Runs [body] once every earlier holder of conversation [k]'s lock has
  /// finished. Not reentrant: [body] must not take the same lock.
  Future<T> _locked<T>(String k, Future<T> Function() body) async {
    final before = _catchingUp[k];
    final mine = Completer<void>();
    _catchingUp[k] = mine.future;
    try {
      // Completes normally whatever the run before it did.
      await before;
      return await body();
    } finally {
      mine.complete();
      if (identical(_catchingUp[k], mine.future)) {
        // Already complete: removed, not awaited.
        _catchingUp.remove(k)?.ignore();
      }
    }
  }

  /// The lock holder running or queued last, per conversation (hex).
  final Map<String, Future<void>> _catchingUp = {};

  /// Changes this phone made, held, whose offer has had no answer from the
  /// server, per conversation (hex), kept to offer again; [epoch] is the one
  /// the commit leads to. Kept with the client's state, so a restart offers
  /// it again; a change held in the key store whose bytes were not kept is
  /// dropped by the first catch-up unless the server took it (see
  /// [_catchUpNow]).
  final Map<String, ({Change change, BigInt epoch})> _unoffered = {};

  /// Changes of [_unoffered] that a server which answers other requests did
  /// not take or answer: how often, and when on [_since] to offer them next.
  final Map<String, ({int tries, Duration at})> _offerAgain = {};

  /// Whether the change held in [k] is not to be offered again yet.
  bool _notYet(String k) {
    final again = _offerAgain[k];
    return again != null && _since.elapsed < again.at;
  }

  /// Conversations (hex) given a full catch-up, with its self-check, since
  /// this client started. A send in any other runs one first.
  final Set<String> _checked = {};

  /// Conversations (hex) where a change of this phone's own was taken, and
  /// the one that led to it not looked for since. A server put back to an
  /// earlier day just as the change went to it holds the change and nothing
  /// under it, which the other can never follow; seen by nobody, as this
  /// phone finds its own epoch there (M1 of the fifty-fifth fresh review,
  /// seed 43, 2027-01-01, by its log). Looked for before this phone next
  /// writes, and at its first catch-up after a start.
  final Set<String> _belowUnseen = {};

  /// Whether this phone made the commit [e], by the snapshot beside it.
  bool _isOwn(Envelope e) {
    try {
      return e.extra.isNotEmpty &&
          _sameBytes(signerKeyOf(e.extra[0]), keys.identity.publicKey);
    } on KeysError {
      return false;
    }
  }

  Future<int> _catchUpNow(Conversation held, {BigInt? upTo}) async {
    final k = conversationKey(held.id);
    var c = held;
    var applied = 0;
    // The join was done and the app died before its commit was kept: the
    // one way this phone is in an epoch whose commit the server may never
    // have held (or the delete failed, and the walk finds the stale state
    // out of step as before). The entry stays until the walk has looked.
    var unoffered = false;
    if (_rejoining.containsKey(k)) {
      // Asked of openmls, not the key store's list: a delete whose second
      // step failed leaves the conversation listed and gone (thirty-third
      // fresh review 2026-12-28, measured: the entry was dropped and the
      // conversation lost at the next restart).
      final kept = _rejoining[k]!;
      if (kept.first && await _invitationWaits(k)) {
        // As before the first try ([_awaitInvited]): joined past an
        // invitation, this phone could not read what the peer wrote before
        // (A1, A2, forty-second fresh review 2026-12-31, measured).
        await _dropFirstJoin(k);
        if (_conversations[k] == null) {
          // For the collect running now, which may have read before it came.
          if (_collecting) {
            _again = true;
          }
          return applied;
        }
      }
      if (await keys.holds(held.id)) {
        if (kept.first &&
            !await _holdsOnly(keys.conversation(held.id), kept.trusted)) {
          return applied;
        }
        unoffered = true;
      } else if (kept.first) {
        if (!await _rejoinFromServer(k)) {
          _giveUpFirstJoin(k);
          return applied;
        }
        final joined = _conversations[k];
        if (joined == null) {
          return applied;
        }
        applied++;
        c = joined;
      } else {
        try {
          applied += await _finishRejoin(k);
        } on BytesRefused catch (err) {
          // The kept snapshot cannot be joined from, now or ever (its
          // saved bytes are damaged, or openmls refuses it): tried again
          // at every catch-up, the conversation never came back, even
          // once the server held a newer one (S2, thirty-fourth fresh
          // review 2026-12-28, measured). The server's newest takes its
          // place if it passes the checks the kept one passed.
          report({
            'event': 'kept-snapshot-refused',
            'conversation': k,
            'error': err.message,
          });
          if (!await _rejoinFromServer(k)) {
            // Nothing on the server to join from yet: the conversation
            // is still gone, and the next catch-up looks again.
            return applied;
          }
          applied++;
        }
        c = _conversations[k]!;
      }
    }
    applied += await _catchUpWalk(c, upTo: upTo, rejoinUnoffered: unoffered);
    // A welcome whose commit this walk applied (held before a restart).
    if (_unwelcomed.containsKey(k)) {
      try {
        await _sendWelcome(k);
      } on MailboxError catch (e) {
        report({
          'event': 'welcome-failed',
          'conversation': k,
          'error': e.message,
        });
      }
    }
    return applied;
  }

  /// Whether [e] says the server will not take the request, now or later.
  static bool _refusedForGood(MailboxError e) =>
      e is TooLarge ||
      (e is AnswerError &&
          e.status >= 400 &&
          e.status < 500 &&
          e.status != 401 &&
          e.status != 408 &&
          e.status != 429);

  /// Whether [e] is the server's own answer to one request, the link up and
  /// the person signed in.
  static bool _answered(MailboxError e) =>
      e is TooLarge || (e is AnswerError && e.status != 401);

  /// [rejoinUnoffered]: this phone joined [c] again and may have died
  /// before its commit was kept to offer (see [_catchUpNow]).
  Future<int> _catchUpWalk(
    Conversation c, {
    BigInt? upTo,
    bool rejoinUnoffered = false,
  }) async {
    final k = conversationKey(c.id);
    if (_unwelcomed.containsKey(k)) {
      try {
        await _sendWelcome(k);
      } on MailboxError catch (e) {
        if (!_answered(e)) {
          rethrow;
        }
        // A server that answers may hold what the other wrote, having
        // joined without the invitation: looked for all the same (O2,
        // fifty-first fresh review 2027-01-01, measured: neither could
        // write). A message of this phone's still waits for it
        // ([_deliverNow]).
        report({
          'event': 'welcome-failed',
          'conversation': k,
          'error': e.message,
        });
      }
    }
    // A change of this phone's own whose offer failed goes again first, the
    // same bytes under the same epoch (a conditional create, so a copy that
    // did land is not stored twice). Taken or refused, the walk below
    // finds which holds the epoch: this one (taken now, or earlier with the
    // answer lost), which it applies, or a rival's, which applying drops
    // this one.
    final unoffered = _unoffered[k];
    if (unoffered != null) {
      // Offered as this Device: a change kept when registering failed
      // comes here first (thirteenth fresh review 2026-12-28, measured:
      // "register() first" on the next refreshKeys).
      await _register();
      // What led to it first, if the server was put back to before that:
      // it took this one all the same, and the gap under it was never seen
      // again, each phone in an epoch the other could not reach (D1, D2,
      // fifty-sixth fresh review 2027-01-01, measured).
      try {
        await _putBack(c, unoffered.epoch - BigInt.one);
      } on MailboxError catch (e) {
        if (!_refusedForGood(e) || await c.epoch() >= unoffered.epoch) {
          // For another time; or a rejoin's, which nobody can follow.
          rethrow;
        }
        // A held change is dropped, and the self-check below says whether
        // the chat can go on without what is lost.
        await c.discard();
        _offeredCommits.remove(k);
        _unoffered.remove(k);
        _changeRefused[k] = _since.elapsed;
        _saveState();
        report({
          'event': 'put-back-refused',
          'conversation': k,
          'error': e.message,
        });
      }
    }
    if (unoffered != null && _unoffered.containsKey(k)) {
      final to = await _others(c);
      var accepted = false;
      var held = false;
      try {
        if (_notYet(k)) {
          throw const _HeldBack();
        }
        accepted = await mailbox.sendCommit(
          to: to,
          conversation: c.id,
          epoch: unoffered.epoch,
          commit: unoffered.change.commit,
          groupInfo: unoffered.change.snapshot.groupInfo,
        );
      } on MailboxError catch (e) {
        if (e is MailboxSignInError || (e is AnswerError && e.status == 401)) {
          rethrow;
        }
        // The server will not take it, or gave no answer. It may hold one for
        // that epoch all the same, this one, its answer lost, or the other's:
        // the walk below goes by that (O1, fifty-first fresh review
        // 2027-01-01, measured: never asked, no message from anyone came).
        final before = unoffered.epoch - BigInt.one;
        final asked = mailbox.commitAfter(c.id, before);
        final there = _answered(e)
            ? await asked
            : await asked.timeout(_askFor, onTimeout: () => throw e);
        if (there == null) {
          final now = await c.epoch();
          if (now == BigInt.zero ||
              now >= unoffered.epoch ||
              _unwelcomed.containsKey(k)) {
            // The chat's first, a rejoin's, or one that brings somebody in:
            // nothing can be said without it.
            rethrow;
          }
          if (_refusedForGood(e)) {
            // A new key for this phone, and the chat goes on without one: the
            // change is dropped. Offered again before every message, it
            // stopped them all (L3, fiftieth fresh review 2027-01-01,
            // measured).
            await c.discard();
            _offeredCommits.remove(k);
            _changeRefused[k] = _since.elapsed;
          } else {
            // The server answers and does not hold it: the change stays held
            // and the chat goes on in the epoch it is in. Waited for, a link
            // that carried a message and not a change, twice the size, let
            // nothing more through (S2, seventieth fresh review 2027-01-02,
            // measured). One that lands late all the same is found as any
            // change that gets in front of a message is ([_crossed]).
            held = true;
            if (e is! _HeldBack) {
              final tries = (_offerAgain[k]?.tries ?? 0) + 1;
              _offerAgain[k] = (
                tries: tries,
                // Twice more at the next calls (a collect and the tick it
                // sends), a link down for a moment being the usual reason;
                // then further and further apart.
                at:
                    _since.elapsed +
                    (tries < 3 ? Duration.zero : _backOff(tries - 3)),
              );
            }
          }
        }
        report({
          'event': 'commit-refused',
          'conversation': k,
          'epoch': '${unoffered.epoch}',
          'error': e.message,
        });
      }
      if (!held) {
        // Taken or refused, the walk below applies it (see _applyOwn).
        _unoffered.remove(k);
        _offerAgain.remove(k);
        _saveState();
        report({
          'event': 'commit-reoffered',
          'conversation': k,
          'epoch': '${unoffered.epoch}',
          'commit-accepted': accepted,
        });
      }
    }
    // Self-check: the commit that produced this phone's current epoch
    // must carry the confirmation tag this phone holds. If not, this phone
    // applied a commit the server never took and is out of step. Its own
    // changes are held until taken, so the one such commit is a rejoin's
    // (the library applies an external join at once).
    final current = await c.epoch();
    String? cameBy;
    Envelope? ours;
    // Whether the server holds no commit into this phone's epoch.
    var unheld = false;
    if (current > BigInt.zero) {
      var mine = await mailbox.commitAfter(c.id, current - BigInt.one);
      var refused = false;
      if (mine == null && !rejoinUnoffered) {
        try {
          if (await _putBack(c, current)) {
            mine = await mailbox.commitAfter(c.id, current - BigInt.one);
          }
        } on MailboxError catch (e) {
          if (!_refusedForGood(e) || !await _allIn(c, current)) {
            rethrow;
          }
          // The other has been heard from in this epoch: this phone goes on
          // there. Thrown, nobody could write though both were in step (B1,
          // fifty-second fresh review 2027-01-01, measured). Gone on with
          // not knowing that, what it wrote could not be read and showed as
          // sent (P1, fifty-third, measured). Offered again after a start.
          refused = true;
          report({
            'event': 'put-back-refused',
            'conversation': k,
            'error': e.message,
          });
        }
      }
      cameBy = mine?.id;
      ours = mine;
      unheld = mine == null && !refused;
      // One that leads on from this epoch is walked to below: applied, this
      // phone was where its maker was; not, it joins again from there.
      // Thrown, neither could read the other again, past Start chat (R2,
      // sixty-first fresh review 2027-01-01, measured).
      if (mine == null &&
          !refused &&
          await mailbox.commitAfter(c.id, current) == null) {
        // The server holds no commit for this phone's epoch: a rejoin's
        // commit never reached it, and the offer is not in memory (a
        // restart). The others are behind it and can read nothing it
        // writes. Rejoin from the newest commit the server does hold.
        // Epoch 1 has none to rejoin from; there the others joined by
        // welcome at epoch 1 and are with it.
        for (var e = current - BigInt.one; e > BigInt.zero; e -= BigInt.one) {
          final held = await mailbox.commitAfter(c.id, e - BigInt.one);
          if (held != null && held.extra.isNotEmpty) {
            if (!rejoinUnoffered && await _allIn(c, current)) {
              // The server no longer has the change and this phone cannot
              // give it back, but the other is in this epoch too. Here, for
              // every caller: thrown, two phones that had both started again
              // could neither write, for good (U1, sixty-fourth fresh review
              // 2027-01-02, measured), and gone on with by a send alone, no
              // key change was made in the chat again (K1, K2, sixty-fifth,
              // measured). Noted in [_cameBy] below, so not asked again.
              break;
            }
            if (!rejoinUnoffered) {
              // This phone reached its epoch by a commit the server held:
              // one it read from the server, or its own that the server
              // took (a rejoin's commit, the one applied before it is
              // offered, is kept to offer again, and [rejoinUnoffered]
              // covers a death before it was kept). So an answer holding
              // none is a wrong answer, not a reason to go back to an
              // older snapshot: the catch-up fails and is tried again.
              // Rejoined on one such answer, a message waiting in the
              // epoch was lost (S3, S3b, thirty-fourth fresh review
              // 2026-12-28, measured).
              report({
                'event': 'commit-unanswered',
                'conversation': k,
                'epoch': current.toString(),
                'server-epoch': e.toString(),
              });
              throw const _Unanswered();
            }
            report({
              'event': 'commit-missing',
              'conversation': k,
              'epoch': current.toString(),
              'server-epoch': e.toString(),
            });
            _checked.add(k);
            // If the server did take the commit and this answer is wrong,
            // the others are in this epoch and may have written in it.
            await _drain(c);
            return _rejoin(c, held, e);
          }
        }
      }
      if (mine != null && mine.extra.isNotEmpty) {
        // The tag is the one in the GroupInfo beside the commit, under its
        // committer's signature. One that cannot be read is no match either.
        String? differs;
        try {
          final theirs = Snapshot(groupInfo: mine.extra[0]).confirmationTag;
          if (!_sameBytes(theirs, await c.confirmationTag())) {
            differs = "confirmation tag differs from the server's commit";
          }
        } on BytesRefused catch (err) {
          // The server's GroupInfo, unreadable. A key store that fails to
          // give this phone's own tag is no difference: the catch-up
          // fails, and the conversation is not rejoined for it.
          differs = err.message;
        }
        if (differs != null) {
          report({
            'event': 'out-of-step',
            'conversation': conversationKey(c.id),
            'epoch': current.toString(),
            'error': differs,
          });
          return _rejoin(c, mine, current);
        }
      }
    }
    // Its epoch's commit is the server's, by the look above.
    _seenInto(k, current, cameBy);
    _cameBy[k] = (epoch: current, id: cameBy);
    final joining = _joining[k];
    if (joining != null && current >= joining) {
      _tellAgain(c, k, joining);
    }
    if (ours != null) {
      // Kept already, unless it is a rejoin's whose answer was lost, or the
      // one an invitation led to (R4, fifty-second fresh review 2027-01-01,
      // measured: the phone could not give it back).
      _keepCommit(k, current, ours.bytes, ours.extra);
      _heard(k, current, await _madeBy(c, ours));
      if ((!_checked.contains(k) || _belowUnseen.contains(k)) && _isOwn(ours)) {
        try {
          await _putBack(c, current - BigInt.one);
        } on MailboxError catch (e) {
          if (!_refusedForGood(e)) {
            rethrow;
          }
          report({
            'event': 'put-back-refused',
            'conversation': k,
            'error': e.message,
          });
        }
      }
    }
    _belowUnseen.remove(k);
    _refusedRejoin.remove(k);
    if (rejoinUnoffered) {
      // In step, or with nothing on the server to rejoin from: the rejoin
      // is over. Saved, or after a restart the note stood again for a join
      // long made (A4, forty-second fresh review 2026-12-31, measured).
      if (_rejoining.remove(k) != null) {
        try {
          _saveState();
        } on MailboxError {
          // The note stays saved; the next catch-up looks again.
        }
      }
    }
    var applied = 0;
    while (true) {
      final epoch = await c.epoch();
      if (upTo != null && epoch >= upTo) {
        // Not the end of what the server holds, so neither the self-check's
        // first-catch-up mark nor the drop of a held change below: a later
        // catch-up walks the rest.
        return applied;
      }
      final next = await mailbox.commitAfter(c.id, epoch);
      if (next == null) {
        if (!_checked.contains(k) && !_unoffered.containsKey(k)) {
          // First catch-up since start: a change held before a restart,
          // which the server does not hold, is dropped, so the next one
          // can be made. Nobody has it: commits reach the others only
          // through the server.
          await c.discard();
          _offeredCommits.remove(k);
          if (epoch == BigInt.zero) {
            // An open() the app died in before the server took its add: a
            // conversation of one, which left in place is caught up and
            // changes its key alone forever (D22; seventeenth fresh review
            // 2026-12-28, measured). Decided here, against the server, not
            // at start: an add the server took, with the app dead before
            // applying it, is at epoch 0 too, and is applied by this walk
            // (eighteenth fresh review 2026-12-28, measured: start
            // destroyed it and the peer never joined).
            _conversations.remove(k);
            _unwelcomed.remove(k);
            _saveState();
            await c.destroy();
            report({'event': 'unoffered-dropped', 'conversation': k});
            return applied;
          }
        }
        _checked.add(k);
        return applied;
      }
      // What the others wrote in this epoch is read before the phone
      // leaves it, or it is unreadable after (see [_drain]). Not at epoch
      // 0: nobody else is in a conversation this phone has only started,
      // and what waits under its id was written in the conversation that
      // took it, to be read once this phone has joined that one.
      if (_unoffered[k]?.epoch == epoch + BigInt.one) {
        // Held on to above, and there after all, it or another's.
        _unoffered.remove(k);
        _offerAgain.remove(k);
        _saveState();
      }
      if (epoch > BigInt.zero) {
        await _drain(c, before: next.stored);
      }
      final joins = isExternalCommit(next.bytes);
      if (joins && (_told[k]?.isNotEmpty ?? false)) {
        _joining[k] = epoch + BigInt.one;
        _saveState();
      }
      try {
        await c.receive(next.bytes);
        applied++;
        _keepCommit(k, epoch + BigInt.one, next.bytes, next.extra);
        _cameBy[k] = (epoch: epoch + BigInt.one, id: next.id);
        if (_unwelcomed.containsKey(k) && (await c.members()).length == 2) {
          // The other has joined without the invitation. With three in the
          // chat it may be the third who did.
          _unwelcomed.remove(k);
          _saveState();
        }
        if (joins) {
          _tellAgain(c, k, epoch + BigInt.one);
        } else {
          // Another member's own change: it had read what was sent to it
          // before, and made the change in the epoch this phone wrote in.
          // With three in the chat that says nothing of the third (G1,
          // fifty-fourth fresh review 2027-01-01, measured).
          if ((await c.members()).length == 2) {
            _told.remove(k);
          }
        }
        // Whoever made it is in the epoch it led to, one that joined again
        // too (P1, fifty-fourth, measured: each waited for the other).
        _heard(k, epoch + BigInt.one, await _madeBy(c, next));
      } on BytesRefused catch (err) {
        if (joins) {
          _joining.remove(k);
        }
        // This phone's own held change, read back: the library recognises
        // its own commit but refuses to process it, asking for it to be
        // merged instead (openmls 0.9.2 `OwnPendingCommit`, wrapper
        // `engine.rs`). Apply it, if the tag beside the server's copy is
        // the one it leads to. Does nothing if none is held.
        if (await _applyOwn(c, next)) {
          applied++;
          _keepCommit(k, epoch + BigInt.one, next.bytes, next.extra);
          _cameBy[k] = (epoch: epoch + BigInt.one, id: next.id);
          continue;
        }
        if (epoch == BigInt.zero) {
          // This phone started the conversation and another's first
          // commit was kept under its id (the two phones opened to each
          // other at once, and this one's answer was lost). Its own copy
          // holds nobody else and no message: dropped, so the invitation
          // into the one that was kept can be joined. Rejoined instead,
          // the snapshot was refused (nobody this phone's copy knows
          // signed it) and the copy stayed in the way for good.
          await c.discard();
          await _dropCopy(c, k);
          report({'event': 'open-lost', 'conversation': k});
          return applied;
        }
        report({
          'event': 'out-of-step',
          'conversation': conversationKey(c.id),
          'epoch': epoch.toString(),
          'error': err.message,
        });
        final joined = await _rejoin(c, next, epoch + BigInt.one);
        if (joined == 0) {
          _notFollowed[k] = next.id;
          if (unheld && epoch == current && !await _allIn(c, epoch)) {
            // What leads on from here is nobody's, and the server does not
            // hold what led here: written in this epoch, a message stood as
            // sent and could not be read (G2, sixty-second fresh review
            // 2027-01-01, measured).
            throw const _Unanswered();
          }
        }
        return applied + joined;
      }
    }
  }

  /// The commits kept of conversation [k] (hex), by the epoch each leads to:
  /// commit and snapshot, hex.
  Map<String, Object?> _commitsOf(String k) {
    final kept = history.state('commits-$k');
    return {
      if (kept != null)
        ...jsonDecode(utf8.decode(kept)) as Map<String, Object?>,
      ...?_unkept[k],
    };
  }

  /// Commits the store would not keep, as [_commitsOf] gives them, until it
  /// does (P1, fifty-third fresh review 2027-01-01, measured: the phone
  /// could not give one back).
  final Map<String, Map<String, Object?>> _unkept = {};

  /// How many of a conversation's last commits a phone keeps. Ours: a server
  /// restored from a backup older than this many key changes is not mended.
  static const _commitsKept = 16;

  /// Keeps the commit the server holds for [epoch] of [k], just applied or
  /// taken, so that it can be put back ([_putBack]). Nothing in it is
  /// secret: the server holds the same bytes.
  void _keepCommit(
    String k,
    BigInt epoch,
    Uint8List commit,
    List<Uint8List> extra,
  ) {
    if (extra.isEmpty) {
      return;
    }
    final now = [hexOf(commit), hexOf(extra[0])];
    try {
      final kept = _commitsOf(k);
      if (kept['$epoch'] case [
        final String a,
        final String b,
      ] when a == now[0] && b == now[1] && !_unkept.containsKey(k)) {
        return;
      }
      kept
        ..remove('$epoch')
        ..['$epoch'] = now;
      while (kept.length > _commitsKept) {
        kept.remove(kept.keys.first);
      }
      history.setState(
        'commits-$k',
        Uint8List.fromList(utf8.encode(jsonEncode(kept))),
      );
      _unkept.remove(k);
    } on KeysError catch (e) {
      // The change stands all the same.
      (_unkept[k] ??= {})['$epoch'] = now;
      report({
        'event': 'commit-unkept',
        'conversation': k,
        'error': e.message,
      });
    }
  }

  /// Forgets the commits kept of [k] that lead past [epoch], the newest the
  /// server holds as this phone joins again: they are of another line than
  /// the one it goes on in.
  void _dropCommits(String k, BigInt epoch) {
    bool past(String e, Object? _) => BigInt.parse(e) > epoch;
    _unkept[k]?.removeWhere(past);
    try {
      final kept = _commitsOf(k);
      final had = kept.length;
      kept.removeWhere(past);
      if (kept.length < had) {
        history.setState(
          'commits-$k',
          Uint8List.fromList(utf8.encode(jsonEncode(kept))),
        );
      }
    } on KeysError {
      // Left: [_putBack] offers only those that lead to its own epoch, and
      // the server keeps what it holds.
    }
  }

  /// The commit the server holds into [at], if it holds none for the epoch
  /// after [c]'s: a gap no walk crosses. Left by a server put back from a
  /// backup when the phone that is past it cannot give the missing one back;
  /// both then wrote where the other could not read, for good, and Start
  /// chat did not help (D5 and M1 of review56_test.dart, 2027-01-01,
  /// measured). Whoever is past it has looked for it before writing
  /// ([_belowUnseen]), so this phone joins again from what there is.
  Future<Envelope?> _overGap(Conversation c, BigInt at) async {
    final epoch = await c.epoch();
    if (at <= epoch + BigInt.one ||
        await mailbox.commitAfter(c.id, epoch) != null) {
      return null;
    }
    final over = await mailbox.commitAfter(c.id, at - BigInt.one);
    if (over == null || over.extra.isEmpty) {
      return null;
    }
    report({
      'event': 'gap-crossed',
      'conversation': conversationKey(c.id),
      'epoch': '$epoch',
      'server-epoch': '$at',
    });
    return over;
  }

  /// Gives the server back the commits that led to [current], the epoch this
  /// phone is in, where it holds none: a server restored from a backup made
  /// before them. Until then nobody could write in the chat again after a
  /// start (B1, fiftieth fresh review 2027-01-01, measured). True if any was
  /// offered.
  ///
  /// The same bytes under the same epoch, each a conditional create
  /// ([Mailbox.sendCommit]), oldest first: a server that holds one after
  /// all, its answer having been wrong, keeps its own, and the self-check
  /// goes by that.
  Future<bool> _putBack(Conversation c, BigInt current) async {
    final k = conversationKey(c.id);
    final kept = await _stored(() => _commitsOf(k));
    final lost = <(BigInt, Uint8List, Uint8List)>[];
    // All that are kept, in one request: stopped at the first the server
    // held, a gap further down stayed, and the other crossed it without what
    // was written till then (Z1, Z2 of review66_test.dart, 2027-01-02,
    // measured).
    final had = [
      for (final n in kept.keys.map(BigInt.parse))
        if (n <= current) n,
    ]..sort((a, b) => b.compareTo(a));
    if (had.firstOrNull != current) {
      return false;
    }
    final there = await mailbox.commitsHeld(c.id, had);
    for (final e in had) {
      if (there.contains(e)) {
        continue;
      }
      if (kept['$e'] case [final String commit, final String info]) {
        if (await mailbox.commitAfter(c.id, e - BigInt.one) == null) {
          lost.add((e, bytesOfHex(commit), bytesOfHex(info)));
        }
      }
    }
    if (lost.isEmpty) {
      return false;
    }
    await _register();
    // A key package used since the backup is on the server again: the next
    // who opened a chat with this phone took it, and was never read (S1, S2,
    // fifty-sixth fresh review 2027-01-01, measured). Counted after this
    // collect ([_lookNow]).
    _stockTaken = true;
    final to = await _others(c);
    // Kept to go before the commit does: one given back, the next look finds
    // it there and nothing lost.
    final invitation = _invited[k];
    if (invitation != null && lost.last.$1 == BigInt.one) {
      _unwelcomed[k] = invitation;
      _saveState();
    }
    for (final (epoch, commit, info) in lost.reversed) {
      final bool accepted;
      try {
        accepted = await mailbox.sendCommit(
          to: to,
          conversation: c.id,
          epoch: epoch,
          commit: commit,
          groupInfo: info,
        );
      } on MailboxError catch (e) {
        if (epoch == lost.first.$1 || !_refusedForGood(e)) {
          rethrow;
        }
        // The newest is what both can go on from: the other crosses the gap
        // ([_overGap]). Kept back for this one, nothing more could be sent, for
        // good (P1, sixty-seventh fresh review 2027-01-02, measured).
        report({
          'event': 'put-back-refused',
          'conversation': k,
          'epoch': '$epoch',
          'error': e.message,
        });
        continue;
      }
      report({
        'event': 'commit-put-back',
        'conversation': k,
        'epoch': '$epoch',
        'commit-accepted': accepted,
      });
    }
    return true;
  }

  /// Why [c], just joined, is not the conversation the server holds under
  /// its id: the confirmation tag beside the server's commit into its
  /// epoch is another (or unreadable). Null when they agree, or when the
  /// server holds no such commit: then nothing on the server is replaced.
  Future<String?> _differsFromServer(Conversation c, Envelope? theirs) async {
    final epoch = await c.epoch();
    if (epoch == BigInt.zero) {
      return null;
    }
    if (epoch > BigInt.one) {
      // Nothing here adds anyone after a conversation starts yet (F01 is
      // two people): every honest welcome is into epoch 1, where the
      // server holds the opener's commit, taken before anyone could learn
      // the id. Past it a forger can make epochs the server holds nothing
      // for, which this check cannot tell from the real one (twenty-third
      // fresh review 2026-12-28, measured). Revisit with adding members.
      return 'a welcome past epoch 1';
    }
    if (theirs == null || theirs.extra.isEmpty) {
      return null;
    }
    try {
      final tag = Snapshot(groupInfo: theirs.extra[0]).confirmationTag;
      if (!_sameBytes(tag, await c.confirmationTag())) {
        return "confirmation tag differs from the server's commit";
      }
    } on BytesRefused catch (err) {
      return err.message;
    }
    return null;
  }

  /// Rejoins [stale] from the newest snapshot the server holds. [from] is a
  /// commit the server holds and [produces] the epoch it leads to.
  Future<int> _rejoin(
    Conversation stale,
    Envelope from,
    BigInt produces,
  ) async {
    // Walk to the newest commit first: the snapshot to rejoin from is the one
    // beside the last commit the server holds. `commitAfter(e)` answers the
    // commit that produces e + 1, so the walk counts epochs itself.
    var newest = from;
    var epoch = produces;
    final walked = [(produces, from)];
    while (true) {
      final next = await mailbox.commitAfter(stale.id, epoch);
      if (next == null) {
        break;
      }
      newest = next;
      epoch += BigInt.one;
      walked.add((epoch, next));
    }
    // Only a snapshot signed by someone already in the conversation is
    // rejoined from, checked before the stale state goes (twenty-third
    // fresh review 2026-12-28, measured: one anyone posted moved the
    // conversation into their group, where they read the next message).
    // Refused, the conversation stays as it is: still readable by its
    // members at its epoch, though whoever posted the commit stops its key
    // changes.
    final trusted = [for (final m in await stale.members()) m.publicKey];
    final Snapshot snapshot;
    try {
      if (newest.extra.isEmpty) {
        // A commit posted with no snapshot beside it threw a RangeError
        // here, which stopped every send and collect (twenty-fourth fresh
        // review 2026-12-28, measured).
        throw const BytesRefused('no snapshot beside the commit');
      }
      snapshot = Snapshot(groupInfo: newest.extra[0]);
      await keys.verifySnapshot(
        snapshot,
        id: stale.id,
        trusted: trusted,
        epoch: epoch,
      );
    } on BytesRefused catch (err) {
      report({
        'event': 'rejoin-refused',
        'conversation': conversationKey(stale.id),
        'error': err.message,
      });
      return 0;
    }
    // Kept before the stale state goes, so a failure between the delete
    // and the join (the app killed, the key store refusing) is finished
    // at the next catch-up ([_finishRejoin]). Without it the conversation
    // was left in the history and not in the key store, and never caught
    // up again (thirty-second fresh review 2026-12-28, measured: no
    // message in or out after it).
    //
    // Still a first join, if it was one and its commit was never taken:
    // made a plain rejoin here, the members were not checked again, and
    // this phone ended in a chat of three (N2, forty-first fresh review
    // 2026-12-31, measured).
    final k = conversationKey(stale.id);
    final before = _rejoining[k];
    _rejoining[k] = before != null && before.first
        ? (snapshot: snapshot, trusted: before.trusted, first: true)
        : (snapshot: snapshot, trusted: trusted, first: false);
    _joining[k] = epoch + BigInt.one;
    try {
      _saveState();
    } on Object {
      // Nothing deleted yet: the next catch-up starts the rejoin again.
      if (before == null) {
        _rejoining.remove(k);
      } else {
        _rejoining[k] = before;
      }
      rethrow;
    }
    // Those that lead to the epoch it joins from: a phone that was away
    // needs them if the server loses them (H1, fifty-third fresh review
    // 2027-01-01, measured: two messages each way lost, shown as sent). So
    // it does those before them (H1, H3, fifty-fourth, measured: a phone
    // away for two changes and the rejoin stayed where it was).
    _dropCommits(k, epoch);
    for (final (into, e) in walked) {
      _keepCommit(k, into, e.bytes, e.extra);
    }
    await stale.destroy();
    return _finishRejoin(k);
  }

  /// Rejoins begun whose stale state may be gone and whose join is not
  /// known to be done, per conversation (hex): the snapshot, verified, and
  /// the members' signature keys read before the delete. Kept with the
  /// client's state.
  ///
  /// [first]: no rejoin but this phone's first join of the chat with one
  /// other, from the server's snapshot ([_joinFromSnapshot]). Whoever
  /// finishes it, it is made from the newest snapshot and only if one of
  /// the two signed that, and nothing is offered unless the conversation
  /// holds the two and nobody else. Checked by the first try alone, one
  /// failed request gave this phone a chat a third phone was in, or one
  /// from an old snapshot that the peer was not in (J1, J2, fortieth fresh
  /// review 2026-12-31, measured).
  final Map<String, ({Snapshot snapshot, List<Uint8List> trusted, bool first})>
  _rejoining = {};

  /// Finishes a rejoin of conversation [k] that was cut short, if one
  /// waits: called before anything encrypts in [k] outside a catch-up.
  /// Until it is finished the key store holds no such conversation, so a
  /// send threw a key error at the app and read ticks were dropped after
  /// five tries (thirty-third fresh review 2026-12-28, measured).
  Future<void> _finishWaitingRejoin(String k) async {
    if (_rejoining.containsKey(k)) {
      await _catchUp(_conversations[k] ?? keys.conversation(bytesOfHex(k)));
    }
  }

  /// Replaces the snapshot kept for the unfinished rejoin of conversation
  /// [k] with the one beside the newest commit the server holds, and joins
  /// from it: false, with nothing changed, if the server holds none that
  /// passes [KeyStore.verifySnapshot] against the members' keys kept with
  /// the old one.
  Future<bool> _rejoinFromServer(String k) async {
    final id = bytesOfHex(k);
    final kept = _rejoining[k]!;
    // From the kept snapshot's epoch if it can still be read, else from
    // the start: `commitAfter(e)` answers the commit into e + 1.
    var epoch = BigInt.zero;
    try {
      final from = kept.snapshot.epoch - BigInt.one;
      if (from > BigInt.zero && await mailbox.commitAfter(id, from) != null) {
        epoch = from;
      }
    } on BytesRefused {
      // Too damaged to say.
    }
    Envelope? newest;
    final walked = <(BigInt, Envelope)>[];
    while (true) {
      final next = await mailbox.commitAfter(id, epoch);
      if (next == null) {
        break;
      }
      newest = next;
      epoch += BigInt.one;
      walked.add((epoch, next));
    }
    final Snapshot snapshot;
    try {
      if (newest == null || newest.extra.isEmpty) {
        throw const BytesRefused('no snapshot beside the commit');
      }
      snapshot = Snapshot(groupInfo: newest.extra[0]);
      await keys.verifySnapshot(
        snapshot,
        id: id,
        trusted: kept.trusted,
        epoch: epoch,
      );
    } on BytesRefused catch (err) {
      report({
        'event': 'rejoin-refused',
        'conversation': k,
        'error': err.message,
      });
      return false;
    }
    _rejoining[k] = (
      snapshot: snapshot,
      trusted: kept.trusted,
      first: kept.first,
    );
    try {
      _saveState();
    } on Object {
      _rejoining[k] = kept;
      rethrow;
    }
    // As in [_rejoin]: if the server loses them, this phone may be the only
    // one that can give them back (D5, review56_test.dart).
    for (final (into, e) in walked) {
      _keepCommit(k, into, e.bytes, e.extra);
    }
    await _finishRejoin(k);
    return true;
  }

  /// Joins conversation [k] from the snapshot kept in [_rejoining] and
  /// offers the commit. The entry goes in the same save that keeps the
  /// commit ([_offer]'s), so a kill before it leaves either the entry (and
  /// this runs again) or the commit to offer.
  Future<int> _finishRejoin(String k) async {
    final kept = _rejoining[k]!;
    final rejoined = await keys.rejoin(
      kept.snapshot,
      id: bytesOfHex(k),
      trusted: kept.trusted,
    );
    final c = rejoined.conversation;
    _conversations[k] = c;
    if (kept.first && !await _holdsOnly(c, kept.trusted)) {
      return 0;
    }
    // Read before the entry goes: if the key store failed at either, the
    // entry was gone with the commit neither kept nor offered, and every
    // later catch-up took the empty answer for this phone's epoch as a
    // wrong one (`commit-unanswered`) until the peer next changed its key
    // (K6, K7, K8, thirty-fifth fresh review 2026-12-29, measured). With
    // the entry still there the next catch-up finds the phone joined and
    // its commit not kept, and rejoins from the server's newest.
    final change = Change(
      commit: rejoined.commit,
      snapshot: await c.snapshot(),
    );
    final epoch = await c.epoch();
    // No wait between this and _offer's save, which keeps the commit to
    // offer again in the save that drops the entry. A first join's stays
    // until the server takes the commit ([_offer]): refused, the next try
    // must check the members again.
    if (!kept.first) {
      _rejoining.remove(k);
    }
    final accepted = await _offer(c, change, epoch: epoch);
    if (accepted) {
      _refusedRejoin.remove(k);
      // Those sent in an epoch the others had left.
      _tellAgain(c, k, epoch);
    } else {
      _refusedRejoin.add(k);
    }
    report({
      'event': 'rejoined',
      'conversation': conversationKey(c.id),
      'epoch': (await c.epoch()).toString(),
      'commit-accepted': accepted,
    });
    return 1;
  }

  /// Offers [change], which leads to [epoch], to the server, and applies it
  /// if the server takes it (a held change; a rejoin's is applied already).
  /// Kept until the server answers, so a failed offer goes again at the
  /// next catch-up (see [_catchUpNow]). Kept before anything that can
  /// fail on the link, the member lookup included: [to] defaults to the
  /// other members, looked up after.
  Future<bool> _offer(
    Conversation c,
    Change change, {
    required BigInt epoch,
    List<String>? to,
    void Function()? posting,
  }) async {
    final k = conversationKey(c.id);
    _unoffered[k] = (change: change, epoch: epoch);
    _offeredCommits[k] = change.commit;
    _saveState();
    // Registered after the save: a registration that fails leaves the
    // change kept for the next catch-up, and nothing waits between open's
    // welcome and this save (thirteenth fresh review 2026-12-28, measured:
    // registering first lost the change and blocked every later one).
    await _register();
    // Not for long: a collect waits for the lock held here. A message this
    // change then gets in front of is sent again ([_crossed]).
    await _sendsTaken(k).timeout(_askFor, onTimeout: () {});
    posting?.call();
    final accepted = await mailbox.sendCommit(
      to: to ?? await _others(c),
      conversation: c.id,
      epoch: epoch,
      commit: change.commit,
      groupInfo: change.snapshot.groupInfo,
    );
    _unoffered.remove(k);
    if (accepted) {
      // A first join, now made ([_finishRejoin]).
      _rejoining.remove(k);
      _belowUnseen.add(k);
    }
    _saveState();
    if (accepted) {
      _keepCommit(k, epoch, change.commit, [change.snapshot.groupInfo]);
      try {
        await _drain(c);
        await c.confirm();
        _offeredCommits.remove(k);
      } on MailboxError catch (e) {
        // Taken, but what waits in this epoch could not be read first, so
        // the change stays held: the next catch-up finds it on the server,
        // reads what waits, and applies it (see [_applyOwn]).
        report({
          'event': 'apply-deferred',
          'conversation': k,
          'epoch': '$epoch',
          'error': e.message,
        });
      }
    }
    return accepted;
  }

  /// The empty pages [_readWaiting] looks past in one read. Ours.
  static const _mostEmpty = 50;

  /// How many waiting blobs are read before they are handled, at least, if so
  /// many wait. Ours: three pages.
  static const _batch = 150;

  /// What waits for this phone, from where [reading] has come to, in the order
  /// the server wrote it ([_inWriteOrder]): [_batch] or a few more, or all
  /// the rest. Never part of one millisecond, which comes in no order.
  Future<List<Envelope>> _readWaiting(_Reading reading) async {
    // Every page first, then the handling: what is skipped stays on the
    // server and would fill the first page (found in review: 100 waiting in
    // another conversation hid the one that mattered). Each page starts
    // from the last one's time, not its position, so an acknowledgement
    // this phone makes meanwhile (a collect, another conversation's drain,
    // one that timed out here and lands late) cannot shift a page past a
    // blob not yet read (third and fourth reviews). The end is the server's
    // last page (no `next` link), not a short one: fhirant returns at most
    // 500 whatever is asked (fifth review). A full page holding nothing new
    // means more than a page share one millisecond: ask for twice as many,
    // and past what the server returns, read that millisecond by position
    // ([_crowded]).
    // Read as this Device: a catch-up (refreshKeys) can drain before any
    // collect has registered (fourteenth fresh review 2026-12-28,
    // measured: "register() first" after an offline start).
    await _register();
    final waiting = <Envelope>[];
    final seen = reading.seen;
    final crowded = <String>[];
    var since = reading.since;
    var empty = 0;
    var count = drainPage;
    while (true) {
      final page = await mailbox.collectPage(count: count, since: since);
      final got = page.envelopes;
      _dated(page);
      final fresh = [
        for (final e in got)
          if (seen.add(e.id)) e,
      ];
      waiting.addAll(fresh);
      if (!page.more) {
        break;
      }
      if (fresh.isEmpty) {
        if (got.length == count) {
          count *= 2;
          continue;
        }
        // A server may say there is more on every page: a collect then never
        // ended (N1, sixty-third fresh review 2027-01-01, measured).
        if (got.isEmpty && ++empty > _mostEmpty) {
          break;
        }
        crowded.add(since!);
        since = _nextMillisecond(since);
        count = drainPage;
        continue;
      }
      since = got.last.stored;
      if (since == null) {
        throw const MailboxError(
          'a collected blob has no stored time to page from',
        );
      }
      count = drainPage;
      if (!reading.whole && crowded.isEmpty && waiting.length >= _batch) {
        final last = _millisecond(since);
        bool early(Envelope e) =>
            e.stored != null && _millisecond(e.stored!) < last;
        if (waiting.any(early)) {
          // The last millisecond may go on: it is read again, whole.
          for (final e in waiting) {
            if (!early(e)) {
              seen.remove(e.id);
            }
          }
          reading.since = DateTime.fromMillisecondsSinceEpoch(
            last,
            isUtc: true,
          ).toIso8601String();
          return _inWriteOrder(waiting.where(early).toList());
        }
      }
    }
    reading.ended = true;
    // A crowded millisecond is read last: a write while the server's clock
    // is behind lands in it, not after the drain's place (sixth review),
    // and is read here as a write elsewhere is by the next page.
    for (final at in crowded) {
      await _readCrowded(at, seen, waiting);
    }
    return _inWriteOrder(waiting);
  }

  /// [envelopes] in the order the server wrote them: by stored time to the
  /// microsecond. fhirant sorts by the millisecond it keeps, then by id, a
  /// random UUID, so blobs written in one millisecond come in no order
  /// (sixth review); a message too far behind the newest read is refused
  /// (openmls `sender_ratchet_max_out_of_order`, [KeyStore]'s config). The
  /// reported time keeps the store's stamp, each write 1 µs after the last
  /// at least (fhir_db `versionStamps`), so it orders them. Stable: blobs
  /// with no time, or the same, keep the server's order.
  static List<Envelope> _inWriteOrder(List<Envelope> envelopes) {
    final ranked =
        [
          for (var i = 0; i < envelopes.length; i++)
            (
              e: envelopes[i],
              i: i,
              t: envelopes[i].stored == null
                  ? null
                  : DateTime.tryParse(
                      envelopes[i].stored!,
                    )?.microsecondsSinceEpoch,
            ),
        ]..sort((a, b) {
          final at = a.t;
          final bt = b.t;
          if (at != null && bt != null && at != bt) {
            return at.compareTo(bt);
          }
          return a.i.compareTo(b.i);
        });
    return [for (final r in ranked) r.e];
  }

  /// Reads every blob the server stored in [at]'s millisecond into
  /// [waiting], for more than a server page holds (fhir_db stamps writes
  /// 1 µs apart while the server's clock is behind its last stamp, so a
  /// time cannot move on past them). Only by position: an acknowledgement
  /// made meanwhile can shift one past a read, so it reads again until a
  /// read finds nothing new; one landing during that last read is not
  /// caught (D9). The caller puts [waiting] in write order.
  Future<void> _readCrowded(
    String at,
    Set<String> seen,
    List<Envelope> waiting,
  ) async {
    final ms = _millisecond(at);
    var found = true;
    while (found) {
      found = false;
      for (final e in await _crowded(at, ms)) {
        if (seen.add(e.id)) {
          waiting.add(e);
          found = true;
        }
      }
    }
  }

  /// One read, by position, of the blobs stored in millisecond [ms], from
  /// [at] on, in the server's order.
  Future<List<Envelope>> _crowded(String at, int ms) async {
    final pass = <Envelope>[];
    var offset = 0;
    while (true) {
      final page = await mailbox.collectPage(
        count: drainPage,
        since: at,
        offset: offset,
      );
      _dated(page);
      for (final e in page.envelopes) {
        final stored = e.stored;
        if (stored == null || _millisecond(stored) != ms) {
          return pass;
        }
        pass.add(e);
      }
      if (!page.more || page.envelopes.isEmpty) {
        return pass;
      }
      offset += page.envelopes.length;
    }
  }

  /// The Date of the collect answer each envelope came in, the server's
  /// time when it was read (F01-STEP3-PLAN.md, "When a message is due").
  final Expando<DateTime> _dateOf = Expando('collect date');

  void _dated(({List<Envelope> envelopes, bool more, DateTime? date}) page) {
    for (final e in page.envelopes) {
      _dateOf[e] = page.date;
    }
  }

  static int _millisecond(String instant) =>
      DateTime.parse(instant).millisecondsSinceEpoch;

  /// The first instant after [instant]'s millisecond; the server keeps
  /// milliseconds, so `ge` it leaves that whole millisecond out.
  static String _nextMillisecond(String instant) =>
      DateTime.fromMillisecondsSinceEpoch(
        _millisecond(instant) + 1,
        isUtc: true,
      ).toIso8601String();

  /// Hands on every message waiting on the server for this phone in [c]'s
  /// current epoch, before the phone moves on to the next: once it has
  /// moved they are unreadable (openmls keeps no past epoch's keys,
  /// `max_past_epochs` 0) and the collect would delete them as
  /// `undecryptable`, the sender told nothing (found in review 2026-12-13:
  /// a send or a key refresh before the first collect after an outage
  /// applied the phone's held change and lost what the others wrote during
  /// it). Messages for other conversations or epochs are left for the
  /// collect. One more read per epoch the phone moves through.
  ///
  /// [before]: when the server stored the change about to be applied. What it
  /// stored later in the epoch left is sent again by whoever wrote it
  /// ([_crossed]), so no more is read once past that. All of it read at each
  /// change, a long backlog was read over and over (K1, seventieth fresh
  /// review 2027-01-02).
  Future<void> _drain(Conversation c, {String? before}) async {
    final epoch = await c.epoch();
    if (epoch == BigInt.zero) {
      // A conversation being started: nobody has written in it.
      return;
    }
    final until = DateTime.tryParse(before ?? '');
    final reading = _Reading();
    while (!reading.ended) {
      final batch = await _readWaiting(reading);
      await _drainThese(c, epoch, batch);
      final last = batch.isEmpty
          ? null
          : DateTime.tryParse(batch.last.stored ?? '');
      if (until != null && last != null && last.isAfter(until)) {
        break;
      }
    }
    if (ticksWaiting > 0) {
      // Once the change under way is done. No collect may come for a while,
      // and the sender waited for it to know the message had arrived (O1,
      // forty-eighth fresh review 2027-01-01, measured).
      unawaited(
        _locked(
          conversationKey(c.id),
          () async {},
        ).then((_) => flushTicks()),
      );
    }
  }

  /// Hands on those of [batch] written in [epoch] of [c].
  Future<void> _drainThese(
    Conversation c,
    BigInt epoch,
    List<Envelope> batch,
  ) async {
    for (final e in batch) {
      if (e.label != Label.message &&
          e.label != Label.status &&
          e.label != Label.call) {
        continue;
      }
      try {
        if (!_sameBytes(peekConversationId(e.bytes), c.id) ||
            peekEpoch(e.bytes) != epoch) {
          continue;
        }
      } on KeysError {
        continue;
      }
      if (!_taken.add(e.id)) {
        continue;
      }
      try {
        try {
          await _handle(e, locked: true);
        } on KeysError catch (err) {
          if (!_refusal(err)) {
            throw _storeFailed(err);
          }
          await _lost(e, err);
        }
      } on MailboxError {
        // The phone's own store, or no server time: the blob stays on the
        // server, and the next collect handles it (second fresh review
        // 2026-12-27: left in [_taken], the collect acknowledged it
        // unread).
        _taken.remove(e.id);
        rethrow;
      }
      await _acknowledge(e.id);
    }
  }

  /// The id of the row that stands for what could not be read in
  /// [conversation] from [epoch] ([unreadable]): a hash no MIMI message
  /// id, itself a hash of other things, will equal.
  static Uint8List unreadableId(Uint8List conversation, BigInt epoch) =>
      Uint8List.fromList(
        sha256.convert([
          ...utf8.encode('tremulator unreadable:'),
          ...conversation,
          ...utf8.encode(':$epoch'),
        ]).bytes,
      );

  static Uint8List _blobMark(Uint8List bytes) =>
      Uint8List.fromList(sha256.convert(bytes).bytes);

  /// Reports a blob that could not be read ([err] a [_refusal], never a
  /// failure of the key store, which leaves the blob on the server:
  /// [_storeFailed]), and for a chat message lost for good keeps a row in
  /// its place ([unreadable]). The caller
  /// acknowledges it afterwards; a store failure or no server time throws
  /// [MailboxError] and the blob stays on the server.
  ///
  /// Lost for good: labelled a message (a report or call setup shows
  /// nothing), an MLS application message by its header, for a
  /// conversation this phone is in or is rejoining, and not the same bytes
  /// as a blob read or counted already (a second copy). Whatever epoch its
  /// header names: the keys of an earlier one are gone, and one in the
  /// phone's own epoch number that does not open was written in a state
  /// the phone is not in (two states can share a number) or by nobody in
  /// the conversation. None of this is proof the blob came from a member:
  /// anyone who can put a blob on the server for this phone can make a
  /// row appear, one for each conversation and epoch number, or raise its
  /// count.
  Future<void> _lost(Envelope e, KeysError err) async {
    try {
      await _lostNow(e, err);
    } on KeysError catch (failed) {
      if (_refusal(failed)) {
        rethrow;
      }
      // The key store failed while it was worked out whose chat this is:
      // thrown as it came, the blob stayed in [_taken] and the next collect
      // deleted it, with no row (L4, sixty-fifth fresh review 2027-01-02,
      // measured).
      throw _storeFailed(failed);
    }
  }

  Future<void> _lostNow(Envelope e, KeysError err) async {
    report({
      'event': 'undecryptable',
      'id': e.id,
      'label': e.label.code,
      'error': err.message,
    });
    final call = e.label == Label.call;
    if (e.label != Label.message && !call) {
      return;
    }
    final Uint8List id;
    final BigInt at;
    try {
      id = peekConversationId(e.bytes);
      at = peekEpoch(e.bytes);
    } on KeysError {
      return;
    }
    if (peekKind(e.bytes) != BlobKind.message) {
      return;
    }
    final k = conversationKey(id);
    if (!_rejoining.containsKey(k) && !_conversations.containsKey(k)) {
      final theirs = _noChat.remove(e.id);
      if (theirs == null) {
        // Asked again at the next collect, whosever it seems: one wrong
        // answer, and the message was gone with no row (G6, sixty-second
        // fresh review 2027-01-01, measured); or its invitation is dated
        // after it, and it was lost with a row though this phone joined in
        // the same collect (B2, sixty-fourth, measured). Once only, as in
        // [_ahead]: anyone can write such an id.
        // A call too: it never rang (L1, sixty-fifth, measured). It shows
        // nothing when lost, so whose it is need not be asked.
        _noChat[e.id] = !call && await _chatWithSender(e, k);
        // Not counted in [_ahead]: once in the chat, a message ahead of it has
        // its own one look (M2, sixty-eighth fresh review 2027-01-02,
        // measured).
        throw _LeftOnce('a message for $k, a chat not known yet');
      }
      if (!call && !theirs && !await _chatWithSender(e, k)) {
        return;
      }
    }
    if (call) {
      return;
    }
    await _locked('unreadable:$k', () => _stored(() => _countLost(e, id, at)));
  }

  /// The signing key of Device [from], which sent something for the
  /// conversation [of] gives the id of; null if nothing says it.
  ///
  /// A Device gone from the server still counts, for an invitation too:
  /// refused, it was deleted, and nothing else brought this phone into the
  /// chat (V1, fifty-seventh fresh review 2027-01-01, measured).
  Future<Uint8List?> _keyOfSender(
    String from,
    Future<Uint8List> Function() of,
  ) async {
    final listed = await _keyOf(from);
    if (listed != null) {
      return listed;
    }
    // One the server no longer holds still has its history.
    try {
      final was = await mailbox.removedKeyOf(from);
      if (was != null) {
        return was;
      }
    } on KeyUnreadable {
      // As one that lists none.
    }
    // The Device it was sent from is gone from the server, its phone
    // registered again under another id: the chat's maker is then the
    // one whose key signed the snapshot beside its first commit. With no
    // row the message was lost with nothing shown to either (K1,
    // forty-first fresh review 2026-12-31, measured).
    final Uint8List id;
    try {
      id = await of();
    } on WelcomeUnmatched {
      return null;
    }
    final first = await mailbox.commitAfter(id, BigInt.zero);
    // And made from that same Device: else anyone naming a Device that
    // is not there made a row in a chat of two others' (G1, forty-second
    // fresh review 2026-12-31, measured).
    if (first == null || first.extra.isEmpty || first.from != from) {
      return null;
    }
    try {
      return signerKeyOf(first.extra[0]);
    } on KeysError {
      return null;
    }
  }

  /// Whether [k], a conversation this phone is not in, is the one chat of
  /// this phone and [e]'s sender as the server shows it: the sender made
  /// it and wrote there, and this phone's invitation is lost or not here.
  /// What was written before this phone joins can never be read; with no
  /// row it was gone from the server with nothing shown to either (J3,
  /// fortieth fresh review 2026-12-31, measured).
  Future<bool> _chatWithSender(Envelope e, String k) async {
    final from = e.from;
    if (from == null) {
      return false;
    }
    final fromKey = await _keyOfSender(from, () async => bytesOfHex(k));
    if (fromKey == null) {
      return false;
    }
    final slot = await _pairSlot(from, [keys.identity.publicKey, fromKey]);
    return slot.first != null && conversationKey(slot.id) == k;
  }

  /// Whether a message of [conversation] kept here gave the franking tag
  /// [frank] when it was read. Reads the conversation's history: only for
  /// a blob that could not be read.
  bool _readWith(Uint8List conversation, String frank) {
    Place? after;
    while (true) {
      final page = history.messages(
        conversation,
        olderThan: after,
        limit: 200,
      );
      if (page.any((kept) => _recordOf(kept.record)['frank'] == frank)) {
        return true;
      }
      if (page.length < 200) {
        return false;
      }
      after = page.last.place;
    }
  }

  /// Whether a row of [conversation] counts a blob that carried the
  /// franking tag [frank]. Reads the history only if one was ever counted.
  bool _countedWith(Uint8List conversation, String frank) {
    if (!history.marked(MarkKind.frank, _frankMark(conversation, frank))) {
      return false;
    }
    Place? after;
    while (true) {
      final page = history.messages(
        conversation,
        olderThan: after,
        limit: 200,
      );
      if (page.any(
        (kept) =>
            _recordOf(kept.record).containsKey('franks') &&
            ChatMessage.fromKept(kept).franks.containsValue(frank),
      )) {
        return true;
      }
      if (page.length < 200) {
        return false;
      }
      after = page.last.place;
    }
  }

  Future<void> _countLost(Envelope e, Uint8List id, BigInt at) async {
    final k = conversationKey(id);
    final mark = _blobMark(e.bytes);
    if (history.marked(MarkKind.blob, mark)) {
      return;
    }
    final date = _dateOf[e] ?? clock.confirmed;
    if (date == null) {
      throw const MailboxError('no server time to date a message by');
    }
    final time = _storedBy(e, date);
    final due = time.add(limit);
    if (!due.isAfter(date)) {
      // Would have been deleted by now had it been read.
      return;
    }
    final markHex = hexOf(mark);
    final frank = _frankOf(e.bytes);
    if (frank != null && _readWith(id, frank)) {
      // An older copy of a message read since, arriving after it (a post
      // given up on that reached the server late): it is that message,
      // not one lost.
      report({'event': 'older-copy', 'id': e.id, 'conversation': k});
      await history.mark(MarkKind.blob, mark, due.add(limit));
      return;
    }
    final rowId = unreadableId(id, at);
    final row = history.findId(rowId);
    final before = row == null ? null : ChatMessage.fromKept(row);
    // Counted in the row itself, by the blob's hash, in the one write that
    // raises the count: a blob whose mark below then failed, or whose
    // mark a death cut off, is found in the row and not counted again
    // (U2, U2b, thirty-fourth fresh review 2026-12-28, measured: 2 after
    // one refusal of the mark, 6 after five).
    if (before != null && before.lost.contains(markHex)) {
      // Told now if the write was made in this run and the app not told
      // of it: a history that wrote the row and then failed broke the
      // collect off before the telling, and this, its retry, told nobody
      // (L1, L2, R3, thirty-sixth fresh review 2026-12-30, measured: told
      // [2], not [1, 2]). After a restart the app reads the row from the
      // history.
      if (_lostUntold.remove(markHex)) {
        report({
          'event': 'unreadable-row',
          'conversation': conversationKey(id),
          'epoch': '$at',
          'count': before.unreadable,
        });
        _unreadableRows.add(before);
      }
      if (frank != null) {
        await history.mark(
          MarkKind.frank,
          _frankMark(id, frank),
          before.due.add(limit),
        );
      }
      await history.mark(MarkKind.blob, mark, before.due.add(limit));
      return;
    }
    if (frank != null && _countedWith(id, frank)) {
      // Another copy of a message counted already, sent again after a lost
      // answer: one message, counted once (the plan, forty-seventh, 10).
      report({'event': 'lost-copy', 'id': e.id, 'conversation': k});
      await history.mark(MarkKind.blob, mark, due.add(limit));
      return;
    }
    // The row stands for every message lost in the epoch, so it is as
    // new, and lasts as long, as the newest of them. Dated by the first
    // alone it was deleted while a later loss was two hours old (U17), and
    // it grew where it stood, above a message read since (U12; same
    // review, measured).
    final rowTime = before == null || time.isAfter(before.time)
        ? time
        : before.time;
    final rowDue = before == null || due.isAfter(before.due) ? due : before.due;
    ChatMessage rowOf(ChatMessage? on, DateTime t, DateTime d) => ChatMessage(
      conversation: id,
      id: rowId,
      time: t,
      due: d,
      outgoing: false,
      senderName: '',
      contentType: '',
      text: '',
      unreadable: (on?.unreadable ?? 0) + 1,
      lost: [...?on?.lost, markHex],
      franks: {...?on?.franks, markHex: ?frank},
    );
    // Before the row, so that a message read later with this tag looks for
    // the row ([_takeDown]) whatever stops this step part way; with no row
    // yet it finds none, and the blob, met again, is an older copy (above).
    // Marked after it, a store that failed or a death between the two left
    // the row beside the message for good (F1, fortieth fresh review
    // 2026-12-31, measured).
    if (frank != null) {
      await history.mark(
        MarkKind.frank,
        _frankMark(id, frank),
        rowDue.add(limit),
      );
    }
    var shown = rowOf(before, rowTime, rowDue);
    var markUntil = rowDue;
    _lostUntold.add(markHex);
    // False if the row went in a purge while the move waited its turn:
    // its losses were all due, and this one starts a row of its own.
    // Taken as moved, the app was told of a row that was in no hour of
    // the history (A1, thirty-fifth fresh review 2026-12-29, measured).
    final moved =
        row != null &&
        await history.move(
          row,
          time: rowTime,
          due: rowDue,
          record: shown.record,
        );
    if (!moved) {
      shown = rowOf(null, time, due);
      markUntil = due;
      await history.keep(
        conversation: id,
        id: rowId,
        time: time,
        due: due,
        record: shown.record,
      );
    }
    // Nothing is read from the store between the write and telling the
    // app: a read that failed there (the row read back; the earliest
    // hour, for the purge timer) broke the collect off, and its retry,
    // finding the blob in the row, told nobody (A5, K9, same review,
    // measured).
    // Told once the row is written: the mark below can fail, and the
    // blob is then found in the row and not told again.
    report({
      'event': 'unreadable-row',
      'conversation': conversationKey(id),
      'epoch': '$at',
      'count': shown.unreadable,
    });
    _unreadableRows.add(shown);
    _lostUntold.remove(markHex);
    if (!moved) {
      _setPurgeTimer();
    }
    // After the row. Only so that a copy of the blob met once the row has
    // been purged is not counted again.
    await history.mark(MarkKind.blob, mark, markUntil.add(limit));
  }

  /// Rows (id, hex) whose take-down's write was begun in this run and the
  /// app not yet told of: a history that wrote it and then failed left the
  /// app showing a row that was gone (F2, fortieth fresh review
  /// 2026-12-31, measured). After a restart the app reads the history.
  final Set<String> _emptiedUntold = {};

  /// Lost blobs (hash, hex) whose row's write was begun in this run and
  /// the app not yet told of.
  final Set<String> _lostUntold = {};

  /// Messages kept in this run and not yet handed on (a later step's store
  /// failure left their blob for the next collect), by conversation and
  /// message id.
  final Set<String> _keptToHandOn = {};

  /// Statuses recorded in this run and not yet handed on, likewise.
  final Map<String, List<PerMessageStatus>> _ticksToHandOn = {};

  /// For each report in [_ticksToHandOn], the positions of its entries
  /// already gathered.
  final Map<String, Set<int>> _ticksGathered = {};

  /// Likewise, the positions of those whose write was begun.
  final Map<String, Set<int>> _ticksBegun = {};

  /// Ids of collected blobs handed to [_handle] in this run, by the collect
  /// or a drain, so neither hands one on twice. A blob about to be
  /// processed is also marked taken in [history], for after a restart.
  final Set<String> _taken = {};

  /// Welcomes not yet taken by the server, per conversation (hex).
  final Map<String, ({String peer, String name, Uint8List welcome})>
  _unwelcomed = {};

  /// Welcomes the server took, until the one invited is heard from: a
  /// server restored from a backup made before the chat lost it with the
  /// chat's first commit, and the commit alone was given back, so nothing
  /// written after could be read (K5, fifty-fifth fresh review 2027-01-01,
  /// measured).
  final Map<String, ({String peer, String name, Uint8List welcome})> _invited =
      {};

  /// The commit this phone last offered in each conversation, until it is
  /// applied or dropped: [_applyOwn] merges a held change only for the
  /// server's copy of it.
  final Map<String, Uint8List> _offeredCommits = {};

  /// Removes [key] from [_opening], put back if the save fails: removed
  /// first, a failed save lost it, and the next open made a second
  /// conversation (twenty-fifth fresh review 2026-12-28, measured).
  void _forgetOpening(String key, String peer) {
    _opening.remove(key);
    try {
      _saveState();
    } on Object {
      _opening[key] = peer;
      rethrow;
    }
  }

  /// Opens that threw after their add may have reached the server, by
  /// conversation key, with the peer: the next [open] to that peer returns
  /// the conversation rather than starting another.
  final Map<String, String> _opening = {};

  /// Sends the welcome waiting for conversation [k], once the server has
  /// taken the commit that adds its peer and this phone has applied it
  /// (RFC 9420 section 14, see [open]); before that, does nothing.
  Future<void> _sendWelcome(String k) async {
    final w = _unwelcomed[k];
    if (w == null || _unoffered.containsKey(k)) {
      return;
    }
    final c = _conversations[k] ?? keys.conversation(bytesOfHex(k));
    if (await c.epoch() == BigInt.zero) {
      return;
    }
    await _register();
    // The Device the peer has now: sent to the one it had when the chat
    // was made, an invitation kept over a dead link reached nobody (W1,
    // forty-first fresh review 2026-12-31, measured). Asked for by the
    // name it was opened to, not as the one other member: with a third
    // phone in the chat there are two, and every collect threw (B1,
    // forty-second, measured).
    final to = await mailbox.findDevice(w.name);
    if (to == null) {
      throw MailboxError('no Device for member ${w.name}');
    }
    await mailbox.send(
      to: to,
      label: Label.welcome,
      bytes: w.welcome,
      uploadKey: sha256.convert(w.welcome).toString(),
    );
    _unwelcomed.remove(k);
    _invited[k] = w;
    _saveState();
    report({'event': 'welcome-sent', 'conversation': k, 'peer': to});
  }

  /// Applies this phone's held change if [held], the server's commit for
  /// the next epoch, is it: true if, once applied, this phone's tag is the
  /// one in the GroupInfo beside [held]. False, with nothing changed, if no
  /// change is held. If one is held and the tags differ the server's commit
  /// is not this phone's, and the caller rejoins, which replaces the state.
  Future<bool> _applyOwn(Conversation c, Envelope held) async {
    // Merged only if the server's commit is the one this phone offered,
    // compared before the merge: merged first and found another's, the
    // phone was left alone in that epoch once the rejoin that used to
    // replace it was refused (twenty-fifth fresh review 2026-12-28,
    // measured: a key change after a forged commit split the members for
    // good). Another's commit there means the held change can never be
    // applied: dropped, so the next one can be made.
    final k = conversationKey(c.id);
    final mine = _offeredCommits[k];
    if (mine == null || !_sameBytes(mine, held.bytes)) {
      if (mine != null) {
        await c.discard();
        _offeredCommits.remove(k);
        try {
          _saveState();
        } on MailboxError {
          // Kept in memory; the saved entry is compared the same way.
        }
      }
      return false;
    }
    if (held.extra.isEmpty) {
      return false;
    }
    final Uint8List theirs;
    try {
      theirs = Snapshot(groupInfo: held.extra[0]).confirmationTag;
    } on BytesRefused {
      return false;
    }
    final before = await c.epoch();
    await c.confirm();
    if (await c.epoch() == before) {
      return false;
    }
    return _sameBytes(await c.confirmationTag(), theirs);
  }

  /// Runs a call on [history] while handling a blob, turning a failure of
  /// the phone's own store (a vault refusal, a full disk, a damaged file:
  /// all [KeysError]) into a [StoreError], so the blob stays on the server
  /// for the next collect: not acknowledged, not reported undecryptable.
  Future<T> _stored<T>(FutureOr<T> Function() call) async {
    try {
      return await call();
    } on KeysError catch (e) {
      throw StoreError(e.message);
    }
  }

  /// Whether [err], met while a blob was handled, says the blob cannot be
  /// read by this phone as it is: the blob was refused, or the key store
  /// holds no such conversation (destroyed for a rejoin that waits, or
  /// never this phone's). Anything else is the key store failing.
  static bool _refusal(KeysError err) => err is BytesRefused || err is NotHeld;

  /// A failure of the key store itself while a blob was handled ([err] is
  /// no [_refusal]): the blob may be one this phone can read, so it
  /// stays on the server for the next collect, as after a failure of the
  /// history. Taken for "cannot decrypt", a message that could be read was
  /// deleted from the server unread (N5, thirty-fourth fresh review
  /// 2026-12-28, measured).
  StoreError _storeFailed(KeysError err) {
    report({'event': 'key-store-failed', 'error': err.message});
    return StoreError(err.message);
  }

  /// A blob this phone marked taken before a restart (see [_handle]): what
  /// it held is kept already. Its key is used up if it is not yet, and the
  /// caller acknowledges it. A refusal means it was processed before the
  /// restart, or the conversation has moved on or gone: not undecryptable.
  Future<void> _finishTaken(Uint8List id, Envelope e) async {
    try {
      final c = _conversations[conversationKey(id)] ?? keys.conversation(id);
      await c.receive(e.bytes);
    } on KeysError catch (err) {
      if (!_refusal(err)) {
        rethrow;
      }
      // Used up already, or the conversation gone.
    }
    report({'event': 'taken-before', 'id': e.id});
    _owedHandOn.remove(e.id)?.call();
  }

  /// What is still to be handed on for a blob kept and marked taken in
  /// this run, whose processing the key store then failed, by blob id
  /// (see [_handleMessage]).
  final Map<String, void Function()> _owedHandOn = {};

  /// Calls whose taken mark was begun in this run and that have not been
  /// read, by blob id ([_handleMessage]).
  final Set<String> _callsBegun = {};

  /// When the server stored [e] (its meta.lastUpdated), or null if it did
  /// not say or said something unreadable.
  static DateTime? _storedAt(Envelope e) =>
      e.stored == null ? null : DateTime.tryParse(e.stored!)?.toUtc();

  /// When the server stored [e], taken as no later than [date], the
  /// collect answer's Date: a missing or unreadable stored time, or one
  /// past the Date, counts as [date].
  static DateTime _storedBy(Envelope e, DateTime date) =>
      _notAfter(_storedAt(e), date);

  /// [stored], the server's stored time, held to [date], the Date of the
  /// same answer: a missing one, or one past the Date, is [date]. Sent and
  /// received alike, so both phones date one message the same way under
  /// the same fault (thirtieth fresh review 2026-12-28, measured: a sent
  /// message stored "30 days ahead" was kept 40 days).
  static DateTime _notAfter(DateTime? stored, DateTime date) {
    // The Date is cut to whole seconds (RFC 9110 section 5.6.7), so a blob
    // stored in the same second as the answer looks up to a second later
    // than it: only a stored time past the Date's second is a clock fault.
    final latest = date.add(const Duration(seconds: 1));
    return stored == null || !stored.isBefore(latest) ? date : stored;
  }

  /// A chat blob, inspected (its key not yet used up): MIMI content, its id
  /// worked out from the sender the encryption names (section 3.3). A
  /// message is kept in history; a status report is marked handed. Returns
  /// what to hand on once it has been processed, or null if nothing is:
  /// a repeat, a message already past due, content refused.
  ///
  /// A message is due the limit after the server stored it, the stored time
  /// taken as no later than [date], the collect answer's Date; one already
  /// due at [date] is processed but neither kept, shown nor ticked
  /// (F01-STEP3-PLAN.md, "When a message is due").
  Future<void Function()?> _keep(
    Conversation c,
    Envelope e,
    ReceivedMessage r,
    DateTime date,
  ) async {
    final k = conversationKey(c.id);
    String? name;
    for (final m in await c.members()) {
      if (m.index == r.senderIndex) {
        name = m.name;
      }
    }
    if (name == null) {
      report({'event': 'no-sender', 'id': e.id, 'conversation': k});
      return null;
    }
    final Content content;
    try {
      content = Content.decode(r.bytes);
    } on FormatException catch (err) {
      report({'event': 'bad-content', 'id': e.id, 'error': err.message});
      return null;
    }
    final sender = senderUri(name);
    final room = roomUri(c.id);
    // Section 3.3: a sender or room URI in the extensions MUST match the
    // enclosing protocol's, or the message is refused.
    if ((content.senderUri != null && content.senderUri != sender) ||
        (content.roomUri != null && content.roomUri != room)) {
      report({'event': 'bad-content', 'id': e.id, 'error': 'uri mismatch'});
      return null;
    }
    final mid = messageId(
      sender: sender,
      room: room,
      message: r.bytes,
      salt: content.salt,
    );
    final key = '$k:${hexOf(mid)}';
    final handed = Uint8List.fromList([...c.id, ...mid]);
    // Kept in this run, and a later step's store failure left the blob on
    // the server before it was handed on: this copy finishes the job, not
    // a repeat (sixth fresh review 2026-12-27).
    final unfinished =
        _keptToHandOn.contains(key) || _ticksToHandOn.containsKey(key);
    if (!unfinished &&
        (_handed.contains(key) ||
            await _stored(() => history.marked(MarkKind.handed, handed)))) {
      report({'event': 'duplicate', 'message-id': hexOf(mid), 'from': name});
      return null;
    }
    final until = date.add(limit);
    switch (content.contentType) {
      case statusType:
        final List<PerMessageStatus> entries;
        try {
          entries = decodeStatus(content.content);
        } on FormatException catch (err) {
          report({'event': 'bad-content', 'id': e.id, 'error': err.message});
          return null;
        }
        final who = name;
        // Gathered as each is recorded, so a store failure part way through
        // a report leaves the ones already written for the retry to hand on
        // (seventh fresh review 2026-12-27).
        final changed = _ticksToHandOn[key] ??= [];
        await _stored(
          () => _recordTicks(
            c,
            who,
            entries,
            changed,
            date,
            key,
            content.times,
          ),
        );
        // In memory only once the mark is written: a failed write leaves
        // the blob for the next collect, which must not take it for a
        // repeat (sixth fresh review 2026-12-27).
        await _stored(() => history.mark(MarkKind.handed, handed, until));
        _handed.add(key);
        return () {
          _ticksToHandOn.remove(key);
          _ticksGathered.remove(key);
          _ticksBegun.remove(key);
          _handOnTicks(c, who, changed);
        };
      case textType:
      case markdownType:
        final String text;
        try {
          text = utf8.decode(content.content);
        } on FormatException catch (err) {
          report({'event': 'bad-content', 'id': e.id, 'error': err.message});
          return null;
        }
        final time = _storedBy(e, date);
        final due = time.add(limit);
        if (!due.isAfter(date)) {
          report({
            'event': 'past-due',
            'message-id': hexOf(mid),
            'from': name,
          });
          return null;
        }
        final kept = ChatMessage(
          conversation: c.id,
          id: mid,
          time: time,
          due: due,
          outgoing: false,
          senderName: name,
          contentType: content.contentType,
          text: text,
          from: e.from,
          replaces: content.replaces,
          inReplyTo: content.inReplyTo,
          frank: hexOf(frankingTag(content.salt, r.bytes)),
        );
        // Noted before the write: a history that kept the message and then
        // failed left the retry to take it for a copy, and nothing was
        // handed on (F8, fortieth fresh review 2026-12-31, measured).
        final unseen = await _stored(() => history.findId(mid)) == null;
        if (unseen) {
          _keptToHandOn.add(key);
        }
        final fresh = await _stored(
          () => history.keep(
            conversation: c.id,
            id: mid,
            time: time,
            due: due,
            record: kept.record,
          ),
        );
        // Handed on by this copy if this run kept it (now, or in an
        // attempt a store failure cut short).
        if (unseen && !fresh) {
          // No row and none made: the history had it before, and let it go.
          _keptToHandOn.remove(key);
        }
        final handOn = _keptToHandOn.contains(key);
        if (fresh) {
          // A row may be the earliest now: the timer follows it, so an
          // idle client deletes it on time (eighth fresh review
          // 2026-12-27: set only on a reading, which came before it).
          _setPurgeTimer();
        }
        // Whether fresh or kept before: an attempt cut short after the
        // row may not have got here. After the note that this run kept
        // the row: a store failure here before it left the retry to take
        // the message for a copy and hand nothing on (K2 of review 35 in
        // the whole suite, 2026-12-30, measured: handed on [b7], expected
        // [a7, b7]).
        await _takeDown(c.id, frankingTag(content.salt, r.bytes));
        // The delivered tick once the message is kept, never before: a
        // store that refused the row must not report it delivered (fourth
        // fresh review 2026-12-27). Queued, and kept with the client's
        // state, before the handed mark, also when the row was there
        // already: a crash after the row and before this queues it on the
        // next copy. Not if this phone has marked it read since: the
        // sender hands on a change back as well as forward (D9), so a late
        // delivered undid the read (fifteenth fresh review 2026-12-28,
        // measured: [1, 2, 1]).
        // Not after a read: one noted in the row, or read here and not
        // noted yet (also on the first copy, which the person can read as
        // soon as it is kept), or still queued.
        final row = fresh ? null : history.findId(mid);
        final readQueued =
            [
              ...?_pendingTicks[k],
              ...?_readyReports[k]?.entries,
            ].any(
              (t) =>
                  _sameBytes(t.messageId, mid) &&
                  t.status != Status.delivered.code,
            );
        final seen =
            _readUnnoted.containsKey(hexOf(mid)) ||
            readQueued ||
            (row != null && _recordOf(row.record)['seen'] == true);
        if (!seen) {
          await _stored(
            () => _queueTicks(c, [
              (messageId: mid, status: Status.delivered.code),
            ]),
          );
        }
        // Kept a further limit past the message's due time, so a copy sent
        // again after the row was deleted is still known (F01-STEP3-PLAN.md,
        // "Deleting"; fourth fresh review 2026-12-27). In memory only once
        // written (sixth fresh review: a failed write made the retry a
        // "duplicate", never handed on).
        await _stored(
          () => history.mark(MarkKind.handed, handed, due.add(limit)),
        );
        _handed.add(key);
        if (!handOn) {
          // Kept before a restart, by a run that died ahead of its handed
          // mark: in history, which the app reads at start.
          report({
            'event': 'duplicate',
            'message-id': hexOf(mid),
            'from': name,
          });
          return null;
        }
        return () {
          _keptToHandOn.remove(key);
          _incoming.add(
            Incoming(
              conversation: c.id,
              from: e.from,
              text: text,
              messageId: mid,
              senderName: name,
              contentType: content.contentType,
              replaces: content.replaces,
              inReplyTo: content.inReplyTo,
            ),
          );
        };
      default:
        report({
          'event': 'unsupported-content',
          'type': content.contentType,
          'message-id': hexOf(mid),
        });
        return null;
    }
  }

  /// Records each status in [entries] that [name] reported on this phone's
  /// own sent message, in its row, and returns those that changed it. A
  /// repeat of the status last recorded for this sender and message is not
  /// handed on: the same tick can come in two different reports (markSeen
  /// called twice for one message; a rewritten report is dropped earlier,
  /// by its id). A change is, back as well as forward: status-02 section 3
  /// has a message go "delivered, then read, then unread", each update in a
  /// "subsequent notification". The row is the record, so a restart keeps
  /// it; a message with no row here (not this phone's, purged, or still
  /// moving out of the outbox) is checked against [_lastTick] in memory,
  /// and one still moving gets its status once it lands
  /// ([_applyEarlyTicks]).
  Future<void> _recordTicks(
    Conversation c,
    String name,
    List<PerMessageStatus> entries,
    List<PerMessageStatus> changed,
    DateTime date,
    String key,
    List<DateTime?>? times,
  ) async {
    final k = conversationKey(c.id);
    // Entries already gathered by an attempt a store failure cut short, by
    // position: by value, a report naming a message as [2, 0, 2] lost the
    // second 2 (fifteenth fresh review 2026-12-28, traced).
    final gathered = _ticksGathered[key] ??= {};
    final begun = _ticksBegun[key] ??= {};
    for (final (i, t) in entries.indexed) {
      final back = hexOf(t.messageId);
      if (_sameBytes(_givenUp[back]?.conversation ?? Uint8List(0), c.id)) {
        await _comeBack(back);
      }
      // One time for each entry, or the sender is not one of ours.
      final shown = times?.length == entries.length ? times![i] : null;
      // [date] is cut to whole seconds ([_notAfter]): a time later in its
      // second was refused, and the order stayed wrong (T1, R1, forty-ninth
      // fresh review 2027-01-01, measured).
      if (shown != null &&
          _notAfter(shown, date) == shown &&
          shown.isAfter(date.subtract(limit))) {
        await _adoptTime(c, t.messageId, shown);
      }
      final row = history.findId(t.messageId);
      if (row != null && _sameBytes(row.conversation, c.id)) {
        final m = _recordOf(row.record);
        final ticks = {...?(m['ticks'] as Map<String, Object?>?)};
        if (m['out'] == true) {
          // Gathered by an attempt a store failure cut short: applied
          // already. Compared with the row alone, a retry of [delivered,
          // read] applied delivered again (sixteenth fresh review
          // 2026-12-28, measured: [1, 2, 1, 2]).
          if (gathered.contains(i)) {
            continue;
          }
          if (ticks[name] == t.status) {
            // By this report, in an attempt whose write was made and then
            // failed: still to be handed on (K2, forty-second fresh review
            // 2026-12-31, measured).
            if (begun.contains(i)) {
              gathered.add(i);
              changed.add(t);
            }
            continue;
          }
          begun.add(i);
          await _mergeTicks(t.messageId, (now) => {...now, name: t.status});
          gathered.add(i);
          changed.add(t);
          continue;
        }
      }
      final tk = '$k:$name:${hexOf(t.messageId)}';
      // Kept across a restart as marks, as the plan's table says
      // ("Deleting": a further limit past the message's due time, which
      // is at most a limit after this report came; eleventh fresh review
      // 2026-12-28: it lived in memory only, so a restart repeated it).
      // A mark cannot be read back or removed, so the last status is a
      // chain: `#i` for each change handed on, `#i=s` for its status. A
      // status is the last one if `#(n-1)=s` is marked, n the first
      // unmarked `#n`. Keyed on the value alone, a change back to a status
      // seen before was dropped (thirteenth fresh review 2026-12-28,
      // measured: read, unread, read gave [2, 0]).
      Uint8List markOf(String s) => Uint8List.fromList(utf8.encode('$tk$s'));
      var n = 0;
      while (history.marked(MarkKind.status, markOf('#$n'))) {
        n++;
      }
      final last =
          n > 0 &&
          history.marked(MarkKind.status, markOf('#${n - 1}=${t.status}'));
      final unfinished = begun.contains(i) && !gathered.contains(i);
      if (!unfinished &&
          (_lastTick[tk] == t.status || (!_lastTick.containsKey(tk) && last))) {
        continue;
      }
      begun.add(i);
      if (history.outbox().any((q) => _sameBytes(q.id, t.messageId))) {
        final hex = hexOf(t.messageId);
        final had = _earlyTicks[hex]?[name];
        (_earlyTicks[hex] ??= {})[name] = t.status;
        try {
          _saveState();
        } on Object {
          // Not saved, so not in memory either: a filing meanwhile must not
          // write it to the row, where the retry would take it as handed
          // on (fifteenth fresh review 2026-12-28, measured: ticks [1],
          // not [1, 2]).
          if (had == null) {
            _earlyTicks[hex]!.remove(name);
            if (_earlyTicks[hex]!.isEmpty) {
              _earlyTicks.remove(hex);
            }
          } else {
            _earlyTicks[hex]![name] = had;
          }
          rethrow;
        }
        // Saved with the message now: handed on even if the mark below
        // fails, since a retry may find the message filed with this status
        // already and skip it (fourteenth fresh review 2026-12-28,
        // measured: ticks gave [1], not [1, 2]).
        if (gathered.add(i)) {
          changed.add(t);
        }
      }
      // The value first, then the whole chain again with this until: the
      // marks of an earlier report live in an earlier hour and may be
      // purged first, and a gap would end the count early.
      final until = date.add(limit + limit);
      await history.mark(MarkKind.status, markOf('#$n=${t.status}'), until);
      for (var i = 0; i <= n; i++) {
        await history.mark(MarkKind.status, markOf('#$i'), until);
      }
      // Only once saved: a failed save leaves the report for the next
      // collect, which must hand the status on (sixth fresh review
      // 2026-12-27).
      _lastTick[tk] = t.status;
      if (gathered.add(i)) {
        changed.add(t);
      }
    }
  }

  /// Shows this phone's message [id] in [c] at [shown], the time the phone
  /// that read it shows. Which copy of a message sent more than once was
  /// read, and when the server stored it, only that phone knows: with the
  /// server's answer lost the two showed a question and its answer in
  /// different orders (O1 to O4, forty-eighth fresh review 2027-01-01,
  /// measured). When it is deleted stays this phone's own.
  Future<void> _adoptTime(Conversation c, Uint8List id, DateTime shown) {
    final next = _tickWrites.then((_) async {
      final row = history.findId(id);
      if (row != null) {
        if (_sameBytes(row.conversation, c.id) &&
            _recordOf(row.record)['out'] == true &&
            !row.time.isAtSameMomentAs(shown)) {
          if (await history.move(
            row,
            time: shown,
            due: row.due,
            record: row.record,
          )) {
            _moved.add((conversation: c.id, messageId: id));
          }
        }
        return;
      }
      final hex = hexOf(id);
      if (_shownBy[hex] != shown &&
          history.outbox().any(
            (q) => _sameBytes(q.id, id) && _sameBytes(q.conversation, c.id),
          )) {
        _shownBy[hex] = shown;
        _saveState();
      }
    });
    _tickWrites = next.then((_) {}, onError: (_) {});
    return next;
  }

  /// The time the other phone shows for messages still in the outbox when
  /// its tick came, by message id (hex): used once the message lands in
  /// history ([_adoptTime]).
  final Map<String, DateTime> _shownBy = {};

  /// Moves [hex], in history by now, to the time in [_shownBy], if any.
  Future<void> _useShown(String hex) async {
    final shown = _shownBy[hex];
    if (shown == null) {
      return;
    }
    final row = await _stored(() => history.findId(bytesOfHex(hex)));
    if (row != null) {
      await _stored(
        () => _adoptTime(
          keys.conversation(row.conversation),
          bytesOfHex(hex),
          shown,
        ),
      );
    }
    _shownBy.remove(hex);
    _saveState();
  }

  /// Statuses for this phone's messages still in the outbox when they
  /// came, by message id (hex), applied once the message lands in history.
  /// Kept in [history] with the rest of the client's state.
  final Map<String, Map<String, int>> _earlyTicks = {};

  /// Puts the statuses that came while [o] was in the outbox into its row,
  /// due [sent] plus the limit.
  Future<void> _applyEarlyTicks(Uint8List id, DateTime sent) async {
    final hex = hexOf(id);
    if (_firstTimes.remove(hex) != null) {
      _saveState();
    }
    await _useShown(hex);
    final early = _earlyTicks[hex];
    if (early == null) {
      return;
    }
    await _writeEarly(
      await _stored(() => history.find(id, sent.add(limit))),
      early,
    );
    // Forgotten only once the row holds them: a crash before this point
    // keeps them, and the next start writes them (second fresh review
    // 2026-12-27).
    _earlyTicks.remove(hex);
    _saveState();
  }

  /// A status the row holds already came later than an early one, so it
  /// wins (third fresh review 2026-12-27: written over it, a seen tick
  /// went back to delivered).
  Future<void> _writeEarly(Kept? row, Map<String, int> early) async {
    if (row == null) {
      return;
    }
    await _stored(() => _mergeTicks(row.id, (now) => {...early, ...now}));
  }

  /// Changes the ticks of this phone's message [id] in history, one change
  /// at a time, each reading the row as the one before left it: two
  /// changes that both read it first would lose one (third fresh review
  /// 2026-12-27). Nothing if the row is gone.
  Future<void> _mergeTicks(
    Uint8List id,
    Map<String, Object?> Function(Map<String, Object?> now) change,
  ) {
    final next = _tickWrites.then((_) async {
      final row = history.findId(id);
      if (row == null) {
        return;
      }
      final m = _recordOf(row.record);
      final ticks = change({...?(m['ticks'] as Map<String, Object?>?)});
      await history.update(
        row,
        Uint8List.fromList(utf8.encode(jsonEncode({...m, 'ticks': ticks}))),
      );
    });
    _tickWrites = next.then((_) {}, onError: (_) {});
    return next;
  }

  Future<void> _tickWrites = Future.value();

  /// Statuses saved for messages that reached history before they were
  /// written to their row (a crash between the two): written now.
  /// False if the store refused one: to be tried again.
  Future<bool> _writeLoadedEarly() async {
    var all = true;
    // Reads a refused note left (each start, and after each purge).
    if (_readUnnoted.isNotEmpty) {
      _noteReads();
    }
    final unsent = {for (final q in history.outbox()) hexOf(q.id)};
    for (final hex in {..._earlyTicks.keys, ..._shownBy.keys}) {
      if (unsent.contains(hex)) {
        continue;
      }
      try {
        await _useShown(hex);
      } on MailboxError catch (e) {
        report({
          'event': 'early-ticks-unwritten',
          'message-id': hex,
          'error': e.message,
        });
        all = false;
        continue;
      }
      // Another write (a filing beside a purge) may have taken it already.
      final early = _earlyTicks[hex];
      if (early == null) {
        continue;
      }
      try {
        final row = await _stored(() => history.findId(bytesOfHex(hex)));
        await _writeEarly(row, early);
        _earlyTicks.remove(hex);
        if (row != null && !_moved.isClosed) {
          // Told here: the tick's own word went when it came (M1,
          // fifty-first fresh review 2027-01-01, measured).
          _moved.add((conversation: row.conversation, messageId: row.id));
        }
        _saveState();
      } on MailboxError catch (e) {
        // The store: kept, and tried at the next start. A start must not
        // fail over a status (third fresh review 2026-12-27).
        report({
          'event': 'early-ticks-unwritten',
          'message-id': hex,
          'error': e.message,
        });
        all = false;
      }
    }
    return all;
  }

  /// The key [_saveState] keeps the client's own state under.
  static const _stateKey = 'client-state';

  /// Writes what this client must not lose on a restart, beside the
  /// messages (F01-STEP3-PLAN.md, "What survives a restart today"): ticks
  /// queued and reports not yet taken, welcomes not yet taken, held
  /// changes not yet answered, and statuses for messages still in the
  /// outbox. Called after every change to them. The sealed blobs are not
  /// kept: what was encrypted is encrypted again at the next send.
  void _saveState() {
    List<List<Object>> entries(List<PerMessageStatus> l) => [
      for (final e in l) [hexOf(e.messageId), e.status],
    ];
    final state = {
      'ticks': {
        for (final MapEntry(:key, :value) in _pendingTicks.entries)
          if (value.isNotEmpty) key: entries(value),
      },
      'ready': {
        for (final MapEntry(:key, :value) in _readyReports.entries)
          key: {
            'entries': entries(value.entries),
            'id': hexOf(value.outgoing.messageId),
            'plain': hexOf(value.outgoing.plain),
          },
      },
      for (final (name, welcomes) in [
        ('welcomes', _unwelcomed),
        ('invited', _invited),
      ])
        name: {
          for (final MapEntry(:key, :value) in welcomes.entries)
            key: {
              'peer': value.peer,
              'name': value.name,
              'welcome': hexOf(value.welcome),
            },
        },
      'opening': _opening,
      'devices': _myDevices.toList(),
      'device-copies': _copies.toList(),
      'subscriptions': _subscriptions.toList(),
      'peerIn': {
        for (final MapEntry(:key, :value) in _peerIn.entries)
          key: {'epoch': '${value.epoch}', 'from': value.from.toList()},
      },
      'unsettled': _unsettled,
      'peers': _peers,
      'rejoining': {
        for (final MapEntry(:key, :value) in _rejoining.entries)
          key: {
            'groupInfo': hexOf(value.snapshot.groupInfo),
            'trusted': [for (final t in value.trusted) hexOf(t)],
            'first': value.first,
          },
      },
      'offered': {
        for (final MapEntry(:key, :value) in _offeredCommits.entries)
          key: hexOf(value),
      },
      'unoffered': {
        for (final MapEntry(:key, :value) in _unoffered.entries)
          key: {
            'epoch': '${value.epoch}',
            'commit': hexOf(value.change.commit),
            'groupInfo': hexOf(value.change.snapshot.groupInfo),
          },
      },
    };
    // About outbox messages: their times and who answered them early. In
    // the outbox file, whose key each purge replaces, not under the
    // storage key, which outlives every purge (eleventh fresh review
    // 2026-12-28: a leftover copy showed when each message was sent).
    final outboxState = {
      'early': _earlyTicks,
      'told': _told,
      'joining': {
        for (final MapEntry(:key, :value) in _joining.entries) key: '$value',
      },
      'shownBy': {
        for (final MapEntry(:key, :value) in _shownBy.entries)
          key: value.toIso8601String(),
      },
      'read': _readUnnoted,
      'refused': {for (final id in _wasRefused) id: true},
      'givenUp': {
        for (final MapEntry(:key, :value) in _givenUp.entries)
          key: {
            'conversation': hexOf(value.conversation),
            'record': hexOf(value.record),
            'written': value.written.toIso8601String(),
            'shown': value.shown.toIso8601String(),
          },
      },
      'first': {
        for (final MapEntry(:key, :value) in _firstTimes.entries)
          key: {
            'time': value.time.toIso8601String(),
            'epoch': '${value.epoch}',
          },
      },
      'unfiled': {
        for (final MapEntry(:key, :value) in _unfiled.entries)
          key: value.toIso8601String(),
      },
    };
    // A failure of the phone's own store is a StoreError, like any other
    // (second fresh review 2026-12-27: as a KeysError a tick flush counted
    // it as this phone unable to encrypt, and dropped the ticks).
    try {
      history
        ..setOutboxState(
          _stateKey,
          Uint8List.fromList(utf8.encode(jsonEncode(outboxState))),
        )
        ..setState(
          _stateKey,
          Uint8List.fromList(utf8.encode(jsonEncode(state))),
        );
    } on KeysError catch (e) {
      throw StoreError(e.message);
    }
  }

  /// Reads what [_saveState] kept, at start.
  void _loadState() {
    final saved = history.state(_stateKey);
    final savedOutbox = history.outboxState(_stateKey);
    if (saved == null && savedOutbox == null) {
      return;
    }
    final s = {
      if (saved != null)
        ...jsonDecode(utf8.decode(saved)) as Map<String, Object?>,
      if (savedOutbox != null)
        ...jsonDecode(utf8.decode(savedOutbox)) as Map<String, Object?>,
    };
    Map<String, Object?> part(String name) =>
        (s[name] as Map<String, Object?>?) ?? const {};
    List<PerMessageStatus> entries(Object? l) => [
      for (final e in l! as List<Object?>)
        if (e case [final String id, final int status])
          (messageId: bytesOfHex(id), status: status),
    ];
    Conversation conversationOf(String k) =>
        _conversations[k] ?? keys.conversation(bytesOfHex(k));
    for (final MapEntry(:key, :value) in part('ticks').entries) {
      _pendingTicks[key] = entries(value);
      _tickConversations[key] = conversationOf(key);
    }
    for (final MapEntry(:key, :value) in part('joining').entries) {
      _joining[key] = BigInt.parse(value! as String);
    }
    for (final MapEntry(:key, :value) in part('peerIn').entries) {
      final m = value! as Map<String, Object?>;
      _peerIn[key] = (
        epoch: BigInt.parse(m['epoch']! as String),
        from: (m['from']! as List<Object?>).cast<int>().toSet(),
      );
    }
    for (final MapEntry(:key, :value) in part('told').entries) {
      _told[key] = (value! as Map<String, Object?>).cast<String, int>();
    }
    for (final MapEntry(:key, :value) in part('ready').entries) {
      final r = value! as Map<String, Object?>;
      final o =
          Outgoing._(
              conversation: bytesOfHex(key),
              messageId: bytesOfHex(r['id']! as String),
              plain: bytesOfHex(r['plain']! as String),
            )
            .._chat = false
            .._needsSeal = true;
      _readyReports[key] = (entries: entries(r['entries']), outgoing: o);
      _tickConversations[key] = conversationOf(key);
    }
    _wasRefused.addAll(part('refused').keys);
    for (final MapEntry(:key, :value) in part('givenUp').entries) {
      final g = value! as Map<String, Object?>;
      _givenUp[key] = (
        conversation: bytesOfHex(g['conversation']! as String),
        record: bytesOfHex(g['record']! as String),
        written: DateTime.parse(g['written']! as String),
        shown: DateTime.parse(g['shown']! as String),
      );
    }
    for (final MapEntry(:key, :value) in part('offered').entries) {
      _offeredCommits[key] = bytesOfHex(value! as String);
    }
    for (final MapEntry(:key, :value) in part('opening').entries) {
      _opening[key] = value! as String;
    }
    _myDevices.addAll(
      ((s['devices'] as List<Object?>?) ?? const []).cast<String>(),
    );
    _copies.addAll(
      ((s['device-copies'] as List<Object?>?) ?? const []).cast<String>(),
    );
    _subscriptions.addAll(
      ((s['subscriptions'] as List<Object?>?) ?? const []).cast<String>(),
    );
    for (final MapEntry(:key, :value) in part('unsettled').entries) {
      _unsettled[key] = value as String?;
    }
    for (final MapEntry(:key, :value) in part('peers').entries) {
      _peers[key] = value! as String;
    }
    for (final MapEntry(:key, :value) in part('rejoining').entries) {
      final r = value! as Map<String, Object?>;
      _rejoining[key] = (
        snapshot: Snapshot(groupInfo: bytesOfHex(r['groupInfo']! as String)),
        trusted: [
          for (final t in r['trusted']! as List<Object?>)
            bytesOfHex(t! as String),
        ],
        first: r['first'] as bool? ?? false,
      );
      // Not in the key store, so not listed at start: caught up with the
      // rest, where its rejoin is finished.
      _conversations[key] ??= keys.conversation(bytesOfHex(key));
    }
    for (final (name, welcomes) in [
      ('welcomes', _unwelcomed),
      ('invited', _invited),
    ]) {
      for (final MapEntry(:key, :value) in part(name).entries) {
        final w = value! as Map<String, Object?>;
        welcomes[key] = (
          peer: w['peer']! as String,
          name: w['name']! as String,
          welcome: bytesOfHex(w['welcome']! as String),
        );
      }
    }
    for (final MapEntry(:key, :value) in part('unoffered').entries) {
      final u = value! as Map<String, Object?>;
      _unoffered[key] = (
        change: Change(
          commit: bytesOfHex(u['commit']! as String),
          snapshot: Snapshot(groupInfo: bytesOfHex(u['groupInfo']! as String)),
        ),
        epoch: BigInt.parse(u['epoch']! as String),
      );
    }
    // Statuses for messages still in the outbox, or moved to history
    // before the statuses reached their row (written at start).
    for (final MapEntry(:key, :value) in part('early').entries) {
      _earlyTicks[key] = {
        for (final MapEntry(:key, :value)
            in (value! as Map<String, Object?>).entries)
          key: value! as int,
      };
    }
    for (final MapEntry(:key, :value) in part('shownBy').entries) {
      _shownBy[key] = DateTime.parse(value! as String);
    }
    for (final MapEntry(:key, :value) in part('read').entries) {
      _readUnnoted[key] = value! as String;
    }
    final unsent = {for (final q in history.outbox()) hexOf(q.id)};
    for (final MapEntry(:key, :value) in part('first').entries) {
      if (unsent.contains(key)) {
        final first = value! as Map<String, Object?>;
        _firstTimes[key] = (
          time: DateTime.parse(first['time']! as String),
          epoch: BigInt.parse(first['epoch']! as String),
        );
      }
    }
    for (final MapEntry(:key, :value) in part('unfiled').entries) {
      if (unsent.contains(key)) {
        _unfiled[key] = DateTime.parse(value! as String);
      }
    }
  }

  void _handOnTicks(
    Conversation c,
    String name,
    List<PerMessageStatus> entries,
  ) {
    for (final t in entries) {
      _ticks.add(
        Tick(
          conversation: c.id,
          senderName: name,
          messageId: t.messageId,
          status: t.status,
        ),
      );
    }
  }

  /// Messages kept for [conversation], newest first: at most [limit], all
  /// after [olderThan] if given (the [ChatMessage.place] of the last
  /// message a page showed). A message's place can change between two
  /// pages ([moved]): the same one can then come again, or not at all, so
  /// the app goes by its id and reads anew. Those due by now on the server's
  /// clock are left out, and on unconfirmed time those that look due
  /// (F01-STEP3-PLAN.md, "Confirmed and unconfirmed time"): hidden, not
  /// deleted, until a purge on confirmed time.
  List<ChatMessage> messages(
    Uint8List conversation, {
    Place? olderThan,
    int limit = 50,
  }) {
    final kept = <Kept>[];
    var after = olderThan;
    while (kept.length < limit) {
      final page = history.messages(
        conversation,
        olderThan: after,
        dueAfter: clock.hiding,
        limit: limit,
      );
      kept.addAll(page.where((k) => !_leftBehind(k) && !_emptied(k)));
      if (page.length < limit) {
        break;
      }
      // Only if a copy was left out: the page is filled from what follows.
      after = page.last.place;
    }
    if (kept.length > limit) {
      kept.length = limit;
    }
    // Messages every recipient has whose filing into history failed: shown
    // as sent, with any statuses that came, until they are filed (sixth
    // fresh review 2026-12-27: they were shown nowhere).
    final hiding = clock.hiding;
    final waiting = [
      for (final q in history.outbox())
        // Not one already in history: a move cut short between the hour
        // file and the outbox leaves both (seventh fresh review 2026-12-27).
        if (_sameBytes(q.conversation, conversation) &&
            _sentToAll(q) &&
            history.findId(q.id) == null)
          if (q.time ?? _unfiled[hexOf(q.id)] case final DateTime t)
            if (_keptOf(q, t) case final k
                when (olderThan == null ||
                        newestFirst(k.place, olderThan) > 0) &&
                    t.add(this.limit).isAfter(hiding))
              k,
    ];
    if (waiting.isEmpty) {
      return [for (final k in kept) ChatMessage.fromKept(k)];
    }
    final all = [...kept, ...waiting]
      ..sort((a, b) => newestFirst(a.place, b.place));
    return [for (final k in all.take(limit)) ChatMessage.fromKept(k)];
  }

  /// Whether [k] is an older copy of a row for unreadable messages, left
  /// in the hour it was moved out of by a death between the two writes of
  /// [History.move]: not shown. The next move of the row deletes it.
  /// Whether [k] is a row for unreadable messages that counts none any
  /// more ([_takeDown]): not shown.
  bool _emptied(Kept k) => _recordOf(k.record)['unreadable'] == 0;

  bool _leftBehind(Kept k) {
    if (!_recordOf(k.record).containsKey('unreadable')) {
      return false;
    }
    final newest = history.findId(k.id);
    return newest != null && (newest.hour != k.hour || newest.row != k.row);
  }

  /// Outbox row [q], sent to everyone and shown at [time], as a history
  /// row, with the statuses that came while it waited: hour -1, so it comes
  /// after kept rows of the same time, ordered among its own by outbox row.
  Kept _keptOf(Queued q, DateTime time) {
    final m = _recordOf(q.record);
    final early = _earlyTicks[hexOf(q.id)];
    final shown = _shownBy[hexOf(q.id)] ?? time;
    return Kept(
      hour: -1,
      row: q.row,
      conversation: q.conversation,
      id: q.id,
      time: shown,
      due: time.add(limit),
      record: Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            ...m,
            'ticks': {...?(m['ticks'] as Map<String, Object?>?), ...?early},
          }),
        ),
      ),
    );
  }

  /// The Device ids of [c]'s other members. With [all], a member the
  /// server has no Device for is a [MailboxError]: a message or call setup
  /// sent to the rest would be filed as sent with no copy for that member
  /// anywhere (F01-STEP3-PLAN.md: a message "stays there, shown as not
  /// sent, until the server has taken it for every recipient"; thirtieth
  /// fresh review 2026-12-28, measured). Without it, as for a commit's
  /// wake-ups, the member is skipped and reported.
  Future<List<String>> _others(Conversation c, {bool all = false}) async {
    final me = await c.ownIndex();
    final others = <String>[];
    for (final m in await c.members()) {
      if (m.index != me) {
        // Asked each time, never remembered: a member whose Device the
        // server no longer held, and who had registered again under a new
        // id, was sent to at the old one, and what was sent was filed as
        // sent and reached nobody (V1, thirty-ninth fresh review
        // 2026-12-30, measured).
        final d = await mailbox.findDevice(m.name);
        if (d == null) {
          report({'event': 'member-not-registered', 'name': m.name});
          if (all) {
            throw MailboxError('no Device for member ${m.name}');
          }
        } else {
          others.add(d);
        }
      }
    }
    return others;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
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
}

/// How far one reading of what waits has come ([Client._readWaiting]).
class _Reading {
  /// Blobs (ids) given already.
  final seen = <String>{};

  /// Where the next page starts.
  String? since;

  /// To read all the rest at once.
  bool whole = false;

  /// Nothing is left to read.
  bool ended = false;
}

/// A key change not offered now, the last try having failed a short while
/// ago.
class _HeldBack extends MailboxError {
  const _HeldBack() : super('held back');
}
