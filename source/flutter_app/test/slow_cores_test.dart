import 'package:flutter_test/flutter_test.dart';
import 'package:khmer_translator/ai/ondevice/slow_cores.dart';

void main() {
  group('slowCoreMask', () {
    test('empty list gives 0', () {
      expect(slowCoreMask([]), 0);
    });

    test('any null gives 0', () {
      expect(slowCoreMask([100, null, 60]), 0);
      expect(slowCoreMask([null]), 0);
    });

    test('all equal gives 0', () {
      expect(slowCoreMask([100, 100, 100]), 0);
      expect(slowCoreMask([7]), 0);
    });

    test('one bit per core below the highest', () {
      expect(slowCoreMask([100, 60, 100]), 1 << 1);
      expect(slowCoreMask([60, 100]), 1);
      expect(slowCoreMask([100, 60, 80]), (1 << 1) | (1 << 2));
      expect(slowCoreMask([100, 90, 80, 70]), 14);
    });
  });

  group('onSlowCores with mask 0', () {
    test('runs the work and returns its result', () {
      expect(onSlowCores(0, () => 42), 42);
      expect(onSlowCores(0, () => 'done'), 'done');
    });

    test('errors pass through', () {
      expect(
        () => onSlowCores(0, () => throw StateError('boom')),
        throwsStateError,
      );
    });
  });

  group('onSlowCores with mask 63 on this PC', () {
    test('runs the work once and returns its result', () {
      var calls = 0;
      final result = onSlowCores(63, () {
        calls++;
        return 'ok';
      });
      expect(calls, 1);
      expect(result, 'ok');
    });

    test('a throwing work runs exactly once and its error reaches the caller', () {
      var calls = 0;
      expect(
        () => onSlowCores(63, () {
          calls++;
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(calls, 1);
    });
  });
}