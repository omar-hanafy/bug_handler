import 'dart:async';

import 'package:bug_handler/core/client.dart';
import 'package:bug_handler/core/guard.dart';
import 'package:bug_handler/exceptions/base_exception.dart';
import 'package:bug_handler/exceptions/unexpected_exception.dart';
import 'package:flutter/foundation.dart';
// Use the host app's SDK Material theme and messenger on supported Flutter versions.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

/// Signature for builders that render the fallback UI once an error is captured.
typedef ErrorFallbackBuilder = Widget Function(
  BuildContext context,
  BaseException error,
  VoidCallback onRetry,
  Future<void> Function() onReport,
);

/// A pragmatic error boundary for Flutter apps.
///
/// ### What it does well
/// - Provides a **local** place to render a fallback UI when an operation in
///   this subtree fails and is **reported** through the boundary (e.g. via
///   [ErrorBoundaryState.guardFuture], [ErrorBoundaryState.guardCallback], or
///   [ErrorBoundaryState.guardStream]).
/// - Integrates with your reporting pipeline via [BugReportClient].
/// - Lets you decide the UX via [fallbackBuilder] or use a sensible default.
///
/// ### What it doesn't try to do
/// - It **does not** intercept framework build/layout/paint exceptions. Those
///   should be wired globally via `BugReportBindings` (see `bindings.dart`).
///
/// ### Typical usage
/// ```dart
/// class ProfileScreen extends StatelessWidget {
///   const ProfileScreen({super.key});
///
///   @override
///   Widget build(BuildContext context) {
///     return ErrorBoundary(
///       onRetry: () => context.read<ProfileCubit>().refresh(),
///       child: _ProfileContent(),
///     );
///   }
/// }
///
/// class _ProfileContent extends StatelessWidget {
///   @override
///   Widget build(BuildContext context) {
///     final boundary = ErrorBoundary.of(context);
///
///     return ElevatedButton(
///       onPressed: () async {
///         try {
///           await boundary.guardFuture(
///             () => context.read<ProfileCubit>().load(),
///             source: 'ProfileScreen.load',
///           );
///         } on BaseException {
///           // The boundary captured the failure and shows the fallback.
///         }
///       },
///       child: const Text('Load profile'),
///     );
///   }
/// }
/// ```
class ErrorBoundary extends StatefulWidget {
  /// Wraps a subtree with error handling and reporting helpers.
  const ErrorBoundary({
    required this.child,
    this.fallbackBuilder,
    this.onException,
    this.onRetry,
    this.showDetails = false,
    super.key,
  });

  /// The subtree the boundary wraps.
  final Widget child;

  /// Optional custom fallback UI when an error is captured.
  final ErrorFallbackBuilder? fallbackBuilder;

  /// Called whenever a [BaseException] is captured by this boundary.
  final void Function(BaseException exception)? onException;

  /// Called when the user taps "Retry" in the default fallback UI.
  final VoidCallback? onRetry;

  /// Whether to show developer details (dev message, type) in the default UI.
  final bool showDetails;

  /// Obtain the nearest [ErrorBoundaryState] from the given [context].
  static ErrorBoundaryState of(BuildContext context) {
    final state = context.findAncestorStateOfType<ErrorBoundaryState>();
    assert(
      state != null,
      'ErrorBoundary.of(context) called with no ErrorBoundary ancestor.',
    );
    return state!;
  }

  @override
  State<ErrorBoundary> createState() => ErrorBoundaryState();
}

/// Backing state for [ErrorBoundary], exposing guard helpers to descendants.
class ErrorBoundaryState extends State<ErrorBoundary> {
  /// Default constructor; prefer using [ErrorBoundaryState.of] to obtain instances.
  ErrorBoundaryState();

  /// Obtain the nearest [ErrorBoundary] state to guard operations conveniently.
  factory ErrorBoundaryState.of(BuildContext context) {
    final state = context.findAncestorStateOfType<ErrorBoundaryState>();
    assert(
      state != null,
      'ErrorBoundaryState.of(context) called with no ErrorBoundaryState ancestor.',
    );
    return state!;
  }

  // === Public helpers ========================================================

  _ErrorOccurrence? _occurrence;

  /// Guard an async operation and route failures into this boundary.
  Future<T> guardFuture<T>(
    Future<T> Function() action, {
    String? source,
    FutureOr<void> Function(T value)? onSuccess,
    FutureOr<void> Function(BaseException e)? onError,
  }) async {
    final res = await guard<T>(
      action,
      source: source,
      onSuccess: onSuccess,
      onError: (e) async {
        await onError?.call(e);
        _setError(e);
      },
    );

    return res.match(
      ok: (v) => v,
      err: (e) => throw e, // propagate, while boundary shows fallback
    );
  }

  /// Wraps a synchronous callback, rethrowing the normalized error to its caller.
  ///
  /// Reports the error automatically and updates the fallback in a microtask.
  VoidCallback guardCallback(
    VoidCallback action, {
    String? source,
    FutureOr<void> Function(BaseException e)? onError,
  }) {
    return () {
      try {
        action();
      } catch (e, s) {
        final normalized = _normalize(e, s, source: source);
        scheduleMicrotask(() => _captureAutomatic(normalized, onError));
        Error.throwWithStackTrace(normalized, s);
      }
    };
  }

  /// Wrap an async callback to capture errors.
  AsyncCallback guardAsyncCallback(
    Future<void> Function() action, {
    String? source,
    FutureOr<void> Function(BaseException e)? onError,
  }) {
    return () async {
      await guardFuture<void>(
        () async => action(),
        source: source,
        onError: onError,
      );
    };
  }

  /// Forwards data and normalized errors in source order.
  ///
  /// The returned single-subscription stream waits for [onError] and automatic
  /// reporting before forwarding each error with its original stack trace.
  Stream<T> guardStream<T>(
    Stream<T> source, {
    String? sourceName,
    FutureOr<void> Function(BaseException e)? onError,
  }) {
    final controller = StreamController<T>(sync: true);

    Future<void> forwardError(Object error, StackTrace stack) async {
      final normalized = _normalize(error, stack, source: sourceName);
      try {
        await _captureAutomatic(normalized, onError);
      } finally {
        controller.addError(normalized, stack);
      }
    }

    controller.onListen = () {
      final subscription =
          source.listen(controller.add, onDone: controller.close);
      subscription.onError((Object error, StackTrace stack) {
        subscription.pause(forwardError(error, stack));
      });
      controller
        ..onPause = subscription.pause
        ..onResume = subscription.resume
        ..onCancel = subscription.cancel;
    };
    return controller.stream;
  }

  /// Programmatically show an error in this boundary (e.g., from state).
  void show(BaseException error) {
    _setError(error);
  }

  // === Internal helpers ======================================================

  void _setError(BaseException e) {
    if (!mounted) return;
    setState(() => _occurrence = _ErrorOccurrence(e));
    widget.onException?.call(e);
  }

  Future<void> _captureAutomatic(
    BaseException error,
    FutureOr<void> Function(BaseException error)? onError,
  ) async {
    await onError?.call(error);
    _setError(error);
    await BugReportClient.instance.captureSafely(error);
  }

  void _retry() {
    if (!mounted) return;
    setState(() => _occurrence = null);
    widget.onRetry?.call();
  }

  Future<bool?> _reportManually(_ErrorOccurrence occurrence) async {
    if (!mounted || _occurrence != occurrence || occurrence.reportingManually) {
      return null;
    }
    occurrence.reportingManually = true;
    try {
      final client = BugReportClient.instance;
      final event = await client.createEvent(occurrence.error, manual: true);
      return await client.report(event);
    } catch (_) {
      return false;
    } finally {
      occurrence.reportingManually = false;
    }
  }

  Future<void> _reportFromDefaultFallback(_ErrorOccurrence occurrence) async {
    final delivered = await _reportManually(occurrence);
    if (delivered == null || !mounted || _occurrence != occurrence) return;
    final message =
        delivered ? 'Error report delivered' : 'Delivery not confirmed';
    final scaffold = Scaffold.maybeOf(context);
    final messenger =
        scaffold == null ? null : ScaffoldMessenger.maybeOf(scaffold.context);
    if (messenger == null) {
      setState(() => occurrence.inlineReportStatus = message);
      return;
    }
    messenger.showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  BaseException _normalize(Object error, StackTrace stack, {String? source}) {
    if (error is BaseException) return error;
    return UnexpectedException(
      cause: error,
      stack: stack,
      devMessage:
          source != null ? 'Unhandled error in $source' : 'Unhandled error',
    );
  }

  // === Build ================================================================

  @override
  Widget build(BuildContext context) {
    final occurrence = _occurrence;
    if (occurrence == null) return widget.child;

    final builder = widget.fallbackBuilder;
    if (builder != null) {
      return builder(context, occurrence.error, _retry, () async {
        await _reportManually(occurrence);
      });
    }
    return _defaultFallback(context, occurrence);
  }

  Widget _defaultFallback(
    BuildContext context,
    _ErrorOccurrence occurrence,
  ) {
    final error = occurrence.error;
    final theme = Theme.of(context);
    final color = theme.colorScheme.error;
    final onColor = theme.colorScheme.onError;

    return Material(
      color: color.withValues(alpha: 0.06),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: color.withValues(alpha: 0.25)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.error_outline, size: 36, color: color),
                  const SizedBox(height: 12),
                  Text(
                    'Something went wrong',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    error.userMessage,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.8),
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (widget.showDetails) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: SelectableText(
                        '${error.runtimeType}: ${error.devMessage}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontFamily: 'monospace',
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: color,
                          foregroundColor: onColor,
                        ),
                        onPressed: _retry,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _reportFromDefaultFallback(occurrence),
                        icon: const Icon(Icons.report),
                        label: const Text('Report'),
                      ),
                    ],
                  ),
                  if (occurrence.inlineReportStatus case final message?) ...[
                    const SizedBox(height: 8),
                    Semantics(liveRegion: true, child: Text(message)),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorOccurrence {
  _ErrorOccurrence(this.error);

  final BaseException error;
  bool reportingManually = false;
  String? inlineReportStatus;
}
