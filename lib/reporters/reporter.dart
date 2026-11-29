import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/src/reporters/report_payload.dart';
import 'package:bug_handler/src/reporters/reporter_file_io.dart'
    if (dart.library.js_interop) 'package:bug_handler/src/reporters/reporter_file_web.dart';
import 'package:meta/meta.dart';

export 'package:bug_handler/reporters/report_attachment.dart';

/// Base contract for delivering [ReportEvent]s to one or more destinations.
///
/// Implementations should be resilient and never throw; return `false` on
/// delivery failure so the pipeline can fallback (e.g., queue to outbox).
abstract class Reporter with ReporterFileSupport {
  /// Const constructor to support lightweight subclasses.
  const Reporter();

  /// Sends a [ReportEvent] to the remote/system of choice.
  ///
  /// Returns `true` iff the event was successfully delivered.
  Future<bool> send(ReportEvent event);

  /// User-initiated sharing of a [ReportEvent] (e.g., via share sheet).
  ///
  /// Default is a no-op; override in reporters that support manual sharing.
  Future<bool> share(ReportEvent event) async => false;

  /// A JSON file name derived from the ID and timestamp retained in the payload.
  @protected
  String defaultFileName(ReportEvent event) => defaultReportFileName(event);
}
