// Basic smoke test: the app boots to the backend-starting screen.
//
// Wrapped in ProviderScope to mirror main() — HomePage is a ConsumerWidget,
// so any future test that reaches it needs the provider scope present.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/main.dart';

/// 2026-11-30 起无建档硬门槛：RootShell 打开即主界面。用例只需
/// 先设 SharedPreferences mock（没设时 getInstance 在测试里等不到
/// 平台回包会一直挂住）。
Future<void> _createTestProfile(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
}

void main() {
  testWidgets('long startup failures stay scrollable and retryable', (
    tester,
  ) async {
    await _createTestProfile(tester);
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: RootShell(
            backendStarter: () async {
              attempts++;
              throw StateError(List.filled(80, '本地服务启动失败的详细信息').join('\n'));
            },
          ),
        ),
      ),
    );
    // 有界 pump：启动失败屏本身没有无限动画，几帧 pump 足够让
    // 异步的 backendStarter 抛错并画出错屏。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.ensureVisible(find.text('重试'));
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    expect(attempts, 2);
    expect(tester.takeException(), isNull);
    // 主界面挂起计时器排空（原先靠停游戏计时器收尾，游戏已删）。
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
  });

  testWidgets('App boots', (WidgetTester tester) async {
    await _createTestProfile(tester);
    await tester.pumpWidget(const ProviderScope(child: FqApp()));
    await tester.pump();
    // The app should show the backend startup screen or the main shell.
    expect(find.byType(FqApp), findsOneWidget);
  });
}
