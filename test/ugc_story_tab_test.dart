import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/homepage_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';

/// 首页「短篇」页签接线（2026-12-03 番茄 UGC 短故事接入）：
/// 分类表多一格短篇（听书后、网盘前）、恒显；homeProvider 对这一格
/// 只认身份不拉书城流、不落搜索兜底（与网盘档同法短路）。
void main() {
  group('homeCategories', () {
    test('短篇 sits between 听书 and 网盘', () {
      final labels = homeCategories.map((c) => c.label).toList();
      final ugc = labels.indexOf(ugcHomeCategoryLabel);
      expect(ugc, greaterThan(0));
      expect(labels[ugc - 1], '听书');
      expect(labels[ugc + 1], panHomeCategoryLabel);
    });

    // 旧树的 homeZoneTabVisible 分区显隐门在新底不存在：新底
    // _categoriesOf 直出 homeCategories 全表、无站点门禁过滤，
    // 短篇在表即恒显——恒显性由上一条的在位断言保证，本例
    // 只钉住「短篇不在任何按站显隐的标签集里」无从谈起这一
    // 事实，改为断言标签常量与分类表条目同名同位。
    test('短篇 label matches the category entry (always listed)', () {
      expect(
        homeCategories.map((c) => c.label),
        contains(ugcHomeCategoryLabel),
      );
    });
  });

  group('HomeNotifier ugc tab', () {
    late List<String> searches;
    late int homepageCalls;

    HomeNotifier notifier() => HomeNotifier(
      usesLocalTabs: true,
      panTabEnabled: true,
      ugcTabEnabled: true,
      homepageLoader:
          ({int tabType = 0, int offset = 0, String? sessionId}) async {
            homepageCalls++;
            return const HomepagePage(
              items: [],
              nextOffset: null,
              sessionId: null,
            );
          },
      searchLoader: (query, {int page = 1}) async {
        searches.add(query);
        return const [];
      },
    );

    setUp(() {
      searches = [];
      homepageCalls = 0;
    });

    test('identityOf resolves 短篇 with no bookstore tabType', () {
      final provider = NotifierProvider<HomeNotifier, HomeState>(notifier);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final n = container.read(provider.notifier);
      final ugcIndex = homeCategories.indexWhere(
        (c) => c.label == ugcHomeCategoryLabel,
      );
      expect(n.isUgcTab(ugcIndex), isTrue);
      expect(n.identityOf(ugcIndex), (
        name: ugcHomeCategoryLabel,
        kind: 'book',
        tabType: null,
      ));
      // 网盘特判不被短篇插入挪位影响（仍按标签对位）。
      final panIndex = homeCategories.indexWhere(
        (c) => c.label == panHomeCategoryLabel,
      );
      expect(n.isPanTab(panIndex), isTrue);
      expect(n.isUgcTab(panIndex), isFalse);
    });

    test('selecting 短篇 loads nothing from the bookstore or search', () async {
      final provider = NotifierProvider<HomeNotifier, HomeState>(notifier);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final n = container.read(provider.notifier);
      final ugcIndex = homeCategories.indexWhere(
        (c) => c.label == ugcHomeCategoryLabel,
      );
      n.selectTab(ugcIndex);
      expect(container.read(provider).tabIndex, ugcIndex);
      await n.load();
      final state = container.read(provider);
      expect(state.items, isEmpty);
      expect(state.error, isNull);
      expect(state.hasMore, isFalse);
      expect(homepageCalls, 0);
      expect(searches, isEmpty);
    });
  });
}
