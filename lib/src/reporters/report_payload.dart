import 'dart:convert';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/src/json_object.dart';

/// Fields a built-in reporter can display after sanitizers have removed,
/// rewritten, or replaced parts of a report.
extension ReportPayloadFields on Map<String, dynamic> {
  /// The nonempty text at [key], if retained as a string.
  String? text(String key) {
    final value = this[key];
    return value is String && value.isNotEmpty ? value : null;
  }

  /// The fields retained at [key], or an empty map if the object was removed.
  Map<String, Object?> fields(String key) =>
      jsonObject(this[key]) ?? const <String, Object?>{};
}

final _unsafeFileCharacters = RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]');
final _trailingDotsAndSpaces = RegExp(r'[. ]+$');
final _windowsDeviceName = RegExp(
  r'^(con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[1-9¹²³]) *(?:\.|$)',
  caseSensitive: false,
);

/// A single JSON file name within 255 UTF-8 bytes, including the optional
/// native handoff [suffix] and extension.
String jsonFileName(String name, {String suffix = ''}) {
  var safe = name
      .replaceAll(_unsafeFileCharacters, '_')
      .replaceFirst(_trailingDotsAndSpaces, '');
  if (safe.isEmpty) safe = 'bug_report';
  const extension = '.json';
  final stem = safe.endsWith(extension)
      ? safe.substring(0, safe.length - extension.length)
      : safe;
  final ending = '$suffix$extension';
  final bytes = utf8.encode(stem);
  final budget = 255 - utf8.encode(ending).length;
  String fitStem(int end) {
    if (bytes.length <= end) return stem;
    // If the cut falls inside a scalar, back up to its leading byte.
    while ((bytes[end] & 0xc0) == 0x80) {
      end--;
    }
    return utf8.decoder.convert(bytes, 0, end);
  }

  final nameWithinBudget = '${fitStem(budget)}$ending';
  // Truncation can itself expose a reserved basename.
  if (_windowsDeviceName.hasMatch(nameWithinBudget)) {
    return '_${fitStem(budget - 1)}$ending';
  }
  return nameWithinBudget;
}

/// The JSON file name derived from the fields retained in a report.
String defaultReportFileName(ReportEvent event) {
  final payload = event.toMap();
  final name = [
    'bug_report',
    if (payload.text('id') case final String id) id,
    if (payload.text('timestamp') case final String timestamp)
      timestamp.replaceAll(':', '').replaceAll('.', ''),
  ].join('_');
  return jsonFileName('$name.json');
}
