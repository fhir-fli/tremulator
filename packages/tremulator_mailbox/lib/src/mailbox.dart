import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fhir_r4/fhir_r4.dart';
import 'package:fhir_r4_at_rest/fhir_r4_at_rest.dart';
import 'package:http/http.dart' as http;
import 'package:tremulator_mailbox/src/envelope.dart';
import 'package:tremulator_mailbox/src/labels.dart';
import 'package:tremulator_mailbox/src/session.dart';
import 'package:tremulator_mailbox/src/wakeup.dart';

/// The hex form of a conversation id, as it appears in identifiers.
String conversationKey(Uint8List id) =>
    id.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Hands the mailbox a bearer token. Called with `fresh: false` for the
/// first request, and with `fresh: true` when the server refused the last
/// one (401), so the source signs in again rather than answer from its own
/// cache. Null means no token (a server with authentication off). In Scarab
/// this is the signed-in person's main-server token (fhirant
/// `MainServerSync.access`, five-minute tokens).
typedef TokenSource = Future<String?> Function({required bool fresh});

/// One answer's reading of the server's clock (F01-STEP3-PLAN.md, "Purge
/// time follows the server's clock").
class ClockReading {
  /// A reading.
  const ClockReading({
    required this.date,
    required this.roundTrip,
    required this.uptime,
    required this.phone,
  });

  /// The answer's HTTP Date header: the server's time when it answered, cut
  /// to whole seconds (RFC 9110 section 6.6.1).
  final DateTime date;

  /// How long the request took, on the phone's time since boot.
  final Duration roundTrip;

  /// The phone's time since boot when the answer arrived.
  final Duration uptime;

  /// The phone's own clock when the answer arrived.
  final DateTime phone;
}

/// What the server answered to a send.
typedef SendAnswer = ({String id, DateTime? stored, DateTime? date});

/// One phone's view of the group's server.
///
/// Every call is one FHIR request. Nothing here reads a payload.
class Mailbox {
  /// A mailbox on [base] (the server root, e.g. `http://10.42.0.1:8080`),
  /// signed in with a fixed [token], or with tokens from [tokens], asked
  /// again once whenever the server refuses one. Give at most one; neither
  /// means a server with authentication off.
  Mailbox({
    required Uri base,
    String? token,
    TokenSource? tokens,
    http.Client? client,
    this.connectSocket,
    this.requestTimeout = const Duration(seconds: 30),
    Duration Function()? uptime,
    this.onReading,
    DateTime Function()? phoneClock,
  }) : assert(token == null || tokens == null, 'give token or tokens'),
       base = _bare(base),
       _fixed = token,
       _tokens = tokens,
       _client = _Patient(client ?? http.Client(), requestTimeout),
       _uptime = uptime ?? _stopwatchSince(),
       _phoneClock = phoneClock ?? (() => DateTime.now().toUtc());

  /// The time since boot the round trips are timed on. A phone hands in
  /// Android's `SystemClock.elapsedRealtime`, which counts sleep. The
  /// default, for the lab and tests, is a Stopwatch, which does not
  /// (CLOCK_MONOTONIC, F01-STEP3-PLAN.md).
  final Duration Function() _uptime;
  final DateTime Function() _phoneClock;

  /// The time since boot the round trips are timed on (see above), for the
  /// client's clock, which must use the same one.
  Duration Function() get uptime => _uptime;

  /// The phone's own clock, as readings record it.
  DateTime Function() get phoneClock => _phoneClock;

  /// Called with every answer that carries a Date header. The client sets
  /// it at start to keep its clock (ServerClock).
  void Function(ClockReading reading)? onReading;

  static Duration Function() _stopwatchSince() {
    final w = Stopwatch()..start();
    return () => w.elapsed;
  }

  /// The Date header of [r], or null if it has none or cannot be read.
  static DateTime? dateOf(http.BaseResponse r) =>
      parseHttpDate(r.headers['date']);

  /// How long one request may take before it counts as failed. A dead link
  /// otherwise holds a request open for the socket's own timeout, which on a
  /// phone can be minutes. A timeout surfaces as a [MailboxError].
  final Duration requestTimeout;

  /// The server root, without a slash at its end (R4B http.html 3.1.0.1.2,
  /// read: the base has none). Typed with one, every request was answered
  /// 404 (sixty-first fresh review 2027-01-01, measured).
  final Uri base;

  static Uri _bare(Uri base) =>
      base.replace(path: base.path.replaceFirst(RegExp(r'/+$'), ''));

  final String? _fixed;
  final TokenSource? _tokens;

  /// Opens the wake-up websocket; null uses the platform's trust store. A
  /// phone talking to a main server known by its pinned certificate passes
  /// one built on the pinned client, as it passes [client] for HTTP.
  final SocketConnector? connectSocket;
  final _Patient _client;
  String? _device;

  /// The Device ids this phone had before [device], what was sent to them
  /// collected too: a Device can be deleted on the server and the phone
  /// registered again under a new id, and what was waiting for the old one,
  /// or on its way to it, was never collected and nobody was told (R3,
  /// forty-first fresh review 2026-12-31, measured).
  final Set<String> formerDevices = {};

  /// This phone as the recipient of a search: any of its Device ids (FHIR
  /// R4B search.html, a comma is OR).
  String get _me =>
      [device, ...formerDevices].map((d) => 'Device/$d').join(',');

  /// This phone's Device id on the server, once [register] has run.
  String get device {
    final d = _device;
    if (d == null) {
      throw const MailboxError('register() first');
    }
    return d;
  }

  /// The authorization headers for one request. The source is asked every
  /// time, not cached here: it keeps its own token while it is good, renews
  /// it before it runs out, and refuses once the person has signed out
  /// (fhirant `_personToken`). A [TokenRefused] from it is a
  /// [MailboxSignInError]; anything else it throws is a plain
  /// [MailboxError], an outage.
  Future<Map<String, String>> _auth({required bool fresh}) async {
    final source = _tokens;
    final String? t;
    if (source == null) {
      t = _fixed;
    } else {
      try {
        t = await source(fresh: fresh).timeout(_client.left);
      } on TokenRefused catch (e) {
        throw MailboxSignInError(e);
      } catch (e) {
        // A timeout, a dead link, a captive portal's page, a server error:
        // an outage, whatever its type, unless the source said refused.
        throw MailboxError('token request failed: $e');
      }
    }
    return {if (t != null) 'Authorization': 'Bearer $t'};
  }

  /// Registers this phone as a Device named [deviceName] carrying its
  /// public signing key, or finds the one already there. Returns the id.
  Future<String> register({
    required String deviceName,
    required Uint8List publicKey,
  }) async {
    final device = Device(
      identifier: [
        Identifier(
          system: FhirUri(deviceNameSystem),
          value: FhirString(_nameValue(deviceName)),
        ),
        Identifier(
          system: FhirUri(signingKeySystem),
          value: FhirString(base64Url.encode(publicKey)),
        ),
      ],
      status: FHIRDeviceStatus.active,
      deviceName: [
        if (deviceName.isNotEmpty)
          DeviceDeviceName(
            name: FhirString(deviceName),
            type: DeviceNameType.userFriendlyName,
          ),
      ],
    );
    final r = await _send(
      (h) => FhirCreateRequest(
        base: base,
        resourceType: 'Device',
        resource: device.toJsonString(),
        headers: {
          ...h,
          // "what would be in the URL following the ?" (FHIR R4B http.html,
          // create), so percent-encoded as a URL is.
          'If-None-Exist':
              'identifier='
              '${Uri.encodeComponent(_named(deviceName))}',
        },
        client: _client,
      ).sendRequest(),
    );
    if (r.statusCode == 412) {
      // More than one of this name (FHIR R4B http.html, conditional create).
      // With this phone's own key, each is this phone (two servers' records
      // merged, a copy): the oldest is taken, as [findDevice] does, and what
      // is sent to another is read too (J3, fifty-ninth fresh review
      // 2027-01-01, measured: never registered again).
      final mine = await devicesNamed(deviceName, publicKey);
      if (mine.isNotEmpty) {
        formerDevices.addAll(mine.skip(1));
        return _device = mine.first;
      }
    }
    try {
      _check(r, [200, 201]);
    } on MailboxError {
      if (r.statusCode == 401 || r.statusCode == 429) {
        rethrow;
      }
      // A server that takes no writes, its disk full, may hold this phone's
      // Device and let it read: an app started then showed nothing of what
      // waited (F5, seventieth fresh review 2027-01-02, measured).
      var mine = const <String>[];
      try {
        mine = await devicesNamed(deviceName, publicKey);
      } on MailboxError {
        // The first answer is the one to tell.
      }
      if (mine.isEmpty) {
        rethrow;
      }
      formerDevices.addAll(mine.skip(1));
      return _device = mine.first;
    }
    return _device = _idOf(r);
  }

  /// The Devices named [deviceName] that list [publicKey], oldest first.
  Future<List<String>> devicesNamed(
    String deviceName,
    Uint8List publicKey,
  ) async {
    // Every page: of three to a page, this phone's own was on none it saw
    // (D3, sixty-third fresh review 2027-01-01, measured).
    final found = <Device>[];
    for (var i = 0; i < _mostEmpty; i++) {
      final page = await _page<Device>('Device', {
        'identifier': _named(deviceName),
        '_sort': '_lastUpdated',
        '_count': '100',
        if (found.isNotEmpty) '_offset': '${found.length}',
      });
      found.addAll(page.found);
      if (page.next == null || page.found.isEmpty) {
        break;
      }
    }
    final key = base64Url.encode(publicKey);
    final mine = {
      for (final d in found)
        if (d.id?.valueString case final String id
            when (d.identifier ?? const <Identifier>[]).any(
              (i) =>
                  i.system?.valueString == signingKeySystem &&
                  i.value?.valueString == key,
            ))
          id,
    }.toList();
    deviceCopies = mine.isEmpty ? 0 : mine.length - 1;
    return mine;
  }

  /// How many Devices beside this phone's own had its name and key when last
  /// asked ([devicesNamed]).
  int deviceCopies = 0;

  /// The token search value for [deviceName].
  static String _named(String deviceName) =>
      '$deviceNameSystem|${_nameValue(deviceName)}';

  /// [deviceName] as its Device's identifier. One a search value cannot
  /// carry as it is goes as base64url with `b64.` before it: one holding a
  /// character that hl7.org/fhir/R4B/search.html (read) has escaped, since
  /// fhir_db 0.16.8 leaves the escape on a token's code, and one that is
  /// empty or has a blank at either end, which a server may take off
  /// for comparing (hl7.fhir.r4b.core 4.3.0, the comment on Identifier.value
  /// in StructureDefinition-Identifier.json, read). Sent as they were,
  /// a phone was given the Device of another whose name differed by a
  /// comma or a blank and took its messages off the server, and one with a
  /// dollar sign was never found (H1, H2, forty-third fresh review
  /// 2026-12-31; D1 to D4, forty-fourth, measured).
  static String _nameValue(String deviceName) =>
      deviceName.isEmpty ||
          deviceName.trim() != deviceName ||
          deviceName.startsWith('b64.') ||
          deviceName.contains(RegExp(r'[\\$,|]'))
      ? 'b64.${base64Url.encode(utf8.encode(deviceName))}'
      : deviceName;

  /// The Device id for [deviceName], or null if it is not registered.
  Future<String?> findDevice(String deviceName) async {
    final page = await _page<Device>('Device', {
      'identifier': _named(deviceName),
      // The oldest, as [register] takes where there are several.
      '_sort': '_lastUpdated',
      '_count': '1',
    });
    return page.found.firstOrNull?.id?.valueString;
  }

  static final _fhirId = RegExp(r'^[A-Za-z0-9\-.]{1,64}$');

  /// The public signing key of Device [deviceId], from its identifier;
  /// null if it lists none or the server holds no such Device. One
  /// listed that is not base64url is a [KeyUnreadable].
  Future<Uint8List?> signingKeyOf(String deviceId) async {
    // A sender is whatever its writer wrote. One that is no id (FHIR R4B
    // datatypes.html, id: letters, digits, '-' and '.', at most 64) names
    // no Device; asked for, the server answers 400 or "Route not found",
    // no word on a Device, and a welcome from one stopped every collect
    // for good (E1, fortieth fresh review 2026-12-31, measured).
    if (!_fhirId.hasMatch(deviceId) || deviceId == '.' || deviceId == '..') {
      return null;
    }
    final r = await _send(
      (h) => _client.get(_uri('Device/$deviceId'), headers: h),
    );
    // The server's own word that it holds no such Device (FHIR R4B
    // http.html, read: 404 for one unknown, 410 for one deleted) is an
    // answer, not a failed link: thrown like one, a welcome naming such a
    // sender stopped every collect for good, and an unchecked join from
    // one stopped every open too (D1, D2, D3, thirty-seventh fresh review
    // 2026-12-30, measured). Only from the server: a portal's 404 page is
    // still a failed link.
    if ((r.statusCode == 404 || r.statusCode == 410) && _fromServer(r)) {
      return null;
    }
    _check(r, [200]);
    return _keyIn(_read(r, Device.fromJsonString), deviceId);
  }

  /// Whether the server still holds this phone's Device: false only on its
  /// own word that it does not.
  Future<bool> deviceHeld() async => await _held('Device/$device') != null;

  /// Whether the server still holds Subscription [id] and sends by it: false
  /// only on its own word, and for one it has turned `off` (FHIR R4B
  /// subscription-status: after too many errors, or once expired).
  Future<bool> subscriptionWorks(String id) async {
    final r = await _held('Subscription/$id');
    return r != null &&
        _read(r, Subscription.fromJsonString).status.valueString != 'off';
  }

  /// The server's answer for [what]; null if it says it holds none.
  Future<http.Response?> _held(String what) async {
    final r = await _send((h) => _client.get(_uri(what), headers: h));
    if ((r.statusCode == 404 || r.statusCode == 410) && _fromServer(r)) {
      return null;
    }
    _check(r, [200]);
    return r;
  }

  /// The public signing key Device [deviceId] listed before it was removed
  /// from the server, from its history (FHIR R4B http.html, history); null
  /// if the server has no such Device in its history either.
  Future<Uint8List?> removedKeyOf(String deviceId) async {
    if (!_fhirId.hasMatch(deviceId) || deviceId == '.' || deviceId == '..') {
      return null;
    }
    final r = await _send(
      (h) => _client.get(_uri('Device/$deviceId/_history'), headers: h),
    );
    if ((r.statusCode == 404 || r.statusCode == 410) && _fromServer(r)) {
      return null;
    }
    _check(r, [200]);
    final versions = _read(r, Bundle.fromJsonString);
    for (final e in versions.entry ?? const <BundleEntry>[]) {
      final d = e.resource;
      if (d is Device) {
        final key = _keyIn(d, deviceId);
        if (key != null) {
          return key;
        }
      }
    }
    return null;
  }

  static Uint8List? _keyIn(Device d, String deviceId) {
    for (final i in d.identifier ?? const <Identifier>[]) {
      if (i.system?.valueString == signingKeySystem &&
          i.value?.valueString != null) {
        try {
          return base64Url.decode(i.value!.valueString!);
        } on FormatException catch (e) {
          // The server's answer, not a failed link, so of its own kind:
          // told apart, a caller can refuse what such a Device sent and
          // go on (N1, N2, thirty-eighth fresh review 2026-12-30).
          throw KeyUnreadable('Device/$deviceId signing key unreadable: $e');
        }
      }
    }
    return null;
  }

  /// Publishes [keyPackages] for other phones to take, one resource each.
  Future<void> publishKeyPackages(List<Uint8List> keyPackages) async {
    for (final kp in keyPackages) {
      await _create(
        _communication(label: Label.keyPackage, payloads: [(mlsMediaType, kp)]),
      );
    }
  }

  /// Takes one of [deviceId]'s key packages, removing it from the server so
  /// nobody else can. Null when the stock is empty. Two takers racing for the
  /// same one are settled by the delete: the loser's delete finds nothing and
  /// moves to the next.
  ///
  /// Only one [isTheirs] says is that phone's own: a Communication's sender
  /// is what its writer wrote. Others are left and looked past.
  Future<Uint8List?> takeKeyPackage(
    String deviceId, {
    bool Function(Uint8List keyPackage)? isTheirs,
  }) async {
    final seen = <String>{};
    MailboxError? refused;
    var looked = 0;
    var fresh = false;
    for (var pages = 0; pages < 50; pages++) {
      final page = await _page<Communication>('Communication', {
        'sender': 'Device/$deviceId',
        'category': '$labelSystem|${Label.keyPackage.code}',
        // The newest: the oldest is the first to pass its lifetime, and five
        // such in front of five good ones were five taps on Start chat that
        // failed (S3, forty-fifth fresh review 2026-12-31, measured).
        '_sort': '-_lastUpdated',
        '_count': '20',
        if (looked > 0) '_offset': '$looked',
      });
      for (final c in page.found) {
        final id = c.id?.valueString;
        if (id == null || !seen.add(id)) {
          continue;
        }
        fresh = true;
        if (isTheirs != null) {
          final bool theirs;
          try {
            theirs = isTheirs(_firstPayload(c));
          } on MailboxError {
            // Not readable: nobody's.
            continue;
          }
          if (!theirs) {
            continue;
          }
        }
        final r = await _send(
          (h) => FhirDeleteRequest(
            base: base,
            resourceType: 'Communication',
            id: id,
            headers: h,
            client: _client,
          ).sendRequest(),
        );
        if (r.statusCode == 200 || r.statusCode == 204) {
          return _firstPayload(c);
        }
        try {
          // Gone: another took it.
          _check(r, [404, 410]);
        } on MailboxError catch (e) {
          // Another may still be given. If none is, the server's reason is
          // told, not that the stock is empty (F2, fifty-ninth fresh review
          // 2027-01-01, measured).
          refused = e;
        }
      }
      // Not by its length: a server may give fewer than asked (R4B
      // search.html 3.1.1.5.3, read).
      if (page.next != null) {
        looked += page.found.length;
        continue;
      }
      if (looked == 0 || !fresh) {
        break;
      }
      // From the start, until nothing new is there: one taken between two
      // pages moves another onto the page already read (P5, sixty-fourth
      // fresh review 2027-01-02, measured: his only one was missed).
      looked = 0;
      fresh = false;
    }
    // Only now: thrown at the end of its page, a good one on the next was
    // never looked at (T2, sixty-fifth fresh review 2027-01-02, measured).
    if (refused != null) {
      throw refused;
    }
    return null;
  }

  /// Sends [bytes] labelled [label] to Device [to]. Returns the server id.
  ///
  /// With [uploadKey], sending the same blob again keeps one copy: the
  /// Communication carries `<uploadKey>:<to>` under [uploadSystem] and the
  /// create is conditional on it (R4 http.html "cond-create"; fhirant answers
  /// 200 with the stored one). A send whose answer was lost (text24a: the
  /// first try timed out after reaching the server, the retry made a second
  /// copy) can then be repeated safely.
  Future<String> send({
    required String to,
    required Label label,
    required Uint8List bytes,
    String? uploadKey,
  }) async => (await sendAnswer(
    to: to,
    label: label,
    bytes: bytes,
    uploadKey: uploadKey,
  )).id;

  /// [send], answering also the time the server stored the blob
  /// (`meta.lastUpdated` of the copy it holds; with [uploadKey], of the
  /// first copy) and the answer's Date (F01-STEP3-PLAN.md, "Sent").
  Future<SendAnswer> sendAnswer({
    required String to,
    required Label label,
    required Uint8List bytes,
    String? uploadKey,
  }) async {
    if (uploadKey == null) {
      return _createAnswer(
        _communication(
          label: label,
          recipients: [to],
          payloads: [(mlsMediaType, bytes)],
        ),
      );
    }
    final key = '$uploadKey:$to';
    final c = _communication(
      label: label,
      recipients: [to],
      payloads: [(mlsMediaType, bytes)],
      identifier: Identifier(
        system: FhirUri(uploadSystem),
        value: FhirString(key),
      ),
    );
    final r = await _send(
      (h) => FhirCreateRequest(
        base: base,
        resourceType: 'Communication',
        resource: c.toJsonString(),
        headers: {
          ...h,
          'If-None-Exist': 'identifier=$uploadSystem|$key',
        },
        client: _client,
      ).sendRequest(),
    );
    if (r.statusCode == 412) {
      // The server holds more than one of it (FHIR R4B http.html, conditional
      // create), so it has it: the first is the answer. Refused each time, an
      // invitation stopped all that was written after it (U1, sixtieth fresh
      // review 2027-01-01, measured).
      final held = await _page<Communication>('Communication', {
        'identifier': '$uploadSystem|$key',
        '_sort': '_lastUpdated',
        '_count': '1',
      });
      final first = held.found.firstOrNull;
      final id = first?.id?.valueString;
      if (id != null) {
        return (
          id: id,
          stored: DateTime.tryParse(
            first?.meta?.lastUpdated?.valueString ?? '',
          )?.toUtc(),
          date: held.date,
        );
      }
    }
    _check(r, [200, 201]);
    return _answerOf(r);
  }

  /// Offers a commit that would move [conversation] to [epoch], with the
  /// snapshot (the GroupInfo, which holds the key tree and the epoch's
  /// confirmation tag) beside it, addressed to every member
  /// in [to]. Returns true if the server took it, false if another phone's
  /// commit for that epoch was there first (the server keeps the first:
  /// conditional create on the commit identifier, R4 http.html "cond-create",
  /// fhirant `resource_handler.dart` read 2026-10-06).
  Future<bool> sendCommit({
    required List<String> to,
    required Uint8List conversation,
    required BigInt epoch,
    required Uint8List commit,
    required Uint8List groupInfo,
  }) async {
    final key = '${conversationKey(conversation)}:$epoch';
    final c = _communication(
      label: Label.commit,
      recipients: to,
      payloads: [
        (mlsMediaType, commit),
        (mlsMediaType, groupInfo),
      ],
      identifier: Identifier(
        system: FhirUri(commitSystem),
        value: FhirString(key),
      ),
    );
    final r = await _send(
      (h) => FhirCreateRequest(
        base: base,
        resourceType: 'Communication',
        resource: c.toJsonString(),
        headers: {
          ...h,
          'If-None-Exist': 'identifier=$commitSystem|$key',
        },
        client: _client,
      ).sendRequest(),
    );
    _check(r, [200, 201]);
    return r.statusCode == 201;
  }

  /// The commit that moves [conversation] from [epoch] to the next, or null
  /// if the conversation has not moved past [epoch]. A phone walks forward
  /// from its own epoch; the last envelope's `extra` is the snapshot to
  /// rejoin from if it is out of step.
  Future<Envelope?> commitAfter(Uint8List conversation, BigInt epoch) async {
    final key = '${conversationKey(conversation)}:${epoch + BigInt.one}';
    // The first the server took is the one (RFC 9420 section 14: the
    // application's rule for which of several commits in an epoch is
    // canonical; here the server's first, as sendCommit's conditional
    // create keeps for honest phones). Anyone can still post another under
    // the same identifier without the condition, and unsorted the search
    // answered either (twenty-sixth fresh review 2026-12-28, measured:
    // the forgery came first in 3 of 5 runs and split the members).
    final page = await _page<Communication>('Communication', {
      'identifier': '$commitSystem|$key',
      '_sort': '_lastUpdated',
      '_count': '1',
    });
    final c = page.found.firstOrNull;
    return c == null ? null : _envelope(c);
  }

  /// The server's ids of the commit that moved [conversation] to [epoch] and
  /// of the one that moves it on, each null if it holds none: one small
  /// answer, without the commits. By the same rule as [commitAfter].
  Future<({String? into, String? after})> commitIds(
    Uint8List conversation,
    BigInt epoch,
  ) async {
    final k = conversationKey(conversation);
    final into = '$k:$epoch';
    final after = '$k:${epoch + BigInt.one}';
    const most = 10;
    final page = await _page<Communication>('Communication', {
      'identifier': '$commitSystem|$into,$commitSystem|$after',
      '_sort': '_lastUpdated',
      '_count': '$most',
      '_elements': 'identifier',
    });
    final ids = <String?, String?>{};
    for (final c in page.found) {
      for (final i in c.identifier ?? const <Identifier>[]) {
        ids.putIfAbsent(i.value?.valueString, () => c.id?.valueString);
      }
    }
    if (page.found.length >= most || page.next != null) {
      // Others posted under one of the two may have kept the other out. A
      // server may give fewer than asked, so the link is looked at too (N5,
      // sixty-third fresh review 2027-01-01, measured: a message stood as
      // sent and could not be read).
      return (
        into: (await commitAfter(conversation, epoch - BigInt.one))?.id,
        after: (await commitAfter(conversation, epoch))?.id,
      );
    }
    return (into: ids[into], after: ids[after]);
  }

  /// Which of the commits that moved [conversation] to each of [epochs] the
  /// server shows it holds: one small answer, as [commitIds]. One left out
  /// may be there all the same, kept out by others posted under the same
  /// identifiers: ask for it by itself ([commitAfter]) before taking it for
  /// gone.
  Future<Set<BigInt>> commitsHeld(
    Uint8List conversation,
    Iterable<BigInt> epochs,
  ) async {
    final k = conversationKey(conversation);
    final asked = {for (final e in epochs) '$k:$e': e};
    if (asked.isEmpty) {
      return {};
    }
    final page = await _page<Communication>('Communication', {
      'identifier': [for (final i in asked.keys) '$commitSystem|$i'].join(','),
      '_sort': '_lastUpdated',
      '_count': '100',
      '_elements': 'identifier',
    });
    return {
      for (final c in page.found)
        for (final i in c.identifier ?? const <Identifier>[])
          ?asked[i.value?.valueString],
    };
  }

  /// Everything addressed to this phone that is not a commit, at most
  /// [count] of them, by stored millisecond (fhirant lists blobs within one
  /// millisecond by id, so not oldest first there: order by
  /// [Envelope.stored]). Call [acknowledge] on each once it is safely
  /// stored. One page of [collectPage].
  Future<List<Envelope>> collect({int count = 100}) async =>
      (await collectPage(count: count)).envelopes;

  /// One page of what [collect] returns: at most [count] (the server may
  /// return fewer; fhirant at most 500), with [since] only blobs the server
  /// wrote at or after that instant (`_lastUpdated=ge`), skipping [offset]
  /// of them; [more] is whether the server's answer had a `next` link (R4B
  /// http.html 3.1.0.14, Paging), which a short page does not settle. That
  /// section has a client follow the server's links; this one builds its
  /// own (`since`, `_offset`), which fhirant's `next` (offset plus count,
  /// same query) matches.
  ///
  /// A reader wanting more than one page passes the last one's
  /// [Envelope.stored] as [since], and drops the ids it already has: the
  /// next page starts from a time, not a position, so a blob deleted
  /// meanwhile cannot shift it past one not yet read (third review of the
  /// drain: paging by `_offset`, two were lost). fhirant reports
  /// microseconds and keeps milliseconds; measured 2026-12-13, its `ge`
  /// with the reported value still returns the blob it came from. [offset]
  /// is for more blobs in one millisecond than a page holds, where a time
  /// cannot move on.
  Future<({List<Envelope> envelopes, bool more, DateTime? date})> collectPage({
    int count = 100,
    String? since,
    int offset = 0,
  }) async {
    final first = since == null && offset == 0;
    final page = await _page<Communication>(
      'Communication',
      {
        'recipient': _me,
        'status': 'in-progress',
        'category': _collectable,
        '_sort': '_lastUpdated',
        '_count': '$count',
        if (since != null) '_lastUpdated': 'ge$since',
        if (offset > 0) '_offset': '$offset',
      },
      // Nothing was read yet: said, not taken for nothing waiting.
      orFail: first,
    );
    return (
      envelopes: [for (final c in page.found) _envelope(c)],
      more: page.next != null,
      date: page.date,
    );
  }

  /// The pages with nothing in them that [_page] looks past.
  static const _mostEmpty = 50;

  /// One page of a search for [T]s and the `next` link it came with.
  ///
  /// A page with none of them that has a `next` link, empty or holding only
  /// what the server has to say (a search entry of mode `outcome`), is not
  /// the end: the link is followed (P1, fifty-ninth fresh review, and P1,
  /// sixtieth, 2027-01-01, measured: nothing was read; N2, sixty-third,
  /// measured: key packages without end). Not one that leads to another
  /// server, as a server behind a proxy may give: that page comes as it is.
  /// After [_mostEmpty] of those it is the end, with no link given (N1,
  /// sixty-third, measured: a collect that never ended). With [orFail] both
  /// are a [MailboxError].
  Future<({List<T> found, String? next, DateTime? date})>
  _page<T extends Resource>(
    String type,
    Map<String, String> params, {
    bool orFail = false,
  }) async {
    var uri = _uri(type, params);
    for (var empty = 0; ; empty++) {
      final r = await _send((h) => _client.get(uri, headers: h));
      _check(r, [200]);
      final bundle = _read(r, Bundle.fromJsonString);
      final found = [
        for (final e in bundle.entry ?? const <BundleEntry>[])
          if (e.resource case final T t) t,
      ];
      final link = _nextOf(bundle);
      if (found.isNotEmpty || link == null) {
        return (found: found, next: link, date: dateOf(r));
      }
      // Under the base's own path, which [base] ends without a slash.
      final next = Uri.parse('$base/').resolve(link);
      // The sign-in token goes with the request.
      // One that is no web address has no origin to compare (P3, sixty-fourth
      // fresh review 2027-01-02, measured: a StateError, and the message was
      // not tried again).
      final elsewhere =
          !(next.isScheme('http') || next.isScheme('https')) ||
          next.origin != base.origin;
      if (empty >= _mostEmpty || elsewhere) {
        if (orFail) {
          throw MailboxError('no page to go on from after an empty one: $next');
        }
        return (
          found: found,
          next: elsewhere ? link : null,
          date: dateOf(r),
        );
      }
      uri = next;
    }
  }

  /// The `next` link of [bundle], if it has one.
  static String? _nextOf(Bundle bundle) {
    for (final l in bundle.link ?? const <BundleLink>[]) {
      if (l.relation.valueString == 'next') {
        return l.url.valueString ?? '';
      }
    }
    return null;
  }

  /// Deletes a collected blob so the server keeps nothing (D8).
  Future<void> acknowledge(String id) async {
    final r = await _send(
      (h) => FhirDeleteRequest(
        base: base,
        resourceType: 'Communication',
        id: id,
        headers: h,
        client: _client,
      ).sendRequest(),
    );
    _check(r, [200, 204, 404, 410]);
  }

  /// How many collectable blobs (not commits) the server still holds for
  /// this phone.
  Future<int> pending() async {
    final bundle = await _search('Communication', {
      'recipient': _me,
      'category': _collectable,
      '_summary': 'count',
    });
    return bundle.total?.valueInt ?? 0;
  }

  /// How many key packages the server holds for others to take to reach
  /// this phone.
  Future<int> keyPackagesHeld() async {
    final bundle = await _search('Communication', {
      'sender': 'Device/$device',
      'category': '$labelSystem|${Label.keyPackage.code}',
      '_summary': 'count',
    });
    return bundle.total?.valueInt ?? 0;
  }

  /// The key packages the server holds for others to take to reach this
  /// phone.
  Future<List<Envelope>> ownKeyPackages() =>
      _sentBy('Device/$device', Label.keyPackage);

  /// Messages this phone sent, under any of its Device ids, that their
  /// recipients have not collected.
  Future<List<Envelope>> uncollected() => _sentBy(_me, Label.message);

  static bool _sameMillisecond(String a, String b) =>
      DateTime.parse(a).millisecondsSinceEpoch ==
      DateTime.parse(b).millisecondsSinceEpoch;

  /// Every blob labelled [label] the server holds from [sender], oldest
  /// first. Each page starts at the time the last one ended, as
  /// [collectPage]'s do: by offset alone, blobs collected between two pages
  /// moved later ones past unread (G5, forty-fifth fresh review 2026-12-31,
  /// measured).
  Future<List<Envelope>> _sentBy(String sender, Label label) async {
    const most = 100;
    final found = <String, Envelope>{};
    String? since;
    var offset = 0;
    while (true) {
      final page = await _page<Communication>('Communication', {
        'sender': sender,
        'category': '$labelSystem|${label.code}',
        '_sort': '_lastUpdated',
        '_count': '$most',
        if (since != null) '_lastUpdated': 'ge$since',
        if (offset > 0) '_offset': '$offset',
      });
      final got = [for (final c in page.found) _envelope(c)];
      for (final e in got) {
        found[e.id] = e;
      }
      // Not by its length: a server may give fewer than asked (R4B
      // search.html 3.1.1.5.3, read), and a phone that took three of its key
      // packages for all of them made more at each look (T1, sixty-second
      // fresh review 2027-01-01, measured).
      // A full one is not taken for the last either, link or none.
      if (got.isEmpty || (page.next == null && got.length < most)) {
        return found.values.toList();
      }
      final last = got.last.stored;
      // By the millisecond, which is what the server keeps and pages by: by
      // the whole time, two full pages of one millisecond were read by turns
      // for good (P3, fifty-ninth fresh review 2027-01-01, measured).
      if (last == null || (since != null && _sameMillisecond(last, since))) {
        offset += got.length;
      } else {
        since = last;
        offset = 0;
      }
    }
  }

  /// Opens the wake-up connection: a Subscription on everything addressed to
  /// this phone, bound over the server's websocket. [made] is told its id
  /// before it is bound: a link that goes then leaves it on the server.
  Future<Wakeup> wakeups({void Function(String id)? made}) async {
    final sub = Subscription(
      status: SubscriptionStatusCodes.requested,
      reason: FhirString('tremulator wake-up for Device/$device'),
      criteria: FhirString(
        'Communication?recipient=$_me&status=in-progress',
      ),
      channel: const SubscriptionChannel(
        type: SubscriptionChannelType.websocket,
      ),
    );
    final id = await _create(sub);
    made?.call(id);
    final socket = base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}/ws',
    );
    try {
      return await Wakeup.bind(
        socket: socket,
        subscriptionId: id,
        headers: await _auth(fresh: false),
        connect: connectSocket,
      );
    } on Object catch (e) {
      // One type for callers, as for every request (a socket failure came
      // back as WebSocketChannelException or TimeoutException; eighteenth
      // fresh review 2026-12-28, measured), and no Subscription left on the
      // server for a socket that never bound.
      await endSubscription(id);
      if (e is MailboxError) {
        rethrow;
      }
      throw MailboxError('wake-up socket failed: $e');
    }
  }

  /// Closes [wakeup] and removes its Subscription from the server, so
  /// reconnecting leaves none behind. A failed removal is left: the
  /// server's Subscription has no socket bound and pings nobody. Whether it
  /// is gone.
  Future<bool> endWakeups(Wakeup wakeup) async {
    await wakeup.close();
    return endSubscription(wakeup.subscriptionId);
  }

  /// Removes Subscription [id], of a connection there is no more, from the
  /// server: whether it is gone. Never throws a [MailboxError].
  Future<bool> endSubscription(String id) async {
    try {
      final r = await _send(
        (h) => FhirDeleteRequest(
          base: base,
          resourceType: 'Subscription',
          id: id,
          headers: h,
          client: _client,
        ).sendRequest(),
      );
      return const [200, 204, 404, 410].contains(r.statusCode);
    } on MailboxError {
      // Left on the server; see [endWakeups].
      return false;
    }
  }

  /// Every request has until [requestTimeout] from now, in all, and none
  /// goes after that: for a client about to close.
  void hurry() => _client.hurry();

  /// Releases the HTTP client.
  void close() => _client.close();

  // ---- private ------------------------------------------------------------

  /// Runs one request under [requestTimeout]. A timeout, a refused or
  /// dropped connection, or any other transport failure comes back as a
  /// [MailboxError], so callers catch one type. run4 P4: a bare
  /// TimeoutException escaped through the wake-up handler and killed the
  /// client.
  ///
  /// [request] builds the request from the authorization headers, so that
  /// when a token source's token is refused (401) the token is fetched again
  /// and the request sent once more. Only once: a second refusal is returned
  /// to the caller, which reports it.
  Future<http.Response> _send(
    Future<http.Response> Function(Map<String, String> auth) request,
  ) async {
    try {
      final auth = await _auth(fresh: false);
      final first = await _timed(() => request(auth));
      if (first.statusCode != 401 || _tokens == null) {
        return first;
      }
      final again = await _auth(fresh: true);
      return await _timed(() => request(again));
    } on MailboxError {
      rethrow;
    } catch (e) {
      throw MailboxError('request failed: $e');
    }
  }

  /// Sends one request under [requestTimeout], timing it on [_uptime] and
  /// passing the answer's clock reading to [onReading].
  Future<http.Response> _timed(Future<http.Response> Function() send) async {
    final start = _uptime();
    // Its time limit is the client's ([_Patient]).
    final r = await send();
    final end = _uptime();
    // Only a FHIR server's answer is read: a hotel or airport sign-in page
    // answers 200 with HTML, and its Date moved the clock the purge runs
    // on, deleting messages early; its 200 also passed for a taken key
    // package and a lost commit race (eighteenth fresh review 2026-12-28,
    // measured). R4B http.html: a FHIR server's JSON is
    // application/fhir+json (application/json also read); fhirant sends
    // that on every answer but a bodiless 204 (measured 2026-12-28, 1,149
    // answers in epoch_test and ticks_test).
    final fromServer = _fromServer(r);
    if (!fromServer && r.statusCode >= 200 && r.statusCode < 300) {
      final start = r.body.length > 80 ? r.body.substring(0, 80) : r.body;
      throw MailboxError(
        '${r.request?.method} ${r.request?.url}: ${r.statusCode} is not a '
        'FHIR server answer (${r.headers['content-type']}): $start',
      );
    }
    final date = fromServer ? dateOf(r) : null;
    final listener = onReading;
    if (date != null && listener != null) {
      listener(
        ClockReading(
          date: date,
          roundTrip: end - start,
          uptime: end,
          phone: _phoneClock(),
        ),
      );
    }
    return r;
  }

  static final String _collectable = [
    for (final l in Label.values)
      if (l != Label.commit) '$labelSystem|${l.code}',
  ].join(',');

  Communication _communication({
    required Label label,
    required List<(String, Uint8List)> payloads,
    List<String> recipients = const [],
    Identifier? identifier,
  }) => Communication(
    status: EventStatus.inProgress,
    category: [
      CodeableConcept(
        coding: [
          Coding(system: FhirUri(labelSystem), code: FhirCode(label.code)),
        ],
      ),
    ],
    identifier: identifier == null ? null : [identifier],
    sender: Reference(reference: FhirString('Device/$device')),
    recipient: recipients.isEmpty
        ? null
        : [
            for (final r in recipients)
              Reference(reference: FhirString('Device/$r')),
          ],
    sent: FhirDateTime.fromDateTime(DateTime.now().toUtc()),
    payload: [
      for (final (type, bytes) in payloads)
        CommunicationPayload(
          contentX: Attachment(
            contentType: FhirCode(type),
            data: FhirBase64Binary(base64.encode(bytes)),
          ),
        ),
    ],
  );

  Envelope _envelope(Communication c) {
    final payloads = [
      for (final p in c.payload ?? const <CommunicationPayload>[])
        if (p.contentX case final Attachment a) _bytesOf(a),
    ];
    final code =
        c.category?.firstOrNull?.coding?.firstOrNull?.code?.valueString;
    return Envelope(
      id: c.id?.valueString ?? '',
      label: Label.fromCode(code) ?? Label.message,
      bytes: payloads.isEmpty ? Uint8List(0) : payloads.first,
      extra: payloads.length > 1 ? payloads.sublist(1) : const <Uint8List>[],
      from: c.sender?.reference?.valueString?.replaceFirst('Device/', ''),
      sent: c.sent?.valueString,
      stored: c.meta?.lastUpdated?.valueString,
    );
  }

  Uint8List _firstPayload(Communication c) {
    final p = c.payload?.firstOrNull?.contentX;
    return p is Attachment ? _bytesOf(p) : Uint8List(0);
  }

  /// The bytes of [a]'s data. FHIR base64Binary allows whitespace (R4B
  /// StructureDefinition-base64Binary.json, base64Binary.value regex
  /// `(\s*([0-9a-zA-Z\+/=]){4}\s*)+`, read 2026-12-28),
  /// and fhir_r4 0.19.1 keeps it in the value while its `object` getter
  /// refuses it: a payload line-wrapped by anyone who could post one threw a
  /// FormatException past every catch and stopped the phone's collects for
  /// good (twenty-fifth fresh review 2026-12-28, measured). Whitespace is
  /// dropped first; anything still unreadable is a [MailboxError].
  static Uint8List _bytesOf(Attachment a) {
    final raw = a.data?.valueString;
    if (raw == null) {
      return Uint8List(0);
    }
    try {
      return base64.decode(raw.replaceAll(RegExp(r'\s'), ''));
    } on FormatException catch (e) {
      throw MailboxError('an unreadable payload: ${e.message}');
    }
  }

  Future<String> _create(Resource resource) async =>
      (await _createAnswer(resource)).id;

  Future<SendAnswer> _createAnswer(Resource resource) async {
    final r = await _send(
      (h) => FhirCreateRequest(
        base: base,
        resourceType: resource.resourceType.toString(),
        resource: resource.toJsonString(),
        headers: h,
        client: _client,
      ).sendRequest(),
    );
    _check(r, [201]);
    return _answerOf(r);
  }

  SendAnswer _answerOf(http.Response r) {
    final id = _idOf(r);
    DateTime? stored;
    final body = _read(r, jsonDecode);
    if (body is Map<String, dynamic>) {
      final meta = body['meta'];
      final last = meta is Map<String, dynamic> ? meta['lastUpdated'] : null;
      if (last is String) {
        stored = DateTime.tryParse(last)?.toUtc();
      }
    }
    return (id: id, stored: stored, date: dateOf(r));
  }

  Future<Bundle> _search(String type, Map<String, String> params) async =>
      (await _searchDated(type, params)).$1;

  Future<(Bundle, DateTime?)> _searchDated(
    String type,
    Map<String, String> params,
  ) async {
    final r = await _send((h) => _client.get(_uri(type, params), headers: h));
    _check(r, [200]);
    return (_read(r, Bundle.fromJsonString), dateOf(r));
  }

  Uri _uri(String path, [Map<String, String>? params]) => base.replace(
    path: '${base.path}/$path',
    queryParameters: {...?params, '_format': 'json'},
  );

  static bool _fromServer(http.Response r) {
    if (r.statusCode == 204) {
      return r.bodyBytes.isEmpty;
    }
    final type = (r.headers['content-type'] ?? '').toLowerCase();
    return type.startsWith('application/fhir+json') ||
        type.startsWith('application/json');
  }

  /// Parses an answer's body, which comes back as a [MailboxError] when it
  /// is not what a FHIR server sends: a hotel or airport sign-in page
  /// answers 200 with HTML (seventeenth fresh review 2026-12-28, measured:
  /// a FormatException escaped an automatic resend and was uncaught).
  T _read<T>(http.Response r, T Function(String) parse) {
    try {
      return parse(r.body);
    } on MailboxError {
      rethrow;
    } catch (e) {
      final start = r.body.length > 80 ? r.body.substring(0, 80) : r.body;
      throw MailboxError(
        '${r.request?.method} ${r.request?.url}: ${r.statusCode} answer is '
        'not FHIR JSON ($e): $start',
      );
    }
  }

  String _idOf(http.Response r) {
    final body = _read(r, jsonDecode);
    final id = body is Map<String, dynamic> ? body['id'] : null;
    if (id is! String) {
      throw MailboxError('server answered ${r.statusCode} without an id');
    }
    return id;
  }

  void _check(http.Response r, List<int> ok) {
    if (r.statusCode == 413) {
      throw TooLarge('${r.request?.method} ${r.request?.url}: 413 ${r.body}');
    }
    if (!ok.contains(r.statusCode)) {
      throw AnswerError(
        '${r.request?.method} ${r.request?.url}: ${r.statusCode} ${r.body}',
        r.statusCode,
      );
    }
  }
}

/// Gives a request up once nothing has come for [limit], not once it has
/// taken that long in all. On a slow link (docs/NETWORK-CONDITIONS.md, P1:
/// 50 kbit/s) an answer of 200 kB takes longer than 30 s, and was asked for
/// again from its start each time: a backlog never arrived (S1, S2,
/// forty-seventh fresh review 2027-01-01, measured).
class _Patient extends http.BaseClient {
  _Patient(this._inner, this.limit);

  final http.Client _inner;
  final Duration limit;

  /// How slow a link a large body is still sent over, in bytes a second. How
  /// much of a body has gone is not known, so the wait for the answer is
  /// longer by what the body takes at this rate. Ours: about two thirds of
  /// P1's.
  static const _slowest = 4096;

  /// The longest wait a body adds, for a link that hangs.
  static const _most = Duration(minutes: 10);

  /// What cuts short each request still running.
  final Set<Completer<Never>> _running = {};

  /// How long ago [hurry] was called, and what ends the time it gave. One
  /// for all requests: with a limit for each, closing took one for every
  /// chat on a link gone silent (P2, P3, forty-ninth fresh review
  /// 2027-01-01, measured: 12 s at a limit of 1 s).
  Stopwatch? _hurried;
  Timer? _end;

  /// The time a request begun now may take.
  Duration get left {
    final since = _hurried;
    if (since == null) {
      return limit;
    }
    final left = limit - since.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  void hurry() {
    if (_hurried != null) {
      return;
    }
    _hurried = Stopwatch()..start();
    _end = Timer(limit, () {
      for (final cut in _running.toList()) {
        _running.remove(cut);
        cut.completeError(TimeoutException('closing', limit));
      }
    });
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (left == Duration.zero) {
      throw TimeoutException('closing', limit);
    }
    final cut = Completer<Never>();
    cut.future.ignore();
    _running.add(cut);
    final body = Duration(seconds: (request.contentLength ?? 0) ~/ _slowest);
    final http.StreamedResponse r;
    try {
      r = await Future.any([
        _inner.send(request),
        cut.future,
      ]).timeout(limit + (body > _most ? _most : body));
    } on Object {
      _running.remove(cut);
      rethrow;
    }
    return http.StreamedResponse(
      _watched(r.stream, cut),
      r.statusCode,
      contentLength: r.contentLength,
      request: r.request,
      headers: r.headers,
      isRedirect: r.isRedirect,
      persistentConnection: r.persistentConnection,
      reasonPhrase: r.reasonPhrase,
    );
  }

  /// [pieces], ended with an error once none has come for [limit]. Not
  /// `Stream.timeout`: its error waits until the stream under it has been
  /// cancelled, which one that hangs may not answer (measured 2027-01-01
  /// with a stand-in link: 7 s for a limit of 1 s).
  Stream<List<int>> _watched(
    Stream<List<int>> pieces,
    Completer<Never> cut,
  ) {
    final out = StreamController<List<int>>(sync: true);
    StreamSubscription<List<int>>? from;
    Timer? silent;
    void ended() {
      silent?.cancel();
      _running.remove(cut);
    }

    void giveUp(Object e) {
      if (out.isClosed) {
        return;
      }
      ended();
      unawaited(from?.cancel().then((_) {}, onError: (_) {}));
      out.addError(e);
      unawaited(out.close());
    }

    unawaited(cut.future.then<void>((_) {}, onError: giveUp));
    void watch() {
      silent?.cancel();
      silent = Timer(
        limit,
        () => giveUp(TimeoutException('nothing more came', limit)),
      );
    }

    out
      ..onListen = () {
        watch();
        from = pieces.listen(
          (piece) {
            watch();
            out.add(piece);
          },
          onError: (Object e, StackTrace st) {
            ended();
            out.addError(e, st);
          },
          onDone: () {
            ended();
            unawaited(out.close());
          },
        );
      }
      ..onPause = () {
        silent?.cancel();
        from?.pause();
      }
      ..onResume = () {
        from?.resume();
        watch();
      }
      ..onCancel = () {
        ended();
        unawaited(from?.cancel().then((_) {}, onError: (_) {}));
      };
    return out.stream;
  }

  @override
  void close() {
    _end?.cancel();
    _inner.close();
  }
}
