import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/adult_site_order.dart';

import 'embedded_test_entries.dart';

/// 影视页站点可见性：2026-12-05 修仙体系摘除后无门禁——
/// 统一表全量直通，不按修为分档、不藏站。内嵌站的行 id 是种子
/// `seed_<id>` / jar `jar:zakatv:<key>`；成人站序表
/// （adult_site_order.dart）只管成人区排序与归一化，不再是门禁。
void main() {
  /// 内嵌站测试条目（种子 + jar），与生产登记一致。
  final entries = embeddedTestEntries();

  test('无门禁：统一表全量可见，不多不少', () {
    final visible = visibleVideoZoneSites(entries);
    final ids = visible.map((site) => site.id).toSet();
    // 全开 = 统一表原样。377 行（站点库批 2026-11-27 口径，
    // 来历见 git 历史版文件头注）。
    expect(ids.length, unifiedVideoZoneSites(entries).length);
    expect(ids.length, 377);
    // 原钉在最高档末尾的站现在无条件可见。
    expect(ids.contains('seed_missav'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaJavrate'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaMjv011'), isTrue);
    expect(ids.contains('jar:zakatv:zakajavverse'), isTrue);
    // 不分档的站原样保留：YouTube。
    expect(ids.contains('jar:youtube:youtube'), isTrue);
  });

  test('成人站序表相对序不变：javrate 在 missav 之前', () {
    expect(
      adultVideoSiteOrder.indexOf('javrate'),
      lessThan(adultVideoSiteOrder.indexOf('missav')),
    );
    expect(adultVideoSiteOrder.first, 'mjv011');
    expect(adultVideoSiteOrder.last, 'hsvoice31');
  });
}
