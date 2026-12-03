import 'dart:async';

import 'package:flutter/material.dart';

import '../services/engine_runtime_status.dart';
import '../services/mpv_engine.dart';

/// MPV 起播前的引擎门（引擎外置第 1 步）：安卓上 MPV 已外置，
/// 进播放页之前先经 [MpvEngine] 对账＋跨包加载——就绪才把
/// [child] 亮出来；不可用把分因状态交给 [onUnavailable]（门面
/// 据此提示并回退 EXO），绝不让用户对着静默黑屏等。
/// 判定中只是一帧带文字的加载面，不是无声黑屏。
///
/// 本门只在真安卓上启用（门面判定）；桌面/iOS 的 media_kit
/// 用自带库，不经此门。[resolver] 可注入以便测试。
class MpvEngineGate extends StatefulWidget {
  const MpvEngineGate({
    super.key,
    required this.child,
    required this.onUnavailable,
    this.resolver,
  });

  final Widget child;
  final void Function(EngineRuntimeStatus status) onUnavailable;
  final Future<MpvEngineReadiness> Function()? resolver;

  @override
  State<MpvEngineGate> createState() => _MpvEngineGateState();
}

class _MpvEngineGateState extends State<MpvEngineGate> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    final resolve = widget.resolver ?? MpvEngine.instance.ensureReady;
    final readiness = await resolve();
    if (!mounted) return;
    if (readiness.isReady) {
      setState(() => _ready = true);
    } else {
      widget.onUnavailable(readiness.status!);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ready) return widget.child;
    return const Scaffold(
      backgroundColor: Colors.black,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Colors.white70),
            SizedBox(height: 16),
            Text(
              '正在准备 MPV 播放内核…',
              style: TextStyle(color: Colors.white70, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}
