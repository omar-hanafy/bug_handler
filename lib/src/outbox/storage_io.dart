import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Stores each report under its original filename in application documents.
final class OutboxStorage {
  OutboxStorage._(this._directory);

  final Directory _directory;

  /// Opens the existing queue or creates its directory on first use.
  static Future<OutboxStorage> open() async {
    final documents = await getApplicationDocumentsDirectory();
    final directory = Directory('${documents.path}/bug_report_outbox');
    return OutboxStorage._(await directory.create(recursive: true));
  }

  File _file(String id) {
    if (id.contains('/') || id.contains(Platform.pathSeparator)) {
      throw ArgumentError.value(
          id, 'id', 'Must be a single filename component');
    }
    return File('${_directory.path}/$id.json');
  }

  /// Returns the IDs of complete records, excluding temporary files and links.
  Future<List<String>> ids() async {
    final ids = <String>[];
    await for (final entry in _directory.list(followLinks: false)) {
      if (entry is File && entry.path.endsWith('.json')) {
        final name = entry.uri.pathSegments.last;
        ids.add(name.substring(0, name.length - '.json'.length));
      }
    }
    return ids;
  }

  /// Returns null if a record disappeared or temporarily cannot be read.
  Future<String?> read(String id) async {
    try {
      return await _contents(_file(id));
    } on FileSystemException {
      return null;
    }
  }

  Future<String> _contents(File file) async {
    final bytes = await file.readAsBytes();
    try {
      return utf8.decode(bytes);
    } on FormatException {
      // Treat invalid UTF-8 as malformed JSON when scanning the queue.
      return '';
    }
  }

  /// Finishes writing the JSON before exposing it to readers at its final path.
  Future<void> write(String id, String json) async {
    final destination = _file(id);
    final staging = await _directory.createTemp('.write-');
    try {
      final file = File('${staging.path}/payload');
      await file.writeAsString(json, flush: true);
      await file.rename(destination.path);
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Attempts to clean up malformed JSON while leaving later records available.
  Future<void> discardMalformed(String id, String json) async {
    try {
      await remove(id, ifMatches: json);
    } on FileSystemException {
      // A locked file can be cleaned up during a later scan.
    }
  }

  /// Deletes a record if it is present and still matches [ifMatches], if given.
  Future<void> remove(String id, {String? ifMatches}) async {
    final file = _file(id);
    try {
      if (ifMatches != null && await _contents(file) != ifMatches) return;
      await file.delete();
    } on PathNotFoundException {
      // Already acknowledged.
    }
  }
}
