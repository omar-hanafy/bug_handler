import 'dart:async';
import 'dart:ui' as ui;

import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/flutter/bindings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _Unprintable implements Exception {
  @override
  String toString() => throw StateError('Cannot format error');
}

class _RecordingReporter extends Reporter {
  final events = <ReportEvent>[];

  @override
  Future<bool> send(ReportEvent event) async {
    events.add(event);
    return true;
  }
}

void main() {
  test('bootstrap uses the existing binding zone and chains custom handlers',
      () async {
    final originalFatal = BindingBase.debugZoneErrorsAreFatal;
    final originalHandler = FlutterError.onError;
    final originalPlatformHandler = ui.PlatformDispatcher.instance.onError;
    addTearDown(() {
      BindingBase.debugZoneErrorsAreFatal = originalFatal;
      FlutterError.onError = originalHandler;
      ui.PlatformDispatcher.instance.onError = originalPlatformHandler;
    });

    BindingBase.debugZoneErrorsAreFatal = true;
    final uncaught = <Object>[];
    final callerZone = Zone.current.fork(
      specification: ZoneSpecification(
        handleUncaughtError: (self, parent, zone, error, stack) =>
            uncaught.add(error),
      ),
    );
    final binding = callerZone.run(WidgetsFlutterBinding.ensureInitialized);
    Zone? appZone;
    final previousFlutter = <FlutterErrorDetails>[];
    final previousPlatform = <(Object, StackTrace)>[];
    FlutterError.onError = previousFlutter.add;
    ui.PlatformDispatcher.instance.onError = (error, stack) {
      previousPlatform.add((error, stack));
      return false;
    };

    final ownedError = StateError('uncaught in caller zone');
    final reporter = _RecordingReporter();
    await callerZone.run(() => BugReportBindings.runAppWithReporting(
          config: ClientConfig(
            environment: 'test',
            reporters: [reporter],
          ),
          app: () {
            appZone = Zone.current;
            binding.debugCheckZone('app factory');
            scheduleMicrotask(() => throw ownedError);
            return const SizedBox.shrink();
          },
          useDefaultFlutterErrorPresentation: false,
        ));
    expect(appZone, same(callerZone));

    final details = FlutterErrorDetails(exception: StateError('framework'));
    FlutterError.reportError(details);
    final error = UnexpectedException(devMessage: 'platform');
    final stack = StackTrace.current;
    final onPlatformError = ui.PlatformDispatcher.instance.onError!;
    expect(onPlatformError(error, stack), isFalse);
    final unprintable = _Unprintable();
    expect(onPlatformError(unprintable, stack), isFalse);
    final badDetails = FlutterErrorDetails(exception: unprintable);
    FlutterError.reportError(badDetails);
    await Future<void>.delayed(Duration.zero);

    expect(previousFlutter, [same(details), same(badDetails)]);
    expect(previousPlatform, [(error, stack), (unprintable, stack)]);
    expect(uncaught, [same(ownedError)]);
    final events = reporter.events;
    expect(events, hasLength(2));
    expect(events.where((event) => event.handled), isEmpty);
    expect(events.map((event) => event.exception),
        unorderedEquals([isA<FlutterErrorException>(), same(error)]));
  });
}
