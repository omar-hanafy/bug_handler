import 'dart:async';

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/error_boundary.dart';
// Exercise the same SDK Material theme and messenger as the default fallback.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingReporter extends Reporter {
  final events = <ReportEvent>[];
  Future<bool>? pendingDelivery;

  @override
  Future<bool> send(ReportEvent event) async {
    events.add(event);
    return await pendingDelivery ?? true;
  }
}

class _UnprintableError implements Exception {
  @override
  String toString() => throw StateError('source error cannot be printed');
}

Future<ErrorBoundaryState> _mount(WidgetTester tester,
    {bool scaffold = true}) async {
  const boundary = ErrorBoundary(showDetails: true, child: SizedBox());
  await tester.pumpWidget(
      MaterialApp(home: scaffold ? const Scaffold(body: boundary) : boundary));
  return tester.state(find.byType(ErrorBoundary));
}

void main() {
  final reporter = _RecordingReporter();

  setUpAll(() async {
    await BugReportClient.instance.initialize(
      ClientConfig(environment: 'test', reporters: [reporter]),
    );
  });

  setUp(() {
    reporter.events.clear();
    reporter.pendingDelivery = null;
  });

  testWidgets(
      'Report shows unconfirmed delivery when default policy drops the repeat',
      (tester) async {
    final boundary = await _mount(tester);
    final error = CacheException(key: 'profile', operation: 'read');
    expect(boundary.guardCallback(() => throw error), throwsA(same(error)));
    await tester.pumpAndSettle();
    expect(reporter.events.single.exception, same(error));

    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();

    expect(reporter.events, hasLength(1));
    expect(find.text('Delivery not confirmed'), findsOneWidget);
  });

  testWidgets('Report confirms one acknowledged delivery for overlapping taps',
      (tester) async {
    final boundary = await _mount(tester);
    final error = ParsingException(rawData: null, targetType: 'Profile');
    final acknowledgement = Completer<bool>();
    reporter.pendingDelivery = acknowledgement.future;
    boundary.show(error);
    await tester.pump();

    await tester.tap(find.text('Report'));
    await tester.pump();
    await tester.tap(find.text('Report'));
    await tester.pump();
    expect(reporter.events.single.exception, same(error));
    expect(find.byType(SnackBar), findsNothing);

    acknowledgement.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Error report delivered'), findsOneWidget);
  });

  testWidgets(
      'Retry lets a new error report while the previous send is pending',
      (tester) async {
    final boundary = await _mount(tester, scaffold: false);
    final first = SecureStorageException(key: 'token', operation: 'read');
    final second = StorageException(
      userMessage: 'Saving failed',
      devMessage: 'write failed',
      operation: 'write',
    );
    final firstReceipt = Completer<bool>();
    final secondReceipt = Completer<bool>();
    reporter.pendingDelivery = firstReceipt.future;
    boundary.show(first);
    await tester.pump();
    await tester.tap(find.text('Report'));
    await tester.pump();
    expect(reporter.events.single.exception, same(first));

    await tester.tap(find.text('Retry'));
    await tester.pump();
    reporter.pendingDelivery = secondReceipt.future;
    boundary.show(second);
    await tester.pump();
    await tester.tap(find.text('Report'));
    await tester.pump();
    expect(reporter.events, hasLength(2));
    expect(reporter.events.last.exception, same(second));

    secondReceipt.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Error report delivered'), findsOneWidget);
    firstReceipt.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('Error report delivered'), findsOneWidget);
    expect(find.text('Delivery not confirmed'), findsNothing);
  });

  testWidgets('Retry treats the same exception instance as a new occurrence',
      (tester) async {
    final boundary = await _mount(tester, scaffold: false);
    final error = NavigationException(
      route: '/profile',
      operation: 'push',
      severity: Severity.error,
    );
    final firstReceipt = Completer<bool>();
    reporter.pendingDelivery = firstReceipt.future;
    boundary.show(error);
    await tester.pump();
    await tester.tap(find.text('Report'));
    await tester.pump();
    expect(reporter.events.single.exception, same(error));

    await tester.tap(find.text('Retry'));
    await tester.pump();
    boundary.show(error);
    await tester.pump();
    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    // The default deduplication policy declines the second report.
    expect(find.text('Delivery not confirmed'), findsOneWidget);
    firstReceipt.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Delivery not confirmed'), findsOneWidget);
    expect(find.text('Error report delivered'), findsNothing);
    expect(reporter.events, hasLength(1));
  });

  testWidgets('Report can show its result without a host Scaffold',
      (tester) async {
    final boundary = await _mount(tester, scaffold: false);
    final error = InitializationException(component: 'profile');
    boundary.show(error);
    await tester.pump();

    await tester.tap(find.text('Report'));
    await tester.pumpAndSettle();
    expect(reporter.events.single.exception, same(error));
    expect(find.text('Error report delivered'), findsOneWidget);
  });

  testWidgets(
      'a failing cause formatter preserves the callback and stream errors',
      (tester) async {
    final boundary = await _mount(tester);
    final cause = _UnprintableError();
    final callbackStack = StackTrace.fromString('callback source stack');
    final callback = boundary.guardCallback(
      () => Error.throwWithStackTrace(cause, callbackStack),
      source: 'save',
    );
    late UnexpectedException callbackError;
    try {
      callback();
      fail('guardCallback returned normally');
    } on UnexpectedException catch (error, stack) {
      callbackError = error;
      expect(stack.toString(), callbackStack.toString());
    }
    expect(identical(callbackError.cause, cause), isTrue);
    expect(callbackError.stack.toString(), callbackStack.toString());
    await tester.pumpAndSettle();
    expect(find.textContaining('Unhandled error in save'), findsOneWidget);
    expect(reporter.events.single.exception, same(callbackError));
    final event =
        reporter.events.single.toMap()['exception'] as Map<String, dynamic>;
    expect(event['cause'], Error.safeToString(cause));
    expect(callbackError.metadata['originalError'], Error.safeToString(cause));

    final streamStack = StackTrace.fromString('stream source stack');
    await tester.runAsync(() async {
      final stream = boundary.guardStream(
        Stream<int>.error(cause, streamStack),
        sourceName: 'updates',
      );
      try {
        await stream.drain<void>();
        fail('guardStream finished without forwarding the error');
      } on UnexpectedException catch (error, stack) {
        expect(identical(error.cause, cause), isTrue);
        expect(error.stack.toString(), streamStack.toString());
        expect(stack.toString(), streamStack.toString());
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('Unhandled error in updates'), findsOneWidget);
  });
}
