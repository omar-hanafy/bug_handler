import 'dart:async';
import 'dart:ui' as ui;

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/bindings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
      'default bootstrap initializes Flutter before building the app and '
      'reports uncaught async and framework errors', () async {
    final originalFatal = BindingBase.debugZoneErrorsAreFatal;
    final originalHandler = FlutterError.onError;
    final originalPresentation = FlutterError.presentError;
    final originalPlatformHandler = ui.PlatformDispatcher.instance.onError;
    addTearDown(() {
      BindingBase.debugZoneErrorsAreFatal = originalFatal;
      FlutterError.onError = originalHandler;
      FlutterError.presentError = originalPresentation;
      ui.PlatformDispatcher.instance.onError = originalPlatformHandler;
    });

    BindingBase.debugZoneErrorsAreFatal = true;
    final presented = <FlutterErrorDetails>[];
    final previous = <FlutterErrorDetails>[];
    FlutterError.onError = previous.add;
    final events = <ReportEvent>[];
    final asyncError = StateError('uncaught in app zone');
    var built = false;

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
      app: () {
        WidgetsBinding.instance.debugCheckZone('app factory');
        scheduleMicrotask(() => throw asyncError);
        built = true;
        return const SizedBox.shrink();
      },
    );
    expect(built, isTrue);

    FlutterError.presentError = presented.add;
    final details = FlutterErrorDetails(exception: StateError('framework'));
    FlutterError.reportError(details);
    await Future<void>.delayed(Duration.zero);

    expect(presented, [same(details)]);
    expect(previous, isEmpty);
    expect(events, hasLength(2));
    expect(events.where((event) => event.handled), isEmpty);
    expect(events.map((event) => event.exception.cause),
        unorderedEquals([same(asyncError), same(details.exception)]));
    final framework =
        events.singleWhere((event) => event.exception is FlutterErrorException);
    expect(
        (framework.exception as FlutterErrorException).details, same(details));
  });
}
