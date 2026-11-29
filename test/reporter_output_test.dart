@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _TemporaryPathProvider extends PathProviderPlatform {
  _TemporaryPathProvider(this.directory);

  final Directory directory;

  @override
  Future<String> getTemporaryPath() async => directory.path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final rawEvent = ReportEvent(
    id: 'raw-identifier',
    timestamp: DateTime.utc(2003, 1, 2),
    exception: UnexpectedException(
      userMessage: 'raw user message',
      devMessage: 'raw developer message',
      stack: StackTrace.fromString('raw stack'),
    ),
    context: const {'rawContextKey': true},
  );
  final event = rawEvent.withPayload({
    'id': 'visible-id',
    'timestamp': '2030-11-10T00:00:00.000Z',
    'exception': <Object?, Object?>{
      'type': 'VisibleError',
      'severity': 'warning',
      'userMessage': 'visible user message',
      'devMessage': 'visible developer message',
      'stack': 'visible stack',
    },
    'context': <Object?, Object?>{'visibleContextKey': 1},
  });

  test('console summary uses the sanitized fields even in compact mode',
      () async {
    final lines = <String>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => lines.add(message ?? '');
    addTearDown(() => debugPrint = previous);

    expect(await const ConsoleReporter().send(event), isTrue);
    final output = lines.join('\n');
    for (final visible in [
      'visible-id',
      '2030-11-10',
      'VisibleError',
      'warning',
      'visible user message',
      'visible developer message',
      'visible stack',
      'visibleContextKey',
    ]) {
      expect(output, contains(visible));
    }
    for (final hidden in ['raw', 'UnexpectedException', '2003-01-02']) {
      expect(output, isNot(contains(hidden)));
    }
  });

  group('share platform handoff', () {
    const channel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    late Directory directory;
    late Map<Object?, Object?> parameters;
    late List<String> paths;
    String? result;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('reporter_test_');
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TemporaryPathProvider(directory);
      paths = [];
      result = 'selected target';
      messenger.setMockMethodCallHandler(channel, (call) async {
        parameters = call.arguments as Map<Object?, Object?>;
        paths.add((parameters['paths']! as List<Object?>).single! as String);
        return result;
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        PathProviderPlatform.instance = previous;
        await directory.delete(recursive: true);
      });
    });

    test('subject, body, file name and JSON all use the sanitized event',
        () async {
      expect(await const ShareReporter().send(event), isTrue);
      expect(parameters['subject'], contains('visible-id'));
      expect(parameters['subject'], contains('VisibleError'));
      expect(parameters['text'], contains('visible developer message'));
      expect(parameters['text'], contains('visible user message'));
      final file = File(paths.single);
      final fileName = file.uri.pathSegments.last;
      expect(fileName, contains('visible-id'));
      expect(fileName, contains('2030-11-10'));
      expect(parameters['text'], contains(fileName));
      expect(jsonDecode(await file.readAsString()), event.toMap());
      for (final hidden in ['raw', 'UnexpectedException', '2003-01-02']) {
        expect('${parameters['subject']} ${parameters['text']} $fileName',
            isNot(contains(hidden)));
      }
    });

    test('removed fields never fall back to the original event', () async {
      final filtered = rawEvent.withPayload({'allowed': 'ok'});
      expect(await const ShareReporter().share(filtered), isTrue);
      final file = File(paths.single);
      expect(jsonDecode(await file.readAsString()), filtered.toMap());
      for (final hidden in ['raw', 'UnexpectedException', '2003-01-02']) {
        expect(
          '${parameters['subject']} ${parameters['text']} ${file.uri.pathSegments.last}',
          isNot(contains(hidden)),
        );
      }
    });

    test('custom builders receive the event and control its text and name',
        () async {
      final reporter = ShareReporter(
        textBuilder: (input) {
          expect(input, same(event));
          return 'Custom body';
        },
        fileNameBuilder: (input) {
          expect(input, same(event));
          return 'custom.json';
        },
      );
      expect(await reporter.share(event), isTrue);
      expect(parameters['text'], 'Custom body');
      final file = File(paths.single);
      expect(file.uri.pathSegments.last, 'custom.json');
    });

    test('native handoffs with filtered identities have distinct file names',
        () async {
      final first = event.withPayload({'message': 'first'});
      final second = event.withPayload({'message': 'second'});
      for (final item in [first, second]) {
        expect(await const ShareReporter().share(item), isTrue);
      }
      final contents =
          await Future.wait(paths.map((path) => File(path).readAsString()));
      expect(contents, unorderedEquals([first.toJson(), second.toJson()]));
      expect(paths.map((path) => File(path).uri.pathSegments.last).toSet(),
          hasLength(2));
    });

    test(
        'native handoffs of replayed placeholder identities use distinct basenames',
        () async {
      final events = [
        for (final detail in ['first', 'second'])
          ReportEvent.fromMap({
            'id': 'placeholder',
            'timestamp': '2030-01-02T03:04:05.000Z',
            'detail': detail,
          }),
      ];
      for (final event in events) {
        expect(await const ShareReporter().share(event), isTrue);
      }
      final files = paths.map(File.new).toList();
      expect(files.map((file) => file.uri.pathSegments.last).toSet(),
          hasLength(2));
      for (var index = 0; index < events.length; index++) {
        expect(await files[index].readAsString(), events[index].toJson());
      }
    });

    test(
        'long replay basenames preserve the native handoff suffix within 255 bytes',
        () async {
      for (final id in ['a' * 217, '💡' * 55]) {
        final names = <String>{};
        for (final detail in ['first', 'second']) {
          final event = ReportEvent.fromMap({
            'id': id,
            'timestamp': '2030-01-02T03:04:05.000Z',
            'detail': detail,
          });
          expect(await const ShareReporter().share(event), isTrue);
          final file = File(paths.last);
          final name = file.uri.pathSegments.last;
          final suffix = file.parent.path
              .split(Platform.pathSeparator)
              .last
              .substring('bug_report_'.length);
          expect(name, endsWith('_$suffix.json'));
          expect(utf8.encode(name).length, lessThanOrEqualTo(255));
          expect(name, isNot(contains('�')));
          expect(await file.readAsString(), event.toJson());
          names.add(name);
        }
        expect(names, hasLength(2));
      }
    });

    test('another reporter cannot supersede an outstanding native share',
        () async {
      final opened = Completer<void>();
      final close = Completer<void>();
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        if (++calls == 1) {
          opened.complete();
          await close.future;
        }
        return 'selected';
      });
      final first = const ShareReporter().share(event);
      await opened.future;
      try {
        final second =
            const ShareReporter(subjectPrefix: 'Second').share(event);
        expect(await second.timeout(const Duration(seconds: 2)), isFalse);
        expect(calls, 1);
      } finally {
        close.complete();
        expect(await first, isTrue);
      }
      expect(await const ShareReporter().share(event), isTrue);
      expect(calls, 2);
    });

    test('unsupported file sharing returns false', () async {
      String? submitted;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final arguments = call.arguments as Map<Object?, Object?>;
        final path = (arguments['paths']! as List<Object?>).single! as String;
        submitted = await File(path).readAsString();
        throw PlatformException(code: 'file_sharing_unavailable');
      });
      expect(await const ShareReporter().share(event), isFalse);
      expect(submitted, event.toJson());
      expect(await directory.list().toList(), isEmpty);
    });

    test('a failed custom body releases only the current attempt', () async {
      expect(await const ShareReporter().share(event), isTrue);
      final successful = File(paths.single);
      final failed =
          ShareReporter(textBuilder: (_) => throw StateError('fixture'));
      expect(await failed.share(event), isFalse);
      expect((await directory.list().toList()).single.path,
          successful.parent.path);
      expect(await successful.readAsString(), event.toJson());
    });

    test('dismissal is a failed delivery, unavailable feedback is a handoff',
        () async {
      result = '';
      expect(await const ShareReporter().send(event), isFalse);
      expect(await directory.list().toList(), isEmpty);
      result = 'dev.fluttercommunity.plus/share/unavailable';
      expect(await const ShareReporter().send(event), isTrue);
      expect(await File(paths.last).readAsString(), event.toJson());
    });
  });
}
