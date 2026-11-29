# bug_handler API quick reference (1.0.0-dev.7)

Verified against package source. When in doubt, read the installed package source in
`~/.pub-cache/hosted/pub.dev/bug_handler-<version>/lib/` instead of guessing.

## Import map (critical, commonly gotten wrong)

`package:bug_handler/bug_handler.dart` exports: core (client, config, event, guard,
outbox, result), all 13 exception files, context providers, privacy
(sanitizers, filters), reporters (reporter, composite, console, share).

It does NOT export these; they need their own imports:

```dart
import 'package:bug_handler/flutter/bindings.dart';        // BugReportBindings
import 'package:bug_handler/flutter/error_boundary.dart';  // ErrorBoundary
import 'package:bug_handler/helpers.dart';                 // HttpStatusCodeInfo, sensitiveFields, isSensitiveField, maskSensitiveValue
```

`ApiException` requires `HttpStatusCodeInfo`, so constructing one always needs the
`helpers.dart` import. The empty files `reporters/adapters/sentry.dart` and
`reporters/adapters/crashlytics.dart` are placeholders with no code; never import them.

## BugReportClient (core/client.dart)

Singleton: `BugReportClient.instance`.

```dart
bool get isInitialized;
Future<void> initialize(ClientConfig config);       // second call is silently ignored; no reset API
void addContextProvider(ContextProvider p);          // runtime providers (e.g., user after login)
void removeContextProvider(ContextProvider p);
void clearContextProviders();
void addBreadcrumb(String message, {Map<String, dynamic> data = const {}, DateTime? timestamp});
void clearBreadcrumbs();
Future<ReportEvent> createEvent(BaseException e, {Map<String, dynamic> additionalContext = const {}, bool manual = false, bool handled = true});
Future<bool> report(ReportEvent event);              // applies policy; may enqueue to outbox
Future<ReportEvent> capture(BaseException e, {...}); // createEvent + report; THROWS StateError if uninitialized
Future<void> captureSafely(BaseException e, {...});  // never throws; no-op before initialize (since 1.0.0-dev.5)
Future<void> flush();                                // drain outbox through current pipeline
```

Version note: `captureSafely` exists only since 1.0.0-dev.5. On 1.0.0-dev.1..4,
`guard` used `capture` and could throw from the reporting path; recommend upgrading
to >= 1.0.0-dev.5 before relying on the never-throw guarantee.

## ClientConfig and Policy (core/config.dart)

```dart
ClientConfig({
  required String environment,                 // free-form label: 'dev' | 'staging' | 'prod' | AppMode.name
  List<ContextProvider> baseProviders = const [],
  List<ContextProvider> additionalProviders = const [],
  List<Sanitizer> sanitizers = const [],
  List<EventTransform> transforms = const [],  // ReportEvent Function(ReportEvent)
  Policy policy = const Policy(),
  List<Reporter> reporters = const [],
  int maxBreadcrumbs = 100,
})

Policy({
  Severity minSeverity = Severity.error,
  bool reportHandled = true,
  Set<String> environments = const {},         // empty = allow all
  double sampling = 1.0,
  RateLimit rateLimit = const RateLimit(10, Duration(minutes: 1)),
  DedupeStrategy dedupe = const DedupeStrategy.windowed(), // default 60s window
})
```

`Severity` order: `critical(0) < error(1) < warning(2) < info(3)` by index. An
event is dropped when `event.exception.severity.index > minSeverity.index`, so
`minSeverity: Severity.error` drops warnings and info; `Severity.warning` keeps
critical+error+warning. `typedef ErrorSeverity = Severity` exists for legacy code.

`BaseException.isReportable` is NOT consulted anywhere in the current pipeline.
See policy-and-delivery.md for the full gate order and this trap.

## Guards and Result (core/guard.dart, core/result.dart)

```dart
Future<Result<T, BaseException>> guard<T>(Future<T> Function() action, {
  String? source,                       // stable label 'ClassName.method'; feeds fingerprints
  FutureOr<void> Function(T)? onSuccess,
  FutureOr<void> Function(BaseException)? onError,
  bool manual = false,
  Map<String, dynamic> additionalContext = const {},
});
Result<T, BaseException> guardSync<T>(T Function() compute, {same params});
T parser<T>(T Function() build, {required Object? data}); // throws ParsingException on failure
BaseException normalizeError(Object error, StackTrace stack, {String? source, Severity defaultSeverity = Severity.error});
```

- `guard` awaits `captureSafely`; `guardSync` fire-and-forgets it (`unawaited`).
- Both report with `handled: true`. `BugReportBindings` reports uncaught errors with `handled: false`.
- Normalization order: `BaseException` passthrough -> `PlatformException` ->
  `PlatformOperationException.fromPlatformException(operation: source ?? 'unknown_operation')`
  -> `FormatException` -> `ParsingException` -> anything else -> `UnexpectedException`
  with `metadata['source']` set when provided.

`Result<T, E extends BaseException>` is sealed: `Ok(value)` / `Err(error)`.
Members: `isOk`, `isErr`, `match(ok:, err:)`, `unwrap()`, `unwrapOr(fallback)`,
`unwrapOrElse(f)`, `map`, `mapErr`, `andThen`, `andThenAsync`, extension `mapAsync`.
Dart 3 pattern matching works: `switch (res) { case Ok(:final value): ...; case Err(:final error): ...; }`.

## ReportEvent (core/event.dart)

Immutable. Fields: `id`, `exception`, `context`, `timestamp`, `fingerprints`,
`breadcrumbs`, `attachments`, `handled`, plus an embedded pre-sanitized payload.
`createEvent` and `capture` embed the configured sanitizers’ result.
`toMap()` and `toJson()` serialize a directly constructed event as supplied.
`report(event)` consumes that representation as prepared. Custom reporters
should read `event.toMap()` to honor the filters. `ReportEvent.fromMap/fromJson` rehydrate outbox items using
`SerializedException` (original subtype is not preserved across outbox replay).
Generated IDs are time-ordered and distinguish captures within the same
clock tick. Treat the full ID as an opaque string.

Fingerprints computed by the client: `[runtimeType, 'src:<metadata.source>',
'frame:<top stack line>', 'msg:<hash(devMessage)>']` (src/frame included only when
available).

## Reporters (reporters/)

```dart
abstract class Reporter {
  const Reporter();
  Future<bool> send(ReportEvent event);                  // required; true == delivered
  Future<bool> share(ReportEvent event) async => false;  // optional user-initiated share
  @protected String defaultFileName(ReportEvent event);
}
```

- `ReportAttachment.fromEvent(event, fileName: optionalName)` gives native and
  web code a fresh `Uint8List` on each read of `bytes`, a sanitized `name` ending in
  `.json`, and `mimeType` of `application/json`. It serializes `event.toJson()`.
- Native subclasses also have the dev.6 protected
  `Future<File> generateFile(ReportEvent event, {String? fileName, Directory? directory})`.
- `CompositeReporter(reporters)`: fan-out; success if ANY reporter returns true;
  individual throws are swallowed.
- `ConsoleReporter` logs a compact summary from the serialized payload.
  `prettyJson` adds the full serialized JSON. Options include `enabled`,
  `maxContextKeysPreview` and `maxMessageLength`.
- `ShareReporter.send()` delegates to `share()` for automatic reports and
  retries too. The default subject, text, file name and JSON use the serialized
  payload. Custom text and file name builders receive the event and should read
  `event.toMap()`. Native uses the registered share plugin and appends a unique
  suffix to the default name on each handoff. Supply `fileNameBuilder` for a
  specific name. Web uses Web Share for supported files or starts a download
  if file sharing is unavailable.
  A dismissal or thrown error returns `false`. A platform handoff without
  completion feedback counts as success.

## Context providers (context/)

```dart
abstract class ContextProvider {                 // const-able, @immutable
  String get name;                               // context key
  bool get manualReportOnly => false;            // true = only for manual reports
  FutureOr<Map<String, dynamic>> getData();      // must never throw; return {} on failure
  bool validateData(Map<String, dynamic> data) => data.isNotEmpty;
}
mixin CachedContextProvider on ContextProvider { // TTL cache + in-flight dedupe
  Duration get cacheDuration => const Duration(minutes: 5);
  @protected FutureOr<Map<String, dynamic>> collect();   // override this, not getData
  void clearCache();
}
```

Built-ins: `AppContextProvider` (name 'app', cache 2 min; package info, network
interfaces, battery, optional `additional` fields), `DeviceContextProvider`
(name 'device', cache 1h; device or browser details), `NetworkContextProvider`
(name 'network', cache 1 min; interfaces, plus permitted native Wi-Fi details),
`UIContextProvider(context)`
(name 'ui', manualReportOnly = true, needs BuildContext), `UserContextProvider`
(name 'user'; `id`, `email`, `role`, `tenantId`, `traits`, `manualOnly` flag).

For portable injections use `AppContextProvider.withReaders(readPackage: …,
readBatteryLevel: …, readInterfaces: …)`, `DeviceContextProvider.withReader(readDevice)`
and `NetworkContextProvider.withReaders(readInterfaces: …, readWifi: …)`. App
and network readers are optional and can return their values synchronously
or asynchronously. The package and Wi-Fi records are `AppPackageData` and
`WifiContextData`. Native constructors still accept the dev.6 plugin instances
(`packageInfo`, `battery`, `connectivity`, `deviceInfo`, `info`). On web,
`readPackage` can supply an app-owned cached package or use the app's custom
manifest URL. The registered browser connectivity plugin reports `wifi` for
online and `none` for offline. Browser battery readings can be `0` when the
browser lacks a battery API, or `-1` when the provider catches a read error.

## Sanitizers and filters (privacy/)

The client runs each configured sanitizer in order on `event.toMap()`. The
default list is empty.

- `DefaultSanitizer({matcher, fieldMask, contentMask, enableContentBasedDetection = true})`
  matches built-in and custom keys across case, whitespace, dashes and underscores.
  The default field mask fully hides strings of up to three characters. The
  content checks recognize token-like strings and card-like digit counts.
  Encoded report and breadcrumb timestamps survive card detection. Extend keys via
  `SensitiveFieldMatcher(extraKeys: {...})`; tune `MaskingStrategy(keepStart:, keepEnd:)`.
- `RegexValueSanitizer({RegExp: replacement})` global string rewrites.
- `MaxDepthSanitizer({maxDepth = 8})` -> '<redacted:depth>'.
- `TruncatingSanitizer({maxString = 1000, maxList = 200, maxMapEntries = 200})`.
- `SizeBudgetSanitizer({required maxBytes, pinnedTopLevelKeys = {'exception','timestamp','fingerprints'}})`
  enforces a UTF-8 JSON byte budget by marking or removing top-level values,
  trimming pinned keys last. The minimum result is the two-byte `{}`.
- `FilterSanitizer(DataFilter)` bridges `AllowListFilter(paths, {keepEmptyParents})` /
  `DenyListFilter(paths)` / `FilterChain([...])`.
- Path syntax: `a.b.c` exact, `a.*.c` one segment, `a.**.c` any depth, `**.token`
  key anywhere. Lists retain selected sibling fields on the same element.
  A terminal `**` matches the whole subtree. Empty or dots-only paths are ignored.

## Flutter wiring (flutter/)

```dart
BugReportBindings.runAppWithReporting({
  required Widget Function() app,
  required ClientConfig config,
  bool captureFrameworkErrors = true,
  bool capturePlatformDispatcherErrors = true,
  bool attachIsolateErrorListener = true,
  bool useDefaultFlutterErrorPresentation = true,
});
```

On fresh startup, the helper initializes Flutter and runs the app in one
guarded zone. When a binding already exists, call the helper from the zone that
initialized it. The app stays in that zone and relies on its handling of uncaught
async errors. Framework and dispatcher handlers still run when enabled. The
isolate listener covers the current native isolate and is skipped on web.
Uncaught errors captured by the bindings use `handled: false`.

`ErrorBoundary({required child, fallbackBuilder, onException, onRetry, showDetails})`
with `ErrorBoundary.of(context)` state helpers: `guardFuture`, `guardCallback`,
`guardAsyncCallback`, `guardStream`, `show(BaseException)`. Guard failures
capture automatically and exclude manual-only providers. The guarded stream
forwards each normalized error with its source stack in order. **Report**
captures the displayed error with `manual: true` under the usual policy,
including dedupe. **Retry** clears the fallback and calls `onRetry`.

## HttpStatusCodeInfo (helpers.dart)

`HttpStatusCodeInfo(statusCode)` exposes `isSuccess/isClientError/isServerError/
isAuthenticationError/isValidationError/isRateLimitError/isTimeoutError/
isConflictError/isNotFoundError/isRetryableError`, `statusCodeRetryDelay`,
`statusUserMessage`, `statusDevMessage`, and `errorSeverity` (5xx -> error,
401/403 -> warning, 404 -> info, 429 -> warning, else error). `toMap()` feeds
`ApiException.metadata['http']`.

## Outbox (core/outbox.dart)

The outbox uses files under the app’s documents directory on native platforms
and the origin’s `localStorage` on web. Rate-limited events and failed sends
are queued. `flush()` replays the saved JSON through the current reporters.
A successful send removes the original record even if a filter removed or
changed the serialized event ID. Failed deliveries remain queued.
`Outbox.pending()` exposes the storage key as `event.id` for use with `ack`.
Read `event.toMap()` for the payload delivered to a reporter.
