import 'package:flutter/material.dart';

import 'plugin_market_xp.dart';

/// 插件市场独立页（R24 直达入口的落点）：演员库空态条与直播
/// 数据包错误面板都直达这里，不必先绕「我的」页找市场区段。
/// 内容就是我的页同款市场区段本体（同一个 [PluginMarketSection]，
/// 账只有一本），本页只给它一个 Scaffold 壳。
class PluginMarketPage extends StatelessWidget {
  const PluginMarketPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('插件市场')),
      body: const SingleChildScrollView(
        child: PluginMarketSection(key: Key('plugin-market-page-section')),
      ),
    );
  }
}
