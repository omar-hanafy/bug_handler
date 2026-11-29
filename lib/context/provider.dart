import 'dart:async';

import 'package:meta/meta.dart';

/// Base contract for providing structured diagnostic context that can be
/// attached to error/report events.
///
/// Providers should be:
/// - Fast and resilient (never throw out of [getData]).
/// - Conscious about privacy (avoid PII by default).
/// - Lightweight by default; heavy data should be opt‑in or manual‑only.
@immutable
abstract class ContextProvider {
  /// Allows subclasses to be `const` and satisfy immutability lint rules.
  const ContextProvider();

  /// The key under which this provider's map is attached to the report context.
  String get name;

  /// If true, this context is collected only for **manual** user‑initiated reports
  /// (e.g., when the user taps "Send diagnostics"), and **not** for automatic
  /// background reporting.
  bool get manualReportOnly => false;

  /// Collects context data. Implementations must never throw; if an internal
  /// error occurs, return an empty map instead.
  FutureOr<Map<String, dynamic>> getData();

  /// Optional validation; return `true` to keep the data in the report.
  /// The default keeps any non‑empty map.
  bool validateData(Map<String, dynamic> data) => data.isNotEmpty;
}

/// A simple wrapper that keeps a mutable [value] while allowing the field
/// that holds the wrapper to remain `final`, satisfying `@immutable` lints.
class _Cell<T> {
  _Cell(this.value);

  T value;
}

class _ContextCache {
  Map<String, dynamic>? data;
  DateTime? collectedAt;
  Future<Map<String, dynamic>>? inFlight;
}

/// Shares in-flight context collection and caches successful values for
/// [cacheDuration]. Collection failures return an empty map.
mixin CachedContextProvider on ContextProvider {
  final _cache = _Cell(_ContextCache());

  /// Cache TTL for this provider. Keep short for dynamic data, longer for static.
  Duration get cacheDuration => const Duration(minutes: 5);

  /// Override this instead of [getData] to implement the actual data collection.
  @protected
  FutureOr<Map<String, dynamic>> collect();

  /// Forces the next call to collect fresh context. Pending callers can finish
  /// with their original result without replacing the new cached value.
  void clearCache() => _cache.value = _ContextCache();

  @override
  Future<Map<String, dynamic>> getData() {
    final cache = _cache.value;
    final collectedAt = cache.collectedAt;
    if (collectedAt != null &&
        DateTime.now().difference(collectedAt) < cacheDuration) {
      return Future.value(cache.data!);
    }

    return cache.inFlight ??= _safeCollect(cache).whenComplete(() {
      cache.inFlight = null;
    });
  }

  Future<Map<String, dynamic>> _safeCollect(_ContextCache cache) async {
    try {
      final result = await collect();
      if (validateData(result)) {
        cache.data = result;
        cache.collectedAt = DateTime.now();
      }
      return result;
    } catch (_) {
      return <String, dynamic>{};
    }
  }
}
