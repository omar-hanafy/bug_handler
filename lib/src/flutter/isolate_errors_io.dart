import 'dart:isolate';

RawReceivePort? _port;

/// Observes uncaught errors on the current native isolate.
void listenForIsolateErrors(void Function(Object, StackTrace) onError) {
  if (_port != null) return;
  _port = RawReceivePort((Object? data) {
    if (data case [final String error, final String? trace]) {
      onError(error, StackTrace.fromString(trace ?? ''));
    }
  });
  Isolate.current.addErrorListener(_port!.sendPort);
}
