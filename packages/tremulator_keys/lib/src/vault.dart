import 'dart:typed_data';

/// The phone's key hardware, as the app hands it in (F01-STEP3-PLAN.md,
/// "Deleting"). Each key is a 256-bit AES key made inside the hardware and
/// known only by [name]: it never leaves, so destroying it with [delete]
/// leaves nothing in this app's memory or files that can open what it
/// sealed.
///
/// On Android, Scarab's KeyVault is the real one (step 4 wires it). A key
/// deleted there "could be deleted and then restored from backup" (KeyMint
/// Tag.aidl, ROLLBACK_RESISTANCE), which apps cannot ask for; the plan
/// says so under "What is left".
abstract class KeyVault {
  /// Makes a fresh key called [name]. Does nothing if it already exists.
  Future<void> make(String name);

  /// Encrypts [plain] under the key called [name].
  Future<Uint8List> seal(String name, Uint8List plain);

  /// Decrypts [sealed], made by [seal] under the key called [name]. Throws
  /// if the key is gone or [sealed] was changed.
  Future<Uint8List> open(String name, Uint8List sealed);

  /// Destroys the key called [name]. Does nothing if it does not exist.
  Future<void> delete(String name);

  /// The names of every key that starts with [prefix].
  Future<List<String>> names(String prefix);
}
