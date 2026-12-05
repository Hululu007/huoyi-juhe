import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/adult_site_order.dart';

import 'embedded_test_entries.dart';

/// 成人站序表（内嵌版）：adultVideoSiteOrder 是成人站的登记顺序表
/// （删核心前的核心登记顺序 + 之后追加的资源站 + 2026-11-28 对齐
/// 补齐的名单站），只供成人区排序与「是否登记成人站」判定；
/// 2026-12-05 修仙体系摘除后不再有境界分档与门禁开关，本文件
/// 只验序表本身与行 id 归一化。
///
/// 注：本文件旧版的 377 站口径是 hmtomato 底自带旧账——底表经
/// 鲍鱼盒子摘除等删改后实为 376 站，旧分档断言在基线已与表不符；
/// 本次按现表真数（376）重写。
void main() {
  /// 原始短剧站（Dart 客户端，不在成人站序表里）。原 19 站里的
  /// huangdou 已于 2026-11-28 因同 canon 的 jar 行标成人而入表，
  /// 不在此列。
  const original19 = [
    'original',
    'hongguo',
    'hgtv',
    'hgtvmirror',
    'huangju',
    'yeguo',
    'yaguo',
    'maoguo',
    'fanguo',
    'guanguo',
    'heguo',
    'xingguo',
    'huaguo',
    'niuguo',
    'wangguo',
    'faguo',
    'wuguo',
    'huangdou_yh',
  ];

  test('成人站序表：376 站、无重复、首站 mjv011、末站 hsvoice31', () {
    expect(adultVideoSiteOrder.length, 376);
    expect(adultVideoSiteOrder.toSet().length, 376);
    expect(adultVideoSiteOrder.first, 'mjv011');
    expect(adultVideoSiteOrder.last, 'hsvoice31');
  });

  test('3 个留站在表里，原始短剧站（huangdou 除外）都不在', () {
    for (final id in ['hgdj', 'hgdj58', 'hgdjv']) {
      expect(adultVideoSiteOrder.contains(id), isTrue);
      expect(isRegisteredAdultVideoSite(id), isTrue);
    }
    for (final id in original19) {
      expect(adultVideoSiteOrder.contains(id), isFalse);
      expect(isRegisteredAdultVideoSite(id), isFalse);
    }
  });

  test('统一表行 id 归一化成核心站 id', () {
    expect(adultSiteIdForUnifiedId('seed_abjav'), 'abjav');
    expect(adultSiteIdForUnifiedId('seed_missav'), 'missav');
    expect(adultSiteIdForUnifiedId('seed_yaguo'), 'yaguo');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaMjv011'), 'mjv011');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaMissav'), 'missav');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaJavrate'), 'javrate');
    expect(adultSiteIdForUnifiedId('jar:zakatv:av123'), '123av');
    expect(adultSiteIdForUnifiedId('jar:zakatv:av321'), '321av');
    expect(adultSiteIdForUnifiedId('jar:zakatv:av591'), '591av');
    expect(adultSiteIdForUnifiedId('jar:zakatv:jj99'), '99jj');
    expect(adultSiteIdForUnifiedId('jar:zakatv:rip17'), '17rip');
    expect(adultSiteIdForUnifiedId('jar:zakatv:vj69'), '69vj');
    expect(adultSiteIdForUnifiedId('jar:zakatv:zaketxfans'), 'txfans');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaWhos'), 'wohs');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaHjApp'), 'hjapp');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaHgdjV'), 'hgdjv');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaLissavCn'), 'lissavcn');
    expect(adultSiteIdForUnifiedId('jar:zakatv:ZakaJavPlay'), 'javplay');
    expect(adultSiteIdForUnifiedId('jar:zakatv:haijiao4k'), 'haijiao4k');
    expect(adultSiteIdForUnifiedId('jar:zakatv:hgdj58'), 'hgdj58');
    expect(adultSiteIdForUnifiedId('jar:zakatv:rouvideo'), 'rouvideo');
    expect(adultSiteIdForUnifiedId('jar:zakatv:wohs'), 'wohs');
    expect(adultSiteIdForUnifiedId('jar:zakatv:xj2'), 'xj2');
    expect(adultSiteIdForUnifiedId('jar:zakatv:dsav'), 'dsav');
    expect(adultSiteIdForUnifiedId('hgdj'), 'hgdj');
    expect(adultSiteIdForUnifiedId('youtube'), 'youtube');
    expect(adultSiteIdForUnifiedId('jar:youtube:youtube'), 'youtube');
    // 2026-11-28 对齐补齐后：javverse（jar 行）、91sanji（种子行）
    // 库内都标成人，已登记入表；yaguo 库内未标成人，不在表里。
    expect(isRegisteredAdultVideoSite('jar:zakatv:zakajavverse'), isTrue);
    expect(isRegisteredAdultVideoSite('seed_91sanji'), isTrue);
    expect(isRegisteredAdultVideoSite('seed_yaguo'), isFalse);
  });

  test('内嵌站成人登记覆盖：站点库条目 + 核心 3 站（zy360 除外）', () {
    // 分档表改序表后同口径：序表 375 个 id 里 zy360 的 py 种子
    // 未进站点库、jar 里也没有此站，该 id 暂成孤儿。
    // 本 helper 按口径不搭 nativeGate 与直播行：2026-11-28 补入的
    // 站里，阅读原生独占 17 站与直播独占 25 站不在本测试的条目
    // 形态内；本测试覆盖数 = 376 − zy360 − 17 − 25 = 333。
    final covered = <String>{};
    for (final entry in embeddedTestEntries()) {
      if (isRegisteredAdultVideoSite(entry.id)) {
        covered.add(adultSiteIdForUnifiedId(entry.id));
      }
    }
    covered.addAll(['hgdj', 'hgdj58', 'hgdjv']);
    expect(covered.length, 333);
    expect(
      covered,
      adultVideoSiteOrder.toSet()
        ..remove('zy360')
        ..removeAll(const {
          // 阅读原生独占 17（核心阅读站，另有同名行的 hysxs 除外）
          '1000novel', '69story', 'buliang', 'canovel', 'cheniyo',
          'cjg', 'h528', 'hwg4', 'jywx2', 'lbwen', 'ssxxs', 'yinse',
          '55comics', 'csmanhua', 'ho5ho', 'modu18', 'hsvoice31',
          // 直播独占 25（m3u 22 + user_m3u + 平台 2，bnzb 除外）
          'user_m3u', 'maiyoux', 'xiuguo',
          'm3u_zhubo', 'm3u_luanlun', 'm3u_huayu', 'm3u_guochan',
          'm3u_xuesheng', 'm3u_tanhua', 'm3u_riben', 'm3u_oumei',
          'm3u_heilian', 'm3u_community10', 'm3u_community11',
          'm3u_wuma', 'm3u_wanghong', 'm3u_xingba', 'm3u_chengtou',
          'm3u_zhifu', 'm3u_qunjiao', 'm3u_mingxing', 'm3u_zipai',
          'm3u_avxiongdi', 'm3u_guochanse', 'm3u_riben2',
        }),
    );
  });

  test('影视区可见站表：无门禁，内嵌行全量直通', () {
    final entries = embeddedTestEntries();
    final allIds = unifiedVideoZoneSites(
      entries,
    ).map((site) => site.id).toList();
    expect(visibleVideoZoneSites(entries).map((s) => s.id).toList(), allIds);
    final ids = visibleVideoZoneSites(entries).map((s) => s.id).toSet();
    expect(ids.contains('jar:zakatv:ZakaMjv011'), isTrue);
    expect(ids.contains('seed_missav'), isTrue);
    expect(ids.contains('seed_abjav'), isTrue);
    expect(ids.contains('jar:zakatv:zakajavverse'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaJavrate'), isTrue);
  });
}
