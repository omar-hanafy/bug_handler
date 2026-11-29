/// Describes an error even if its own diagnostic formatter throws.
String describeError(Object error) {
  try {
    return error.toString();
  } catch (_) {
    return Error.safeToString(error);
  }
}
