import 'dart:ui' as ui;

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/bindings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a failing app factory reports once and bootstrap completes', () async {
    WidgetsFlutterBinding.ensureInitialized();
    final originalFrameworkHandler = FlutterError.onError;
    final originalPlatformHandler = ui.PlatformDispatcher.instance.onError;
    final events = <ReportEvent>[];
    final cause = StateError('app construction failed');
    final stack = StackTrace.current;

    await BugReportBindings.runAppWithReporting(
      config: ClientConfig(
        environment: 'test',
        transforms: [
          (event) {
            events.add(event);
            return event;
          },
        ],
        policy: const Policy(environments: {'production'}),
      ),
      app: () => Error.throwWithStackTrace(cause, stack),
      captureFrameworkErrors: false,
      capturePlatformDispatcherErrors: false,
      attachIsolateErrorListener: false,
    );
    await Future<void>.delayed(Duration.zero);

    expect(events, hasLength(1));
    expect(events.single.handled, isFalse);
    expect(events.single.exception.cause, same(cause));
    expect(events.single.exception.stack.toString(), stack.toString());
    expect(FlutterError.onError, same(originalFrameworkHandler));
    expect(
        ui.PlatformDispatcher.instance.onError, same(originalPlatformHandler));
  });
}
