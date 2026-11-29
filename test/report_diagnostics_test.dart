import 'package:bug_handler/bug_handler.dart';
// The provider reads inherited widgets from the Flutter SDK Material tree.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';

class _BrokenDescription {
  @override
  String toString() => throw StateError('description unavailable');
}

void main() {
  testWidgets('manual UI reports retain context between frames',
      (tester) async {
    late BuildContext appContext;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        appContext = context;
        return const Scaffold();
      }),
    ));
    expect(SchedulerBinding.instance.schedulerPhase, SchedulerPhase.idle);
    final provider = UIContextProvider(appContext);
    final client = BugReportClient.instance;
    await client.initialize(ClientConfig(
      environment: 'test',
      additionalProviders: [provider],
    ));
    final event = await client.createEvent(UnexpectedException(), manual: true);
    expect(event.context['ui'], isA<Map<String, dynamic>>());
    final ui = event.context['ui'] as Map<String, dynamic>;
    expect(ui['theme'], isA<Map<String, dynamic>>());
    expect(ui['scheduler'], containsPair('frameTime', null));

    Map<String, dynamic>? duringFrame;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      duringFrame = provider.getData();
    });
    await tester.pump();
    expect(duringFrame?['scheduler'], containsPair('frameTime', isA<String>()));
  });

  test('framework error metadata and serialization survive a broken toString',
      () {
    final cause = _BrokenDescription();
    final error = FlutterErrorException(FlutterErrorDetails(exception: cause));
    expect(error.cause, same(cause));
    final event = ReportEvent(
      id: 'framework',
      exception: error,
      context: const {},
      timestamp: DateTime.utc(2026),
    );
    expect(event.toJson(), contains(Error.safeToString(cause)));
    expect(error.toString(), contains(Error.safeToString(cause)));
  });
}
