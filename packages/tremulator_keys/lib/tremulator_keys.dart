/// Each phone's keys, and all encryption and decryption, for tremulator.
///
/// This is the only package in the repo that imports `openmls`. Everything
/// else talks to [KeyStore] and [Conversation] in plain terms: make a key
/// package, start or join a conversation, encrypt, receive. If the library
/// underneath ever has to change, this package is rewritten and nothing
/// else moves (DECISIONS.md D16).
library;

export 'src/conversation.dart';
export 'src/errors.dart';
export 'src/history.dart';
export 'src/history_io.dart'
    if (dart.library.js_interop) 'src/history_web.dart'
    hide secureDeleteOf;
export 'src/identity.dart';
export 'src/key_store.dart';
export 'src/mls_message.dart'
    show
        isExternalCommit,
        peekAuthenticatedData,
        safeAad,
        safeAadItems,
        signerKeyOf,
        signerKeyOfPackage;
export 'src/peek.dart';
export 'src/vault.dart';
