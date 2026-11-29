import 'dart:convert';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/exceptions/unexpected_exception.dart';
import 'package:bug_handler/reporters/reporter.dart';
import 'package:flutter_test/flutter_test.dart';

class _ByteReporter extends Reporter {
  late ReportAttachment delivered;

  @override
  Future<bool> send(ReportEvent event) async {
    delivered = ReportAttachment.fromEvent(event);
    return true;
  }
}

void main() {
  test('a portable reporter can send a retained JSON attachment', () async {
    final event = ReportEvent(
      id: 'private',
      exception: UnexpectedException(devMessage: 'private'),
      timestamp: DateTime.utc(2000),
      context: const {},
    ).withPayload({'id': 'public/id', 'message': 'résumé'});
    final reporter = _ByteReporter();
    expect(await reporter.send(event), isTrue);
    expect(await reporter.share(event), isFalse);
    final attachment = reporter.delivered;
    expect(attachment.name, 'bug_report_public_id.json');
    expect(attachment.mimeType, 'application/json');
    expect(utf8.decode(attachment.bytes), event.toJson());
    final outgoing = attachment.bytes;
    outgoing[0] = 0;
    expect(utf8.decode(attachment.bytes), event.toJson());
    expect(ReportAttachment.fromEvent(event, fileName: '  x/y  ').name,
        'x_y.json');
    expect(ReportAttachment.fromEvent(event, fileName: '  ').name,
        attachment.name);
  });

  test('attachment names are safe as Windows and Unix file components', () {
    final event = ReportEvent(
      id: 'fixture',
      timestamp: DateTime.utc(2000),
      exception: UnexpectedException(devMessage: 'fixture'),
      context: const {},
    );
    const names = {
      'my\x00report\x1f\x7f': 'my_report__.json',
      'nul.txt': '_nul.txt.json',
      'CoM3.json': '_CoM3.json',
      'LPT¹.json': '_LPT¹.json',
      'AuX   .txt': '_AuX   .txt.json',
      'notes.json.  ': 'notes.json',
      'notes..': 'notes.json',
      'console.json': 'console.json',
      'COM10.txt': 'COM10.txt.json',
      '.profile.json': '.profile.json',
    };
    for (final entry in names.entries) {
      final attachment = ReportAttachment.fromEvent(event, fileName: entry.key);
      expect(attachment.name, entry.value, reason: entry.key);
      expect(utf8.decode(attachment.bytes), event.toJson());
    }
  });
  test('truncation cannot expose a reserved device basename', () {
    final event = ReportEvent(
      id: 'fixture',
      timestamp: DateTime.utc(2000),
      exception: UnexpectedException(),
      context: const {},
    );
    for (final token in ['CON', 'aux', 'NUL', 'COM3', 'LPT¹', r'CONOUT$']) {
      final spaces = ' ' * (250 - utf8.encode(token).length);
      for (final tail in ['X', 'é', '😀']) {
        final name = ReportAttachment.fromEvent(
          event,
          fileName: '$token$spaces$tail.json',
        ).name;
        expect(name, startsWith('_$token'));
        expect(name, endsWith('.json'));
        expect(utf8.encode(name).length, lessThanOrEqualTo(255));
      }
    }
  });

  test('complete attachment names fit 255 UTF-8 bytes at scalar boundaries',
      () {
    final event = ReportEvent(
      id: 'fixture',
      timestamp: DateTime.utc(2000),
      exception: UnexpectedException(devMessage: 'fixture'),
      context: const {},
    );
    final names = {
      '${'a' * 249}.json': '${'a' * 249}.json',
      '${'a' * 250}.json': '${'a' * 250}.json',
      '${'a' * 251}.json': '${'a' * 250}.json',
      '${'a' * 246}💡.json': '${'a' * 246}💡.json',
      '${'a' * 247}💡.json': '${'a' * 247}.json',
      '${'é' * 126}.json': '${'é' * 125}.json',
    };
    for (final entry in names.entries) {
      final attachment = ReportAttachment.fromEvent(event, fileName: entry.key);
      expect(attachment.name, entry.value);
      expect(utf8.encode(attachment.name).length, lessThanOrEqualTo(255));
    }
  });
}
