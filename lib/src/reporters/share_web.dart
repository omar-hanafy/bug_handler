import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:bug_handler/core/event.dart';
import 'package:bug_handler/reporters/reporter.dart';
import 'package:bug_handler/src/reporters/share_content.dart';
import 'package:web/web.dart' as web;

/// Browser file delivery through Web Share or a local download.
mixin PlatformSharing on ShareReporterBase {
  @override
  Future<bool> share(ReportEvent event) async {
    try {
      final custom = fileNameBuilder?.call(event).trim();
      final attachment = ReportAttachment.fromEvent(
        event,
        fileName:
            custom == null || custom.isEmpty ? defaultFileName(event) : custom,
      );
      final content = shareContent(this, event, attachment.name);
      final file = web.File(
        [attachment.bytes.toJS].toJS,
        attachment.name,
        web.FilePropertyBag(type: attachment.mimeType),
      );
      final navigator = web.window.navigator;
      final data = web.ShareData(
        files: [file].toJS,
        title: content.subject,
        text: content.body,
      );
      if (navigator['share'].isA<JSFunction>() &&
          navigator['canShare'].isA<JSFunction>() &&
          navigator.canShare(data)) {
        // Invoke while a user gesture is still active. A rejected handoff,
        // including dismissal, must not initiate a second delivery.
        await navigator.share(data).toDart;
      } else {
        _download(file);
      }
      return true;
    } catch (_) {
      return false;
    }
  }
}

void _download(web.File file) {
  final anchor = web.HTMLAnchorElement()
    ..download = file.name
    ..style.display = 'none';
  final url = web.URL.createObjectURL(file);
  var clicked = false;
  try {
    anchor.href = url;
    web.document.body!.appendChild(anchor);
    anchor.click();
    clicked = true;
  } finally {
    anchor.remove();
    if (clicked) {
      // Give the browser time to resolve the URL after the click returns.
      Timer(const Duration(seconds: 30), () => web.URL.revokeObjectURL(url));
    } else {
      web.URL.revokeObjectURL(url);
    }
  }
}
