@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _DocumentsProvider extends PathProviderPlatform {
  _DocumentsProvider(this.directory);

  final Directory directory;

  @override
  Future<String> getApplicationDocumentsPath() async => directory.path;
}

// Keep the file readable and deny only its deletion on any native test host.
final class _LockedRecordIO extends IOOverrides {
  _LockedRecordIO(this.locked, {this.denyRead});
  final File locked;
  final bool Function()? denyRead;

  @override
  File createFile(String path) => path == locked.path
      ? _LockedFile(locked, denyRead)
      : super.createFile(path);
}

class _LockedFile extends Fake implements File {
  _LockedFile(this.real, this.denyRead);
  final File real;
  final bool Function()? denyRead;

  @override
  Future<Uint8List> readAsBytes() async {
    if (denyRead?.call() == true) {
      throw FileSystemException('Cannot verify delivered record', real.path);
    }
    return real.readAsBytes();
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async =>
      throw FileSystemException('Locked test record', real.path);
}

Future<void> _withMacFileFlag(File file, Future<void> Function() run) async {
  final lock = await Process.run('chflags', ['uchg', file.path]);
  expect(lock.exitCode, 0, reason: lock.stderr.toString());
  try {
    await run();
  } finally {
    final unlock = await Process.run('chflags', ['nouchg', file.path]);
    expect(unlock.exitCode, 0, reason: unlock.stderr.toString());
  }
}

class _Reporter extends Reporter {
  _Reporter(this.deliver);

  final Future<bool> Function(ReportEvent) deliver;

  @override
  Future<bool> send(ReportEvent event) => deliver(event);
}

ReportEvent _event(String id) => ReportEvent(
      id: id,
      timestamp: DateTime.utc(2026, 1, 3),
      exception: UnexpectedException(
          devMessage: 'fixture detail', stack: StackTrace.empty),
      context: const {'label': 'public fixture', 'hidden': 'private fixture'},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory documents;
  late Directory directory;
  late PathProviderPlatform previous;
  final outbox = Outbox();

  setUp(() async {
    documents = await Directory.systemTemp.createTemp('bug-handler-outbox-');
    directory = Directory('${documents.path}/bug_report_outbox');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _DocumentsProvider(documents);
  });

  tearDown(() async {
    PathProviderPlatform.instance = previous;
    await documents.delete(recursive: true);
  });

  test('retries an existing filtered native file without adding removed data',
      () async {
    final event = _event('r_existing');
    final payload = AllowListFilter({'context.label'}).apply(event.toMap());
    final file = File('${directory.path}/${event.id}.json');
    await directory.create();
    await file.writeAsString(jsonEncode(payload));

    final stored = (await outbox.pending()).single;
    expect(stored.id, event.id);
    expect(stored.toMap(), {
      'context': {'label': 'public fixture'}
    });
    var delivered = false;
    final attempts = <ReportEvent>[];
    final reporter = _Reporter((item) async {
      attempts.add(item);
      return delivered;
    });

    await outbox.flushWith(reporter);
    expect(await file.readAsString(), jsonEncode(payload));
    delivered = true;
    await Outbox().flushWith(reporter);
    expect(attempts.map((item) => item.toMap()), [payload, payload]);
    expect(attempts.first.id, isEmpty);
    expect(attempts.first.timestamp,
        DateTime.fromMillisecondsSinceEpoch(0, isUtc: true));
    expect(attempts.first.context, payload['context']);
    expect(
        attempts.first.exception.devMessage, isNot(contains('fixture detail')));
    expect(file.existsSync(), isFalse);
  });

  test('acknowledges the original key when sanitized IDs coincide', () async {
    final first = _event('r_a');
    final second = _event('r_b');
    final aliased = {...first.toMap(), 'id': second.id, 'marker': 'first'};
    await outbox.enqueue(first.withPayload(aliased));
    await outbox.enqueue(second);

    final attempted = <ReportEvent>[];
    await outbox.flushWith(_Reporter((item) async {
      attempted.add(item);
      return item.toMap()['marker'] == 'first';
    }));

    expect(attempted.map((item) => item.id), [second.id, second.id]);
    expect(attempted.first.toMap(), aliased);
    expect(
        (await outbox.pending()).map((item) => item.toMap()), [second.toMap()]);
    expect(File('${directory.path}/${first.id}.json').existsSync(), isFalse);
  });

  test('filtered nested fields remain intact in the serialized retry',
      () async {
    final event = _event('r_nested');
    final payload = <String, dynamic>{
      'id': 42,
      'timestamp': '<redacted>',
      'handled': '<redacted>',
      'exception': {
        'userMessage': 'ok',
        'devMessage': {'masked': true},
        'metadata': '<redacted>',
        'severity': false,
        'cause': [0],
        'stack': 1,
      },
      'fingerprints': [
        'safe',
        {'masked': true}
      ],
      'breadcrumbs': [
        {'message': 'visible', 'data': '<redacted>'},
        '<redacted>',
      ],
      'attachments': [
        {'name': 'visible'},
        '<redacted>',
      ],
      'context': '<redacted>',
    };
    await outbox.enqueue(event.withPayload(payload));

    final stored = (await outbox.pending()).single;
    expect(stored.id, event.id);
    expect(stored.exception.userMessage, 'ok');
    expect(stored.context, isEmpty);
    expect(stored.fingerprints, ['safe']);
    expect(stored.breadcrumbs.single.message, 'visible');
    expect(stored.attachments.single.name, 'visible');
    expect(stored.toMap(), payload);
    final file = File('${directory.path}/${event.id}.json');
    expect(jsonDecode(await file.readAsString()), payload);
    await Outbox().ack(stored.id);
    expect(file.existsSync(), isFalse);
  });

  test('overlapping flushes acknowledge a queued event once', () async {
    await outbox.enqueue(_event('r_pending'));
    final started = Completer<void>();
    final finish = Completer<bool>();
    final attempted = <String>[];
    final reporter = _Reporter((item) async {
      attempted.add(item.id);
      if (!started.isCompleted) started.complete();
      return finish.future;
    });

    final first = outbox.flushWith(reporter);
    await started.future;
    final second = Outbox().flushWith(reporter);
    await outbox.pending();
    finish.complete(true);
    await Future.wait([first, second]);
    expect(attempted, ['r_pending']);
    expect(await outbox.pending(), isEmpty);
  });

  test('an older delivery does not acknowledge its queued replacement',
      () async {
    final event = _event('r_replace');
    await outbox.enqueue(event);
    final started = Completer<void>();
    final finish = Completer<bool>();
    final flushing = outbox.flushWith(_Reporter((_) {
      started.complete();
      return finish.future;
    }));
    await started.future;
    final replacement = {...event.toMap(), 'revision': 2};
    await Outbox().enqueue(event.withPayload(replacement));
    finish.complete(true);
    await flushing;
    expect((await outbox.pending()).single.toMap(), replacement);
  });

  test('a throwing reporter leaves its record available for retry', () async {
    final event = _event('r_failed');
    await outbox.enqueue(event);
    await expectLater(
      outbox.flushWith(_Reporter((_) async => throw StateError('offline'))),
      throwsStateError,
    );
    expect((await outbox.pending()).single.toMap(), event.toMap());
    await Outbox().flushWith(_Reporter((_) async => true));
    expect(await outbox.pending(), isEmpty);
  });

  test('drops malformed records and preserves other files', () async {
    final event = _event('r_good');
    await outbox.enqueue(event);
    final invalid = File('${directory.path}/r_bad.json');
    final nonObject = File('${directory.path}/r_list.json');
    final nonUtf8 = File('${directory.path}/r_bytes.json');
    final unrelated = File('${directory.path}/note.txt');
    await invalid.writeAsString('{');
    await nonObject.writeAsString('[]');
    await nonUtf8.writeAsBytes([0xff]);
    await unrelated.writeAsString('keep');
    expect((await outbox.pending()).single.toMap(), event.toMap());
    expect(invalid.existsSync(), isFalse);
    expect(nonObject.existsSync(), isFalse);
    expect(nonUtf8.existsSync(), isFalse);
    expect(await unrelated.readAsString(), 'keep');
  });

  for (final actualLock in [false, if (Platform.isMacOS) true]) {
    final kind = actualLock ? 'macOS file flag' : 'portable delete failure';
    test('a locked malformed file cannot strand a later report ($kind)',
        () async {
      final event = _event('r_b');
      await outbox.enqueue(event);
      final malformed = File('${directory.path}/r_a.json');
      await malformed.writeAsString('{');

      Future<void> scanAndFlush() async {
        expect((await outbox.pending()).map((item) => item.id), [event.id]);
        final delivered = <String>[];
        await outbox.flushWith(_Reporter((item) async {
          delivered.add(item.id);
          return true;
        }));
        expect(delivered, [event.id]);
        expect(
            File('${directory.path}/${event.id}.json').existsSync(), isFalse);
        expect(await malformed.readAsString(), '{');
      }

      if (actualLock) {
        await _withMacFileFlag(malformed, scanAndFlush);
      } else {
        await IOOverrides.runWithIOOverrides(
            scanAndFlush, _LockedRecordIO(malformed));
      }
      expect(await outbox.pending(), isEmpty);
      expect(malformed.existsSync(), isFalse);
    });
  }

  test('an acknowledgment failure after delivery is visible to the caller',
      () async {
    final event = _event('r_locked');
    await outbox.enqueue(event);
    final file = File('${directory.path}/${event.id}.json');
    await IOOverrides.runWithIOOverrides(() async {
      await expectLater(outbox.flushWith(_Reporter((_) async => true)),
          throwsA(isA<FileSystemException>()));
    }, _LockedRecordIO(file));
    expect(file.existsSync(), isTrue);
  });

  test('a failed reread after delivery leaves acknowledgement unconfirmed',
      () async {
    final event = _event('r_recheck');
    await outbox.enqueue(event);
    final file = File('${directory.path}/${event.id}.json');
    var received = false;
    await IOOverrides.runWithIOOverrides(() async {
      await expectLater(
        outbox.flushWith(_Reporter((_) async {
          received = true;
          return true;
        })),
        throwsA(isA<FileSystemException>().having(
          (error) => error.message,
          'message',
          'Cannot verify delivered record',
        )),
      );
    }, _LockedRecordIO(file, denyRead: () => received));
    expect(received, isTrue);
    expect((await outbox.pending()).single.toMap(), event.toMap());
  });

  test('an unreadable file survives while readable records can retry',
      () async {
    final event = _event('r_readable');
    final unreadable = _event('r_unreadable');
    await outbox.enqueue(event);
    await outbox.enqueue(unreadable);
    final file = File('${directory.path}/${unreadable.id}.json');
    final chmod = await Process.run('chmod', ['000', file.path]);
    expect(chmod.exitCode, 0);
    try {
      if (await file.openRead().drain<void>().then((_) => true,
          onError: (Object error, StackTrace stack) => false)) {
        markTestSkipped('This user can read files regardless of their mode.');
        return;
      }
      expect((await outbox.pending()).map((item) => item.id), [event.id]);
      expect(file.existsSync(), isTrue);
    } finally {
      if (file.existsSync()) await Process.run('chmod', ['600', file.path]);
    }
    expect((await outbox.pending()).map((item) => item.id),
        [event.id, unreadable.id]);
  }, skip: Platform.isWindows ? 'Uses POSIX file modes.' : false);

  test('generated IDs are distinct and ordered during a burst', () {
    final ids = List.generate(2048, (_) => ReportEvent.generateId());
    expect(ids.toSet().length, ids.length);
    expect(ids, orderedEquals([...ids]..sort()));
  });
}
