import 'package:bug_handler/src/reporters/share_content.dart';
import 'package:bug_handler/src/reporters/share_io.dart'
    if (dart.library.js_interop) 'package:bug_handler/src/reporters/share_web.dart';

/// A reporter that hands a JSON attachment to the platform share sheet.
///
/// [send] opens the same sharing UI as [share], including for automatic reports.
/// Browsers can download the attachment when native sharing is unavailable.
/// Both methods return false on dismissal, failure, or an outstanding native
/// [ShareReporter] handoff in this isolate. File sharing is
/// unavailable on Linux and older Windows versions. A platform handoff with
/// unavailable feedback counts as success.
///
/// On native platforms a successful handoff leaves the attachment in the
/// application's temporary directory for the recipient. The OS may reclaim
/// these files. Failed and dismissed attempts remove their temporary files.
class ShareReporter extends ShareReporterBase with PlatformSharing {
  /// Creates a share reporter with optional customization hooks for text and filenames.
  const ShareReporter({
    super.subjectPrefix,
    super.textBuilder,
    super.fileNameBuilder,
  });
}
