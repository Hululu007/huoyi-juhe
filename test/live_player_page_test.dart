import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/live_player_page.dart';
import 'package:fqapp/pages/live_status_panel.dart';
import 'package:fqapp/services/live_sources.dart';

const _testSource = LiveSource(
  id: 'test',
  name: '测试源',
  description: '测试用',
  protocol: LiveProtocol.list,
);

List<LiveChannel> _channels() => [
  LiveChannel(title: '频道一', url: 'https://example.invalid/a.m3u8', group: '测试分组'),
  LiveChannel(title: '频道二', url: 'https://example.invalid/b.m3u8', group: '测试分组'),
];

Widget _wrap(Widget child) => MaterialApp(home: child);

/// 测试里没有原生播放器，取流必然失败：页面出 LiveStatusPanel 报错卡
/// （「直播暂时中断」），控制层（顶栏标题、上一集/下一集、选集）被报错卡
/// 盖住不显示；切台走报错卡上的「换个频道」选集表，当前台以 selected 标记。
Future<void> _pumpPlayer(WidgetTester tester) async {
  await tester.pumpWidget(
    _wrap(
      LivePlayerPage(
        channels: _channels(),
        startIndex: 0,
        source: _testSource,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// 选集表里当前台的 ListTile（selected 为真且标题是 [title]）。
Finder _selectedChannel(String title) => find.byWidgetPredicate(
  (widget) =>
      widget is ListTile &&
      widget.selected &&
      widget.title is Text &&
      (widget.title as Text).data == title,
);

/// 点报错卡上的「换个频道」，等选集表弹出来。
Future<void> _openSheet(WidgetTester tester) async {
  await tester.tap(find.text('换个频道'));
  await tester.pumpAndSettle();
}


/// 站点库批（2026-11-27）适配（组装 20261127+3 补）：直播 26 源
/// （3 平台＋23 清单）已改由manifest 供数（LiveSources.manifestSources），
/// 未导入时 builtin 只剩原生 2 源。本文件验的是「导入后」的完整
/// 源表行为，故在 setUp 注入与生产站点库等值的 26 源夹具（id/名/
/// 协议与生成器 ACCOUNT 对账一致，与 live_port_verify_test 同款），
/// tearDown 清空。断言一字未动。
void injectSqlLiveFixture() {
  LiveSources.manifestSources = <LiveSource>[
    const LiveSource(
      id: 'xiuguo',
      name: '秀果',
      description: '主播直播 · 实时开播',
      protocol: LiveProtocol.pingtai,
      endpoints: ['http://api.vipmisss.com:81/xcdsw', 'http://api.hclyz.com:81/mf'],
      adult: true,
    ),
    const LiveSource(
      id: 'maiyoux',
      name: '欲火聚合',
      description: '欲火移植 · 平台动态聚合 · 实时开播',
      protocol: LiveProtocol.pingtai,
      endpoints: ['http://api.maiyoux.com:81/mf', 'http://api.vipmisss.com:81/xcdsw'],
      adult: true,
    ),
    const LiveSource(
      id: 'bnzb',
      name: '百年直播',
      description: '百年直播 · 多平台聚合 · 实时开播',
      protocol: LiveProtocol.pingtai,
      endpoints: ['http://api.vipmisss.com:81/xcdsw'],
      adult: true,
    ),
    for (final e in <String, String>{
      'user_m3u': '成人点播',
      'm3u_zhubo': '主播网红',
      'm3u_luanlun': '乱伦精品',
      'm3u_huayu': '华语精品',
      'm3u_guochan': '国产精品',
      'm3u_xuesheng': '学生合集',
      'm3u_tanhua': '探花约炮',
      'm3u_riben': '日本有码',
      'm3u_oumei': '欧美大屌',
      'm3u_heilian': '黑料吃瓜',
      'm3u_community10': '社区合集10',
      'm3u_community11': '社区合集11',
      'm3u_wuma': '無碼專區',
      'm3u_wanghong': '網紅頭條',
      'm3u_xingba': '杏吧原創',
      'm3u_chengtou': '成人頭條',
      'm3u_zhifu': '制服絲襪',
      'm3u_qunjiao': '群交淫亂',
      'm3u_mingxing': '明星換臉',
      'm3u_zipai': '自拍偷拍',
      'm3u_avxiongdi': 'AV兄弟无码',
      'm3u_guochanse': '国产色情',
      'm3u_riben2': '日本有码2',
    }.entries)
      LiveSource(
        id: e.key,
        name: e.value,
        description: '',
        protocol: LiveProtocol.list,
        endpoints: ['sql://${e.key}'],
        adult: true,
      ),
  ];
}

void main() {
  setUp(injectSqlLiveFixture);

  tearDown(() {
    LiveSources.manifestSources = <LiveSource>[];
  });
  test('内置直播源：内置片库、秀果、欲火聚合、百年直播、成人点播（至尊 m3u）与 22 个合入 m3u 源与哔哩哔哩', () {
    expect(
      [for (final source in LiveSources.builtin) source.id],
      const [
        'whos_lib',
        'xiuguo',
        'maiyoux',
        'bnzb',
        'user_m3u',
        'm3u_zhubo',
        'm3u_luanlun',
        'm3u_huayu',
        'm3u_guochan',
        'm3u_xuesheng',
        'm3u_tanhua',
        'm3u_riben',
        'm3u_oumei',
        'm3u_heilian',
        'm3u_community10',
        'm3u_community11',
        'm3u_wuma',
        'm3u_wanghong',
        'm3u_xingba',
        'm3u_chengtou',
        'm3u_zhifu',
        'm3u_qunjiao',
        'm3u_mingxing',
        'm3u_zipai',
        'm3u_avxiongdi',
        'm3u_guochanse',
        'm3u_riben2',
        'bilibili',
      ],
    );
    expect(
      LiveSources.builtin.map((source) => source.adult).toSet(),
      {true, false},
    );
  });

  testWidgets('直播播放器取流失败出报错卡，选集表切台', (tester) async {
    await _pumpPlayer(tester);

    // 报错卡出现，不再是旧的 PlayerErrorFeedback；「直播中」角标已按火蚁TV去掉，
    // 控制层被报错卡盖住，顶栏标题与上一集/下一集/选集都不显示。
    expect(find.byType(LiveStatusPanel), findsOneWidget);
    expect(find.text('直播暂时中断'), findsOneWidget);
    expect(find.text('重新连接'), findsOneWidget);
    expect(find.text('换个频道'), findsOneWidget);
    expect(find.text('直播中'), findsNothing);
    expect(find.text('频道一 · 测试源'), findsNothing);
    expect(find.byTooltip('上一集'), findsNothing);
    expect(find.byTooltip('下一集'), findsNothing);
    expect(find.byTooltip('选集'), findsNothing);
    expect(find.byTooltip('退出全屏'), findsNothing);

    // 选集表切到频道二：当前台标记跟着走。
    await _openSheet(tester);
    expect(find.text('测试源 · 2 个频道'), findsOneWidget);
    expect(find.text('频道一'), findsOneWidget);
    expect(find.text('频道二'), findsOneWidget);
    expect(_selectedChannel('频道一'), findsOneWidget);
    await tester.tap(find.text('频道二'));
    await tester.pumpAndSettle();
    expect(find.text('测试源 · 2 个频道'), findsNothing);

    await _openSheet(tester);
    expect(_selectedChannel('频道二'), findsOneWidget);
    await tester.tap(find.text('频道一'));
    await tester.pumpAndSettle();
    expect(find.text('测试源 · 2 个频道'), findsNothing);

    await _openSheet(tester);
    expect(_selectedChannel('频道一'), findsOneWidget);
  });

  testWidgets('上下滑切频道：上滑下一个、下滑上一个', (tester) async {
    // 报错卡是全屏 SingleChildScrollView（与火蚁TV 的 StatusPanel 同构），
    // 报错态下上下滑会被它当滚动吃掉，切台走「换个频道」；真机正常播放时
    // 没有报错卡盖屏，上下滑直达播放器手势层。下面在首帧加载态（报错卡
    // 还没画出来）起手滑，验的就是这条手势链路；起手点与旧测试一致。
    await tester.pumpWidget(
      _wrap(
        LivePlayerPage(
          channels: _channels(),
          startIndex: 0,
          source: _testSource,
        ),
      ),
    );
    await tester.flingFrom(
      const Offset(100, 300),
      const Offset(0, -300),
      1000,
    );
    await tester.pumpAndSettle();

    await _openSheet(tester);
    expect(_selectedChannel('频道二'), findsOneWidget);
    await tester.tap(find.text('频道二'));
    await tester.pumpAndSettle();

    // 下滑方向另起一页（startIndex: 1）验：先 pump 占位页再起新页，
    // 否则同型 widget 会复用旧 State、报错卡还挂在树上；同样在首帧加载态起手。
    await tester.pumpWidget(_wrap(const SizedBox()));
    await tester.pumpWidget(
      _wrap(
        LivePlayerPage(
          channels: _channels(),
          startIndex: 1,
          source: _testSource,
        ),
      ),
    );
    await tester.flingFrom(
      const Offset(100, 300),
      const Offset(0, 300),
      1000,
    );
    await tester.pumpAndSettle();

    await _openSheet(tester);
    expect(_selectedChannel('频道一'), findsOneWidget);
  });

  testWidgets('选集表是纯频道列表，不含源切换', (tester) async {
    await _pumpPlayer(tester);

    await _openSheet(tester);

    expect(find.text('测试源 · 2 个频道'), findsOneWidget);
    expect(find.text('频道一'), findsOneWidget);
    expect(find.text('频道二'), findsOneWidget);
    expect(find.text('秀果'), findsNothing);
    expect(find.text('欲火聚合'), findsNothing);
    expect(find.text('成人点播'), findsNothing);
  });

  testWidgets('系统返回键两步走：先退出沉浸式，再按退出播放页', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => LivePlayerPage(
                      channels: _channels(),
                      startIndex: 0,
                      source: _testSource,
                    ),
                  ),
                ),
                child: const Text('打开直播播放页'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开直播播放页'));
    await tester.pumpAndSettle();
    expect(find.byType(LiveStatusPanel), findsOneWidget);

    // 第一步：退出沉浸式（恢复系统栏），仍在播放页。
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(LiveStatusPanel), findsOneWidget);

    // 第二步：退出播放页，回到首页。
    expect(await tester.binding.handlePopRoute(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(LiveStatusPanel), findsNothing);
    expect(find.text('打开直播播放页'), findsOneWidget);
  });
}
