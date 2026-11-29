@TestOn('vm')
library;

import 'dart:io';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:share_plus_platform_interface/share_plus_platform_interface.dart';

class _PathProvider extends PathProviderPlatform {
  _PathProvider(this.directory);

  final Directory directory;

  @override
  Future<String> getTemporaryPath() async => directory.path;
}

class _FileReporter extends ShareReporter {
  File? generated;

  @override
  Future<File> generateFile(ReportEvent event,
      {String? fileName, Directory? directory}) async {
    final file = await super
        .generateFile(event, fileName: fileName, directory: directory);
    generated = file;
    return file;
  }

  Future<File> file(ReportEvent event, {String? name}) =>
      generateFile(event, fileName: name);

  @override
  String defaultFileName(ReportEvent event) => 'custom/retained';
}

class _RecordingPlatform extends SharePlatform {
  late ShareParams received;

  @override
  Future<ShareResult> share(ShareParams params) async {
    received = params;
    return ShareResult.unavailable;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final event = ReportEvent(
    id: 'native-event',
    exception: UnexpectedException(devMessage: 'fixture'),
    context: const {'message': 'é'},
    timestamp: DateTime.utc(2026),
  );
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('reporter_hooks_');
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PathProvider(directory);
    addTearDown(() async {
      PathProviderPlatform.instance = previous;
      await directory.delete(recursive: true);
    });
  });

  test('native file helper matches portable bytes and name, including defaults',
      () async {
    final reporter = _FileReporter();
    for (final name in <String?>[
      null,
      '  ',
      'my/custom',
      'my\x00file',
      'NUL.json',
      'trailing.json. '
    ]) {
      final filtered = event.withPayload({'id': 'allowed', 'note': 'résumé'});
      final file = await reporter.file(filtered, name: name);
      final attachment = ReportAttachment.fromEvent(filtered, fileName: name);
      expect(file.uri.pathSegments.last, attachment.name);
      expect(await file.readAsBytes(), attachment.bytes);
    }
  });

  test('native sharing uses the registered platform and subclass file hooks',
      () async {
    final previous = SharePlatform.instance;
    final plugin = _RecordingPlatform();
    SharePlatform.instance = plugin;
    addTearDown(() => SharePlatform.instance = previous);

    final reporter = _FileReporter();
    expect(await reporter.send(event), isTrue);
    final file = reporter.generated!;
    expect(plugin.received.files!.single.path, file.path);
    expect(plugin.received.fileNameOverrides, ['custom_retained.json']);
    expect(await file.readAsBytes(), ReportAttachment.fromEvent(event).bytes);
  });
}
