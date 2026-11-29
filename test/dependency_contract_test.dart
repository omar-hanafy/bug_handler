import 'package:bug_handler/bug_handler.dart';
import 'package:bug_handler/helpers.dart';
import 'package:equatable/equatable.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('API exceptions carry HTTP messages, severity and retry metadata', () {
    final info = HttpStatusCodeInfo(429);
    final error = ApiException(
      httpStatusInfo: info,
      method: 'GET',
      endpoint: '/orders',
    );

    expect(info.isClientError, isTrue);
    expect(info.isRateLimitError, isTrue);
    expect(info.isRetryableError, isTrue);
    expect(info.statusCodeRetryDelay, const Duration(minutes: 1));
    expect(info.statusMessages, 'Too Many Requests');
    expect(
      error.userMessage,
      "Please slow down! You're making too many requests.",
    );
    expect(error.devMessage, 'HTTP 429 GET /orders');
    expect(error.severity, Severity.warning);
    expect(error.metadata['http'], containsPair('statusCodeRetryDelay', 60000));

    expect(HttpStatusCodeInfo(200).isOk, isTrue);
    expect(HttpStatusCodeInfo(401).isAuthenticationError, isTrue);
    expect(HttpStatusCodeInfo(404).errorSeverity, Severity.info);
    expect(
      HttpStatusCodeInfo(503).statusCodeRetryDelay,
      const Duration(minutes: 5),
    );
    final unknown = HttpStatusCodeInfo(999);
    expect(unknown.statusMessages, 'Not Found');
    expect(unknown.isRetryableError, isFalse);
    expect(unknown.statusCodeRetryDelay, Duration.zero);
  });

  test('exception equality compares nested data and ignores the stack', () {
    UnexpectedException errorWithStack(String stack, num id) =>
        UnexpectedException(
          stack: StackTrace.fromString(stack),
          metadata: {
            'orders': [
              {'id': id},
            ],
          },
        );

    final first = errorWithStack('first', 1);
    final second = errorWithStack('second', 1.0);
    expect(first, isA<Equatable>());
    expect(first, equals(second));
    expect(first.hashCode, second.hashCode);
    expect(first, isNot(equals(errorWithStack('first', 2))));
    expect(first.stringify, isNull);
    expect(first.toString(), contains(first.devMessage));
  });

  test('URI metadata follows the resolved Equatable comparison', () {
    final parsed = Uri.parse('https://example.com/orders');
    final built = Uri.https('example.com', '/orders');
    UnexpectedException errorWith(Object uri) =>
        UnexpectedException(metadata: {'uri': uri});

    // Equal URIs may have different runtime types. Equatable 2 checks those
    // types, while Equatable 3 delegates to the URI's own equality.
    expect(parsed, equals(built));
    expect(
      errorWith(parsed) == errorWith(built),
      _ComparableProp(parsed) == _ComparableProp(built),
    );
    expect(
      errorWith({'kind': 'cached', 'url': parsed.toString()}),
      isNot(equals(errorWith({'kind': 'network', 'url': built.toString()}))),
    );
  });
}

class _ComparableProp extends Equatable {
  const _ComparableProp(this.value);

  final Object value;

  @override
  List<Object?> get props => [value];
}
