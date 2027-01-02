import 'dart:async';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tremulator_calls/tremulator_calls.dart';
import 'package:tremulator_client/tremulator_client.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

class _Client implements Client {
  final ctl = StreamController<Incoming>.broadcast();
  bool down = false;
  final sent = <String>[];
  @override
  Stream<Incoming> get incoming => ctl.stream;
  @override
  void Function(Map<String, Object?>) get report => (_) {};
  @override
  Future<void> sendCall(Conversation c, String t) async {
    if (down) {
      throw StateError('link down');
    }
    sent.add(t);
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

class _Conv implements Conversation {
  @override
  Uint8List get id => Uint8List(16);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('$i');
}

const sdp = 'v=0\r\na=ice-ufrag:abcd\r\na=fingerprint:sha-256 AA\r\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final log = <(String, Duration)>[];
  final w = Stopwatch()..start();
  setUp(() {
    log.clear();
    var n = 0;
    final m = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('FlutterWebRTC.Method'), (
      call,
    ) async {
      log.add((call.method, w.elapsed));
      switch (call.method) {
        case 'createPeerConnection':
          final id = 'pc${n++}';
          m
            ..setMockStreamHandler(
              EventChannel('FlutterWebRTC/peerConnectionEvent$id'),
              MockStreamHandler.inline(onListen: (_, _) {}),
            )
            ..setMockStreamHandler(
              EventChannel('FlutterWebRTC/dataChannelEvent${id}f'),
              MockStreamHandler.inline(onListen: (_, _) {}),
            );
          return {'peerConnectionId': id};
        case 'createDataChannel':
          return {'id': 1, 'flutterId': 'f'};
        case 'createOffer' || 'getLocalDescription':
          return {'sdp': sdp, 'type': 'offer'};
        case 'getStats':
          return {'stats': <Object>[]};
      }
      return null;
    });
    m.setMockStreamHandler(
      const EventChannel('FlutterWebRTC.Event'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
  });

  Calls callsOn(_Client c) => Calls(
    c,
    gatherTimeout: const Duration(milliseconds: 50),
    reconnectGrace: const Duration(seconds: 6),
    sendRetry: const Duration(milliseconds: 200),
    report: (_) {},
  );

  Iterable<Duration> closedAfter(Duration at) => [
    for (final (m, t) in log)
      if (m == 'peerConnectionClose') t - at,
  ];

  // Seventieth fresh review 2027-01-02, measured before the change: with a
  // grace of 9 s the two connections closed at 9.1 s and 18.1 s.
  test('hung up with the link down, a call is disconnected at once, and the '
      'other phone is told once the link is back', () async {
    final c = _Client();
    final calls = callsOn(c);
    final call = await calls.start(_Conv());
    c.down = true;
    final at = w.elapsed;
    await call.hangUp();
    expect(w.elapsed - at, lessThan(const Duration(seconds: 3)));
    expect(closedAfter(at), hasLength(1));
    c
      ..down = false
      ..sent.clear();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(c.sent, hasLength(1));
    await calls.close();
  });

  test('closing with the link down disconnects every call at once and waits '
      'for the grace once, not for each', () async {
    final c = _Client();
    final calls = callsOn(c);
    await calls.start(_Conv());
    await calls.start(_Conv());
    c.down = true;
    final at = w.elapsed;
    await calls.close();
    expect(w.elapsed - at, lessThan(const Duration(seconds: 9)));
    expect(closedAfter(at), hasLength(2));
    expect(
      closedAfter(at),
      everyElement(lessThan(const Duration(seconds: 3))),
    );
  });
}
