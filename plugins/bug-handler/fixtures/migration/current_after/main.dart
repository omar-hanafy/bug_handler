// FIXTURE (current 1.0.0-dev.x API) - illustrative only, not analyzed/compiled.
// The ../legacy_before/main.dart bootstrap + feature, migrated to the CURRENT
// bug_handler API. Comments mark each mapping decision.
import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/bindings.dart'; // not exported by main entrypoint
import 'package:bug_handler/flutter/error_boundary.dart';
// Match the SDK Material widgets used by ErrorBoundary on Flutter 3.38.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:sentry_flutter/sentry_flutter.dart'; // now an explicit app dependency

enum AppEnv { dev, staging, prod }

Future<void> main() async {
  const dsn = String.fromEnvironment('SENTRY_DSN');
  if (dsn.isNotEmpty) {
    // When Sentry initializes Flutter first, run the rest of startup in this
    // same zone. The app owns uncaught async errors in an existing zone.
    await SentryFlutter.init((options) {
      options
        ..dsn = dsn
        ..environment = AppEnv.prod.name;
      options.integrations.removeWhere((i) => i is OnErrorIntegration);
    });
  }

  await BugReportBindings.runAppWithReporting(
    app: () => const MyApp(),
    config: ClientConfig(
      // enum currentEnvironment -> String; allow-list moved into Policy.
      environment: AppEnv.prod.name,
      policy: const Policy(
        minSeverity:
            Severity.warning, // ErrorSeverity -> Severity (typedef also ok)
        environments: {'dev', 'staging', 'prod'},
      ),
      baseProviders: [AppContextProvider(), DeviceContextProvider()],
      transforms: [recordSentryDecision],
      sanitizers: [DefaultSanitizer()],
      reporters: [
        if (dsn.isNotEmpty) const SentryReporter(),
      ],
    ),
  );
}

// Retain the old pre-send decision when a rate-limited event goes straight
// to the outbox. Replayed exceptions use a generic type.
ReportEvent recordSentryDecision(ReportEvent event) => event.copyWith(
      context: {
        ...event.context,
        'sendToSentry': event.exception.isReportable &&
            event.exception.severity != Severity.info,
      },
    );

class SentryReporter extends Reporter {
  const SentryReporter();

  @override
  Future<bool> send(ReportEvent event) async {
    final payload = event.toMap();
    final context = payload['context'];
    if (context is! Map || context['sendToSentry'] != true) {
      return true; // A missing or false opt-in intentionally skips delivery.
    }
    try {
      final exception = payload['exception'];
      final message = switch (exception) {
        {'devMessage': final String text} => text,
        _ => 'Bug report',
      };
      final fingerprints = payload['fingerprints'];
      await Sentry.captureEvent(SentryEvent(
        message: SentryMessage(message),
        fingerprint: fingerprints is List
            ? fingerprints.whereType<String>().toList()
            : null,
        contexts: Contexts()..['bug_handler'] = payload,
      ));
      return true;
    } catch (_) {
      return false; // genuine failure -> outbox retry
    }
  }
}

class ProfileController {
  ProfileController(this._repo);
  final ProfileRepository _repo;

  // String errorMessage -> the typed exception (UI renders userMessage).
  BaseException? error;
  Profile? profile;

  Future<void> load() async {
    // wrapper()/ReportResult -> guard()/Result. shouldReport moved to reporter.
    final res = await guard<Profile>(
      () => _repo.fetchProfile(),
      source: 'ProfileController.load',
    );
    switch (res) {
      case Ok(:final value):
        profile = value;
        error = null;
      case Err(:final error):
        // didReport branch DELETED: delivery outcome is intentionally not
        // exposed; app logic must not depend on it.
        this.error = error;
    }
  }
}

class ProfileScreen extends StatelessWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // ErrorDisplayWidget(config:) -> ErrorBoundary (default fallback already
    // provides Retry + Report; customize via fallbackBuilder if needed).
    return const ErrorBoundary(
      showDetails: false,
      child: SizedBox.shrink(),
    );
  }
}

// --- stubs so the fixture reads standalone ---
class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) =>
      const MaterialApp(home: ProfileScreen());
}

class Profile {}

class ProfileRepository {
  Future<Profile> fetchProfile() async => Profile();
}
