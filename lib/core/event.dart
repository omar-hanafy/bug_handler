import 'dart:convert';
import 'dart:math';

import 'package:bug_handler/core/config.dart';
import 'package:bug_handler/exceptions/base_exception.dart';
import 'package:bug_handler/src/error_description.dart';

/// A compact, typed breadcrumb.
/// Keep payload small; for large blobs prefer attachments or context providers.
class Breadcrumb {
  /// Creates a breadcrumb entry with the given timestamp, message, and metadata.
  const Breadcrumb({
    required this.timestamp,
    required this.message,
    this.data = const {},
  });

  /// Rehydrates a breadcrumb from its serialized map form.
  factory Breadcrumb.fromMap(Map<String, dynamic> map) => Breadcrumb(
        timestamp: _timestamp(map['ts']),
        message: _value<String>(map['message']) ?? '',
        data: _map(map['data']),
      );

  /// Moment in time when the breadcrumb was recorded.
  final DateTime timestamp;

  /// Human-readable diagnostic message.
  final String message;

  /// Optional structured metadata associated with the breadcrumb.
  final Map<String, dynamic> data;

  /// Serializes the breadcrumb back to a JSON-friendly map.
  Map<String, dynamic> toMap() => <String, dynamic>{
        'ts': timestamp.toIso8601String(),
        'message': message,
        if (data.isNotEmpty) 'data': data,
      };
}

/// Lightweight attachment descriptor (payload sourcing is implementation-defined).
class Attachment {
  /// Creates an attachment descriptor with a display [name] and [contentType].
  const Attachment({
    required this.name,
    required this.contentType,
  });

  /// Rehydrates an attachment from a serialized map.
  factory Attachment.fromMap(Map<String, dynamic> map) => Attachment(
        name: _value<String>(map['name']) ?? '',
        contentType: _value<String>(map['contentType']) ?? '',
      );

  /// Human-readable attachment name.
  final String name;

  /// Mime type describing the attachment payload.
  final String contentType;

  /// Serializes the attachment to a JSON-friendly map.
  Map<String, dynamic> toMap() => <String, dynamic>{
        'name': name,
        'contentType': contentType,
      };
}

/// Canonical, serializable error event.
/// This object is immutable; sanitized payload can be embedded via [withPayload].
class ReportEvent {
  /// Constructs an immutable report event with optional initial payload.
  const ReportEvent({
    required this.id,
    required this.exception,
    required this.context,
    required this.timestamp,
    this.fingerprints = const [],
    this.breadcrumbs = const [],
    this.attachments = const [],
    this.handled = true,
    Map<String, dynamic>? payload,
  }) : _payload = payload;

  // ---- deserialization helpers for outbox ----

  /// Recreates a [ReportEvent] from a JSON string.
  factory ReportEvent.fromJson(String json) =>
      ReportEvent.fromMap(jsonDecode(json) as Map<String, dynamic>);

  /// Rehydrates an event, including a payload trimmed or rewritten by filters.
  ///
  /// [toMap] retains the supplied payload. Typed fields use the values that
  /// still match their types. An unavailable ID becomes an empty string and
  /// an unavailable timestamp becomes the Unix epoch in UTC.
  factory ReportEvent.fromMap(Map<String, dynamic> map) {
    final exception = map['exception'];
    return ReportEvent(
      id: _value<String>(map['id']) ?? '',
      exception: exception is Map<Object?, Object?>
          ? SerializedException.fromMap(exception.cast<String, dynamic>())
          : SerializedException(
              userMessage: 'Unknown error',
              devMessage: 'Unknown error',
              stack: StackTrace.empty,
            ),
      context: _map(map['context']),
      timestamp: _timestamp(map['timestamp']),
      fingerprints: _value<List<Object?>>(map['fingerprints'])
              ?.whereType<String>()
              .toList() ??
          const [],
      breadcrumbs: _objects(map['breadcrumbs'], Breadcrumb.fromMap),
      attachments: _objects(map['attachments'], Attachment.fromMap),
      handled: _value<bool>(map['handled']) ?? true,
      payload: Map<String, dynamic>.from(map),
    );
  }

  /// Stable identifier for the event.
  final String id;

  /// The captured exception details.
  final BaseException exception;

  /// Structured diagnostic context gathered for the event.
  final Map<String, dynamic> context;

  /// Timestamp for when the event was created.
  final DateTime timestamp;

  /// Fingerprint hints used for deduplication and grouping.
  final List<String> fingerprints;

  /// Breadcrumbs leading up to the event.
  final List<Breadcrumb> breadcrumbs;

  /// Attachments associated with the event.
  final List<Attachment> attachments;

  /// Whether the error was handled (caught) at the call site.
  final bool handled;

  /// An optional pre-sanitized payload (serialized form).
  final Map<String, dynamic>? _payload;

  static int _lastMicros = 0;
  static final _random = Random();

  /// Generates IDs in increasing time order within the current isolate.
  ///
  /// A random suffix distinguishes simultaneous captures in separate isolates
  /// or browser tabs that share the same queue.
  static String generateId() {
    _lastMicros = max(DateTime.now().microsecondsSinceEpoch, _lastMicros + 1);
    // Letters avoid adding digits that could trigger a card-number filter.
    final suffix = String.fromCharCodes(
      Iterable.generate(10, (_) => 0x61 + _random.nextInt(26)),
    );
    return 'r_${_lastMicros.toRadixString(36)}_$suffix';
  }

  /// Returns the serialized map (prefer sanitized payload when present).
  Map<String, dynamic> toMap() =>
      _payload ??
      <String, dynamic>{
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'handled': handled,
        'exception': <String, dynamic>{
          'type': exception.runtimeType.toString(),
          'userMessage': exception.userMessage,
          'devMessage': exception.devMessage,
          'severity': exception.severity.name,
          'metadata': exception.metadata,
          if (exception.cause case final cause?) 'cause': describeError(cause),
          if (exception.stack != null) 'stack': exception.stack.toString(),
        },
        'context': context,
        if (fingerprints.isNotEmpty) 'fingerprints': fingerprints,
        if (breadcrumbs.isNotEmpty)
          'breadcrumbs': breadcrumbs.map((b) => b.toMap()).toList(),
        if (attachments.isNotEmpty)
          'attachments': attachments.map((a) => a.toMap()).toList(),
      };

  /// Serializes the event to a JSON string.
  String toJson() => jsonEncode(toMap());

  /// Returns a copy of the event with updated fields.
  ReportEvent copyWith({
    String? id,
    BaseException? exception,
    Map<String, dynamic>? context,
    DateTime? timestamp,
    List<String>? fingerprints,
    List<Breadcrumb>? breadcrumbs,
    List<Attachment>? attachments,
    bool? handled,
  }) {
    return ReportEvent(
      id: id ?? this.id,
      exception: exception ?? this.exception,
      context: context ?? this.context,
      timestamp: timestamp ?? this.timestamp,
      fingerprints: fingerprints ?? this.fingerprints,
      breadcrumbs: breadcrumbs ?? this.breadcrumbs,
      attachments: attachments ?? this.attachments,
      handled: handled ?? this.handled,
      payload: _payload,
    );
  }

  /// Returns a copy embedding a pre-sanitized payload.
  ReportEvent withPayload(Map<String, dynamic> payload) => ReportEvent(
        id: id,
        exception: exception,
        context: context,
        timestamp: timestamp,
        fingerprints: fingerprints,
        breadcrumbs: breadcrumbs,
        attachments: attachments,
        handled: handled,
        payload: payload,
      );
}

/// A generic, serializable exception used when reconstructing events from JSON.
/// This allows outbox -> pipeline replay without requiring the original subtype.
class SerializedException extends BaseException {
  /// Creates a serializable wrapper around exception details.
  SerializedException({
    required super.userMessage,
    required super.devMessage,
    super.cause,
    super.stack,
    super.metadata = const {},
    super.severity = Severity.error,
    super.isReportable = true,
  });

  /// Rehydrates a serialized exception from a JSON map.
  factory SerializedException.fromMap(Map<String, dynamic> map) {
    final stackStr = _value<String>(map['stack']);
    final sevName = _value<String>(map['severity']);

    return SerializedException(
      userMessage: _value<String>(map['userMessage']) ?? 'An error occurred',
      devMessage: _value<String>(map['devMessage']) ?? 'Unknown error',
      cause: _value<String>(map['cause']),
      stack:
          stackStr == null ? StackTrace.empty : StackTrace.fromString(stackStr),
      metadata: _map(map['metadata']),
      severity: Severity.values.firstWhere(
        (s) => s.name == sevName,
        orElse: () => Severity.error,
      ),
    );
  }
}

T? _value<T>(Object? value) => value is T ? value : null;

Map<String, dynamic> _map(Object? value) =>
    value is Map<Object?, Object?> ? value.cast<String, dynamic>() : const {};

final _epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

DateTime _timestamp(Object? value) =>
    value is String ? DateTime.tryParse(value) ?? _epoch : _epoch;

List<T> _objects<T>(
  Object? value,
  T Function(Map<String, dynamic>) decode,
) =>
    [
      if (value is List<Object?>)
        for (final item in value)
          if (item is Map<Object?, Object?>)
            decode(item.cast<String, dynamic>()),
    ];
