import 'dart:typed_data';

import 'package:tremulator_keys/src/errors.dart';

/// The MLSMessage header, RFC 9420 section 6 (rfc9420.txt, read
/// 2026-11-02): ProtocolVersion `mls10(1)`, then the WireFormat from the
/// IANA "MLS Wire Formats" registry (mls-wire-formats.csv, read 2026-11-02).
/// `message/mls` (section 17.10) carries an MLSMessage, so every blob this
/// package hands out starts with one.
const _mls10 = 1;
const _publicMessage = 1;
const _privateMessage = 2;
const _groupInfo = 4;

/// ExtensionType ratchet_tree (section 17.3) and NodeType (section 12.4.3.3).
const _ratchetTree = 2;
const _leaf = 1;
const _parent = 2;
const _keyPackage = 5;

/// [keyPackage] (a bare KeyPackage, as the library makes it) as an
/// MLSMessage of kind mls_key_package. The KeyPackage follows the header
/// as it is: section 6 selects it in place, with no length of its own.
Uint8List wrapKeyPackage(Uint8List keyPackage) => Uint8List.fromList([
  0,
  _mls10,
  0,
  _keyPackage,
  ...keyPackage,
]);

/// The bare KeyPackage inside [message], for the library.
Uint8List unwrapKeyPackage(Uint8List message) {
  final r = _Reader(message)..header(_keyPackage);
  return Uint8List.sublistView(message, r.at);
}

/// SenderType new_member_commit (section 6).
const _newMemberCommit = 4;

/// Whether [commit] is an external commit: a phone joining, or joining
/// again, from a snapshot. Sent as a PublicMessage (RFC 9420 section
/// 12.4.3.2, rfc9420.txt read 2027-01-01), whose FramedContent starts with
/// `group_id<V>`, epoch (uint64) and the Sender, its SenderType (uint8)
/// first (section 6). False for what cannot be read.
bool isExternalCommit(Uint8List commit) {
  try {
    final r = _Reader(commit)
      ..header(_publicMessage)
      ..vector()
      ..fixed(8);
    return r.fixed(1)[0] == _newMemberCommit;
  } on BytesRefused {
    return false;
  }
}

/// The confirmation tag inside [groupInfo], an MLSMessage of kind
/// mls_group_info. Section 12.4.3:
///
///     struct {
///         GroupContext group_context;
///         Extension extensions<V>;
///         MAC confirmation_tag;
///         uint32 signer;
///         opaque signature<V>;
///     } GroupInfo;
///
/// and section 8.1, GroupContext: version (uint16), cipher_suite (uint16),
/// `group_id<V>`, epoch (uint64), `tree_hash<V>`,
/// `confirmed_transcript_hash<V>`, `extensions<V>`. MAC is `opaque MAC<V>`
/// (section 6.1). The whole message must be read exactly.
Uint8List confirmationTagOf(Uint8List groupInfo) {
  final r = _Reader(groupInfo)
    ..header(_groupInfo)
    ..fixed(2) // version
    ..fixed(2) // cipher_suite
    ..vector() // group_id
    ..fixed(8) // epoch
    ..vector() // tree_hash
    ..vector() // confirmed_transcript_hash
    ..vector() // GroupContext.extensions
    ..vector(); // GroupInfo.extensions
  final tag = r.vector();
  r
    ..fixed(4) // signer
    ..vector() // signature
    ..end();
  return tag;
}

/// The group id inside [groupInfo], an MLSMessage of kind mls_group_info:
/// GroupContext's `group_id<V>`, the third field (section 8.1, laid out at
/// [confirmationTagOf]). Read before a rejoin, so a snapshot of another
/// conversation is refused before openmls writes anything.
Uint8List groupIdOf(Uint8List groupInfo) {
  final r = _Reader(groupInfo)
    ..header(_groupInfo)
    ..fixed(2) // version
    ..fixed(2); // cipher_suite
  return r.vector();
}

/// The epoch inside [groupInfo], an MLSMessage of kind mls_group_info:
/// GroupContext's `uint64 epoch`, after `group_id<V>` (section 8.1).
BigInt epochOf(Uint8List groupInfo) {
  final r = _Reader(groupInfo)
    ..header(_groupInfo)
    ..fixed(2) // version
    ..fixed(2) // cipher_suite
    ..vector(); // group_id
  var e = BigInt.zero;
  for (final b in r.fixed(8)) {
    e = (e << 8) | BigInt.from(b);
  }
  return e;
}

/// The signature key of the member who signed [groupInfo], an MLSMessage
/// of kind mls_group_info, read from its ratchet_tree extension (type
/// 0x0002, section 12.4.3.3): the leaf at GroupInfo's `uint32 signer`,
/// node 2 * signer (section 4.1.1). Read before a rejoin, so one signed by
/// nobody the phone knew is refused before anything is written. RFC 9420
/// sections read 2026-12-28 (rfc9420.txt): 7.1 ParentNode, 7.2 LeafNode,
/// Capabilities, Lifetime, Extension; 5.3 Credential; 2.1.1 `optional<T>`.
/// Throws [KeysError] for one with no tree, or no leaf there.
Uint8List signerKeyOf(Uint8List groupInfo) {
  final r = _Reader(groupInfo)
    ..header(_groupInfo)
    ..fixed(2) // version
    ..fixed(2) // cipher_suite
    ..vector() // group_id
    ..fixed(8) // epoch
    ..vector() // tree_hash
    ..vector() // confirmed_transcript_hash
    ..vector(); // GroupContext.extensions
  Uint8List? tree;
  final ext = _Reader(r.vector()); // GroupInfo.extensions
  while (!ext.done) {
    final type = ext.uint16();
    final data = ext.vector();
    if (type == _ratchetTree) {
      tree = data;
    }
  }
  r.vector(); // confirmation_tag
  final s = r.fixed(4);
  final signer = (s[0] << 24) | (s[1] << 16) | (s[2] << 8) | s[3];
  r
    ..vector() // signature
    ..end();
  if (tree == null) {
    throw const BytesRefused('a GroupInfo with no ratchet_tree');
  }
  final t = _Reader(_Reader(tree).vector()); // optional<Node> ratchet_tree<V>
  for (var node = 0; !t.done; node++) {
    if (t.fixed(1)[0] == 0) {
      continue; // blank
    }
    final kind = t.fixed(1)[0];
    if (kind == _leaf) {
      t.vector(); // encryption_key
      final key = t.vector(); // signature_key
      if (node == 2 * signer) {
        return key;
      }
      t
        ..fixed(2) // credential_type
        ..vector() // basic identity (the only type this package makes)
        ..vector() // capabilities.versions
        ..vector() // capabilities.cipher_suites
        ..vector() // capabilities.extensions
        ..vector() // capabilities.proposals
        ..vector(); // capabilities.credentials
      switch (t.fixed(1)[0]) {
        case 1: // key_package
          t.fixed(16); // lifetime
        case 2: // update
          break;
        case 3: // commit
          t.vector(); // parent_hash
        default:
          throw const BytesRefused('malformed MLS message: leaf_node_source');
      }
      t
        ..vector() // extensions
        ..vector(); // signature
    } else if (kind == _parent) {
      t
        ..vector() // encryption_key
        ..vector() // parent_hash
        ..vector(); // unmerged_leaves
    } else {
      throw const BytesRefused('malformed MLS message: node_type');
    }
  }
  throw const BytesRefused('the GroupInfo signer has no leaf in its tree');
}

/// The MAC value in [serialized], an `opaque MAC<V>` as the library hands
/// a confirmation tag out (its length first), so it compares with
/// [confirmationTagOf].
Uint8List macValue(Uint8List serialized) {
  final r = _Reader(serialized);
  final value = r.vector();
  r.end();
  return value;
}

/// The contents of [serialized], one `opaque x<V>` with its length first,
/// as the library hands out a leaf node's encryption key
/// (`tls_serialize_detached`, wrapper `engine.rs` `leaf_node_info`).
Uint8List opaqueValue(Uint8List serialized) => macValue(serialized);

/// The leaf node's encryption key in [keyPackage], a bare KeyPackage as the
/// library makes it, without its length. Section 10:
///
///     struct {
///         ProtocolVersion version;
///         CipherSuite cipher_suite;
///         HPKEPublicKey init_key;
///         LeafNode leaf_node;
///         ...
///     } KeyPackage;
///
/// and section 7.2, LeafNode, whose first field is
/// `HPKEPublicKey encryption_key`; HPKEPublicKey is
/// `opaque HPKEPublicKey<V>` (section 5.1.1). Only the fields up to it are
/// read.
Uint8List leafKeyOfPackage(Uint8List keyPackage) {
  final r = _Reader(keyPackage)
    ..fixed(2) // version
    ..fixed(2) // cipher_suite
    ..vector(); // init_key
  return r.vector();
}

/// The signature key in [message], a key package as this package hands it
/// out: the second field of its LeafNode, `signature_key` (RFC 9420
/// section 7.2), a variable-size vector (section 5.1.1). The library
/// checks, as the package is added, that it was signed with this key
/// (section 10.1). Throws [BytesRefused] for what is no key package.
Uint8List signerKeyOfPackage(Uint8List message) {
  final r = _Reader(unwrapKeyPackage(message))
    ..fixed(2) // version
    ..fixed(2) // cipher_suite
    ..vector() // init_key
    ..vector(); // encryption_key
  return r.vector();
}

/// The length a variable-size vector header gives (section 2.1.2). The
/// header must be the whole of [header]. The official test vectors
/// (mlswg/mls-implementations `deserialization.json`) give headers for
/// lengths up to 2^30 - 1, with no body, so the length is read on its own.
int vectorLengthOf(Uint8List header) {
  final r = _Reader(header);
  final n = r.length();
  r.end();
  return n;
}

/// The `authenticated_data` of [blob], an MLSMessage of kind
/// mls_private_message, without decrypting it. RFC 9420 section 6.3
/// (rfc9420.txt, read 2026-12-30):
///
///     struct {
///         opaque group_id<V>;
///         uint64 epoch;
///         ContentType content_type;
///         opaque authenticated_data<V>;
///         opaque encrypted_sender_data<V>;
///         opaque ciphertext<V>;
///     } PrivateMessage;
///
/// It is sent in the clear and is part of the AAD of the content's
/// encryption (section 6.3.1, PrivateContentAAD), so whoever holds the
/// blob can read it and nobody outside the group can change it and leave
/// the blob readable. Throws [BytesRefused] for anything else.
Uint8List peekAuthenticatedData(Uint8List blob) {
  final r = _Reader(blob)
    ..header(_privateMessage)
    ..vector() // group_id
    ..fixed(8) // epoch
    ..fixed(1); // content_type
  return r.vector();
}

/// [items], by component id, framed as a SafeAAD for a message's
/// `authenticated_data`. draft-ietf-mls-extensions-08 section 4.9 (read
/// 2026-12-30): "Safe AAD items are framed using the SafeAAD struct and
/// are sorted in increasing numerical order of the component_id":
///
///     struct {
///       ComponentID component_id;
///       opaque aad_item_data<V>;
///     } SafeAADItem;
///
///     struct {
///       SafeAADItem aad_items<V>;
///     } SafeAAD;
///
/// with `uint32 ComponentID` (section 4.2).
Uint8List safeAad(Map<int, Uint8List> items) {
  final inner = BytesBuilder();
  for (final id in items.keys.toList()..sort()) {
    final data = items[id]!;
    inner
      ..add([id >> 24 & 0xFF, id >> 16 & 0xFF, id >> 8 & 0xFF, id & 0xFF])
      ..add(_length(data.length))
      ..add(data);
  }
  final all = inner.takeBytes();
  return Uint8List.fromList([..._length(all.length), ...all]);
}

/// The items of [authenticatedData], a SafeAAD (see [safeAad]), by
/// component id; what follows the SafeAAD ("non-safe data", section 4.9)
/// is not read. Throws [BytesRefused] if it does not start with one.
Map<int, Uint8List> safeAadItems(Uint8List authenticatedData) {
  final r = _Reader(_Reader(authenticatedData).vector());
  final items = <int, Uint8List>{};
  while (!r.done) {
    final id = r.fixed(4);
    items[(id[0] << 24) | (id[1] << 16) | (id[2] << 8) | id[3]] = r.vector();
  }
  return items;
}

/// [n] as the length of an `opaque x<V>` (section 2.1.2 of RFC 9420), in
/// its shortest form.
List<int> _length(int n) {
  if (n < 64) {
    return [n];
  }
  if (n < 16384) {
    return [0x40 | n >> 8, n & 0xFF];
  }
  if (n < 1 << 30) {
    return [0x80 | n >> 24, n >> 16 & 0xFF, n >> 8 & 0xFF, n & 0xFF];
  }
  throw const BytesRefused('too long for an MLS vector');
}

class _Reader {
  _Reader(this.b);

  final Uint8List b;
  int at = 0;

  void header(int wireFormat) {
    if (_uint16() != _mls10) {
      throw const BytesRefused('not an MLS 1.0 message');
    }
    final kind = _uint16();
    if (kind != wireFormat) {
      throw BytesRefused('MLS message of kind $kind, expected $wireFormat');
    }
  }

  Uint8List fixed(int n) {
    _need(n);
    return Uint8List.sublistView(b, at, at += n);
  }

  /// An `opaque x<V>`: the length as a variable-size integer (section
  /// 2.1.2: the top two bits of the first byte give 1, 2 or 4 bytes, 11 is
  /// invalid, and the shortest encoding is required), then the bytes.
  Uint8List vector() => fixed(length());

  /// The length of an `opaque x<V>`, see [vector].
  int length() {
    _need(1);
    final prefix = b[at] >> 6;
    if (prefix == 3) {
      throw const BytesRefused('malformed MLS message: length prefix 11');
    }
    final size = 1 << prefix;
    _need(size);
    var n = b[at] & 0x3F;
    for (var i = 1; i < size; i++) {
      n = (n << 8) | b[at + i];
    }
    if (prefix > 0 && n < const [0, 64, 16384][prefix]) {
      throw const BytesRefused('malformed MLS message: length not minimal');
    }
    at += size;
    return n;
  }

  void end() {
    if (at != b.length) {
      throw const BytesRefused('malformed MLS message: bytes left over');
    }
  }

  int _uint16() {
    final x = fixed(2);
    return (x[0] << 8) | x[1];
  }

  int uint16() => _uint16();

  bool get done => at == b.length;

  void _need(int n) {
    if (at + n > b.length) {
      throw const BytesRefused('malformed MLS message: cut short');
    }
  }
}
