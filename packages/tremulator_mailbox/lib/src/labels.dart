/// What a blob on the server is. Carried as `Communication.category`, since
/// a welcome cannot be told from its header and the server must not decrypt.
enum Label {
  /// A phone's single-use public key bundle, waiting to be taken.
  keyPackage('key-package'),

  /// What a newly added phone needs to join a conversation.
  welcome('welcome'),

  /// A change to a conversation, with the snapshot an out-of-step phone
  /// rejoins from. One per epoch; the server keeps the first.
  commit('commit'),

  /// A text or other application message.
  message('message'),

  /// Call setup, itself encrypted.
  call('call'),

  /// A delivered or read report, itself encrypted. Told apart from a
  /// message outside the encryption so that a phone that cannot read one
  /// shows nothing for it: a lost report is not a lost message. Signal
  /// does the same with its content hint (Signal-Android
  /// MessageDecryptor.kt, read 2026-12-28: "The content hint is
  /// $contentHint, so no error message is needed" for IMPLICIT), which
  /// its server cannot see; this label the server can.
  status('status');

  const Label(this.code);

  /// The code on the wire.
  final String code;

  /// The label for [code], or null.
  static Label? fromCode(String? code) {
    for (final l in values) {
      if (l.code == code) {
        return l;
      }
    }
    return null;
  }
}

/// The code system every [Label] is drawn from.
const labelSystem = 'https://tremulator.fhirfli.dev/CodeSystem/blob-label';

/// `Device.identifier` system for the phone's own name (its device id).
const deviceNameSystem = 'https://tremulator.fhirfli.dev/device-name';

/// `Device.identifier` system for the phone's public signing key, base64url.
const signingKeySystem = 'https://tremulator.fhirfli.dev/signing-key';

/// `Communication.identifier` system for a commit: value
/// `<conversation>:<epoch>`,
/// where conversation is the hex of its id and epoch is the one the commit
/// produces. The server keeps one per value (conditional create).
const commitSystem = 'https://tremulator.fhirfli.dev/commit';

/// `Communication.identifier` system for a repeatable send: value
/// `<upload key>:<recipient device>`, the upload key chosen by the sender
/// for one blob (tremulator_client: SHA-256 of the blob, hex). The server
/// keeps one per value (conditional create).
const uploadSystem = 'https://tremulator.fhirfli.dev/upload';

/// Media type of an MLS message, RFC 9420 section 17.10 (read from the
/// rfc-editor.org page 2026-10-06: type "message", subtype "mls").
const mlsMediaType = 'message/mls';
