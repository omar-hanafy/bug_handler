import 'dart:async';
import 'dart:ui' as ui;

import 'package:bug_handler/core/client.dart';
import 'package:bug_handler/core/config.dart';
import 'package:bug_handler/exceptions/base_exception.dart';
import 'package:bug_handler/exceptions/flutter_error_exception.dart';
import 'package:bug_handler/exceptions/unexpected_exception.dart';
import 'package:bug_handler/src/flutter/isolate_errors_stub.dart'
    if (dart.library.io) 'package:bug_handler/src/flutter/isolate_errors_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Application bootstrap that reports uncaught Flutter and Dart errors.
///
/// ```dart
/// await BugReportBindings.runAppWithReporting(
///   app: () => const MyApp(),
///   config: ClientConfig(
///     environment: kReleaseMode ? 'prod' : 'dev',
///     baseProviders: [AppContextProvider(), DeviceContextProvider()],
///     reporters: [ /* Composite/Console/Sentry adapters at app layer */ ],
///   ),
/// );
/// ```
class BugReportBindings {
  BugReportBindings._();

  /// Initializes reporting and Flutter before building [app] and calling [runApp].
  ///
  /// Call this once before initializing Flutter to capture uncaught asynchronous
  /// errors in the app's guarded zone. If the widget binding already exists,
  /// call this from the zone that initialized it. The app then keeps that
  /// zone's asynchronous error handling.
  ///
  /// With [captureFrameworkErrors], errors pass to [FlutterError.presentError]
  /// by default. Set [useDefaultFlutterErrorPresentation] to `false` to invoke
  /// the previously installed [FlutterError.onError] handler instead.
  /// With [capturePlatformDispatcherErrors], the previous
  /// [ui.PlatformDispatcher.onError] handler retains its return value.
  ///
  /// On native platforms, [attachIsolateErrorListener] listens for uncaught
  /// errors on the current isolate. Apps that spawn child isolates must forward
  /// those isolates' errors separately.
  static Future<void> runAppWithReporting({
    required Widget Function() app,
    required ClientConfig config,
    bool captureFrameworkErrors = true,
    bool capturePlatformDispatcherErrors = true,
    bool attachIsolateErrorListener = true,
    bool useDefaultFlutterErrorPresentation = true,
  }) async {
    await BugReportClient.instance.initialize(config);

    if (captureFrameworkErrors) {
      final previous = FlutterError.onError;
      FlutterError.onError = (FlutterErrorDetails details) {
        try {
          if (useDefaultFlutterErrorPresentation) {
            FlutterError.presentError(details);
          } else {
            previous?.call(details);
          }
        } finally {
          _report(() => FlutterErrorException(details));
        }
      };
    }

    if (capturePlatformDispatcherErrors) {
      final previous = ui.PlatformDispatcher.instance.onError;
      ui.PlatformDispatcher.instance.onError =
          (Object error, StackTrace stack) {
        try {
          return previous?.call(error, stack) ?? true;
        } finally {
          _reportUncaught(error, stack);
        }
      };
    }

    if (attachIsolateErrorListener) {
      listenForIsolateErrors(_reportUncaught);
    }

    if (_existingBinding() != null) {
      try {
        runApp(app());
      } catch (error, stack) {
        _reportUncaught(error, stack);
      }
    } else {
      runZonedGuarded<void>(() {
        WidgetsFlutterBinding.ensureInitialized();
        runApp(app());
      }, _reportUncaught);
    }
  }

  static WidgetsBinding? _existingBinding() {
    if (kDebugMode && BindingBase.debugBindingType() == null) return null;
    // In profile and release mode the public getter null-checks the binding.
    try {
      return WidgetsBinding.instance;
    } on TypeError {
      return null;
    }
  }

  static void _reportUncaught(Object error, StackTrace stack) {
    _report(() => error is BaseException
        ? error
        : UnexpectedException(
            cause: error,
            stack: stack,
            devMessage: 'Uncaught asynchronous error',
          ));
  }

  static void _report(BaseException Function() makeException) {
    try {
      unawaited(BugReportClient.instance.captureSafely(
        makeException(),
        handled: false,
      ));
    } catch (_) {
      // User-supplied diagnostics can throw while constructing the exception.
    }
  }
}
