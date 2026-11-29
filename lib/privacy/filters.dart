// Filtering utilities for shaping the diagnostic payload before it leaves
// the device. These filters operate on *arbitrary nested* JSON-like maps and
// support dotted key paths with wildcards.
//
// Supported path syntax:
// - `a.b.c`         : exact path
// - `a.*.c`         : match any single key at `*`
// - `a.**.c`        : match any depth between `a` and `c`
// - `**.token`      : match any key named `token` at any depth
//
// Notes:
// - All operations are *non-mutating*: inputs are not modified in place.
// - Values are deep-copied structurally where necessary to avoid aliasing.
//
// Example:
// ```dart
// final filter = AllowListFilter({
//   'exception',             // keep entire exception object
//   'context.app',           // keep app context section
//   'context.device.model',  // keep only model from device context
//   'breadcrumbs',           // keep breadcrumbs list
// });
//
// final slim = filter.apply(eventMap);
// ```

import 'package:bug_handler/src/json_object.dart';

/// Base interface for map filters.
mixin DataFilter {
  /// Returns a new filtered map. The input map is never mutated.
  Map<String, Object?> apply(Map<String, Object?> input);
}

/// Compose multiple filters in order (left to right).
class FilterChain implements DataFilter {
  /// Creates a filter chain that runs [filters] sequentially.
  FilterChain(this.filters);

  /// Filters that will process the data in sequence.
  final List<DataFilter> filters;

  @override
  Map<String, Object?> apply(Map<String, Object?> input) {
    var out = Map<String, Object?>.unmodifiable(input);
    for (final f in filters) {
      out = Map<String, Object?>.unmodifiable(f.apply(out));
    }
    return out;
  }
}

/// Keeps only data selected by the specified dotted key paths.
///
/// `*` matches one map key and `**` matches zero or more. Paths continue
/// through list elements without consuming a segment. Selecting a key keeps
/// its subtree. Empty maps and lists are pruned throughout the result unless
/// [keepEmptyParents] is enabled. A path with no segments selects nothing.
class AllowListFilter implements DataFilter {
  /// Creates an allow list filter retaining only the given [allowedPaths].
  AllowListFilter(
    Set<String> allowedPaths, {
    this.keepEmptyParents = false,
  }) : _paths = _parsePaths(allowedPaths);

  /// Retains maps and lists matching a path prefix even if they become empty.
  /// A branch visited only to search for a `**` match is omitted if empty.
  final bool keepEmptyParents;

  final Set<_Path?> _paths;

  @override
  Map<String, Object?> apply(Map<String, Object?> input) => _filter(
        input,
        _paths,
        keepMatches: true,
        keepEmptyParents: keepEmptyParents,
      );
}

/// Removes data selected by the specified dotted key paths.
///
/// Paths follow the same wildcard and list traversal rules as [AllowListFilter].
/// Empty maps and lists are pruned throughout the result.
class DenyListFilter implements DataFilter {
  /// Creates a deny list filter that removes values matching [deniedPaths].
  DenyListFilter(Set<String> deniedPaths) : _paths = _parsePaths(deniedPaths);

  final Set<_Path?> _paths;

  @override
  Map<String, Object?> apply(Map<String, Object?> input) =>
      _filter(input, _paths, keepMatches: false);
}

// A path suffix. A null suffix means the entire value at this point matched.
final class _Path {
  _Path(this.segment, this.next);

  final String segment;
  final _Path? next;
}

Set<_Path?> _parsePaths(Set<String> patterns) {
  final paths = <_Path?>{};
  for (final pattern in patterns) {
    _Path? path;
    for (final segment in pattern.split('.').reversed) {
      if (segment.isNotEmpty) path = _Path(segment, path);
    }
    if (path != null) _addSuffix(paths, path);
  }
  return paths;
}

void _addSuffix(Set<_Path?> paths, _Path? path) {
  // A recursive wildcard may consume zero keys, so its suffix also applies.
  while (paths.add(path) && path != null && path.segment == '**') {
    path = path.next;
  }
}

(Set<_Path?>, bool) _matchKey(Set<_Path?> paths, String key) {
  final next = <_Path?>{};
  var matchedPrefix = false;
  for (final path in paths.nonNulls) {
    if (path.segment == '**') {
      _addSuffix(next, path);
    } else if (path.segment == '*' || path.segment == key) {
      matchedPrefix = true;
      _addSuffix(next, path.next);
    }
  }
  return (next, matchedPrefix);
}

enum _FilterResult { omitted }

Map<String, Object?> _filter(
  Map<String, Object?> input,
  Set<_Path?> paths, {
  required bool keepMatches,
  bool keepEmptyParents = false,
}) {
  Object? visit(Object? value, Set<_Path?> remaining,
      {required bool matchedPrefix}) {
    final matched = remaining.contains(null);
    if (keepMatches ? remaining.isEmpty : matched) return _FilterResult.omitted;
    final keepEmpty = keepEmptyParents && (matched || matchedPrefix);
    final fields = jsonObject(value);
    if (fields != null) {
      final out = <String, Object?>{};
      for (final entry in fields.entries) {
        final (next, prefix) = matched || remaining.isEmpty
            ? (remaining, true)
            : _matchKey(remaining, entry.key);
        final child = visit(entry.value, next, matchedPrefix: prefix);
        if (!identical(child, _FilterResult.omitted)) out[entry.key] = child;
      }
      return out.isEmpty && !keepEmpty ? _FilterResult.omitted : out;
    }
    if (value is List<Object?>) {
      final out = <Object?>[];
      for (final item in value) {
        final child = visit(item, remaining, matchedPrefix: matchedPrefix);
        if (!identical(child, _FilterResult.omitted)) out.add(child);
      }
      return out.isEmpty && !keepEmpty ? _FilterResult.omitted : out;
    }
    return matched || !keepMatches ? value : _FilterResult.omitted;
  }

  final result = visit(input, paths, matchedPrefix: true);
  return result is Map<String, Object?> ? result : <String, Object?>{};
}
