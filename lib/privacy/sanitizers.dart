// Sanitization pipeline for privacy and size control.
//
// Sanitizers operate on JSON-like `Map<String, dynamic>` payloads and are
// typically invoked by the client configuration before delivery:
//
// ```dart
// var data = event.toMap();
// for (final s in config.sanitizers) {
//   data = s.sanitize(data);
// }
// final sanitizedEvent = event.withPayload(data);
// ```
//
// This file provides:
// - [Sanitizer] interface
// - [SanitizerChain] composition
// - [DefaultSanitizer] (key-based + content-based masking)
// - [RegexValueSanitizer] (pattern rewrites)
// - [MaxDepthSanitizer] (prune deep structures)
// - [TruncatingSanitizer] (cap string/list/map lengths)
// - [SizeBudgetSanitizer] (UTF-8 JSON byte limit)
// - [FilterSanitizer] (bridges filters with sanitizers)
import 'dart:collection';
import 'dart:convert';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/privacy/filters.dart';
import 'package:bug_handler/src/json_object.dart';

/// Base interface for sanitizers.
mixin Sanitizer {
  /// Returns a new sanitized map. The input is never mutated.
  Map<String, dynamic> sanitize(Map<String, dynamic> data);
}

/// Compose sanitizers in order.
class SanitizerChain implements Sanitizer {
  /// Creates a sanitizer chain that applies [sanitizers] sequentially.
  SanitizerChain(this.sanitizers);

  /// Sanitizers executed in sequence.
  final List<Sanitizer> sanitizers;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    var out = Map<String, dynamic>.unmodifiable(data);
    for (final s in sanitizers) {
      out = Map<String, dynamic>.unmodifiable(s.sanitize(out));
    }
    return out;
  }
}

/// Bridge to apply a [DataFilter] as a [Sanitizer].
class FilterSanitizer implements Sanitizer {
  /// Wraps a [DataFilter] so it can be used as a sanitizer in pipelines.
  FilterSanitizer(this.filter);

  /// Underlying filter invoked during sanitization.
  final DataFilter filter;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) =>
      filter.apply(data);
}

/// Default, privacy-first sanitizer that masks known sensitive fields by key
/// (e.g., "password", "token", "authorization", etc.) and optionally applies
/// content-based masking for values that *look* like secrets (JWTs, access
/// keys, long base64 tokens, card numbers).
class DefaultSanitizer implements Sanitizer {
  /// Creates a default sanitizer with optional overrides for matching and masking.
  DefaultSanitizer({
    SensitiveFieldMatcher? matcher,
    MaskingStrategy? fieldMask,
    MaskingStrategy? contentMask,
    this.enableContentBasedDetection = true,
  })  : _matcher = matcher ?? SensitiveFieldMatcher(),
        _fieldMask = fieldMask ?? const MaskingStrategy(),
        _contentMask =
            contentMask ?? const MaskingStrategy(keepStart: 2, keepEnd: 2);

  final SensitiveFieldMatcher _matcher;
  final MaskingStrategy _fieldMask;
  final MaskingStrategy _contentMask;

  /// If true, values that *look* like secrets are masked even if their keys
  /// are not sensitive (e.g., raw tokens in arrays).
  final bool enableContentBasedDetection;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    return _sanitizeMap(data, const []);
  }

  Object _sanitizeAny(Object? value, List<String> path) {
    final object = jsonObject(value);
    if (object != null) {
      return _sanitizeMap(object, path);
    }
    if (value is List) {
      return _sanitizeList(value, path);
    }
    if (value is String) {
      // If any path segment is sensitive, mask aggressively.
      if (_matcher.matchesAny(path)) return _fieldMask.mask(value);
      if (enableContentBasedDetection) {
        final detected = _detectSecretLike(value);
        if (detected) return _contentMask.mask(value);
      }
      // Special handling: credit-card-like digits
      if (_looksLikeCardNumber(value, path)) {
        return _contentMask.maskCard(value);
      }
      return value;
    }
    return value ?? '';
  }

  Map<String, dynamic> _sanitizeMap(
      Map<String, dynamic> input, List<String> path) {
    final out = <String, dynamic>{};
    input.forEach((k, v) {
      final p = [...path, k.toLowerCase()];
      if (_matcher.matches(k)) {
        out[k] = _fieldMask.mask(_stringify(v));
      } else {
        out[k] = _sanitizeAny(v, p);
      }
    });
    return out;
  }

  List<dynamic> _sanitizeList(List<dynamic> input, List<String> path) {
    return input.map((v) => _sanitizeAny(v, path)).toList(growable: true);
  }

  bool _detectSecretLike(String s) {
    // JWT: header.payload.signature (two dots) with base64url segments.
    if (_jwtRegex.hasMatch(s)) return true;
    // AWS Access Key ID (AKIA... or ASIA...) style
    if (_awsAccessKeyId.hasMatch(s)) return true;
    // Long base64/base62 tokens
    if (_longToken.hasMatch(s)) return true;
    // Bearer tokens in headers
    if (_bearerRegex.hasMatch(s)) return true;
    return false;
  }

  bool _looksLikeCardNumber(String s, List<String> path) {
    final digits = s.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 13 || digits.length > 19) return false;
    // The event and breadcrumb encoders write ISO timestamps that can have
    // 17 digits. Keep them parseable for outbox replay.
    if (path case ['timestamp'] || ['breadcrumbs', 'ts']) {
      return DateTime.tryParse(s)?.toIso8601String() != s;
    }
    return true;
  }
}

/// Rewrites any string values that match a given regex to a replacement.
/// Useful for emails/phones if you want to aggressively strip PII.
class RegexValueSanitizer implements Sanitizer {
  /// Creates a regex-based sanitizer with replacement [rules].
  RegexValueSanitizer(this.rules);

  /// Map of pattern → replacement (applied to all strings recursively).
  final Map<RegExp, String> rules;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    Object walk(Object? v) {
      final object = jsonObject(v);
      if (object != null) {
        return object.map((k, val) => MapEntry(k, walk(val)));
      } else if (v is List) {
        return v.map(walk).toList();
      } else if (v is String) {
        var s = v;
        for (final entry in rules.entries) {
          s = s.replaceAll(entry.key, entry.value);
        }
        return s;
      }
      return v ?? '';
    }

    return walk(data) as Map<String, dynamic>;
  }
}

/// Prunes nested structures beyond [maxDepth]. Replaces pruned nodes with
/// a marker to signal redaction.
class MaxDepthSanitizer implements Sanitizer {
  /// Creates a depth limiter that replaces deep structures beyond [maxDepth].
  const MaxDepthSanitizer(
      {this.maxDepth = 8, this.redactionMarker = '<redacted:depth>'});

  /// Maximum depth allowed before structures are redacted.
  final int maxDepth;

  /// Marker stored in place of pruned data.
  final String redactionMarker;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    Object walk(Object? v, int depth) {
      if (depth >= maxDepth) return redactionMarker;
      final object = jsonObject(v);
      if (object != null) {
        return object.map((k, val) => MapEntry(k, walk(val, depth + 1)));
      } else if (v is List) {
        return v.map((it) => walk(it, depth + 1)).toList();
      }
      return v ?? '';
    }

    return walk(data, 0) as Map<String, dynamic>;
  }
}

/// Caps string length, list length, and map entry count to prevent
/// oversized payloads.
class TruncatingSanitizer implements Sanitizer {
  /// Creates a truncating sanitizer with caps for strings, lists, and maps.
  const TruncatingSanitizer({
    this.maxString = 1000,
    this.maxList = 200,
    this.maxMapEntries = 200,
    this.overflowMarker = '…',
  });

  /// Maximum characters permitted for string values.
  final int maxString;

  /// Maximum items permitted for list values.
  final int maxList;

  /// Maximum entries permitted for map values.
  final int maxMapEntries;

  /// Marker appended to indicate truncated content.
  final String overflowMarker;

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    Object walk(Object? v) {
      if (v is String) {
        if (v.length > maxString) {
          return v.substring(0, maxString) + overflowMarker;
        }
        return v;
      } else if (v is List) {
        if (v.length > maxList) {
          final head = v.take(maxList).map(walk).toList();
          return [
            ...head,
            '[$overflowMarker ${v.length - maxList} more items]'
          ];
        }
        return v.map(walk).toList();
      }
      final object = jsonObject(v);
      if (object != null) {
        if (object.length > maxMapEntries) {
          final keys = object.keys.take(maxMapEntries);
          final trimmed = <String, dynamic>{};
          for (final k in keys) {
            trimmed[k] = walk(object[k]);
          }
          trimmed['__truncated__'] =
              '${object.length - maxMapEntries} more entries $overflowMarker';
          return trimmed;
        }
        return object.map((k, val) => MapEntry(k, walk(val)));
      }
      return v ?? '';
    }

    return walk(data) as Map<String, dynamic>;
  }
}

/// Limits the size of the UTF-8 encoded JSON object to [maxBytes].
///
/// The largest optional values are replaced with [overflowMarker] first. If
/// the markers do not fit, optional entries are removed. [pinnedTopLevelKeys]
/// undergo the same trimming only after all optional entries are gone.
/// A one-byte budget returns an empty map, the smallest JSON object (two bytes).
class SizeBudgetSanitizer implements Sanitizer {
  /// Creates a size budget sanitizer that trims payloads to [maxBytes].
  SizeBudgetSanitizer({
    required this.maxBytes,
    this.pinnedTopLevelKeys = const {'exception', 'timestamp', 'fingerprints'},
    this.overflowMarker = '<redacted:size>',
  }) : assert(maxBytes > 0, 'maxBytes must be greater than zero');

  /// Maximum payload size in UTF-8 bytes, including keys and JSON punctuation.
  final int maxBytes;

  /// Top-level keys to retain as long as the budget allows.
  final Set<String> pinnedTopLevelKeys;

  /// Replacement for an oversized value when the marker fits.
  final String overflowMarker;

  static final _encoder = JsonUtf8Encoder();

  @override
  Map<String, dynamic> sanitize(Map<String, dynamic> data) {
    final out = Map<String, dynamic>.of(data);
    var bytes = _encoder.convert(out).length;
    if (bytes <= maxBytes) return out;

    final markerBytes = _encoder.convert(overflowMarker).length;
    final optional = <_SizedEntry>[];
    final pinned = <_SizedEntry>[];
    for (final entry in out.entries) {
      final group = pinnedTopLevelKeys.contains(entry.key) ? pinned : optional;
      group.add(_SizedEntry(
        entry.key,
        _encoder.convert(entry.key).length,
        _encoder.convert(entry.value).length,
      ));
    }

    for (final group in [optional, pinned]) {
      group.sort((a, b) => b.valueBytes.compareTo(a.valueBytes));
      for (final entry in group) {
        if (entry.valueBytes <= markerBytes) continue;
        out[entry.key] = overflowMarker;
        bytes -= entry.valueBytes - markerBytes;
        entry.valueBytes = markerBytes;
        if (bytes <= maxBytes) return out;
      }

      group.sort((a, b) => b.entryBytes.compareTo(a.entryBytes));
      for (final entry in group) {
        out.remove(entry.key);
        bytes -= entry.entryBytes;
        if (out.isNotEmpty) bytes--; // One fewer comma between entries.
        if (bytes <= maxBytes) return out;
      }
    }
    return out;
  }
}

final class _SizedEntry {
  _SizedEntry(this.key, this.keyBytes, this.valueBytes);

  final String key;
  final int keyBytes;
  int valueBytes;

  int get entryBytes => keyBytes + 1 + valueBytes; // JSON key, colon and value.
}

/// Convenience to apply a sanitizer directly to a [ReportEvent].
extension ReportEventSanitizer on Sanitizer {
  /// Returns a copy of [event] with the sanitized payload embedded.
  ReportEvent sanitizeEvent(ReportEvent event) {
    final m = event.toMap();
    final s = sanitize(m);
    return event.withPayload(s);
  }
}

/// Matches sensitive keys and/or path segments.
class SensitiveFieldMatcher {
  /// Creates a matcher with optional [extraKeys] to extend the defaults.
  SensitiveFieldMatcher({Set<String>? extraKeys})
      : keys = LinkedHashSet<String>(
          equals: (a, b) => _normalize(a) == _normalize(b),
          hashCode: (key) => _normalize(key).hashCode,
        )
          ..addAll(_defaultSensitiveKeys)
          ..addAll(extraKeys ?? const {});

  static final _separators = RegExp(r'[-_\s]');
  static String _normalize(String key) =>
      key.toLowerCase().replaceAll(_separators, '');

  /// Key names to mask, ignoring case, dashes, underscores, and whitespace.
  final Set<String> keys;

  /// Returns true if the immediate key is sensitive.
  bool matches(String key) => keys.contains(key);

  /// Returns true if any path segment is sensitive.
  bool matchesAny(Iterable<String> pathSegments) {
    for (final seg in pathSegments) {
      if (matches(seg)) return true;
    }
    return false;
  }
}

/// Strategy for masking strings while preserving limited structure.
class MaskingStrategy {
  /// Creates a masking strategy describing how many characters to keep visible.
  const MaskingStrategy({
    this.maskChar = '*',
    this.keepStart = 1,
    this.keepEnd = 1,
    this.minMasked = 2,
  })  : assert(keepStart >= 0, 'keepStart must be non-negative'),
        assert(keepEnd >= 0, 'keepEnd must be non-negative'),
        assert(minMasked >= 0, 'minMasked must be non-negative');

  /// Character used to mask hidden portions.
  final String maskChar;

  /// Number of characters preserved at the start.
  final int keepStart;

  /// Number of characters preserved at the end.
  final int keepEnd;

  /// Minimum number of masked characters enforced.
  final int minMasked;

  /// Masks [input] completely when preserving both ends would hide fewer
  /// than [minMasked] characters.
  String mask(String input) {
    final total = input.length;
    final maskedCount = total - keepStart - keepEnd;
    if (maskedCount <= 0 || maskedCount < minMasked) return maskChar * total;
    final start = input.substring(0, keepStart);
    final end = input.substring(total - keepEnd);
    return '$start${maskChar * maskedCount}$end';
  }

  /// Special case for card-like sequences: mask all but last 4 digits and
  /// keep spacing where possible.
  String maskCard(String input) {
    final digits = input.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 8) return mask(input);
    final last4 = digits.substring(digits.length - 4);
    return '${maskChar * (digits.length - 4)}$last4';
  }
}

// --- Heuristics for content-based detection ---

final RegExp _jwtRegex =
    RegExp(r'^[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+\.[A-Za-z0-9\-_]+$');
final RegExp _awsAccessKeyId = RegExp(r'^(AKIA|ASIA)[0-9A-Z]{16}$');
final RegExp _longToken = RegExp(r'^[A-Za-z0-9\-_.]{24,}$');
final RegExp _bearerRegex = RegExp(r'^\s*Bearer\s+.+', caseSensitive: false);

String _stringify(Object? v) {
  if (v == null) return '';
  if (v is String) return v;
  try {
    return jsonEncode(v);
  } catch (_) {
    return v.toString();
  }
}

// A reasonably comprehensive default list of sensitive keys. Keep minimal
// overlap and prefer normalized forms. All comparisons are case-insensitive.
// You can augment this via `SensitiveFieldMatcher(extraKeys: {...})`.
const Set<String> _defaultSensitiveKeys = {
  // Auth
  'authorization',
  'auth',
  'bearer',
  'basic',
  'apikey',
  'api_key',
  'api-key',
  'token',
  'access_token',
  'refresh_token',
  'id_token',
  'session_token',
  'client_secret',
  'clientsecret',
  'secret',
  'private_key',
  'public_key',

  // Passwords & credentials
  'password',
  'passwd',
  'pwd',
  'passphrase',

  // Financial
  'card',
  'cardnumber',
  'card_number',
  'cvv',
  'cvc',
  'iban',
  'swift',
  'bic',

  // PII
  'email',
  'phone',
  'phone_number',
  'mobile',
  'ssn',
  'tax_id',
  'passport',
  'drivers_license',

  // Device/Location identifiers
  'device_id',
  'identifierForVendor',
  'systemGUID',
  'machineId',
  'bssid',
  'imei',
  'mac',
  'geolocation',
  'coordinates',

  // Generic flags
  'private',
  'sensitive',
  'confidential',
  'secretkey',
  'secure',
  'encrypted',
};
