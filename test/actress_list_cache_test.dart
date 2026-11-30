// 列表落盘缓存验收（2026-11-30 追加令一②）：
// 作品列表与名单合并结果落盘——冷启（内存清掉）后从盘
// 恢复、打开不重拉；scope（库指纹＋挂载集合戳）变了自
// 然失效；手动清缓存连落盘份一起清。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';

Drama _drama(String id, String title) => Drama(
  id: id,
  source: 'nvku',
  title: title,
  cover: 'https://img.test/$id.jpg',
  category: 'missav:release',
);

Future<void> _flushSaves() async {
  // 落盘是 microtask 排程的异步写：等它真落下去。
  await Future<void>.delayed(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nvku_cache_');
    NvkuEntryCache.directoryResolver = () async => dir;
    NvkuEntryCache.resetDiskForTest();
    NvkuEntryCache.clear();
    await _flushSaves();
  });

  tearDown(() async {
    NvkuEntryCache.directoryResolver = null;
    NvkuEntryCache.resetDiskForTest();
    NvkuEntryCache.clear();
    await dir.delete(recursive: true);
  });

  test('作品首屏落盘：内存清掉后从盘恢复、分页状态都在', () async {
    NvkuEntryCache.putWorksFirstPage(
      'missav:release',
      '',
      scope: 'db1|mounts1',
      rows: [_drama('a1', '作品一'), _drama('a2', '作品二')],
      hasMore: true,
      tailStage: 1,
      tailPage: 3,
      tailDone: false,
      primaryDone: true,
      shownCodes: const ['ABC-001', 'ABC-002'],
    );
    await _flushSaves();
    final file = File('${dir.path}/nvku_entry_cache.json');
    expect(await file.exists(), isTrue, reason: '缓存必须落盘');

    // 模拟冷启：只清内存（不动盘）、落盘标记复位。
    NvkuEntryCache.clearForTestMemoryOnly();
    NvkuEntryCache.resetDiskForTest();
    expect(
      NvkuEntryCache.worksFirstPage(
        'missav:release',
        '',
        scope: 'db1|mounts1',
      ),
      isNull,
      reason: '内存清掉后内存层应为空',
    );

    await NvkuEntryCache.ensureDiskLoaded();
    final restored = NvkuEntryCache.worksFirstPage(
      'missav:release',
      '',
      scope: 'db1|mounts1',
    );
    expect(restored, isNotNull, reason: '落盘份应恢复进内存');
    expect(restored!.rows.map((d) => d.title), ['作品一', '作品二']);
    expect(restored.hasMore, isTrue);
    expect(restored.tailStage, 1);
    expect(restored.tailPage, 3);
    expect(restored.primaryDone, isTrue);
    expect(restored.shownCodes, ['ABC-001', 'ABC-002']);
  });

  test('scope 变了（导入新库/挂载增删）自然失效', () async {
    NvkuEntryCache.putWorksFirstPage(
      'missav:release',
      '',
      scope: 'db1|mounts1',
      rows: [_drama('a1', '作品一')],
      hasMore: false,
    );
    expect(
      NvkuEntryCache.worksFirstPage(
        'missav:release',
        '',
        scope: 'db2|mounts1',
      ),
      isNull,
    );
    expect(
      NvkuEntryCache.worksFirstPage(
        'missav:release',
        '',
        scope: 'db1|mounts2',
      ),
      isNull,
    );
    expect(
      NvkuEntryCache.worksFirstPage(
        'missav:release',
        '',
        scope: 'db1|mounts1',
      ),
      isNotNull,
    );
  });

  test('名单落盘往返：合并结果冷启恢复', () async {
    NvkuEntryCache.putPersonsFirstPage(
      'stamp|key1',
      persons: const [
        ActressPerson(
          localId: 7,
          displayName: '波多野结衣',
          avatarUrl: 'https://img.test/yui.jpg',
          worksCount: 120,
          fromMissav: true,
          missavPath: '/actresses/yui',
        ),
      ],
      hasMore: true,
      rawOffset: 60,
    );
    await _flushSaves();
    NvkuEntryCache.clearForTestMemoryOnly();
    NvkuEntryCache.resetDiskForTest();
    await NvkuEntryCache.ensureDiskLoaded();
    final restored = NvkuEntryCache.personsFirstPage('stamp|key1');
    expect(restored, isNotNull);
    expect(restored!.persons.single.displayName, '波多野结衣');
    expect(restored.persons.single.fromMissav, isTrue);
    expect(restored.persons.single.missavPath, '/actresses/yui');
    expect(restored.hasMore, isTrue);
    expect(restored.rawOffset, 60);
  });
}
