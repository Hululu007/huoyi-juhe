import 'package:flutter_test/flutter_test.dart';

/// Pumps until [finder] matches at least one widget, or throws after
/// [timeout]. Widget tests run on a fake clock, so the wait is driven by
/// pumped frames instead of real time.
Future<void> pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final steps = timeout.inMilliseconds ~/ 100;
  for (var i = 0; i <= steps; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
  throw StateError('Timed out waiting for $finder');
}
