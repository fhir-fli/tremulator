/// History kept in memory only, for the browser demo and for tests that
/// never restart a phone. Kept out of the main library so nothing on a
/// phone imports it by accident.
library;

export 'src/history_web.dart' show memoryHistory;
