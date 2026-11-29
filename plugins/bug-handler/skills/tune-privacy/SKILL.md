---
name: tune-privacy
description: >-
  Use when configuring or debugging bug_handler sanitizers and filters - masking
  PII/secrets in reports, DenyListFilter/AllowListFilter paths, payload size limits,
  fields arriving masked that should be readable, fields arriving readable that should be
  masked, or compliance requirements on diagnostic data.
---

# Tune the privacy pipeline (sanitizers and filters)

The client runs configured sanitizers in order. The default list is empty.
The outbox and built-in reporters use the resulting serialized payload. Custom
reporters and share text or file name builders should use `event.toMap()` too.

## Canonical chain and why the order

```dart
sanitizers: [
  FilterSanitizer(DenyListFilter({...})),  // 1. structurally REMOVE what must never leave
  DefaultSanitizer(),                      // 2. mask secrets/PII by key + content
  const MaxDepthSanitizer(maxDepth: 8),    // 3. prune pathological nesting
  const TruncatingSanitizer(maxString: 2000, maxList: 100, maxMapEntries: 100),
  SizeBudgetSanitizer(maxBytes: 64 * 1024) // Measure the final payload.
]
```

- Deny/allow filters FIRST: removal beats masking for data that must not leave
  the device at all (masked values still reveal length/presence).
- Put `SizeBudgetSanitizer` last so it measures the UTF-8 bytes of the final
  JSON. It marks or removes top-level values, trimming `exception`, `timestamp`
  and `fingerprints` last. The minimum result is the two-byte `{}`.
- An `AllowListFilter`, when used, defines the ENTIRE payload shape: anything
  not matched is gone, including `exception` itself if you forget to allow it.
  Keep fields your receiver needs. In dev.7, outbox replay works even when
  filters remove the serialized ID, timestamp or exception.

## Filter path syntax (top-level keys are the payload's, not "event.")

Payload top-level keys: `id`, `timestamp`, `handled`, `exception`, `context`,
`fingerprints`, `breadcrumbs`, `attachments`. Provider data sits under
`context.<providerName>` (`context.app`, `context.device`, `context.network`,
`context.user`, plus custom names).

- `a.b.c` exact; `a.*.c` exactly one segment; `a.**.c` any depth (including
  zero); `**.token` any key named token anywhere. Filters recurse into lists of
  maps. When an allow-list selects multiple fields on a list element, those
  fields stay together. Use a terminal `**` for the whole subtree. Empty and
  dots-only paths are ignored.

Proven deny-list for stable device identifiers (from production):
`context.app.buildSignature`, `context.device.fingerprint`,
`context.device.identifierForVendor`, `context.device.hostName`,
`context.device.userName`, `context.device.computerName`,
`context.device.systemGUID`, `context.device.utsname.nodename`. Add
`context.network.wifi` when SSID/BSSID must not leave the device.

## DefaultSanitizer behavior you must know before debugging

In dev.7, sensitive key matches ignore case, whitespace, dashes and underscores
for built-in and custom keys. For example, `accessToken` matches
`access_token`. A matched key masks its whole value. The default field mask
turns `abc` into `***` and `abcd` into `a**d`.

With `enableContentBasedDetection` enabled, JWTs, AWS access key IDs, bearer
strings and long token-like strings can match even under ordinary keys. The
separate card heuristic masks strings containing 13–19 digits and keeps the
last four. Package-generated event and breadcrumb timestamps keep their ISO
text unless you explicitly configure their keys as sensitive.

For a masked order number, check the digit count as well as its key. Disabling
token detection still leaves card masking active. If support needs a readable
identifier, collect a non-sensitive order alias and verify it with a fixture.

Extend rather than replace: `DefaultSanitizer(matcher:
SensitiveFieldMatcher(extraKeys: {'session_key', 'otp'}), fieldMask:
MaskingStrategy(keepStart: 2, keepEnd: 2))`.
`RegexValueSanitizer({RegExp(r'[\w.+-]+@[\w-]+\.[\w.]+'): '<email>'})` for
aggressive global rewrites.

## Verify (never ship a privacy change unverified)

1. Build a representative event and print the final payload:

```dart
final e = await BugReportClient.instance.createEvent(
  UnexpectedException(devMessage: 'privacy check'),
  additionalContext: {'probe': {'email': 'a@b.com', 'authToken': 'abcdefghijklmnopqrstuvwxyz123456', 'orderId': '1234567890123456'}},
);
debugPrint(const JsonEncoder.withIndent('  ').convert(e.toMap()));
```

2. Assert: planted secrets masked; denied paths ABSENT (not masked - absent);
   `exception.devMessage` still readable; payload under the size budget.
3. Check nothing you rely on for triage got masked by the content heuristics.
4. Remove the probe code. For a durable guarantee, move the probe into a unit
   test that runs the app's real sanitizer list over a fixture map and asserts
   on the output.

## Common mistakes

- Putting `SizeBudgetSanitizer` first (measures pre-mask sizes, then masking
  changes them) or omitting it (unbounded payloads).
- Deny-listing `context.user.email` but forgetting breadcrumb data or
  `additionalContext` carrying the same value under another key - content
  heuristics can miss email addresses under other keys or embedded in prose.
  Add a `RegexValueSanitizer` for email patterns your app collects.
- Assuming `isSensitiveField`/`sensitiveFields` from `helpers.dart` drive the
  DefaultSanitizer - they are a separate public utility; the sanitizer has its
  own internal key set. Extending one does not extend the other.
- Expecting sanitizers to protect what a custom Reporter reads from
  `event.context` directly - sanitization only covers `event.toMap()`; fix the
  reporter (see extend-pipeline skill).

## Scenario

"Compliance says device identifiers and wifi info must never be reported" ->
add/extend `FilterSanitizer(DenyListFilter({...device paths above...,
'context.network.wifi'}))` as the FIRST sanitizer, keep the rest of the chain,
run the verification probe, and add the fixture-based unit test asserting those
paths are absent from the final payload.
