# Policy gates and delivery semantics (exact, from source)

This is the ground truth for "why did/didn't my report send". Order matters and
several behaviors are non-obvious.

## The exact pipeline for one event

`capture(e)` = `createEvent(e)` then `report(event)`.

### Event creation

1. Throws `StateError` if `initialize()` was never called (only `captureSafely`
   is a safe no-op when uninitialized).
2. Collects context: baseProviders, then additionalProviders + runtime providers.
   Providers with `manualReportOnly == true` are skipped unless `manual: true`.
   Provider errors are swallowed; failing providers just drop their section.
3. Builds the raw event: context gets `environment`, `handled`, provider maps,
   then your `additionalContext` (can overwrite provider keys).
4. Applies `transforms` in order (each `ReportEvent -> ReportEvent`).
5. Runs every configured sanitizer over `event.toMap()` and embeds the result.
   The outbox and built-in reporter defaults use this payload. Custom reporters
   receive the full event. Read `toMap()` for every value shown, logged or sent.
   A failing custom transform or sanitizer can make `createEvent` throw.

### report (returns false for any drop; true only when a reporter succeeded)

Gate order - the first failing gate wins and NOTHING later runs:

1. Environment: `Policy.environments` non-empty and current environment not in
   the set -> dropped. NOT enqueued to outbox.
2. Severity: `event.exception.severity.index > minSeverity.index` -> dropped.
   (index order: critical 0, error 1, warning 2, info 3). NOT enqueued.
3. Handled: `reportHandled == false` and `event.handled == true` -> dropped.
   NOT enqueued. (guard/guardSync/capture default handled: true; bindings pass
   handled: false for uncaught errors.)
4. Sampling: `sampling < 1.0` and random draw fails -> dropped. NOT enqueued.
5. Dedupe: same PRIMARY fingerprint seen within the dedupe window -> dropped.
   NOT enqueued. THE PRIMARY FINGERPRINT IS `fingerprints.first`, WHICH IS THE
   EXCEPTION runtimeType. Two different errors of the same exception type within
   the window deduplicate against each other even with different messages,
   sources, and stacks. Distinct types are never deduped against each other.
6. Rate limit: window saturated -> event IS enqueued to outbox, report returns
   false.
7. Delivery: `CompositeReporter.send` fans out; any reporter returning true =>
   success. All false/throwing => event enqueued to outbox, returns false.

### Outbox truth table

| Cause of non-delivery | Goes to outbox? |
|---|---|
| environment / severity / handled gate | No |
| sampling / dedupe drop | No |
| rate limit | Yes |
| every reporter failed or threw | Yes |
| a reporter returned true (incl. ShareReporter share sheet) | No (success) |

`flush()` sends the stored payload to the current reporters without repeating
capture-time policy checks. Acknowledgement removes the original native file
or same-origin browser record even when filters removed or changed `id`.
On replay the typed exception is a `SerializedException`. Read any retained
type or message from `event.toMap()`. The app chooses when to flush, such as
after startup or when connectivity returns.

## Traps that cost real debugging time

1. `isReportable` is never enforced. `ValidationException`, `NavigationException`,
   `PermissionException`, `PlatformPaymentException.cancelled` default it to
   false, but they still deliver if severity passes the gate. If you need the
   drop, gate on severity or record the flag with a transform and check the
   serialized value in your reporter. This preserves the decision on replay,
   when the typed exception has been reconstructed.
   When a custom Reporter intentionally skips an event, return TRUE (treat as
   handled) - returning false re-queues it to the outbox forever.
2. Dedupe-by-type (gate 5). A burst of distinct `UnexpectedException`s within
   60s collapses to one delivery. A stable `metadata['source']` can help
   downstream grouping, while the client still deduplicates by type. Adjust
   the window with `DedupeStrategy.windowed(Duration(...))`.
3. Severity direction confuses people: LOWER index = MORE severe.
   `minSeverity: Severity.warning` is MORE permissive than `Severity.error`.
4. `ShareReporter.send()` initiates sharing for every event it receives,
   including automatic reports and replay. A dismissal returns `false`.
   A handoff counts as successful when the platform provides no completion
   feedback. For a share button that operates independently of the delivery
   pipeline, call `ShareReporter.share` on a manually created event.
5. `captureSafely` swallows EVERYTHING (init missing, provider crashes, reporter
   crashes, outbox write failures). Silence is not proof of delivery; check
   reporter-side logs (`ConsoleReporter(enabled: kDebugMode)`) when validating.
6. `initialize()` called twice: the second config is silently ignored. There is
   no reset; in tests, order suites so uninitialized-behavior tests run first
   (see the package's own test/never_throw_invariant_test.dart).
7. Rate limiter default is 10 events/minute; an error storm quietly diverts the
   overflow to the outbox where it waits for `flush()`.
8. For a native file-queue test, stub the path provider with a temporary
   documents directory. For a web queue test, run in a browser using the same
   origin across reloads.

## Never-throw matrix (what is safe where)

| API | Before initialize | Reporter throws | Outbox write fails |
|---|---|---|---|
| `captureSafely` | no-op | swallowed | swallowed |
| `guard` / `guardSync` | Err returned, reporting skipped silently | swallowed | swallowed |
| `ErrorBoundary` helpers | fallback still shows | swallowed | swallowed |
| `BugReportBindings` handlers | n/a (it initializes first) | swallowed | swallowed |
| `capture` / `report` / `flush` | StateError | propagates via return false / outbox | propagates |

The invariant "reporting must never change the outcome of guarded code" is locked
by test/never_throw_invariant_test.dart in the package repo. Preserve it when
proposing package changes.
