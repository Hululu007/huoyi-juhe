// dropPool op（演员库只读桥）＋DbActressDropPoolSource 测试。
// 不碰真 sqlite：注入假查询函数，按 SQL 特征回固定行。
// 断言：同名合并计数相加、头像取首个非空、没头像者的作品
// 封面候选只出自本人作品、通用标注行「素人」不入池。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/services/actress_drop_service.dart';

class _FakeDb {
  final tables = {'videos', 'video_actress', 'actresses'};

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (sql.contains('sqlite_master')) {
      return [for (final t in tables) {'name': t}];
    }
    if (sql.contains('PRAGMA table_info(actresses)')) {
      return [
        {'name': 'cate_id'},
        {'name': 'name'},
        {'name': 'avatar'},
        {'name': 'sex'},
      ];
    }
    if (sql.contains('PRAGMA')) return [];
    if (sql.contains('FROM actresses a ORDER BY')) {
      return [
        {'name': '演员甲', 'avatar': 'https://x.test/a.jpg', 'sex': 'female'},
        // 同一人另一种拼写（归一键相同）：无头像、性别空。
        {'name': '演员 甲', 'avatar': '', 'sex': ''},
        {'name': '演员乙', 'avatar': '', 'sex': 'female'},
        {'name': '演员丙', 'avatar': '', 'sex': 'male'},
        // 通用标注行不是真人，不入池。
        {'name': '素人', 'avatar': '', 'sex': ''},
      ];
    }
    if (sql.contains('COUNT(*) AS c')) {
      return [
        {'name': '演员甲', 'c': 3},
        {'name': '演员 甲', 'c': 2},
        {'name': '演员乙', 'c': 4},
        {'name': '演员丙', 'c': 1},
      ];
    }
    if (sql.contains('v.pic_url AS pic')) {
      // 只有乙名下有带图作品；丙一部带图作品都没有。
      return [
        {'name': '演员乙', 'pic': 'https://x.test/b1.jpg'},
        {'name': '演员乙', 'pic': 'https://x.test/b2.jpg'},
      ];
    }
    return [];
  }
}

ActressLibraryDbFallback _service(_FakeDb db) {
  return ActressLibraryDbFallback(
    pathResolver: () async => '/fake/女优库.db',
    opener: (path) async => db.query,
  );
}

void main() {
  group('dropPool op', () {
    test('名册全量：合并计数、头像对位、影片图只出自本人作品、素人剔除', () async {
      final service = _service(_FakeDb());
      final result = await service.handle({'op': 'dropPool'});
      expect(result['ok'], isTrue);
      final pool = [
        for (final row in (result['pool'] as List))
          Map<String, dynamic>.from(row as Map),
      ];
      expect(pool.length, 3);
      final byName = {for (final row in pool) row['name'] as String: row};

      final jia = byName['演员甲']!;
      expect(jia['count'], 5); // 两种拼写 3 + 2 合并相加。
      expect(jia['avatar'], 'https://x.test/a.jpg');
      expect(jia['sex'], 'female');
      expect(jia['images'], isEmpty); // 有头像的人不凑作品图。

      final yi = byName['演员乙']!;
      expect(yi['count'], 4);
      expect(yi['avatar'], '');
      expect(
        (yi['images'] as List).cast<String>(),
        containsAll(['https://x.test/b1.jpg', 'https://x.test/b2.jpg']),
      );

      final bing = byName['演员丙']!;
      expect(bing['count'], 1);
      expect(bing['images'], isEmpty); // 没带图作品就空，不串人。

      expect(byName.containsKey('素人'), isFalse);
    });

    test('DbActressDropPoolSource 映射成条目', () async {
      final source = DbActressDropPoolSource(_service(_FakeDb()));
      final entries = await source.loadPool();
      expect(entries, isNotNull);
      expect(entries!.length, 3);
      final yi = entries.firstWhere((e) => e.name == '演员乙');
      expect(yi.workCount, 4);
      expect(yi.hasRealAvatar, isFalse);
      expect(yi.bossEligible, isTrue); // 无头像但有本人作品图。
      final bing = entries.firstWhere((e) => e.name == '演员丙');
      expect(bing.bossEligible, isFalse); // 无头像无图，不入 Boss 人选。
    });
  });
}
