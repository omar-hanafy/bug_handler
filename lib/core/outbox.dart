import 'dart:convert';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/reporters/reporter.dart';
import 'package:bug_handler/src/outbox/storage_io.dart'
    if (dart.library.js_interop) 'package:bug_handler/src/outbox/storage_web.dart';

/// A durable queue of serialized reports. Native apps use JSON files in
/// application documents. Browsers use this origin's local storage.
class Outbox {
  // All instances in this isolate use the same persistent queue.
  static final _mutations = _OperationQueue();
  static final _flushes = _OperationQueue();

  /// Stores the event's serialized payload under its original ID.
  /// On native platforms, custom IDs must be single filename components.
  Future<void> enqueue(ReportEvent event) async {
    final json = event.toJson();
    await _mutations.run(() async {
      final storage = await OutboxStorage.open();
      await storage.write(event.id, json);
    });
  }

  /// Lists queued events in storage ID order, chronological for generated IDs.
  ///
  /// Each result's [ReportEvent.id] is its storage key for [ack], even when a
  /// filter removed or rewrote the ID inside its serialized payload.
  Future<List<ReportEvent>> pending() async {
    final storage = await OutboxStorage.open();
    return [
      await for (final record in _records(storage))
        record.event.copyWith(id: record.id),
    ];
  }

  /// Removes the queued event with storage key [id].
  Future<void> ack(String id) => _mutations.run(() async {
        final storage = await OutboxStorage.open();
        await storage.remove(id);
      });

  /// Sends queued payloads through [pipeline], retaining failures for retry.
  ///
  /// Overlapping flushes in this isolate run in order. If a queued report
  /// changes while the reporter is sending it, the replacement stays queued.
  Future<void> flushWith(Reporter pipeline) => _flushes.run(() async {
        final storage = await OutboxStorage.open();
        await for (final record in _records(storage)) {
          if (await pipeline.send(record.event)) {
            await _mutations.run(
              () => storage.remove(record.id, ifMatches: record.json),
            );
          }
        }
      });

  static Stream<_StoredReport> _records(OutboxStorage storage) async* {
    final ids = await storage.ids()
      ..sort();
    for (final id in ids) {
      final json = await storage.read(id);
      if (json == null) continue;
      final event = _decode(json);
      if (event == null) {
        await _mutations.run(() => storage.discardMalformed(id, json));
      } else {
        yield (id: id, json: json, event: event);
      }
    }
  }

  static ReportEvent? _decode(String json) {
    final Object? payload;
    try {
      payload = jsonDecode(json);
    } on FormatException {
      return null;
    }
    return payload is Map<String, dynamic>
        ? ReportEvent.fromMap(payload)
        : null;
  }
}

typedef _StoredReport = ({String id, String json, ReportEvent event});

final class _OperationQueue {
  Future<void> _tail = Future<void>.value();

  Future<void> run(Future<void> Function() operation) {
    final result = _tail.then((_) => operation());
    // A failed operation is reported to its caller. Later work still runs.
    _tail = result.onError<Object>((error, stack) {});
    return result;
  }
}
