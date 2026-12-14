# tremulator_keys

Each phone's keys, and all encryption and decryption. The only package in the
repo that imports `openmls`.

- `Identity`: who the phone signs as. The app stores `secret` in secure storage.
- `KeyStore`: the encrypted database. `makeKeyPackage`, `start`, `join`, `rejoin`.
- `Conversation`: `add`, `remove`, `refreshKeys`, `confirm`, `discard`, `encrypt`, `receive`, `snapshot`, `destroy`.
- `peekConversationId`, `peekEpoch`, `peekKind`: route a blob without decrypting it.

Changes (`add`, `remove`, `refreshKeys`) are held, not applied: the phone
stays in its epoch until the server takes the commit, then calls `confirm`
(RFC 9420 section 14). If another member's change for the same epoch arrived
first, applying theirs with `receive` drops this one; `discard` drops a held
change the server never took. See `docs/DECISIONS.md` D9.
