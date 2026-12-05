// MissAV 映射集合筛人（2026-11-29 搬入）数据层测试（内存库）：
// - listPersons(categoryNames)：按作品主分类名集合筛人，
//   凡人口径＝精确匹配（与凡人既有单值分类条件同口径；
//   火蚁是 LIKE 关联匹配，双边此处实现不同、报告已标注）；
// - listPersons(categoryBrands)：按番号厂牌前缀筛人；
// - 两组皆空＝不筛（旧行为）；两组并用＝OR 并组；
// - mainCategoryFacets/brandFacets 是映射的输入：主分类
//   按作品 category 计数、厂牌按番号前缀计数。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_models.dart';

Future<MemoryActressDatabase> _seedDb() async {
  final db = MemoryActressDatabase();
  Future<void> seed(String name, List<RosterFilm> films) async {
    final p = await db.upsertRosterPerson(
      RosterPerson(
        source: ActressRosterSourceId.chaoliu,
        sourceId: 'id-$name',
        name: name,
        sex: 'female',
      ),
    );
    await db.upsertWorks(p!.localId, films);
  }

  await seed('无码女', const [
    RosterFilm(code: 'IPX-707', title: '一', category: '无码'),
  ]);
  await seed('有码女', const [
    RosterFilm(code: 'SSIS-001', title: '二', category: '有码'),
  ]);
  await seed('厂牌女', const [
    RosterFilm(code: 'GANA-999', title: '三', category: '有码'),
  ]);
  await seed('无作女', const []);
  return db;
}

Future<List<String>> _names(
  MemoryActressDatabase db, {
  List<String> categoryNames = const [],
  List<String> categoryBrands = const [],
}) async {
  final rows = await db.listPersons(
    sex: ActressSexFilter.all,
    sort: ActressSort.worksDesc,
    query: '',
    offset: 0,
    limit: 50,
    categoryNames: categoryNames,
    categoryBrands: categoryBrands,
  );
  return [for (final r in rows) r.displayName]..sort();
}

void main() {
  group('内存库集合筛人', () {
    test('两组皆空：不筛（旧行为）', () async {
      final db = await _seedDb();
      expect(await _names(db), ['厂牌女', '无作女', '无码女', '有码女']);
    });

    test('categoryNames 精确匹配：无码只留无码女，不捎带有码', () async {
      final db = await _seedDb();
      expect(await _names(db, categoryNames: ['无码']), ['无码女']);
      expect(await _names(db, categoryNames: ['有码']), ['厂牌女', '有码女']);
    });

    test('categoryBrands 按番号前缀：gana 只留厂牌女', () async {
      final db = await _seedDb();
      expect(await _names(db, categoryBrands: ['gana']), ['厂牌女']);
      expect(await _names(db, categoryBrands: ['fc2']), isEmpty);
    });

    test('两组并用是 OR 并组', () async {
      final db = await _seedDb();
      expect(
        await _names(
          db,
          categoryNames: ['无码'],
          categoryBrands: ['gana'],
        ),
        ['厂牌女', '无码女'],
      );
    });
  });

  group('映射输入 facets（内存库）', () {
    test('mainCategoryFacets 按作品 category 计数', () async {
      final db = await _seedDb();
      final mains = await db.mainCategoryFacets();
      final byName = {for (final m in mains) m.name: m.count};
      expect(byName['无码'], 1);
      expect(byName['有码'], 2);
    });

    test('brandFacets 按番号前缀计数（小写、长度≥2）', () async {
      final db = await _seedDb();
      final brands = await db.brandFacets();
      final byBrand = {for (final b in brands) b.brand: b.count};
      expect(byBrand['gana'], 1);
      expect(byBrand['ipx'], 1);
      expect(byBrand['ssis'], 1);
    });
  });
}
