import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_site_play.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/reading_zone_sites.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/home/drama_site_grid.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 2026-12-02 用户点名补齐「阅读三区首页点头像弹本区站点列表
/// 窗」的测试：
/// - 组表：第一项「多源合并（默认）」，其后是分区单点
///   zoneSwitchCandidates 的本区全量（核心站计数与单点一致：
///   小说 14 / 漫画 11 / 听书 13，成人各 12 / 4 / 4），核心进
///   内置区、登记行进导入区，普通 / 成人分组算好；
/// - 选择落盘：一区一把键、互不干扰，选合并清键，存过的站
///   不在名单里回落合并（重启不丢、野 id 不留）；
/// - 弹窗层（widget）：听书站表合并项在首、核心站全量，选站
///   返回站 id、选合并返回哨兵 id；网格层（widget）：单源
///   网格按所选站出目录。整页 HomePage 的 widget 层为何不在
///   此列，见文件内「选站弹窗」组上方的实测说明。

SourceEntry _entry(
  String id,
  SourceKind kind,
  String contentType, {
  bool enabled = true,
  Map<String, Object?> extra = const {},
}) {
  return SourceEntry(
    id: id,
    name: id,
    kind: kind,
    enabled: enabled,
    extra: {'contentType': contentType, ...extra},
  );
}

List<SiteGridEntry> _zoneEntries(
  List<SiteGridEntry> entries,
  SiteGridZone zone,
) => [
  for (final e in entries)
    if (e.zone == zone) e,
];

List<SiteGridEntry> _groupEntries(
  List<SiteGridEntry> entries,
  SiteGridGroup group,
) => [
  for (final e in entries)
    if (e.group == group) e,
];

void main() {
  group('阅读区组表 readingZoneSiteEntries', () {
    test('小说区：合并项第一＋核心 14 全量（成人 12），计数与单点一致', () {
      final entries = readingZoneSiteEntries(ReadingZone.novel, const []);
      final candidates = zoneSwitchCandidates(
        const [],
        types: ReadingZone.novel.switchTypes,
      );
      expect(entries.length, candidates.length + 1);
      expect(entries.first.id, readingZoneMergedSiteId);
      expect(entries.first.name, '多源合并（默认）');
      expect(entries.first.zone, SiteGridZone.builtin);
      final builtin = _zoneEntries(entries, SiteGridZone.builtin);
      expect(builtin.length, 1 + 14);
      // 普通组：合并项＋非成人核心站（aabook / ylxs）。
      expect(_groupEntries(entries, SiteGridGroup.novel).length, 3);
      final adult = _groupEntries(entries, SiteGridGroup.adultNovel);
      expect(adult.length, 12);
      expect(
        adult.map((e) => e.id),
        containsAll(['1000novel', '69story', 'yinse', 'ssxxs']),
      );
      // 不串区。
      expect(entries.map((e) => e.id), isNot(contains('tingyou')));
      expect(entries.map((e) => e.id), isNot(contains('55comics')));
    });

    test('听书区：合并项第一＋核心 13 全量（成人 4）', () {
      final entries = readingZoneSiteEntries(ReadingZone.audio, const []);
      final candidates = zoneSwitchCandidates(
        const [],
        types: ReadingZone.audio.switchTypes,
      );
      expect(entries.length, candidates.length + 1);
      expect(entries.first.id, readingZoneMergedSiteId);
      expect(_zoneEntries(entries, SiteGridZone.builtin).length, 1 + 13);
      expect(_groupEntries(entries, SiteGridGroup.audio).length, 1 + 9);
      final adult = _groupEntries(entries, SiteGridGroup.adultAudio);
      expect(adult.length, 4);
      expect(
        adult.map((e) => e.id),
        containsAll(['hsvoice31', 'hysxs', 'asmrmoon', 'asmrhoney']),
      );
      expect(entries.map((e) => e.id), isNot(contains('aabook')));
    });

    test('漫画区：合并项第一＋核心 11 全量（成人 4）', () {
      final entries = readingZoneSiteEntries(ReadingZone.comic, const []);
      final candidates = zoneSwitchCandidates(
        const [],
        types: ReadingZone.comic.switchTypes,
      );
      expect(entries.length, candidates.length + 1);
      expect(entries.first.id, readingZoneMergedSiteId);
      expect(_zoneEntries(entries, SiteGridZone.builtin).length, 1 + 11);
      expect(_groupEntries(entries, SiteGridGroup.comic).length, 1 + 7);
      expect(_groupEntries(entries, SiteGridGroup.adultComic).length, 4);
      expect(entries.map((e) => e.id), isNot(contains('tingyou')));
    });

    test('登记行进导入区、按本区分组；跨区与关掉的不进', () {
      final registry = [
        _entry('leg-novel', SourceKind.legadoImport, 'novel'),
        _entry(
          'jar-audio-adult',
          SourceKind.jarImport,
          'audio',
          extra: {'isAdult': true},
        ),
        _entry('py-mixed', SourceKind.pyImport, 'mixed'),
        _entry('py-video', SourceKind.pyImport, 'video'),
        _entry('leg-off', SourceKind.legadoImport, 'novel', enabled: false),
      ];
      final novel = readingZoneSiteEntries(ReadingZone.novel, registry);
      final legNovel = novel.singleWhere((e) => e.id == 'leg-novel');
      expect(legNovel.zone, SiteGridZone.import);
      expect(legNovel.group, SiteGridGroup.novel);
      expect(novel.map((e) => e.id), isNot(contains('py-video')));
      expect(novel.map((e) => e.id), isNot(contains('leg-off')));
      expect(novel.map((e) => e.id), isNot(contains('jar-audio-adult')));
      // mixed 登记行按本树换源口径进每个阅读区（与页内换源同账）。
      expect(novel.map((e) => e.id), contains('py-mixed'));
      final audio = readingZoneSiteEntries(ReadingZone.audio, registry);
      final jarAudio = audio.singleWhere((e) => e.id == 'jar-audio-adult');
      expect(jarAudio.zone, SiteGridZone.import);
      expect(jarAudio.group, SiteGridGroup.adultAudio);
      expect(audio.map((e) => e.id), contains('py-mixed'));
    });
  });

  group('区选择验账 resolveReadingZoneSiteId', () {
    test('存过的核心站还在名单里：留着（重启不丢）', () {
      expect(
        resolveReadingZoneSiteId('tingyou', const [], ReadingZone.audio),
        'tingyou',
      );
      expect(
        resolveReadingZoneSiteId('1000novel', const [], ReadingZone.novel),
        '1000novel',
      );
    });

    test('野 id / 串区 id / 空值：回落合并态', () {
      expect(
        resolveReadingZoneSiteId('no-such-site', const [], ReadingZone.audio),
        isNull,
      );
      // 听书的站存进小说区也不认（串区不留）。
      expect(
        resolveReadingZoneSiteId('tingyou', const [], ReadingZone.novel),
        isNull,
      );
      expect(
        resolveReadingZoneSiteId(null, const [], ReadingZone.audio),
        isNull,
      );
      expect(resolveReadingZoneSiteId('', const [], ReadingZone.audio), isNull);
    });

    test('存过的登记行被删后回落合并，还在就留着', () {
      final registry = [_entry('leg-audio', SourceKind.legadoImport, 'audio')];
      expect(
        resolveReadingZoneSiteId('leg-audio', registry, ReadingZone.audio),
        'leg-audio',
      );
      expect(
        resolveReadingZoneSiteId('leg-audio', const [], ReadingZone.audio),
        isNull,
      );
    });
  });

  group('区选择落盘（一区一把键）', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('三区互不干扰；选合并清键', () async {
      await saveReadingZoneSiteId(ReadingZone.audio, 'tingyou');
      await saveReadingZoneSiteId(ReadingZone.novel, 'aabook');
      expect(await savedReadingZoneSiteId(ReadingZone.audio), 'tingyou');
      expect(await savedReadingZoneSiteId(ReadingZone.novel), 'aabook');
      expect(await savedReadingZoneSiteId(ReadingZone.comic), isNull);
      await saveReadingZoneSiteId(ReadingZone.audio, null);
      expect(await savedReadingZoneSiteId(ReadingZone.audio), isNull);
      expect(await savedReadingZoneSiteId(ReadingZone.novel), 'aabook');
    });
  });

  // 首页接线的 widget 级实证分两层（弹窗层、网格层）。整页
  // HomePage 的 widget 测试在本机沙箱里跑不通：点头像前的内置
  // 站对账（syncBuiltinStations）要走真实 I/O 链，在测试的假
  // 时钟区里不推进——基线自带的 home_film_tab_test 在同一环境
  // 亦以 pumpAndSettle 超时失败（2026-12-02 实测对账，非本批
  // 引入）。首页接线本身与已出货的影视 / 短剧点头像流程同构，
  // 归属与组表由上面的纯测钉住，弹窗与网格由下面两层钉住。
  group('选站弹窗（widget）', () {
    testWidgets('听书站表：合并项在首、核心站全量；选站与选合并的返回值', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        _ReadingDialogHost(
          entries: readingZoneSiteEntries(ReadingZone.audio, const []),
        ),
      );
      await tester.tap(find.text('打开切换站点'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
      expect(find.text('多源合并（默认）'), findsOneWidget);
      expect(find.text('听书 10'), findsOneWidget);
      expect(find.text('听友听书'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // 选核心站：弹窗以该站 id 返回（首页据此落盘＋单源消费）。
      await tester.tap(find.text('听友听书'));
      await tester.pumpAndSettle();
      expect(find.text('picked:tingyou'), findsOneWidget);
      // 再开弹窗选第一项：返回合并哨兵 id（首页据此清键回合并）。
      await tester.tap(find.text('打开切换站点'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('多源合并（默认）'));
      await tester.pumpAndSettle();
      expect(find.text('picked:$readingZoneMergedSiteId'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('单源消费网格（widget）', () {
    testWidgets('DramaSiteGrid 按所选听书站出目录（假客户端）', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                DramaSiteGrid(
                  siteId: 'tingyou',
                  categoryId: 'all',
                  gridWidth: 390,
                  client: _FakeAudioClient(),
                  readingCore: true,
                  cardKind: ReadingZone.audio.cardKind,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final grid = tester.widget<DramaSiteGrid>(find.byType(DramaSiteGrid));
      expect(grid.siteId, 'tingyou');
      expect(grid.readingCore, isTrue);
      expect(grid.cardKind, 'audio');
      expect(find.text('测试听书书目'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

/// 选站弹窗宿主：按钮开弹窗、选中值写回页面（照 site_grid_dialog
/// 测试的宿主形态）。
class _ReadingDialogHost extends StatefulWidget {
  const _ReadingDialogHost({required this.entries});

  final List<SiteGridEntry> entries;

  @override
  State<_ReadingDialogHost> createState() => _ReadingDialogHostState();
}

class _ReadingDialogHostState extends State<_ReadingDialogHost> {
  String? picked;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (buttonContext) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () async {
                    final result = await showSiteGridDialog(
                      context: buttonContext,
                      sites: widget.entries,
                      selectedId: readingZoneMergedSiteId,
                    );
                    setState(() => picked = result);
                  },
                  child: const Text('打开切换站点'),
                ),
                Text('picked:${picked ?? ''}'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FakeAudioClient extends DramaSiteContentClient {
  @override
  Future<List<DramaSiteCategory>> categories() async => const [
    DramaSiteCategory('all', '全部'),
  ];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    return const DramaSiteCatalogPage(
      items: [DramaSiteItem(id: 'a1', title: '测试听书书目', cover: '')],
      hasMore: false,
    );
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async =>
      const DramaSiteDetail(id: '', title: '', cover: '', episodes: []);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async =>
      const DramaPlaySource(url: '');
}
