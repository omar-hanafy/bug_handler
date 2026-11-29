import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/reporters/reporter.dart';
import 'package:bug_handler/src/reporters/report_payload.dart';

/// Settings common to browser and native share reporters.
abstract class ShareReporterBase extends Reporter {
  /// Configures the optional subject, text and filename builders.
  const ShareReporterBase({
    this.subjectPrefix = 'Bug Report',
    this.textBuilder,
    this.fileNameBuilder,
  });

  /// Subject prefix displayed in the share sheet (email clients, etc.).
  final String subjectPrefix;

  /// Optional share body builder. Read [ReportEvent.toMap] for sanitized fields.
  /// The default body summarizes the fields retained in that payload.
  final String Function(ReportEvent event)? textBuilder;

  /// Optional file name builder. Read [ReportEvent.toMap] for sanitized fields.
  /// Without a nonblank override, native handoffs append a unique suffix to
  /// the standard report name. A distinct [Reporter.defaultFileName] override
  /// keeps its sanitized name.
  final String Function(ReportEvent event)? fileNameBuilder;

  @override
  Future<bool> send(ReportEvent event) => share(event);
}

/// Builds share metadata from fields retained in the serialized event.
({String subject, String body}) shareContent(
  ShareReporterBase reporter,
  ReportEvent event,
  String fileName,
) {
  final payload = event.toMap();
  final exception = payload.fields('exception');
  final id = payload.text('id');
  final timestamp = payload.text('timestamp');
  final type = exception.text('type');
  final severity = exception.text('severity');
  final subject = [
    reporter.subjectPrefix,
    if (id != null) id,
    if (type != null) type,
    if (severity != null) 'Severity.$severity',
  ].join(' • ');
  final body = reporter.textBuilder?.call(event) ??
      [
        'A bug report has been generated.',
        if (id != null) 'ID: $id',
        if (timestamp != null) 'When: $timestamp',
        if (type != null) 'Type: $type',
        if (severity != null) 'Severity: Severity.$severity',
        if (exception.text('userMessage') case final String message)
          'User Message: $message',
        if (exception.text('devMessage') case final String message)
          'Dev Message: $message',
        'The full JSON payload is attached as $fileName.',
      ].join('\n');
  return (subject: subject, body: body);
}
