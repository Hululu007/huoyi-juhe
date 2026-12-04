import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/site_category.dart';

/// 内置站自动分类（2026-11-28 用户令「639 站点列表分类」）验收：
/// 判定规则逐项 + 分组纯函数。
///
/// R15/R16 收口（2026-12-04）：原「包内真名单 639 全量对账」组依赖
/// 已删的 parseSiteLibraryRoster / siteCategoryMetaOfRoster 与已删
/// 资产 assets/site_library/roster.json，整组删除；纯分类用例保留。
void main() {
  group('siteCategoryOf 判定规则', () {
    test('video 按成人标记拆影视 / 成人影视', () {
      expect(
        siteCategoryOf(zone: 'video', adult: false),
        SiteCategory.film,
      );
      expect(
        siteCategoryOf(zone: 'video', adult: true),
        SiteCategory.adultFilm,
      );
    });

    test('novel / comic / audio 同样按成人标记拆', () {
      expect(siteCategoryOf(zone: 'novel', adult: false), SiteCategory.novel);
      expect(
        siteCategoryOf(zone: 'novel', adult: true),
        SiteCategory.adultNovel,
      );
      expect(siteCategoryOf(zone: 'comic', adult: false), SiteCategory.comic);
      expect(
        siteCategoryOf(zone: 'comic', adult: true),
        SiteCategory.adultComic,
      );
      expect(siteCategoryOf(zone: 'audio', adult: false), SiteCategory.audio);
      expect(
        siteCategoryOf(zone: 'audio', adult: true),
        SiteCategory.adultAudio,
      );
    });

    test('drama 恒短剧、live 恒直播、未知分区落其他', () {
      expect(siteCategoryOf(zone: 'drama', adult: false), SiteCategory.drama);
      expect(siteCategoryOf(zone: 'drama', adult: true), SiteCategory.drama);
      expect(siteCategoryOf(zone: 'live', adult: true), SiteCategory.live);
      expect(siteCategoryOf(zone: 'live', adult: false), SiteCategory.live);
      expect(siteCategoryOf(zone: 'weird', adult: false), SiteCategory.other);
      expect(siteCategoryOf(zone: '', adult: false), SiteCategory.other);
    });
  });

  group('siteKindLabel / 分组纯函数', () {
    test('来源形态显示名', () {
      expect(siteKindLabel('pyImport'), 'Python 站');
      expect(siteKindLabel('jarImport'), 'Jar 站');
      expect(siteKindLabel('legadoImport'), '书源站');
      expect(siteKindLabel('nativeGate'), '原生站');
      expect(siteKindLabel('liveM3u'), '直播源');
      expect(siteKindLabel('livePlatform'), '直播平台');
      expect(siteKindLabel('???'), '其他来源');
    });

    test('分组保持原序、空类不出段、每项恰好一段', () {
      final items = ['a', 'b', 'c', 'd'];
      final meta = {
        'a': (zone: 'video', adult: false, kind: 'pyImport'),
        'b': (zone: 'video', adult: true, kind: 'jarImport'),
        'c': (zone: 'novel', adult: false, kind: 'legadoImport'),
        'd': (zone: 'video', adult: false, kind: 'jarImport'),
      };
      final sections = groupStationsByCategory(items, (item) => meta[item]!);
      expect(
        sections.map((s) => s.category),
        [SiteCategory.film, SiteCategory.adultFilm, SiteCategory.novel],
      );
      // 影视段内 a 在 d 前（输入原序不乱）。
      expect(sections.first.items, ['a', 'd']);
      expect(sections.fold<int>(0, (sum, s) => sum + s.count), items.length);
    });

    test('按来源分组：段序按定稿顺序、未知 kind 落最后', () {
      final items = ['x', 'y', 'z', 'w'];
      final kind = {
        'x': 'legadoImport',
        'y': 'pyImport',
        'z': 'weird',
        'w': 'pyImport',
      };
      final sections = groupStationsByKind(items, (item) => kind[item]!);
      expect(sections.map((s) => s.kind), [
        'pyImport',
        'legadoImport',
        'weird',
      ]);
      expect(sections.first.items, ['y', 'w']);
      expect(sections.last.label, '其他来源');
    });
  });

}
