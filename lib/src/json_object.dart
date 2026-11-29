/// Reads the string-keyed fields of [value], or returns null for a non-map.
///
/// Platform channel maps can have a declared key type of `Object?`. Only
/// entries with actual string keys represent named JSON fields and are kept.
Map<String, Object?>? jsonObject(Object? value) {
  if (value is Map<String, Object?>) return value;
  if (value is! Map<Object?, Object?>) return null;
  return {
    for (final entry in value.entries)
      if (entry.key case final String key) key: entry.value,
  };
}
