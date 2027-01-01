import 'dart:convert';
import 'dart:typed_data';

import 'package:tremulator_keys/src/age_store.dart';

/// In a browser the ages live in memory and are lost when the page goes:
/// after a reload the first check counts this phone's key as made then. The
/// browser build is for demonstrations only, never for use (Grey,
/// 2026-12-15).
AgeStore openAgeStore({
  required String dbPath,
  required Uint8List storageKey,
}) => _MemoryAgeStore();

class _MemoryAgeStore implements AgeStore {
  final Map<String, AgeRow> _rows = {};
  final Map<String, DateTime> _packages = {};
  final Map<String, Uint8List> _conversations = {};

  static String _k(Uint8List b) => base64.encode(b);

  @override
  AgeRow? row(Uint8List conversation) => _rows[_k(conversation)];

  @override
  void put(Uint8List conversation, AgeRow row) => _rows[_k(conversation)] = row;

  @override
  void countSent(Uint8List conversation) {
    final r = _rows[_k(conversation)];
    if (r != null) {
      _rows[_k(conversation)] = AgeRow(
        leafKey: r.leafKey,
        since: r.since,
        sent: r.sent + 1,
      );
    }
  }

  @override
  void forget(Uint8List conversation) {
    _rows.remove(_k(conversation));
    _conversations.remove(_k(conversation));
  }

  @override
  void noteConversation(Uint8List conversation) =>
      _conversations[_k(conversation)] = conversation;

  @override
  List<Uint8List> conversations() => _conversations.values.toList();

  @override
  void notePackage(Uint8List leafKey, DateTime made) =>
      _packages[_k(leafKey)] = made;

  @override
  DateTime? takePackage(Uint8List leafKey) => _packages.remove(_k(leafKey));

  @override
  DateTime? packageMade(Uint8List leafKey) => _packages[_k(leafKey)];

  @override
  void forgetPackagesBefore(DateTime cutoff) =>
      _packages.removeWhere((_, made) => made.isBefore(cutoff));

  @override
  void close() {
    _rows.clear();
    _packages.clear();
  }
}
