import 'dart:io';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/src/reporters/report_payload.dart';
import 'package:bug_handler/src/reporters/share_content.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Native share handoff through the registered share_plus platform.
mixin PlatformSharing on ShareReporterBase {
  static const _directoryPrefix = 'bug_report_';
  static bool _sharePending = false;

  @override
  Future<bool> share(ReportEvent event) async {
    if (_sharePending) return false;
    _sharePending = true;
    Directory? directory;
    var handedOff = false;
    try {
      final cache = await getTemporaryDirectory();
      await cache.create(recursive: true);
      directory = await cache.createTemp(_directoryPrefix);
      final name = _fileName(event, directory);
      final file =
          await generateFile(event, fileName: name, directory: directory);
      final content = shareContent(this, event, name);
      final result = await SharePlus.instance.share(ShareParams(
        files: [XFile(file.path, mimeType: 'application/json')],
        fileNameOverrides: [name],
        subject: content.subject,
        text: content.body,
      ));
      handedOff = result.status != ShareResultStatus.dismissed;
      return handedOff;
    } catch (_) {
      return false;
    } finally {
      _sharePending = false;
      if (directory != null && !handedOff) {
        try {
          await directory.delete(recursive: true);
        } on FileSystemException {
          // Temporary storage may already have been cleared.
        }
      }
    }
  }

  String _fileName(ReportEvent event, Directory directory) {
    final custom = fileNameBuilder?.call(event).trim();
    if (custom != null && custom.isNotEmpty) return jsonFileName(custom);
    final name = jsonFileName(defaultFileName(event));
    if (name != defaultReportFileName(event)) return name;
    // Android stages by basename. Separate every handoff, including replayed
    // reports whose retained IDs and timestamps are identical placeholders.
    final component = directory.path.split(Platform.pathSeparator).last;
    final suffix = component.substring(_directoryPrefix.length);
    return jsonFileName(name, suffix: '_$suffix');
  }
}
