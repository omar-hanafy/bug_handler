import 'dart:math';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/reporters/reporter.dart';
import 'package:bug_handler/src/reporters/report_payload.dart';
import 'package:flutter/foundation.dart';

/// A development reporter that logs the fields retained by [ReportEvent.toMap].
///
/// Designed for non-production environments. Returns `true` on send for easy pipelines.
class ConsoleReporter extends Reporter {
  /// Creates a console reporter with optional formatting and verbosity controls.
  const ConsoleReporter({
    this.enabled = true,
    this.prettyJson = false,
    this.maxContextKeysPreview = 12,
    this.maxMessageLength = 240,
  });

  /// If false, send() is a no-op that returns false.
  final bool enabled;

  /// Whether to print the entire JSON payload (can be verbose).
  final bool prettyJson;

  /// Maximum number of top-level context keys to preview inline.
  final int maxContextKeysPreview;

  /// Truncate long messages for readability.
  final int maxMessageLength;

  @override
  Future<bool> send(ReportEvent event) async {
    if (!enabled) return false;

    final payload = event.toMap();
    final exception = payload.fields('exception');
    final context = payload.fields('context');
    final ctxKeys = context.keys.take(maxContextKeysPreview).join(', ');
    final severity = exception.text('severity');

    debugPrint('────────────────────────────────────────────────────────');
    debugPrint('[BugReport][Console] id=${payload.text('id') ?? '-'} '
        'ts=${payload.text('timestamp') ?? '-'}');
    debugPrint('• type=${exception.text('type') ?? '-'}  '
        'severity=${severity == null ? '-' : 'Severity.$severity'}');
    if (exception.text('userMessage') case final String message) {
      debugPrint('• userMessage: ${_truncate(message, maxMessageLength)}');
    }
    if (exception.text('devMessage') case final String message) {
      debugPrint('• devMessage : ${_truncate(message, maxMessageLength)}');
    }
    if (ctxKeys.isNotEmpty) {
      debugPrint(
          '• context    : {$ctxKeys${context.length > maxContextKeysPreview ? ', …' : ''}} '
          '(total: ${context.length})');
    } else {
      debugPrint('• context    : {}');
    }
    if (exception.text('stack') case final String stack) {
      final top = _firstLines(stack, 6);
      debugPrint('• stack:\n$top');
    }
    if (prettyJson) {
      // Print full JSON (can be large).
      debugPrint('• json: ${event.toJson()}');
    }
    debugPrint('────────────────────────────────────────────────────────');

    return true;
  }

  String _truncate(String input, int maxLen) {
    if (input.length <= maxLen) return input;
    return '${input.substring(0, max(0, maxLen - 1))}…';
  }

  String _firstLines(String input, int lines) {
    final parts = input.split('\n');
    final take = min(parts.length, lines);
    return parts.take(take).join('\n');
  }
}
