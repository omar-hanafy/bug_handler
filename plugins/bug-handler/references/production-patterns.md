# Production integration patterns

These examples use the 1.0.0-dev.7 API.

## Pattern A: Sentry as transport only (custom Reporter)

Add `sentry_flutter` to the app and send the serialized payload through a
custom reporter.

```dart
import 'package:bug_handler/bug_handler.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

class SentryReporter extends Reporter {
  const SentryReporter();

  @override
  Future<bool> send(ReportEvent event) async {
    try {
      final payload = event.toMap();
      final exception = payload['exception'];
      final fields = exception is Map<String, dynamic> ? exception : const {};
      final fingerprints = payload['fingerprints'];
      await Sentry.captureEvent(
        SentryEvent(
          message: SentryMessage(fields['devMessage']?.toString() ?? 'Bug report'),
          level: switch (fields['severity']) {
            'critical' => SentryLevel.fatal,
            'error' => SentryLevel.error,
            'warning' => SentryLevel.warning,
            'info' => SentryLevel.info,
            _ => null,
          },
          fingerprint: fingerprints is List ? fingerprints.whereType<String>().toList() : null,
          contexts: Contexts()..['bug_handler'] = payload,
        ),
      );
      return true; // This reporter acknowledges the handoff to the SDK.
    } catch (_) {
      return false; // genuine delivery failure -> client enqueues to outbox
    }
  }
}
```

If the app suppresses events based on `isReportable`, preserve that decision
through replay. A transform can record the boolean in the payload so the
reporter can check it on both initial and queued sends. The current migration
fixture shows this pattern.

When bug_handler owns `PlatformDispatcher.onError`, disable Sentry’s
dispatcher integration during Sentry initialization. Install the app’s
framework error handler afterwards. A previous framework handler that also
reports to Sentry can duplicate a delivery if both handlers capture it.

```dart
await SentryFlutter.init(
  (options) {
    options
      ..dsn = dsn
      ..environment = mode.name;
    options.integrations.removeWhere((i) => i is OnErrorIntegration);
  },
);
```

The same Reporter shape applies to Crashlytics
(`FirebaseCrashlytics.instance.recordError(...)`, return true/false) or a
first-party HTTP endpoint (`postJson('/errors', event.toMap())`).

## Pattern B: log-only reporter while backend is undecided

```dart
class LoggerReporter extends Reporter {
  const LoggerReporter(this.logger);
  final Logger logger;

  @override
  Future<bool> send(ReportEvent event) async {
    final payload = event.toMap();
    final line = '[bug] ${event.toJson()}';
    switch (payload['exception']) {
      case {'severity': 'critical' || 'error'}: logger.error(line);
      case {'severity': 'warning'}: logger.warn(line);
      default: logger.info(line);
    }
    return true; // local logging counts as delivered; nothing accumulates in outbox
  }
}
```

## Pattern C: bootstrap without BugReportBindings (manual zone)

Both known production apps wire the zone by hand for control over ordering with
DI, Sentry, and pre-init fallbacks:

```dart
Future<void> main() async {
  await runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    // ... DI setup, env loading ...
    await BugReportClient.instance.initialize(buildConfig(mode));

    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      unawaited(BugReportClient.instance
          .captureSafely(FlutterErrorException(details), handled: false));
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(BugReportClient.instance.captureSafely(
        normalizeError(error, stack, source: 'PlatformDispatcher.onError'),
        handled: false,
      ));
      return true;
    };

    runApp(const MyApp());
    // Drain offline queue from previous runs once the pipeline is live.
    unawaited(BugReportClient.instance.flush());
  }, (error, stack) {
    unawaited(BugReportClient.instance.captureSafely(
      normalizeError(error, stack, source: 'runZonedGuarded'),
      handled: false,
    ));
  });
}
```

For a fresh bootstrap, call `BugReportBindings.runAppWithReporting` before
initializing Flutter. It creates the guarded zone and installs the handlers.
If startup code already initialized Flutter, call the helper from that same
zone and handle uncaught async errors there. Choose one capture handler per
error source and call `flush()` explicitly when you want to retry old reports.

## Pattern D: config shapes seen in production

```dart
ClientConfig(
  environment: mode.name,                      // enum -> .name string
  baseProviders: [AppContextProvider(), DeviceContextProvider()],
  policy: const Policy(minSeverity: Severity.warning),
  reporters: [
    if (kDebugMode) const ConsoleReporter(),
    if (dsn.isNotEmpty) const SentryReporter(),
  ],
  sanitizers: [
    // Deny FIRST when stripping fields sanitizers would otherwise just mask.
    FilterSanitizer(DenyListFilter({
      'context.app.buildSignature',
      'context.device.fingerprint',
      'context.device.identifierForVendor',
      'context.device.hostName',
      'context.device.userName',
    })),
    DefaultSanitizer(),
    const MaxDepthSanitizer(maxDepth: 8),
    const TruncatingSanitizer(maxString: 2000, maxList: 100, maxMapEntries: 100),
    SizeBudgetSanitizer(maxBytes: 64 * 1024),
  ],
)
```

User context after login (runtime provider, not config-time):

```dart
void onLogin(User u) {
  BugReportClient.instance
    ..clearContextProviders()
    ..addContextProvider(UserContextProvider(id: u.id, email: u.email));
}
void onLogout() => BugReportClient.instance.clearContextProviders();
```

## Pattern E: state-management integration shapes

The package contract: repositories throw `BaseException` subclasses; state layer
calls `guard(...)`; state stores the `BaseException` (NOT a flattened string);
UI renders `error.userMessage`.

Riverpod (Notifier) with a reusable runner mixin:

```dart
mixin AsyncRunner {
  Future<Result<T, BaseException>> run<T>(
    Future<T> Function() action, {
    required String source,          // 'ClassName.method' convention
    FutureOr<void> Function(T)? onSuccess,
    FutureOr<void> Function(BaseException)? onError,
  }) =>
      guard<T>(action, source: source, onSuccess: onSuccess, onError: onError);
}

class ProfileController extends Notifier<ProfileState> with AsyncRunner {
  Future<void> load() async {
    state = state.copyWith(phase: Phase.loading, error: null);
    final res = await run(() => ref.read(profileRepoProvider).fetch(),
        source: 'ProfileController.load');
    state = switch (res) {
      Ok(:final value) => state.copyWith(phase: Phase.loaded, data: value),
      Err(:final error) => state.copyWith(phase: Phase.error, error: error),
    };
  }
}
```

Bloc/Cubit:

```dart
class ProfileCubit extends Cubit<ProfileState> {
  ProfileCubit(this._repo) : super(const ProfileState.initial());
  final ProfileRepository _repo;

  Future<void> load() async {
    emit(const ProfileState.loading());
    final res = await guard(() => _repo.fetch(), source: 'ProfileCubit.load');
    res.match(
      ok: (p) => emit(ProfileState.loaded(p)),
      err: (e) => emit(ProfileState.error(e)), // BaseException in state
    );
  }
}
```

State class stores the exception, UI decides presentation:

```dart
sealed class ProfileState {
  const factory ProfileState.error(BaseException error) = ProfileError;
}
// UI: Text(state.error.userMessage); details behind kDebugMode.
```

Known anti-patterns observed in production (what code review should catch):
- `String? errorMessage` in state containers, set from `e.userMessage`, discarding
  type/metadata/severity (blocks retry logic and error-specific UX).
- Riverpod's `AsyncValue.guard` used where bug_handler's `guard` was intended:
  nothing is normalized or reported and no source label exists.
- Repository helpers reimplementing try/catch without reporting, so unexpected
  errors are swallowed before any observer sees them.
- App-local exception hierarchies (`implements Exception`) crossing repository
  boundaries instead of `BaseException` subclasses: severity/user-vs-dev message
  distinctions are lost and the events bypass the reporting pipeline.
