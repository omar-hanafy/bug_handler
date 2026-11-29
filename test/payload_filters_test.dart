import 'dart:convert';

import 'package:bug_handler/bug_handler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AllowListFilter', () {
    test('selects sibling fields on their original list elements', () {
      final input = {
        'rows': [
          {'id': 'a', 'label': 'first', 'secret': 'hidden'},
          {'label': null},
          {'secret': 'hidden'},
          {'id': 'b'},
          [
            {'id': 'c', 'label': 'nested', 'secret': 'hidden'},
          ],
        ],
        'unrelated': 'hidden',
      };
      final original = jsonEncode(input);
      final expected = {
        'rows': [
          {'id': 'a', 'label': 'first'},
          {'label': null},
          {'id': 'b'},
          [
            {'id': 'c', 'label': 'nested'},
          ],
        ],
      };
      expect(AllowListFilter({'rows.id', 'rows.label'}).apply(input), expected);
      expect(AllowListFilter({'rows.label', 'rows.id'}).apply(input), expected);
      expect(jsonEncode(input), original);
    });

    test('overlapping selections preserve and copy a whole selected subtree',
        () {
      final members = [
        {'id': 'a', 'label': 'first'},
      ];
      final input = {'members': members, 'ignored': 'hidden'};
      for (final paths in [
        {'members', 'members.id'},
        {'members.id', 'members'},
      ]) {
        final selected = AllowListFilter(paths).apply(input);
        expect(selected, {'members': members});
        final copied = selected['members']! as List<Object?>;
        (copied.first! as Map<String, Object?>)['label'] = 'changed';
        expect(members.first['label'], 'first');
      }
    });

    test('a recursive match keeps both the full match and deeper matches', () {
      final input = {
        'record': {
          'value': 'outer',
          'record': {'value': 'inner'},
        },
        'sets': [
          {
            'nested': {
              'record': {'value': 'other'},
              'secret': 'hidden',
            },
          },
        ],
        'unrelated': 'hidden',
      };
      expect(AllowListFilter({'**.record'}).apply(input), {
        'record': input['record'],
        'sets': [
          {
            'nested': {
              'record': {'value': 'other'},
            },
          },
        ],
      });
    });

    test('single-segment and recursive wildcards keep their declared depth',
        () {
      final input = {
        'sections': {
          'label': 'immediate',
          'one': {
            'id': 'selected',
            'nested': {'id': 'hidden', 'label': 'deep'},
          },
        },
      };
      expect(
        AllowListFilter({'sections.*.id', 'sections.**.label'}).apply(input),
        {
          'sections': {
            'label': 'immediate',
            'one': {
              'id': 'selected',
              'nested': {'label': 'deep'},
            },
          },
        },
      );
    });

    test('retains empty matching parents only when requested', () {
      final input = {
        'section': {'secret': 'hidden'},
        'rows': [
          {'id': 1},
          {'secret': 'hidden'},
          <Object?>[],
        ],
        'unrelated': {'other': 'hidden'},
      };
      final paths = {'section.missing', 'rows.id'};
      expect(AllowListFilter(paths, keepEmptyParents: true).apply(input), {
        'section': <String, Object?>{},
        'rows': [
          {'id': 1},
          <String, Object?>{},
          <Object?>[],
        ],
      });
      expect(AllowListFilter(paths).apply(input), {
        'rows': [
          {'id': 1},
        ],
      });
    });

    test('explicitly selected subtrees follow the empty parent policy', () {
      final input = {
        'section': {
          'label': 'selected',
          'empty': [<String, Object?>{}],
        },
      };
      expect(AllowListFilter({'section'}).apply(input), {
        'section': {'label': 'selected'},
      });
      expect(AllowListFilter({'section'}, keepEmptyParents: true).apply(input),
          input);
    });

    test('a recursive search omits unrelated empty parent names', () {
      final input = {
        'rows': [
          {'id': 7},
        ],
        'unrelated': {
          'sensitive-name': <String, Object?>{},
        },
      };
      expect(AllowListFilter({'**.id'}, keepEmptyParents: true).apply(input), {
        'rows': [
          {'id': 7},
        ],
      });
    });

    test('empty selections reveal nothing and a whole-payload wildcard works',
        () {
      final input = {'credentials': 'hidden'};
      for (final paths in [
        <String>{},
        {''},
        {'...'}
      ]) {
        expect(AllowListFilter(paths).apply(input), isEmpty);
      }
      expect(AllowListFilter({'**'}).apply(input), input);
    });
  });

  group('DenyListFilter', () {
    test('a terminal recursive wildcard removes every value in its scope', () {
      final input = {
        'private': [
          'hidden',
          {'value': 'hidden'},
        ],
        'other': 'visible',
      };
      final original = jsonEncode(input);
      expect(DenyListFilter({'private.**'}).apply(input), {'other': 'visible'});
      expect(DenyListFilter({'**'}).apply(input), isEmpty);
      expect(jsonEncode(input), original);
    });

    test('recursive matches inside nested lists keep unrelated fields', () {
      final input = {
        'token': 'hidden',
        'rows': [
          [
            {'name': 'first', 'token': 'hidden'},
            {'token': 'hidden'},
          ],
        ],
      };
      expect(DenyListFilter({'**.token'}).apply(input), {
        'rows': [
          [
            {'name': 'first'},
          ],
        ],
      });
    });
  });

  group('platform channel maps', () {
    const codec = StandardMessageCodec();

    List<Object?> decodedRows() => codec.decodeMessage(codec.encodeMessage([
          {
            'id': 'a',
            'profile': {'label': 'first', 'email': 'private'},
          },
          {
            'profile': {'email': 'private'},
          },
          [
            {
              'id': 'b',
              'profile': {'label': 'nested', 'email': 'private'},
            },
          ],
        ]))! as List<Object?>;

    test('allows only selected fields and preserves nested list positions', () {
      final rows = decodedRows();
      expect(rows.first, isNot(isA<Map<String, Object?>>()));
      final result = AllowListFilter({'rows.id', 'rows.profile.label'})
          .apply({'rows': rows});
      expect(result, {
        'rows': [
          {
            'id': 'a',
            'profile': {'label': 'first'},
          },
          [
            {
              'id': 'b',
              'profile': {'label': 'nested'},
            },
          ],
        ],
      });
    });

    test('denies nested fields and copies the remaining channel maps', () {
      final rows = decodedRows();
      final result = DenyListFilter({'**.email'}).apply({'rows': rows});
      expect(result, {
        'rows': [
          {
            'id': 'a',
            'profile': {'label': 'first'},
          },
          [
            {
              'id': 'b',
              'profile': {'label': 'nested'},
            },
          ],
        ],
      });
      final outputRow =
          (result['rows']! as List<Object?>).first! as Map<String, Object?>;
      (outputRow['profile']! as Map<String, Object?>)['label'] = 'changed';
      final sourceRow = rows.first! as Map<Object?, Object?>;
      expect(sourceRow['profile'], {'label': 'first', 'email': 'private'});
    });

    test('non-string keys cannot replace or disclose a named field', () {
      final mixed = codec.decodeMessage(codec.encodeMessage({
        '1': 'selected',
        1: 'unrepresentable',
        'email': 'private',
      }));
      for (final filter in <DataFilter>[
        AllowListFilter({'row.1'}),
        DenyListFilter({'**.email'}),
      ]) {
        expect(filter.apply({'row': mixed}), {
          'row': {'1': 'selected'},
        });
      }
    });
  });

  group('SizeBudgetSanitizer', () {
    int bytes(Map<String, Object?> data) =>
        utf8.encode(jsonEncode(data)).length;

    test('marks the largest encoded value and accepts an exact UTF-8 budget',
        () {
      final input = {
        'id': 'é',
        'short': 'plain text',
        'detail': {
          'nested': ['🔥' * 30],
        },
      };
      final original = jsonEncode(input);
      final marked = {'id': 'é', 'short': 'plain text', 'detail': '…'};
      final budget = bytes(marked);
      final result = SizeBudgetSanitizer(
        maxBytes: budget,
        pinnedTopLevelKeys: {'id'},
        overflowMarker: '…',
      ).sanitize(input);
      expect(result, marked);
      expect(bytes(result), budget);
      expect(jsonEncode(input), original);
    });

    test('drops optional entries before changing pinned values', () {
      final expected = {'exception': 'é'};
      final input = {...expected, 'detail': '🔥' * 30};
      final result =
          SizeBudgetSanitizer(maxBytes: bytes(expected)).sanitize(input);
      expect(result, expected);
      expect(bytes(result), bytes(expected));
    });

    test('respects every feasible budget with escaped keys and Unicode', () {
      final input = {
        'quote"line\n': [null, true, '🌧' * 8],
        r'back\slash': {'nested': 'é' * 11},
        'fingerprints': ['one', 'two'],
      };
      final originalBytes = bytes(input);
      for (final marker in ['', '…', '"\t🌧']) {
        for (var limit = 2; limit <= originalBytes; limit++) {
          final result = SizeBudgetSanitizer(
            maxBytes: limit,
            overflowMarker: marker,
          ).sanitize(input);
          expect(bytes(result), lessThanOrEqualTo(limit),
              reason: 'limit $limit with marker "$marker"');
          if (limit == originalBytes) expect(result, input);
        }
      }
    });

    test('an oversized marker cannot crowd out smaller values', () {
      final expected = {'id': 'ok', 'count': 1};
      final input = {...expected, 'details': 'a' * 60};
      final result = SizeBudgetSanitizer(
        maxBytes: bytes(expected),
        pinnedTopLevelKeys: {'id'},
        overflowMarker: '🔥' * 100,
      ).sanitize(input);
      expect(result, expected);
    });

    test('redacts pinned values when possible and drops keys at tiny budgets',
        () {
      final marker = {'exception': '<redacted:size>'};
      final input = {'exception': '🔥' * 30};
      final limit = bytes(marker);
      expect(SizeBudgetSanitizer(maxBytes: limit).sanitize(input), marker);
      for (var budget = 2; budget < limit; budget++) {
        final result = SizeBudgetSanitizer(maxBytes: budget).sanitize(input);
        expect(bytes(result), lessThanOrEqualTo(budget),
            reason: 'limit $budget');
      }
      expect(SizeBudgetSanitizer(maxBytes: 1).sanitize(input), isEmpty);
    });
  });
}
