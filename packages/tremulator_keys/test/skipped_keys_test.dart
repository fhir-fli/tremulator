import 'package:test/test.dart';
import 'package:tremulator_keys/tremulator_keys.dart';

import 'helpers.dart';

void main() {
  // RFC 9420 section 15.3 leaves how far ahead of the newest read a message
  // may be to the application; ours is libsignal's MAX_FORWARD_JUMPS, 25,000
  // (KeyStore._config).
  test('a message 20,000 keys ahead of the last one read is read, and so are '
      'the one after it and one sent shortly before it', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    addTearDown(alice.close);
    addTearDown(bob.close);
    final (a, b) = await pair(alice, bob);
    expect(text(await b.receive(await a.encrypt(bytes('one')))), 'one');
    for (var i = 0; i < 20000; i++) {
      await a.encrypt(bytes('never sent'));
    }
    final before = await a.encrypt(bytes('before'));
    final far = await a.encrypt(bytes('far'));
    final w = Stopwatch()..start();
    expect(text(await b.receive(far)), 'far');
    // ignore: avoid_print
    print('20,001 keys ahead took ${w.elapsedMilliseconds} ms');
    expect(text(await b.receive(before)), 'before');
    expect(text(await b.receive(await a.encrypt(bytes('next')))), 'next');
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('one further ahead than that is refused, and the next good one is '
      'read', () async {
    final alice = await phone('alice-phone');
    final bob = await phone('bob-phone');
    addTearDown(alice.close);
    addTearDown(bob.close);
    final (a, b) = await pair(alice, bob);
    final near = await a.encrypt(bytes('near'));
    for (var i = 0; i < 25001; i++) {
      await a.encrypt(bytes('never sent'));
    }
    await expectLater(
      b.receive(await a.encrypt(bytes('far'))),
      throwsA(isA<BytesRefused>()),
    );
    expect(text(await b.receive(near)), 'near');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
