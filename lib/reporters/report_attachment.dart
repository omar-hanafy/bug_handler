import 'dart:convert';
import 'dart:typed_data';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/src/reporters/report_payload.dart';

/// A named JSON report that can be uploaded or shared on any platform.
final class ReportAttachment {
  /// Encodes the payload retained by [ReportEvent.toMap] as UTF-8 JSON.
  ///
  /// The default name uses only the ID and timestamp retained in that payload.
  /// A nonblank [fileName] overrides it. Both names are sanitized for use as a
  /// single file name and end in `.json`. Long names are shortened at a Unicode
  /// character boundary to fit within 255 UTF-8 bytes.
  ReportAttachment.fromEvent(ReportEvent event, {String? fileName})
      : name = fileName == null || fileName.trim().isEmpty
            ? defaultReportFileName(event)
            : jsonFileName(fileName.trim()),
        _bytes = utf8.encode(event.toJson());

  final Uint8List _bytes;

  /// Suggested file name, including the JSON extension.
  final String name;

  /// The media type of [bytes].
  String get mimeType => 'application/json';

  /// A fresh byte array containing the serialized report.
  ///
  /// Callers can pass it to native or browser APIs and mutate it without
  /// changing the attachment.
  Uint8List get bytes => Uint8List.fromList(_bytes);
}
