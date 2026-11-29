import 'package:bug_handler/bug_handler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('objects returned by Flutter platform channels', () {
    const codec = StandardMessageCodec();
    final value = codec.decodeMessage(codec.encodeMessage({
      'token': 'sample',
      'label': 'sample',
      42: 'not a JSON field',
    }));
    final data = {'channel': value};

    test('keeps string fields and masks sensitive values', () {
      expect(DefaultSanitizer().sanitize(data), {
        'channel': {'token': 's****e', 'label': 'sample'},
      });
    });

    test('applies regex rewrites', () {
      expect(RegexValueSanitizer({RegExp('sample'): 'masked'}).sanitize(data), {
        'channel': {'token': 'masked', 'label': 'masked'},
      });
    });

    test('prunes fields beyond the depth limit', () {
      expect(const MaxDepthSanitizer(maxDepth: 2).sanitize(data), {
        'channel': {'token': '<redacted:depth>', 'label': '<redacted:depth>'},
      });
    });

    test('truncates long strings', () {
      expect(const TruncatingSanitizer(maxString: 2).sanitize(data), {
        'channel': {'token': 'sa…', 'label': 'sa…'},
      });
    });
  });

  test('short values cannot expose their contents or break sanitization', () {
    final sanitizer = DefaultSanitizer();
    for (final value in ['', 'a', 'ab', 'abc']) {
      expect(sanitizer.sanitize({'token': value})['token'], '*' * value.length);
    }
    expect(sanitizer.sanitize({'token': 'abcd'})['token'], 'a**d');
  });

  test('key matching normalizes built-in, custom and later-added keys', () {
    final matcher = SensitiveFieldMatcher(extraKeys: {'Sample_Key'});
    matcher.keys.add('Extra_Key');
    final data = {
      'list': [
        for (final key in [
          'accessToken',
          'Access-Token',
          'ACCESS TOKEN',
          'sampleKey',
          'extra-key',
        ])
          {key: 'sample'},
      ],
    };
    final masked = DefaultSanitizer(matcher: matcher).sanitize(data);
    expect(masked['list'], [
      {'accessToken': 's****e'},
      {'Access-Token': 's****e'},
      {'ACCESS TOKEN': 's****e'},
      {'sampleKey': 's****e'},
      {'extra-key': 's****e'},
    ]);
    expect(data['list']!.first.values.single, 'sample');
  });

  test('report and breadcrumb timestamps survive a sanitized JSON round trip',
      () {
    final timestamp = DateTime.utc(2030, 1, 2, 3, 4, 5);
    final event = ReportEvent(
      id: 'report-1',
      exception: UnexpectedException(),
      timestamp: timestamp,
      breadcrumbs: [Breadcrumb(timestamp: timestamp, message: 'example')],
      context: const {},
    );
    final sanitized = DefaultSanitizer().sanitizeEvent(event);
    final restored = ReportEvent.fromJson(sanitized.toJson());
    expect(restored.timestamp, timestamp);
    expect(restored.breadcrumbs.single.timestamp, timestamp);
  });

  test('device identifiers and Wi-Fi BSSID are masked by key', () {
    final data = {
      'device': {
        'identifierForVendor': 'sample',
        'systemGUID': 'sample',
        'machineId': 'sample',
        'id': 'model',
        'name': 'model name',
      },
      'network': {
        'wifi': {'bssid': 'sample'},
      },
    };
    expect(
        DefaultSanitizer(enableContentBasedDetection: false).sanitize(data), {
      'device': {
        'identifierForVendor': 's****e',
        'systemGUID': 's****e',
        'machineId': 's****e',
        'id': 'model',
        'name': 'model name',
      },
      'network': {
        'wifi': {'bssid': 's****e'},
      },
    });
  });

  test(
      'card-like content and explicitly sensitive timestamp keys remain masked',
      () {
    final timestamp = DateTime.utc(2030, 1, 2, 3, 4, 5).toIso8601String();
    final masked = DefaultSanitizer().sanitize({
      'timestamp': '1234 5678 1234 5678',
      'note': 'card 1234 5678 1234 5678',
    });
    expect(masked['timestamp'], '************5678');
    expect(masked['note'], '************5678');
    final configured = DefaultSanitizer(
      matcher: SensitiveFieldMatcher(extraKeys: {'timestamp'}),
    );
    expect(configured.sanitize({'timestamp': timestamp})['timestamp'],
        isNot(timestamp));
  });
}
