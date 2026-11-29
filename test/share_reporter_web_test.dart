@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:web/web.dart' as web;

// Both Web Share methods are ordinary prototype methods. Install per-test
// overrides on the navigator instance and remove them after each test.
void _webShare({
  required bool Function(web.ShareData) canShare,
  required JSPromise<JSAny?> Function(web.ShareData) share,
}) {
  final navigator = web.window.navigator;
  navigator['canShare'] = canShare.toJS;
  navigator['share'] = share.toJS;
  addTearDown(() {
    navigator.delete('canShare'.toJS);
    navigator.delete('share'.toJS);
  });
}

void _observeDownloads(void Function(web.HTMLAnchorElement) onClick) {
  final listener = ((web.Event event) {
    final target = event.target;
    if (target != null && target.isA<web.HTMLAnchorElement>()) {
      event.preventDefault();
      onClick(target as web.HTMLAnchorElement);
    }
  }).toJS;
  web.document.addEventListener('click', listener);
  addTearDown(() => web.document.removeEventListener('click', listener));
}

void main() {
  final event = ReportEvent(
    id: 'private-fixture',
    exception: UnexpectedException(devMessage: 'private-fixture'),
    timestamp: DateTime.utc(2026),
    context: const {},
  ).withPayload({
    'exception': {'devMessage': 'résumé'},
  });

  test('a custom browser consumer can pass its attachment bytes to a Blob',
      () async {
    final attachment = ReportAttachment.fromEvent(event);
    final bytes = attachment.bytes;
    final blob = web.Blob([bytes.toJS].toJS);
    bytes[0] = 0;
    expect((await blob.text().toDart).toDart, event.toJson());
    expect(attachment.bytes.first, isNot(0));
  });

  test('Web Share receives the retained JSON as a named UTF-8 file', () async {
    late web.ShareData received;
    _webShare(
      canShare: (data) => data.files.toDart.length == 1,
      share: (data) {
        received = data;
        return Future<JSAny?>.value().toJS;
      },
    );
    expect(await const ShareReporter().share(event), isTrue);
    final file = received.files.toDart.single;
    expect(file.type, 'application/json');
    expect(file.name, 'bug_report.json');
    expect((await file.text().toDart).toDart, event.toJson());
    expect(received.text, contains('résumé'));
    expect('${received.title} ${received.text}',
        isNot(contains('private-fixture')));
  });

  for (final error in ['AbortError', 'NotAllowedError']) {
    test('Web Share rejection ($error) never downloads another copy', () async {
      var shares = 0;
      var clicks = 0;
      _observeDownloads((_) => clicks++);
      _webShare(
        canShare: (_) => true,
        share: (_) {
          shares++;
          return JSPromise<JSAny?>(((JSFunction resolve, JSFunction reject) {
            reject.callAsFunction(null, web.DOMException('fixture', error));
          }).toJS);
        },
      );
      expect(await const ShareReporter().send(event), isFalse);
      expect(shares, 1);
      expect(clicks, 0);
    });
  }

  test(
      'unsupported files produce a local download and remove the temporary link',
      () async {
    _webShare(
      canShare: (_) => false,
      share: (_) => throw StateError('Unexpected share call'),
    );
    late web.HTMLAnchorElement download;
    _observeDownloads((anchor) => download = anchor);
    final reporter = ShareReporter(fileNameBuilder: (_) => 'custom/name');
    expect(await reporter.share(event), isTrue);
    expect(download.download, 'custom_name.json');
    expect(download.isConnected, isFalse);
    expect(download.href, startsWith('blob:'));
    final response = await web.window.fetch(download.href.toJS).toDart;
    expect((await response.text().toDart).toDart, event.toJson());
  });
}
