import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/mpv_engine_gate.dart';
import 'package:fqapp/services/engine_runtime_status.dart';
import 'package:fqapp/services/mpv_engine.dart';

/// 引擎外置第 1 步：MPV 引擎门的亮/拦两态——就绪才亮播放页；
/// 不可用把分因状态原样交出去（门面据此提示＋回退 EXO），
/// 判定期间只有带文字的加载面，不出现无声黑屏。
void main() {
  testWidgets('就绪 → 亮出子页', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MpvEngineGate(
          resolver: () async => MpvEngineReadiness.external('/x/libmpv.so'),
          onUnavailable: (_) {},
          child: const Scaffold(body: Text('MPV-PAGE')),
        ),
      ),
    );
    // 判定未回之前是带文字的加载面，不是黑屏。
    expect(find.text('正在准备 MPV 播放内核…'), findsOneWidget);
    await tester.pump();
    expect(find.text('MPV-PAGE'), findsOneWidget);
  });

  testWidgets('不可用 → 不亮子页，分因状态原样交出', (tester) async {
    EngineRuntimeStatus? reported;
    await tester.pumpWidget(
      MaterialApp(
        home: MpvEngineGate(
          resolver: () async => MpvEngineReadiness.unavailable(
            const EngineRuntimeStatus(
              engineName: 'MPV 播放内核',
              available: false,
              reason: EngineUnavailableReason.notInstalled,
            ),
          ),
          onUnavailable: (status) => reported = status,
          child: const Scaffold(body: Text('MPV-PAGE')),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('MPV-PAGE'), findsNothing);
    expect(reported, isNotNull);
    expect(reported!.reason, EngineUnavailableReason.notInstalled);
    expect(reported!.message, contains('未安装'));
  });
}
