import 'dart:io';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/reporters/report_attachment.dart';
import 'package:meta/meta.dart';
import 'package:path_provider/path_provider.dart';

/// Native file support for reporter subclasses.
mixin ReporterFileSupport {
  /// Writes the retained JSON to [directory] or the app's temporary directory.
  ///
  /// [fileName] overrides the name derived from the retained ID and timestamp.
  @protected
  Future<File> generateFile(
    ReportEvent event, {
    String? fileName,
    Directory? directory,
  }) async {
    final dir = directory ?? await getTemporaryDirectory();
    final attachment = ReportAttachment.fromEvent(event, fileName: fileName);
    final file = File('${dir.path}${Platform.pathSeparator}${attachment.name}');
    await file.parent.create(recursive: true);
    return file.writeAsBytes(attachment.bytes, flush: true);
  }
}
