# Reporting example

The complete example requires Flutter 3.47.7 or later. The library supports
Flutter 3.38.1 and later.

Run `flutter run` from this directory. Increment the counter to record a
breadcrumb, then tap **Manual report**. The default reporters write to the
debug console and open the platform share sheet or browser download. The
sample collects app, device, network, and synthetic user context. A console
write counts as delivery even if you dismiss the share sheet.

**Load profile (guarded)** simulates a request that can succeed or fail. A
failed request opens the local fallback. **Throw sync error** exercises both
the fallback and Flutter's framework error handler. **Report** in the fallback
shows whether a reporter accepted the event. An immediate repeat can show
**Delivery not confirmed** during the default deduplication window.
**Retry** restores the counter screen. The upload button in the app bar retries
queued reports.

## Browser integration test

The test uses a synthetic user and an in-memory reporter. It checks a failed
manual delivery, a successful retry, a failed profile request, the framework
error from a button tap, both delivery outcomes from the fallback's **Report**
button, and recovery through **Retry**.

Start a matching ChromeDriver on port 4444 and set `BRAVE_EXECUTABLE` to the
installed Brave executable. Run these commands from the example directory.

```sh
flutter pub get
flutter drive -d web-server --headless --no-web-resources-cdn \
  --chrome-binary="$BRAVE_EXECUTABLE" \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/reporting_test.dart
```
