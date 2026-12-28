// Twelfth review: an outbox-state write made while a purge's rotation
// waits on the vault (after the copy into the new outbox, before the
// switch) goes to the old outbox file, which is then deleted.
import 'dart:io';

import 'package:test/test.dart';

import 'helpers.dart';
import 'history_test.dart' show Phone, at, base, keepText;

void main() {
  late Directory tmp;
  late Phone p;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('history');
    p = Phone(Directory('${tmp.path}/phone')..createSync());
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('an outbox-state write during a purge is kept', () async {
    final h = await p.open();
    h.setOutboxState('s', bytes('before'));
    await keepText(h, 'ended', at(base, 10));
    p.vault.delay = const Duration(milliseconds: 300);
    final purge = h.purge(at(base + 1));
    // Step 1 seals once (300 ms), step 3 copies then seals again: write
    // while the second seal waits.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    h.setOutboxState('s', bytes('during'));
    expect(h.outboxState('s'), bytes('during'));
    await purge;
    expect(h.outboxState('s'), bytes('during'));
    await h.close();
    p.vault.delay = Duration.zero;
    final again = await p.open();
    expect(again.outboxState('s'), bytes('during'));
    await again.close();
  });
}
