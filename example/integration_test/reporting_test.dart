import 'dart:convert';
import 'dart:ui' as ui;

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/helpers.dart';
import 'package:example/main.dart' as demo;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

class _RecordingReporter extends Reporter {
  bool online = false;
  final attempts = <ReportEvent>[];
  final ownedIds = <String>{};

  ReportEvent register(ReportEvent event) {
    ownedIds.add(event.id);
    return event;
  }

  @override
  Future<bool> send(ReportEvent event) async {
    if (!ownedIds.contains(event.id)) return false;
    attempts.add(event);
    return online;
  }
}

class _UnavailableApi extends demo.DemoApiClient {
  @override
  Future<String> fetchProfile() async => throw ApiException(
    httpStatusInfo: HttpStatusCodeInfo(503),
    endpoint: '/profile',
  );
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('retries a manual report and captures a Flutter gesture error', (
    tester,
  ) async {
    const email = 'demo@example.invalid';
    final reporter = _RecordingReporter();
    final outbox = Outbox();
    final foreign = ReportEvent(
      id: ReportEvent.generateId(),
      timestamp: DateTime.utc(2025),
      context: const {'environment': 'separate-run'},
      exception: UnexpectedException(
        devMessage: 'Independent queued report',
        stack: StackTrace.empty,
      ),
    );
    final frameworkHandler = FlutterError.onError;
    final platformHandler = ui.PlatformDispatcher.instance.onError;
    try {
      await demo.runDemo(
        api: _UnavailableApi(),
        config: ClientConfig(
          environment: 'integration',
          baseProviders: [
            UserContextProvider(id: 'sample-user', email: email),
            if (kIsWeb) ...[
              AppContextProvider(),
              DeviceContextProvider(),
              NetworkContextProvider(),
            ],
          ],
          transforms: [reporter.register],
          sanitizers: [DefaultSanitizer()],
          reporters: [reporter],
          policy: const Policy(dedupe: DedupeStrategy.windowed(Duration.zero)),
        ),
      );
      await tester.pumpAndSettle();
      expect(reporter.attempts, isEmpty);
      await outbox.enqueue(foreign);

      await tester.tap(find.text('Increment counter'));
      await tester.pumpAndSettle();
      expect(find.text('Counter: 1'), findsOneWidget);

      await tester.tap(find.text('Manual report'));
      await tester.pumpAndSettle();
      await _waitForFeedback(tester, 'Delivery unconfirmed.');
      final manual = reporter.attempts.single;
      expect(manual.context['screen'], 'DemoHomePage');
      expect(manual.breadcrumbs.single.message, 'Counter incremented');
      expect(manual.toJson(), isNot(contains(email)));
      final attachment = ReportAttachment.fromEvent(manual);
      expect(attachment.mimeType, 'application/json');
      expect(attachment.name, endsWith('.json'));
      expect(utf8.decode(attachment.bytes), manual.toJson());
      if (kIsWeb) {
        final payload =
            jsonDecode(utf8.decode(attachment.bytes)) as Map<String, dynamic>;
        final context = payload['context'] as Map<String, dynamic>;
        final app = context['app'] as Map<String, dynamic>;
        final device = context['device'] as Map<String, dynamic>;
        final network = context['network'] as Map<String, dynamic>;
        expect(app['packageName'], 'example');
        expect(app['version'], allOf(isA<String>(), isNotEmpty));
        expect(app['buildNumber'], allOf(isA<String>(), isNotEmpty));
        expect(device['platform'], 'web');
        expect(device['browserName'], allOf(isA<String>(), isNotEmpty));
        expect(
          device['languages'],
          allOf(isA<List<dynamic>>(), everyElement(isA<String>())),
        );
        expect(
          network['interfaces'],
          allOf(isA<List<dynamic>>(), everyElement(isA<String>())),
        );
      }

      reporter.online = true;
      await tester.tap(find.byTooltip('Flush queued reports'));
      await tester.pumpAndSettle();
      expect(reporter.attempts, hasLength(2));
      expect(reporter.attempts.last.toJson(), manual.toJson());

      await tester.tap(find.byTooltip('Flush queued reports'));
      await tester.pumpAndSettle();
      expect(reporter.attempts, hasLength(2));
      final retained = (await outbox.pending()).singleWhere(
        (event) => event.id == foreign.id,
      );
      expect(retained.toJson(), foreign.toJson());

      await tester.tap(find.text('Manual report'));
      await tester.pumpAndSettle();
      await _waitForFeedback(tester, 'Manual report delivered.');

      final attemptsBeforeProfile = reporter.attempts.length;
      await tester.tap(find.text('Load profile (guarded)'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong'), findsOneWidget);
      final profile = reporter.attempts.skip(attemptsBeforeProfile).single;
      expect(profile.handled, isTrue);
      expect(profile.exception, isA<ApiException>());
      reporter.online = false;
      await tester.tap(find.text('Report'));
      await tester.pumpAndSettle();
      await _waitForFeedback(tester, 'Delivery not confirmed');
      final rejected = reporter.attempts.last;
      expect(rejected.exception, same(profile.exception));
      expect(
        (await outbox.pending()).any((event) => event.id == rejected.id),
        isTrue,
      );

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      reporter.online = true;
      await tester.tap(find.text('Throw sync error'));
      await tester.pumpAndSettle();
      expect(find.text('Something went wrong'), findsOneWidget);
      final frameworkReport = reporter.attempts.singleWhere(
        (event) => event.exception is FlutterErrorException,
      );
      expect(frameworkReport.handled, isFalse);
      expect(frameworkReport.exception.cause, isA<UnexpectedException>());
      expect(
        frameworkReport.exception.devMessage,
        contains('Crash button pressed'),
      );

      await tester.tap(find.text('Report'));
      await tester.pumpAndSettle();
      await _waitForFeedback(tester, 'Error report delivered');
      expect(reporter.attempts.last.exception, isA<UnexpectedException>());

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Counter: 1'), findsOneWidget);
    } finally {
      FlutterError.onError = frameworkHandler;
      ui.PlatformDispatcher.instance.onError = platformHandler;
      for (final id in {foreign.id, ...reporter.ownedIds}) {
        await outbox.ack(id);
      }
    }
  });
}

// Platform readers and previously queued SnackBars can delay the response.
Future<void> _waitForFeedback(WidgetTester tester, String message) async {
  final feedback = find.text(message);
  for (var i = 0; i < 30 && feedback.evaluate().isEmpty; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
  expect(feedback, findsOneWidget);
}
