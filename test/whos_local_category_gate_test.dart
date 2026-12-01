// 本地库非数据库模式（JSON 内存）主分类诚实闸（2026-12-02）。
//
// 病灶：WhosLocalLibrary.pageAsync 在未绑 .db 的 JSON 内存模式下
// 把主分类过滤（videoCategory / videoCategories）整组丢掉——
// 框架映射只给主分类名、没给厂牌键的分类，本地段直接回未过滤
// 总流冒充该分类（点哪个分类都是同一批，与火蚁侧 JSON 兜底
// 同型病）。修复后：只给主分类没给厂牌 → 回空（计数回 0），
// 由在线尾段接手或出空态；给厂牌键维持厂牌内存筛；不带过滤
// 的总流与厂牌分类不受影响。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/whos_local_library.dart';

WhosLocalWork _work(String id, String code) => WhosLocalWork(
  id: id,
  title: '作品 $code',
  cover: 'https://img.example/$code.jpg',
  playUrl: 'https://play.example/$code.m3u8',
  code: code,
  brand: WhosLocalWork.brandOfCode(code),
);

void main() {
  // fromWorks 建的是 JSON 内存模式（无 db、无资产索引），正是
  // 本次修复的模式。两厂牌各两部，总流共 4 部。
  final library = WhosLocalLibrary.fromWorks([
    _work('w1', 'SSIS-001'),
    _work('w2', 'SSIS-002'),
    _work('w3', 'IPZZ-101'),
    _work('w4', 'IPZZ-102'),
  ]);

  test('只给主分类组、没给厂牌时不许回总流', () async {
    final rows = await library.pageAsync(videoCategories: ['国产']);
    expect(rows, isEmpty);
  });

  test('只给单值主分类、没给厂牌时不许回总流', () async {
    final rows = await library.pageAsync(videoCategory: '国产');
    expect(rows, isEmpty);
  });

  test('主分类计数同口径回 0，不拿总数冒充', () async {
    expect(await library.countForAsync(videoCategories: ['国产']), 0);
    expect(await library.countForAsync(videoCategory: '国产'), 0);
  });

  test('给了厂牌键时维持厂牌内存筛（主分类组在场也不回总流）', () async {
    final rows = await library.pageAsync(
      videoCategories: ['国产'],
      brands: ['ssis'],
    );
    expect(rows.map((w) => w.id), ['w1', 'w2']);
  });

  test('不带过滤的总流照常回全部', () async {
    final rows = await library.pageAsync();
    expect(rows.map((w) => w.id), ['w1', 'w2', 'w3', 'w4']);
    expect(await library.countForAsync(), 4);
  });

  test('厂牌分类照常按厂牌出', () async {
    final rows = await library.pageAsync(category: 'brand:ipzz');
    expect(rows.map((w) => w.id), ['w3', 'w4']);
  });
}
