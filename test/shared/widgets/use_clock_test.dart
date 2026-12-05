import 'package:buzz/shared/widgets/use_clock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime.utc(2026, 11, 1, 8, 30, 10);

  test('a boundary ahead is waited for', () {
    expect(
      clockDelay(now, DateTime.utc(2026, 11, 1, 9)),
      const Duration(minutes: 29, seconds: 50),
    );
  });

  test('a boundary already past waits for the next minute', () {
    // The second 1:30 on a fall-back night: the next local minute resolves
    // to the first 1:31, an hour back.
    expect(
      clockDelay(now, DateTime.utc(2026, 11, 1, 7, 31)),
      const Duration(seconds: 50),
    );
    expect(clockDelay(now, now), const Duration(seconds: 50));
  });
}
