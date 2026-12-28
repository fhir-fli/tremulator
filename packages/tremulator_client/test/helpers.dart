import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/memory_history.dart';
import 'package:tremulator_keys/tremulator_keys.dart';
import 'package:tremulator_mailbox/tremulator_mailbox.dart';

Uint8List randomKey() {
  final rng = Random.secure();
  return Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256)));
}

/// Keys in memory for a phone named [name].
Future<KeyStore> keyStore(String name) async => KeyStore.open(
  dbPath: ':memory:',
  storageKey: randomKey(),
  identity: await Identity.create(name),
);

/// A client named [name] on [base], keys in memory, events into [log].
Future<Client> phone(
  String name,
  Uri base, {
  List<Map<String, Object?>>? log,
  Mailbox? mailbox,
}) async => Client.start(
  history: memoryHistory(),
  keys: await KeyStore.open(
    dbPath: ':memory:',
    storageKey: randomKey(),
    identity: await Identity.create(name),
  ),
  mailbox: mailbox ?? Mailbox(base: base),
  report: log?.add,
);

/// An HTTP client whose link can be made to fail in the ways a phone's
/// does. [failPosts]: every POST fails as a dead link's would (reads and
/// deletes still go). [loseNextPostAnswer]: the next POST reaches the
/// server, and its answer is lost on the way back.
class Wire extends http.BaseClient {
  final http.Client _inner = http.Client();
  bool failPosts = false;

  /// Every request fails, reads too: the link is gone.
  bool failAll = false;

  /// Acknowledgements (DELETEs) fail as a dead link's would.
  bool failDeletes = false;

  /// Device lookups fail as a dead link's would; the rest goes.
  bool failDeviceReads = false;

  /// Offers of a commit fail as a dead link's would; the rest goes.
  bool failCommitPosts = false;

  /// POSTs other than commit offers (messages, welcomes) fail as a dead
  /// link's would; commit offers go.
  bool failOtherPosts = false;

  /// Lets this many commit offers through, then fails every one after.
  int? commitPostsBeforeFailing;

  Completer<void>? _commitReadHold;

  /// The next this many collect reads fail as a dead link's would.
  int failCollectReads = 0;

  Completer<void>? _collectAnswerHold;

  /// Collect reads whose answer is held by [holdNextCollectAnswer].
  int collectAnswersHeld = 0;

  /// Lets the next collect read reach the server, and holds its answer
  /// (the list as it stood then) until the returned function is called.
  void Function() holdNextCollectAnswer() {
    final hold = _collectAnswerHold = Completer<void>();
    return hold.complete;
  }

  /// Commit reads held by [holdNextCommitRead].
  int commitReadsHeld = 0;

  /// Holds the next commit read open until the returned function is
  /// called.
  void Function() holdNextCommitRead() {
    final hold = _commitReadHold = Completer<void>();
    return hold.complete;
  }

  Completer<void>? _otherPostHold;
  Completer<void>? _deviceReadHold;

  /// Device lookups held by [holdNextDeviceRead].
  int deviceReadsHeld = 0;

  /// Holds the next device lookup open until the returned function is
  /// called.
  void Function() holdNextDeviceRead() {
    final hold = _deviceReadHold = Completer<void>();
    return hold.complete;
  }

  /// POSTs other than commit offers held by [holdNextOtherPost].
  int otherPostsHeld = 0;

  /// Holds the next POST that is not a commit offer (a message, say) open
  /// until the returned function is called; commit offers still go.
  void Function() holdNextOtherPost() {
    final hold = _otherPostHold = Completer<void>();
    return hold.complete;
  }

  bool loseNextPostAnswer = false;
  bool portalNextPost = false;

  /// After [loseNextPostAnswer] fires, every POST fails (the link went).
  bool failPostsAfterLoss = false;

  /// Reads of a commit (the identifier search) fail as a dead link's would.
  bool failCommitReads = false;
  Completer<void>? _hold;

  /// POSTs that have been held by [hangPosts].
  int held = 0;

  /// Holds every POST open until the returned function is called.
  void Function() hangPosts() {
    final hold = _hold = Completer<void>();
    return () {
      _hold = null;
      hold.complete();
    };
  }

  /// Added to the server's Date header on every answer, so a test can put
  /// the server's clock where it needs it (an hour's end, say).
  Duration dateShift = Duration.zero;

  /// Answers to POSTs lose `meta.lastUpdated`, as a server that keeps none
  /// would send them (it is optional in FHIR).
  bool stripStored = false;

  /// Collected blobs (the entries of a search answer) lose
  /// `meta.lastUpdated` too.
  bool stripCollected = false;

  /// How long each answer takes on the phone's clock since boot: passed to
  /// [passTime] before the answer is handed back, so the client measures
  /// that round trip.
  Duration answerTakes = Duration.zero;

  /// Moves the phone's clock since boot on (the Device sets it).
  void Function(Duration)? passTime;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = await _stripped(request, await _send(request));
    if (answerTakes > Duration.zero) {
      passTime?.call(answerTakes);
    }
    final date = r.headers['date'];
    if (dateShift == Duration.zero || date == null) {
      return r;
    }
    return http.StreamedResponse(
      r.stream,
      r.statusCode,
      contentLength: r.contentLength,
      request: r.request,
      headers: {
        ...r.headers,
        'date': HttpDate.format(HttpDate.parse(date).add(dateShift)),
      },
      reasonPhrase: r.reasonPhrase,
    );
  }

  Future<http.StreamedResponse> _stripped(
    http.BaseRequest request,
    http.StreamedResponse r,
  ) async {
    final post = stripStored && request.method == 'POST';
    final read = stripCollected && request.method == 'GET';
    if (!post && !read) {
      return r;
    }
    final body = await r.stream.bytesToString();
    var out = body;
    if (body.isNotEmpty) {
      final json = jsonDecode(body);
      if (json is Map<String, dynamic>) {
        (json['meta'] as Map<String, dynamic>?)?.remove('lastUpdated');
        for (final e in (json['entry'] as List<dynamic>?) ?? const []) {
          final resource = (e as Map<String, dynamic>)['resource'];
          if (resource is Map<String, dynamic>) {
            (resource['meta'] as Map<String, dynamic>?)?.remove(
              'lastUpdated',
            );
          }
        }
        out = jsonEncode(json);
      }
    }
    final bytes = utf8.encode(out);
    return http.StreamedResponse(
      Stream.value(bytes),
      r.statusCode,
      contentLength: bytes.length,
      request: r.request,
      headers: {...r.headers, 'content-length': '${bytes.length}'},
      reasonPhrase: r.reasonPhrase,
    );
  }

  Future<http.StreamedResponse> _send(http.BaseRequest request) async {
    if (failAll ||
        (failDeletes && request.method == 'DELETE') ||
        (failDeviceReads &&
            request.method == 'GET' &&
            request.url.path.endsWith('/Device'))) {
      throw http.ClientException('link down', request.url);
    }
    final commitRead =
        request.method == 'GET' &&
        (request.url.queryParameters['identifier'] ?? '').contains(
          commitSystem,
        );
    final commitPost =
        request.method == 'POST' &&
        (request.headers['If-None-Exist'] ?? '').contains(commitSystem);
    if (request.method == 'GET' &&
        request.url.path.endsWith('/Device') &&
        _deviceReadHold != null) {
      final hold = _deviceReadHold!;
      _deviceReadHold = null;
      deviceReadsHeld++;
      await hold.future;
    }
    if (commitRead && _commitReadHold != null) {
      final hold = _commitReadHold!;
      _commitReadHold = null;
      commitReadsHeld++;
      await hold.future;
    }
    if (commitPost && commitPostsBeforeFailing != null) {
      if (commitPostsBeforeFailing == 0) {
        throw http.ClientException('link down', request.url);
      }
      commitPostsBeforeFailing = commitPostsBeforeFailing! - 1;
    }
    if (commitPost && failCommitPosts) {
      throw http.ClientException('link down', request.url);
    }
    if (request.method == 'POST' && !commitPost && _otherPostHold != null) {
      final hold = _otherPostHold!;
      _otherPostHold = null;
      otherPostsHeld++;
      await hold.future;
    }
    if (request.method == 'POST' && !commitPost && failOtherPosts) {
      throw http.ClientException('link down', request.url);
    }
    if (request.method == 'POST' && failPosts) {
      throw http.ClientException('link down', request.url);
    }
    if (request.method == 'GET' &&
        failCommitReads &&
        (request.url.queryParameters['identifier'] ?? '').contains(
          commitSystem,
        )) {
      throw http.ClientException('link down', request.url);
    }
    if (request.method == 'POST' && _hold != null) {
      held++;
      await _hold!.future;
    }
    if (request.method == 'POST' && portalNextPost) {
      portalNextPost = false;
      await request.finalize().drain<void>();
      return http.StreamedResponse(
        Stream.value(utf8.encode('<html>Sign in to the hotel wifi</html>')),
        201,
        headers: {'content-type': 'text/html'},
      );
    }
    final collectRead =
        request.method == 'GET' &&
        request.url.queryParameters.containsKey('recipient') &&
        request.url.queryParameters['status'] == 'in-progress';
    if (collectRead && _collectAnswerHold != null) {
      final hold = _collectAnswerHold!;
      _collectAnswerHold = null;
      final r = await _inner.send(request);
      final body = await r.stream.toBytes();
      collectAnswersHeld++;
      await hold.future;
      return http.StreamedResponse(
        Stream.value(body),
        r.statusCode,
        headers: r.headers,
        request: request,
      );
    }
    if (collectRead && failCollectReads > 0) {
      failCollectReads--;
      throw http.ClientException('link down', request.url);
    }
    final r = await _inner.send(request);
    if (request.method == 'POST' && loseNextPostAnswer) {
      loseNextPostAnswer = false;
      if (failPostsAfterLoss) {
        failPosts = true;
      }
      await r.stream.drain<void>();
      throw http.ClientException('answer lost', request.url);
    }
    return r;
  }
}

/// Waits until [c] has no tick flush running, without starting one.
Future<void> settle(Client c) async {
  while (c.flushInFlight != null) {
    await c.flushInFlight;
  }
}
