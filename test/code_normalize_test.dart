// 番号前缀归一（2026-11-29，凡人/火蚁双边对齐口径）验收：
// - 键族：normalizeAvCode 全形键（原始口径不可动）、
//   canonicalAvCodeKey 正番号规范键（剥 2–4 位序号前缀）、
//   avCodeMatchKeys 等价键集合交集互认、avCodeBareForm；
// - actressCanonicalCode 是凡人侧保守的种子形态（只剥 0 填
//   充 3 位序号），与键族分工不同、期望分开写；
// - 全入口同口径：候选集/提取/命中判定/线路缓存/通用库反
//   查/115 键，带前缀与正番号同结果；造例番号库里不存在。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_av18_source.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_line_cache.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_online_parse.dart';
import 'package:fqapp/actress/actress_online_sources.dart';
import 'package:fqapp/cloud_drive/cloud_115_offline.dart';

void main() {
  group('全形键 normalizeAvCode：原始口径不可动', () {
    test('带前缀原样、无前缀收敛', () {
      expect(normalizeAvCode('001hmnf-071'), '001HMNF071');
      expect(normalizeAvCode('hmnf-071'), 'HMNF71');
      expect(normalizeAvCode('SSIS-00123'), 'SSIS123');
      expect(normalizeAvCode('FC2-PPV-1234567'), 'FC2PPV1234567');
      expect(normalizeAvCode('200GANA-2200'), '200GANA2200');
      expect(normalizeAvCode(''), '');
    });
  });

  group('规范键 canonicalAvCodeKey：剥 2–4 位序号前缀', () {
    test('用户实报例', () {
      expect(canonicalAvCodeKey('001hmnf-071'), 'HMNF71');
      expect(canonicalAvCodeKey('016dht-0282'), 'DHT282');
    });

    test('造例番号（库里不存在，现编）', () {
      expect(canonicalAvCodeKey('999zzzz-999'), 'ZZZZ999');
      expect(canonicalAvCodeKey('888qrs-123'), 'QRS123');
      expect(canonicalAvCodeKey('42abcd-0001'), 'ABCD1');
      expect(canonicalAvCodeKey('003qwer1234'), 'QWER1234');
    });

    test('不误伤：1 位不剥、日期形不剥、正番号不变', () {
      expect(canonicalAvCodeKey('1PONDO-102726'), '1PONDO102726');
      expect(canonicalAvCodeKey('003826-001'), '003826001');
      expect(canonicalAvCodeKey('042816-01'), '04281601');
      expect(canonicalAvCodeKey('SSIS-00123'), 'SSIS123');
      expect(canonicalAvCodeKey('hmnf-071'), 'HMNF71');
    });

    test('真数字厂牌：规范键剥数字段、全形键保全形（各表一面）', () {
      expect(canonicalAvCodeKey('200GANA-2200'), 'GANA2200');
      expect(canonicalAvCodeKey('259LUXU-0123'), 'LUXU123');
      expect(canonicalAvCodeKey('10MUSUME-123456'), 'MUSUME123456');
      expect(avCodeMatchKeys('200GANA-2200'), {'200GANA2200', 'GANA2200'});
      expect(avCodeMatchKeys('hmnf-071'), {'HMNF71'});
    });
  });

  group('等价键集合 avCodesMatch：互认与不串片', () {
    test('前缀形与正番号互认（双向）', () {
      expect(avCodesMatch('001hmnf-071', 'hmnf-071'), isTrue);
      expect(avCodesMatch('hmnf-071', '001HMNF-071'), isTrue);
      expect(avCodesMatch('016dht-0282', 'DHT-282'), isTrue);
      expect(avCodesMatch('999zzzz-999', 'zzzz-999'), isTrue);
      expect(avCodesMatch('259LUXU-0123', '259luxu-123'), isTrue);
    });

    test('近似番号不串片、空键不认亲', () {
      expect(avCodesMatch('SSIS-001', 'SSIS-100'), isFalse);
      expect(avCodesMatch('HMNF-071', 'HMNF-072'), isFalse);
      expect(avCodesMatch('001hmnf-071', 'dht-0282'), isFalse);
      expect(avCodesMatch('', 'HMNF-071'), isFalse);
      expect(avCodesMatch('HMNF-071', ''), isFalse);
    });
  });

  group('bare 形 avCodeBareForm：保横杠与前导零', () {
    test('剥前缀、原样保留余下', () {
      expect(avCodeBareForm('016dht-0282'), 'DHT-0282');
      expect(avCodeBareForm('001hmnf-071'), 'HMNF-071');
      expect(avCodeBareForm('999zzzz-999'), 'ZZZZ-999');
    });

    test('无前缀可剥回 null', () {
      expect(avCodeBareForm('hmnf-071'), isNull);
      expect(avCodeBareForm('1PONDO-102726'), isNull);
      expect(avCodeBareForm('003826-001'), isNull);
      expect(avCodeBareForm('SSIS-00123'), isNull);
    });
  });

  group('种子形态 actressCanonicalCode：保守剥离（凡人侧）', () {
    test('只剥 0 填充 3 位序号', () {
      expect(actressCanonicalCode('001hmnf-071'), 'HMNF-071');
      expect(actressCanonicalCode('016dht-0282'), 'DHT-0282');
      expect(actressCanonicalCode('007zzzz-999'), 'ZZZZ-999');
      expect(actressCanonicalCode('003T28-262'), 'T28-262');
      // 非 0 开头数字段与数字厂牌同形，不剥（种子保全形更稳）。
      expect(actressCanonicalCode('999zzzz-999'), '999ZZZZ-999');
      expect(actressCanonicalCode('200GANA-2200'), '200GANA-2200');
      expect(actressCanonicalCode('300MIUM-123'), '300MIUM-123');
      expect(actressCanonicalCode('259LUXU-0123'), '259LUXU-0123');
      expect(actressCanonicalCode('1PONDO-102726'), '1PONDO-102726');
      expect(actressCanonicalCode('011516-001'), '011516-001');
      expect(actressCanonicalCode('FC2-PPV-1234567'), 'FC2-PPV-1234567');
      expect(actressCanonicalCode('001FC2-PPV-123456'), 'FC2-PPV-123456');
      expect(actressCanonicalCode('HMNF071'), 'HMNF-071');
      expect(actressCanonicalCode('hmnf_071'), 'HMNF-071');
    });

    test('actressCodeQueryKey 返回规范键', () {
      expect(actressCodeQueryKey('001hmnf-071'), 'HMNF71');
      expect(actressCodeQueryKey('999zzzz-999'), 'ZZZZ999');
      expect(actressCodeQueryKey('001-071'), isNull);
      expect(actressCodeAlnumKey('001hmnf-071'), 'HMNF071');
    });

    test('同番号候选集（全局搜索第一段）含正番号 slug', () {
      final candidates = actressSameCodeCandidateIds(
        vodId: '',
        code: '001hmnf-071',
      );
      expect(candidates, contains('hmnf-071'));
      final fabricated = actressSameCodeCandidateIds(
        vodId: '',
        code: '007zzzz-999',
      );
      expect(fabricated, contains('zzzz-999'));
    });
  });

  group('提取入口', () {
    test('actressExtractCode（出口定形为种子形态）', () {
      expect(actressExtractCode('[001hmnf-071] 标题'), 'HMNF-071');
      expect(actressExtractCode('001FC2-PPV-123456 出演'), 'FC2-PPV-123456');
      expect(actressExtractCode('HMNF071'), 'HMNF-071');
      expect(actressExtractCode('没有番号的一行'), isNull);
    });

    test('extractAvId 本体保全形（比对层认亲）', () {
      expect(extractAvId(title: '001hmnf-071'), '001HMNF-071');
      expect(extractAvId(title: '259LUXU-1234'), '259LUXU-1234');
      expect(extractAvId(title: '1PONDO-102726'), '1PONDO-102726');
    });

    test('extractAvId 两位数字番号与 n 系列护栏（火蚁磁力批转来）', () {
      // 两位数字番号：带分隔符可提（下限已由 3 位降到 2 位）。
      expect(extractAvId(title: 'CWPBD-07'), 'CWPBD-07');
      expect(extractAvId(title: 'CWPBD-09'), 'CWPBD-09');
      expect(extractAvId(title: '【CWPBD-07】标题文字'), 'CWPBD-07');
      // 护栏：连写 2 位尾不认（与普通词/哈希片段同形）。
      expect(extractAvId(title: 'CWPBD07'), isNull);
      // 护栏：停用前缀（EP 等）不认。
      expect(extractAvId(title: 'EP-12'), isNull);
      // Tokyo-hot n 系列：单字母＋数字不在提取语法内，提不出，
      // 绝不误截成 HOT-0999。
      expect(extractAvId(title: 'Tokyo-hot n0999'), isNull);
      expect(extractAvId(title: 'Tokyo-Hot N0999 高清'), isNull);
      expect(extractAvId(title: 'n0999'), isNull);
      expect(extractAvId(title: 'tokyo-hot k1577'), isNull);
    });

    test('actressExtractCode 两位数字与 n 系列', () {
      expect(actressExtractCode('CWPBD-07'), 'CWPBD-07');
      expect(actressExtractCode('Tokyo-hot n0999'), isNull);
      expect(canonicalAvCodeKey('CWPBD-07'), 'CWPBD7');
      expect(actressCanonicalCode('CWPBD-07'), 'CWPBD-07');
    });
  });

  group('命中判定', () {
    test('123AV：地址 slug 与带前缀目标交集互认', () {
      const source = Av123ActressSource();
      const card = OnlineVideoCard(
        pageUrl: 'https://123av.com/cn/v/hmnf-071',
        title: 'HMNF-071',
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: '001hmnf-071'),
        isTrue,
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: 'hmnf-072'),
        isFalse,
      );
    });

    test('PH：标题番号提取后交集判定', () {
      const source = PhActressSource();
      const card = OnlineVideoCard(
        pageUrl: 'https://example.com/view',
        title: 'HMNF-071 高清完整版',
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: '001hmnf-071'),
        isTrue,
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: 'dht-0282'),
        isFalse,
      );
    });

    test('18AV：slug 与带前缀目标交集互认', () {
      const card = OnlineVideoCard(
        pageUrl: 'https://18av.example/mm/hmnf-071.html',
        title: '',
      );
      expect(av18CardMatches(card, '001hmnf-071'), isTrue);
      expect(av18CardMatches(card, 'dht-0282'), isFalse);
    });

    test('跨站探活命中：两个方向都通、近似不认', () {
      expect(
        crossSiteHitMatches(title: 'HMNF-071 高清', id: '', avId: '001hmnf-071'),
        isTrue,
      );
      expect(
        crossSiteHitMatches(title: '001HMNF-071 高清', id: '', avId: 'hmnf-071'),
        isTrue,
      );
      expect(
        crossSiteHitMatches(title: 'DHT-0282 高清', id: '', avId: '001hmnf-071'),
        isFalse,
      );
    });
  });

  group('线路缓存：规范键存取互通', () {
    test('带前缀存、正番号取（及反向）', () async {
      String? stored;
      final cache = ActressLineCache(
        read: () async => stored,
        write: (value) async => stored = value,
        clock: () => DateTime.fromMillisecondsSinceEpoch(1000000),
      );
      await cache.recordSuccess(
        '001hmnf-071',
        const CachedActressLine(
          sourceId: 'missav',
          sourceLabel: 'MissAV',
          url: 'https://cdn.example/hmnf071.m3u8',
          savedAtMs: 1,
          lastSuccessAtMs: 1,
        ),
      );
      expect(await cache.linesFor('hmnf-071'), hasLength(1));
      expect(await cache.linesFor('016HMNF-071'), hasLength(1));
      expect(await cache.linesFor('dht-0282'), isEmpty);
    });
  });

  group('通用库按番号反查：双向收敛', () {
    test('存正番号、带前缀查；存带前缀、正番号查', () async {
      final reader = GenericDbReader.test(
        works: const [
          GenericDbWork(id: 1, title: 'A', code: 'HMNF-071'),
          GenericDbWork(id: 2, title: 'B', code: '003T28-262'),
          GenericDbWork(id: 3, title: 'C', code: 'DHT-0282'),
        ],
      );
      expect(
        (await reader.worksForCode('001hmnf-071')).map((w) => w.id),
        [1],
      );
      expect((await reader.worksForCode('t28-262')).map((w) => w.id), [2]);
      expect(
        (await reader.worksForCode('016dht-0282')).map((w) => w.id),
        [3],
      );
      expect(await reader.worksForCode('007zzzz-999'), isEmpty);
      expect(await reader.worksForCode('hmnf-072'), isEmpty);
    });
  });

  group('115 离线键', () {
    test('pan115CodeKeyOf 带前缀与正番号同键', () {
      expect(pan115CodeKeyOf('001hmnf-071'), 'HMNF071');
      expect(pan115CodeKeyOf('hmnf-071'), 'HMNF071');
      expect(
        pan115CodeKeyOf('文件名 HMNF-071.mp4').contains(
          pan115CodeKeyOf('001hmnf-071'),
        ),
        isTrue,
      );
    });
  });
}
