---
name: diagnose-reporting
description: >-
  Use when bug_handler reports are missing, duplicated, delayed, or unexpected - "nothing
  arrives in Sentry", "capture doesn't send", "errors only show sometimes", outbox files
  piling up in bug_report_outbox, StateError about initialization, or events arriving that
  should have been suppressed.
---

# Diagnose missing, duplicated, or unexpected reports

The pipeline drops events silently by design (`captureSafely` and guards swallow
every failure). Diagnosis is a fixed elimination order - do NOT jump to reporter
code first. Ground truth for every gate:
`../../references/policy-and-delivery.md`.

## Missing reports: eliminate in this exact order

1. Initialization. Was `BugReportClient.instance.initialize` (or
   `runAppWithReporting`) awaited before the failing capture? `capture` throws
   `StateError` when uninitialized. `captureSafely` skips capture. A guard
   still runs the action and returns its result. Check
   `BugReportClient.instance.isInitialized` at the capture site.
   Also: a SECOND initialize call is silently ignored; there is no reset.
2. Is the code path even capturing? Bare try/catch, Riverpod `AsyncValue.guard`,
   or app-local exception types caught before any guard means nothing reaches
   the client. Search the failing flow for `guard(`/`captureSafely(`/`capture(`.
3. Check the policy gates in order. The first failure determines whether the
   event is dropped or queued.
   - environment: `Policy.environments` non-empty and current env not in it;
   - severity: event severity index > `minSeverity` index (critical 0, error 1,
     warning 2, info 3 - `minSeverity: error` DROPS warnings and info; both
     `ValidationException` and `NavigationException` default to warning);
   - handled: `reportHandled: false` drops everything guards capture (guards
     mark `handled: true`; only bindings-caught uncaught errors are false);
   - sampling < 1.0: probabilistic drop;
   - dedupe: same exception TYPE within the window (default 60s) is dropped -
     the primary fingerprint is `fingerprints.first` = runtimeType. Distinct
     errors of one type collapse to the first per window;
   - rate limit (default 10/min): overflow goes to the OUTBOX, not to the
     backend, until `flush()`.
4. Delivery. Inspect the existing reporter’s return value. An enabled
   `ConsoleReporter`, an intentional skip returning `true`, or a completed
   share handoff can acknowledge an event even when a remote reporter fails.
5. Outbox. Inspect `Outbox().pending()` on the device or in the same browser
   origin that queued the report. Check when the app calls
   `BugReportClient.instance.flush()` and which reporter acknowledges the retry.

## Reports that should NOT have arrived

- `isReportable: false` does NOT suppress delivery - the pipeline never reads
  the flag. Suppress via severity (`minSeverity: error` while the type is
  warning/info) or a skip (return true) in the custom Reporter.
- `additionalContext` keys overwrite provider context keys of the same name.
- The boundary’s explicit **Report** action collects manual-only providers
  under normal policy. Its guard methods capture automatically. A prior guard
  capture can suppress the subsequent tap within the dedupe window.

## Duplicates

- Trace which framework, dispatcher and zone handlers forward the same error.
  A caller-owned zone alongside a preinitialized binding is supported. Look
  for two deliveries of one error to the same reporter.
- A reporter that both delivers AND lets Sentry/Crashlytics auto-capture the
  same crash (e.g. Sentry OnErrorIntegration left enabled) duplicates at the
  backend - see Pattern A in `../../references/production-patterns.md`.
- Outbox replay can retry a previously seen event. If the receiver deduplicates
  by ID, ensure your filters retain the ID it expects in the serialized payload.

## Quick probes

```dart
// 1. Are we initialized, and do gates pass? (bypasses capture-site doubts)
debugPrint('init=${BugReportClient.instance.isInitialized}');
final ok = await BugReportClient.instance.report(
  await BugReportClient.instance.createEvent(
    UnexpectedException(devMessage: 'diagnose probe ${DateTime.now()}'),
  ),
);
debugPrint('report() returned $ok'); // false = gated/failed; see order above
```

Vary one dimension at a time: severity (`severity: Severity.critical`),
type (fresh exception class defeats dedupe), environment. Remove probes after.

Use a temporary documents directory via a path-provider stub for native queue
tests. For browser persistence, exercise a page reload on the same origin.

## Report findings before fixing

This skill's output is a diagnosis: state WHICH gate or wiring ate the events,
with the evidence (probe output, config values). Propose the minimal fix
(config change, flush call site, reporter skip-logic fix) and apply it only as
the user confirms or the task clearly includes fixing.

## Scenario

"Sentry shows nothing from staging" -> isInitialized true; probe `report()`
returns false; `Policy(environments: {'prod'})` found in config - staging is
gated out. Fix options: add 'staging' to the set or leave by design; chosen fix
verified with the probe returning true and the event visible in Sentry.
