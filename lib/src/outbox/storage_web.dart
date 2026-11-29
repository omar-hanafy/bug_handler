import 'package:web/web.dart' as web;

/// Stores each serialized report in a separate origin-scoped local storage key.
final class OutboxStorage {
  OutboxStorage._(this._storage);

  static const _prefix = 'bug_handler.outbox.';
  final web.Storage _storage;

  /// Opens this origin's persistent storage.
  static Future<OutboxStorage> open() async =>
      OutboxStorage._(web.window.localStorage);

  /// Returns only this queue's record IDs.
  Future<List<String>> ids() async => [
        for (var index = 0; index < _storage.length; index++)
          if (_storage.key(index) case final key? when key.startsWith(_prefix))
            key.substring(_prefix.length),
      ];

  /// Returns null if another writer has already removed this record.
  Future<String?> read(String id) async => _storage.getItem('$_prefix$id');

  /// Saves the serialized payload under the event's storage key.
  Future<void> write(String id, String json) async =>
      _storage.setItem('$_prefix$id', json);

  /// Removes a malformed record if its content has not changed since the scan.
  Future<void> discardMalformed(String id, String json) =>
      remove(id, ifMatches: json);

  /// Removes this record if it still matches [ifMatches], if given.
  Future<void> remove(String id, {String? ifMatches}) async {
    final key = '$_prefix$id';
    if (ifMatches == null || _storage.getItem(key) == ifMatches) {
      _storage.removeItem(key);
    }
  }
}
