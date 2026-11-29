import 'dart:async';

import 'package:bug_handler/context/provider.dart';
import 'package:flutter_test/flutter_test.dart';

class _ControlledProvider extends ContextProvider with CachedContextProvider {
  final calls = <Completer<Map<String, dynamic>>>[];

  @override
  String get name => 'controlled';

  @override
  Future<Map<String, dynamic>> collect() {
    final call = Completer<Map<String, dynamic>>();
    calls.add(call);
    return call.future;
  }
}

void main() {
  for (final oldCompletesFirst in [true, false]) {
    test(
        'clearCache isolates overlapping collections '
        '(old completes first: $oldCompletesFirst)', () async {
      final provider = _ControlledProvider();
      final old = provider.getData();
      final sharedOld = provider.getData();
      expect(provider.calls, hasLength(1));

      provider.clearCache();
      final fresh = provider.getData();
      expect(provider.calls, hasLength(2));

      if (oldCompletesFirst) {
        provider.calls.first.complete({'version': 'old'});
        expect(await old, {'version': 'old'});
        final sharedFresh = provider.getData();
        expect(provider.calls, hasLength(2));
        provider.calls.last.complete({'version': 'new'});
        expect(await sharedFresh, {'version': 'new'});
      } else {
        provider.calls.last.complete({'version': 'new'});
        expect(await fresh, {'version': 'new'});
        provider.calls.first.complete({'version': 'old'});
      }

      expect(await sharedOld, {'version': 'old'});
      expect(await fresh, {'version': 'new'});
      expect(await provider.getData(), {'version': 'new'});
      expect(provider.calls, hasLength(2));
    });
  }
}
