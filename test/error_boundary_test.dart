import 'dart:async';

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/error_boundary.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _ManualContext extends ContextProvider {
  const _ManualContext(this.onCollect);

  final VoidCallback onCollect;

  @override
  String get name => 'diagnostics';

  @override
  bool get manualReportOnly => true;

  @override
  Map<String, dynamic> getData() {
    onCollect();
    return {'requested': true};
  }
}

Future<ErrorBoundaryState> _mount(
  WidgetTester tester, {
  ErrorFallbackBuilder? fallbackBuilder,
}) async {
  await tester.pumpWidget(
    ErrorBoundary(
      fallbackBuilder: fallbackBuilder ??
          (context, error, retry, report) =>
              Text(error.devMessage, textDirection: TextDirection.ltr),
      child: const SizedBox(),
    ),
  );
  return tester.state(find.byType(ErrorBoundary));
}

void main() {
  final captures = <ReportEvent>[];
  var manualReads = 0;

  setUpAll(() async {
    await BugReportClient.instance.initialize(
      ClientConfig(
        environment: 'test',
        additionalProviders: [_ManualContext(() => manualReads++)],
        transforms: [
          (event) {
            captures.add(event);
            throw StateError('Reporting unavailable');
          },
        ],
      ),
    );
  });

  setUp(() {
    captures.clear();
    manualReads = 0;
  });

  testWidgets('forwards data, normalized errors and done in source order',
      (tester) async {
    final boundary = await _mount(tester);
    final typed = UnexpectedException(devMessage: 'last error');
    await tester.runAsync(() async {
      final source = StreamController<int>(sync: true);
      final release = Completer<void>();
      final done = Completer<void>();
      final raw = StateError('raw');
      final rawStack = StackTrace.fromString('first source stack');
      final typedStack = StackTrace.fromString('second source stack');
      final handled = <BaseException>[];
      final received = <Object>[];
      final stacks = <StackTrace>[];

      boundary.guardStream(
        source.stream,
        sourceName: 'updates',
        onError: (error) {
          handled.add(error);
          return release.future;
        },
      ).listen(
        received.add,
        onError: (Object error, StackTrace stack) {
          received.add(error);
          stacks.add(stack);
        },
        onDone: () {
          received.add('done');
          done.complete();
        },
      );

      source
        ..add(1)
        ..addError(raw, rawStack)
        ..add(2)
        ..addError(typed, typedStack);
      final closed = source.close();
      release.complete();
      await Future.wait([closed, done.future])
          .timeout(const Duration(seconds: 5));

      final first = handled.first;
      expect(first, isA<UnexpectedException>());
      expect(first.cause, same(raw));
      expect(first.stack, same(rawStack));
      expect(first.devMessage, contains('updates'));
      expect(handled, [same(first), same(typed)]);
      expect(received, [1, same(first), 2, same(typed), 'done']);
      expect(stacks, [same(rawStack), same(typedStack)]);
      expect(captures.map((event) => event.exception), handled);
      expect(manualReads, 0);
    });
    await tester.pump();
    expect(find.text(typed.devMessage), findsOneWidget);
  });

  test(
      'forwards pause, resume and cancellation to a single-subscription source',
      () async {
    final boundary = ErrorBoundaryState();
    final source = StreamController<int>(sync: true);
    final received = <int>[];
    final subscription =
        boundary.guardStream(source.stream).listen(received.add);

    subscription.pause();
    expect(source.isPaused, isTrue);
    source.add(1);
    await Future<void>.delayed(Duration.zero);
    expect(received, isEmpty);

    subscription.resume();
    await Future<void>.delayed(Duration.zero);
    expect(source.isPaused, isFalse);
    expect(received, [1]);

    await subscription.cancel();
    expect(source.hasListener, isFalse);
    await source.close();
  });

  test('cancel while handling an error stops delivery and releases the source',
      () async {
    final boundary = ErrorBoundaryState();
    final release = Completer<void>();
    final source = StreamController<int>(sync: true);
    final received = <Object>[];
    final subscription = boundary
        .guardStream(source.stream, onError: (_) => release.future)
        .listen(
          received.add,
          onError: (Object error) => received.add(error),
          onDone: () => received.add('done'),
        );

    source
      ..addError(StateError('cancel'))
      ..add(2);
    await subscription.cancel();
    expect(source.hasListener, isFalse);
    await source.close();
    release.complete();
    await Future<void>.delayed(Duration.zero);

    expect(received, isEmpty);
  });

  testWidgets('only an explicit fallback report collects manual diagnostics',
      (tester) async {
    late Future<void> Function() submit;
    final boundary =
        await _mount(tester, fallbackBuilder: (context, error, retry, report) {
      submit = report;
      return const SizedBox();
    });
    final error = UnexpectedException(devMessage: 'callback');

    final callback = boundary.guardCallback(() => throw error);
    expect(callback, throwsA(same(error)));
    await tester.pumpAndSettle();
    expect(captures.single.exception, same(error));
    expect(captures.single.context, isNot(contains('diagnostics')));
    expect(manualReads, 0);

    await Future.wait([submit(), submit()]);
    expect(captures, hasLength(2));
    expect(captures.last.exception, same(error));
    expect(captures.last.context['diagnostics'], {'requested': true});
    expect(manualReads, 1);
  });

  testWidgets('each guarded callback submits its own error to the client',
      (tester) async {
    final boundary = await _mount(tester);
    final first = UnexpectedException(devMessage: 'first');
    final second = UnexpectedException(devMessage: 'second');
    expect(boundary.guardCallback(() => throw first), throwsA(same(first)));
    expect(boundary.guardCallback(() => throw second), throwsA(same(second)));
    await tester.pumpAndSettle();

    expect(
        captures.map((event) => event.exception), [same(first), same(second)]);
    expect(find.text(second.devMessage), findsOneWidget);
  });
}
