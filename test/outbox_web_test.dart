@TestOn('browser')
library;

import 'dart:convert';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

class _RecordingReporter extends Reporter {
  _RecordingReporter(this.fixture);

  final String fixture;
  final attempts = <Map<String, dynamic>>[];
  bool delivered = false;

  @override
  Future<bool> send(ReportEvent event) async {
    if (event.context['keep'] != fixture) return false;
    attempts.add(event.toMap());
    return delivered;
  }
}

void main() {
  test('persists the filtered payload across outbox instances on this origin',
      () async {
    final id = ReportEvent.generateId();
    final event = ReportEvent(
      id: id,
      timestamp: DateTime.utc(2026),
      exception: UnexpectedException(devMessage: 'private fixture'),
      context: {'keep': id},
    );
    final payload = AllowListFilter({'context.keep'}).apply(event.toMap());
    final storage = web.window.localStorage;
    final key = 'bug_handler.outbox.${event.id}';
    final adjacent = 'outbox-test.${event.id}';
    storage.setItem(adjacent, 'keep');
    addTearDown(() {
      storage.removeItem(key);
      storage.removeItem(adjacent);
    });

    await Outbox().enqueue(event.withPayload(payload));
    expect(jsonDecode(storage.getItem(key)!), {
      'context': {'keep': id}
    });
    final records = await Outbox().pending();
    expect(records.singleWhere((item) => item.id == id).toMap(), payload);
    final reporter = _RecordingReporter(id);
    await Outbox().flushWith(reporter);
    expect(storage.getItem(key), isNotNull);
    reporter.delivered = true;
    await Outbox().flushWith(reporter);
    expect(reporter.attempts, [payload, payload]);
    expect(storage.getItem(key), isNull);
    expect(storage.getItem(adjacent), 'keep');
  });

  test('rapid browser captures keep distinct, ordered IDs', () {
    final ids = List.generate(2048, (_) => ReportEvent.generateId());
    expect(ids.toSet().length, ids.length);
    expect(ids, orderedEquals([...ids]..sort()));
  });
}
