import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:tremulator_keys/src/errors.dart';
import 'package:tremulator_keys/src/vault.dart';

/// A [KeyVault] kept in a folder, one file per key, for the lab and tests.
///
/// Not for phones: its keys are ordinary files and its encryption runs in
/// Dart (package:cryptography's AES-GCM), which DESIGN.md step 1 rules out
/// for real secrets. On a phone, Scarab's KeyVault stands here (step 4).
/// It does what the real one must for the tests to mean anything: a key
/// it deletes is gone, and what that key sealed cannot be opened.
class FileKeyVault implements KeyVault {
  /// Keys kept in [folder], created if missing.
  FileKeyVault(String folder) : _dir = Directory(folder) {
    _dir.createSync(recursive: true);
  }

  final Directory _dir;
  static final _aes = AesGcm.with256bits();

  /// Names refused by [refuse] throw on the next call that uses them.
  final Set<String> refused = {};

  /// Calls made, in order, as `make <name>`, `delete <name>` (for tests).
  final List<String> calls = [];

  File _file(String name) =>
      File('${_dir.path}/${base64Url.encode(utf8.encode(name))}');

  void _check(String op, String name) {
    calls.add('$op $name');
    if (refused.contains('$op $name') || refused.contains(op)) {
      throw KeysError('vault refused $op $name');
    }
  }

  Uint8List _key(String name) {
    final f = _file(name);
    if (!f.existsSync()) {
      throw KeysError('vault has no key $name');
    }
    return f.readAsBytesSync();
  }

  @override
  Future<void> make(String name) async {
    _check('make', name);
    final f = _file(name);
    if (f.existsSync()) {
      return;
    }
    final r = Random.secure();
    File('${f.path}.new')
      ..writeAsBytesSync([
        for (var i = 0; i < 32; i++) r.nextInt(256),
      ], flush: true)
      ..renameSync(f.path);
  }

  @override
  Future<Uint8List> seal(String name, Uint8List plain) async {
    _check('seal', name);
    final box = await _aes.encrypt(plain, secretKey: SecretKey(_key(name)));
    return box.concatenation();
  }

  @override
  Future<Uint8List> open(String name, Uint8List sealed) async {
    _check('open', name);
    try {
      final box = SecretBox.fromConcatenation(
        sealed,
        nonceLength: _aes.nonceLength,
        macLength: _aes.macAlgorithm.macLength,
      );
      return Uint8List.fromList(
        await _aes.decrypt(box, secretKey: SecretKey(_key(name))),
      );
    } on SecretBoxAuthenticationError {
      throw KeysError('vault cannot open what $name did not seal');
    }
  }

  @override
  Future<void> delete(String name) async {
    _check('delete', name);
    final f = _file(name);
    if (f.existsSync()) {
      f.deleteSync();
    }
  }

  @override
  Future<List<String>> names(String prefix) async {
    calls.add('names $prefix');
    return [
      for (final f in _dir.listSync().whereType<File>())
        if (!f.path.endsWith('.new'))
          utf8.decode(base64Url.decode(f.uri.pathSegments.last)),
    ].where((n) => n.startsWith(prefix)).toList()..sort();
  }
}
