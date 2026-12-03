// 女优库索引双路加载测试（2026-12-03 插件化瘦身步骤 1 钉死用）。
//
// 双路口径：已装数据包（落盘目录＋data_manifest.json 的 sha 登记）
// 优先，数据路没有/文件缺失/sha 不过校验 → 回落包内资产路；
// 两路皆无 → who's 回空索引、番号元数据沿旧口径抛给调用方、
// 统一分类回空数据。数据路用临时目录＋注入接缝模拟已装数据包，
// 资产路用注入接缝喂字节（统一分类的资产路走真实包内资产）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/index_data_store.dart';
import 'package:fqapp/actress/jav_code_meta.dart';
import 'package:fqapp/actress/whos_json_index.dart';
import 'package:fqapp/services/unified_video_categories.dart';

Uint8List gzipped(String text) =>
    Uint8List.fromList(gzip.encode(utf8.encode(text)));

ByteData byteDataOf(Uint8List bytes) => ByteData.sublistView(bytes);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dataDir;

  // 数据路样本（番号 AAA-001）与资产路样本（番号 BBB-002）内容
  // 互不重叠，命中哪一路一眼可辨。
  const dataMapText = 'AAA-001||数据女优';
  const dataCatalogText = 'AAA-001||数据标题||http://pic/d.jpg||http://play/d.m3u8';
  const assetMapText = 'BBB-002||资产女优';
  const assetCatalogText = 'BBB-002||资产标题||http://pic/a.jpg||http://play/a.m3u8';
  const dataMetaText = 'AAA-001||数据标题||数据别名||2021||数据导演||数据厂商||数据女优||';
  const assetMetaText = 'BBB-002||资产标题||资产别名||2022||资产导演||资产厂商||资产女优||';
  const dataCategoriesText =
      '{"categories":{"数据分类":[{"siteId":"s1","path":"/c1"}]},'
      '"tags":{},"sites_without_categories":[],"site_count":999,'
      '"total_site_count":1000}';

  /// 往数据目录写文件并按真实 sha 写清单（模拟装载器落盘）。
  /// [corrupt] 非空时把该文件的登记 sha 写错一位，模拟校验不过。
  Future<void> writeDataPackage({
    Map<String, Uint8List> files = const {},
    String? corrupt,
  }) async {
    final shas = <String, String>{};
    for (final entry in files.entries) {
      await File('${dataDir.path}/${entry.key}')
          .writeAsBytes(entry.value, flush: true);
      var sha = sha256.convert(entry.value).toString();
      if (corrupt == entry.key) {
        sha = (sha.startsWith('0') ? '1' : '0') + sha.substring(1);
      }
      shas[entry.key] = sha;
    }
    await File('${dataDir.path}/${ActressIndexDataStore.manifestFileName}')
        .writeAsString(
          ActressIndexDataStore.buildManifestJson(
            pluginId: ActressIndexDataStore.packageId,
            version: '1.0.0',
            fileSha256: shas,
          ),
          flush: true,
        );
  }

  Future<ByteData> whosAssetLoader(String asset) async {
    if (asset == WhosJsonIndex.catalogAsset) {
      return byteDataOf(gzipped(assetCatalogText));
    }
    if (asset == WhosJsonIndex.mapAsset) {
      return byteDataOf(gzipped(assetMapText));
    }
    throw StateError('未知资产：$asset');
  }

  Future<ByteData> javAssetLoader(String asset) async =>
      byteDataOf(gzipped(assetMetaText));

  setUp(() async {
    dataDir = await Directory.systemTemp.createTemp('index_data_path');
    ActressIndexDataStore.debugDataDirectoryProvider = () async => dataDir;
    WhosJsonIndex.debugResetForTest();
    JavCodeMeta.debugResetForTest();
    WhosJsonIndex.debugAssetBytesLoader = whosAssetLoader;
    JavCodeMeta.debugAssetBytesLoader = javAssetLoader;
  });

  tearDown(() async {
    ActressIndexDataStore.debugDataDirectoryProvider = null;
    WhosJsonIndex.debugAssetBytesLoader = null;
    JavCodeMeta.debugAssetBytesLoader = null;
    WhosJsonIndex.debugResetForTest();
    JavCodeMeta.debugResetForTest();
    if (await dataDir.exists()) await dataDir.delete(recursive: true);
  });

  group('WhosJsonIndex 双路', () {
    test('数据包在位且校验过 → 走数据路（优先于资产）', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.catalogFileName: gzipped(dataCatalogText),
          ActressIndexDataStore.mapFileName: gzipped(dataMapText),
        },
      );
      final index = await WhosJsonIndex.instance;
      expect(index.isEmpty, isFalse);
      expect(index.castForCode('AAA-001'), ['数据女优']);
      expect(index.videoForCode('AAA-001')?.title, '数据标题');
      // 资产路的番号不在索引里，证明没有混走资产路。
      expect(index.castForCode('BBB-002'), isEmpty);
    });

    test('数据包 sha 不过校验 → 整路弃用、回落资产路', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.catalogFileName: gzipped(dataCatalogText),
          ActressIndexDataStore.mapFileName: gzipped(dataMapText),
        },
        corrupt: ActressIndexDataStore.mapFileName,
      );
      final index = await WhosJsonIndex.instance;
      expect(index.castForCode('BBB-002'), ['资产女优']);
      expect(index.castForCode('AAA-001'), isEmpty);
    });

    test('数据包缺一件 → 半套不用、回落资产路', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.catalogFileName: gzipped(dataCatalogText),
        },
      );
      final index = await WhosJsonIndex.instance;
      expect(index.castForCode('BBB-002'), ['资产女优']);
    });

    test('没装数据包 → 走资产路', () async {
      final index = await WhosJsonIndex.instance;
      expect(index.castForCode('BBB-002'), ['资产女优']);
      expect(index.videoForCode('BBB-002')?.title, '资产标题');
    });

    test('两路皆无 → 空索引不抛错', () async {
      WhosJsonIndex.debugAssetBytesLoader = (asset) async {
        throw StateError('资产缺失');
      };
      final index = await WhosJsonIndex.instance;
      expect(index.isEmpty, isTrue);
    });
  });

  group('JavCodeMeta 双路', () {
    test('数据包在位且校验过 → 走数据路（优先于资产）', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.codeMetaFileName: gzipped(dataMetaText),
        },
      );
      final meta = await JavCodeMeta.instance;
      expect(meta.codeCount, 1);
      final hit = meta.metaForCode('AAA-001')!;
      expect(hit.director, '数据导演');
      expect(hit.female, ['数据女优']);
      expect(meta.metaForCode('BBB-002'), isNull);
    });

    test('数据包 sha 不过校验 → 回落资产路', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.codeMetaFileName: gzipped(dataMetaText),
        },
        corrupt: ActressIndexDataStore.codeMetaFileName,
      );
      final meta = await JavCodeMeta.instance;
      expect(meta.metaForCode('BBB-002')?.director, '资产导演');
      expect(meta.metaForCode('AAA-001'), isNull);
    });

    test('没装数据包 → 走资产路', () async {
      final meta = await JavCodeMeta.instance;
      expect(meta.metaForCode('BBB-002')?.maker, '资产厂商');
    });
  });

  group('统一分类双路', () {
    // 资产路用注入假 bundle（site_count 555）：步骤 2 摘掉包内
    // 资产后本组不依赖资产实存，仍能分辨走的是哪一路。
    const assetCategoriesText =
        '{"categories":{"资产分类":[{"siteId":"s2","path":"/c2"}]},'
        '"tags":{},"sites_without_categories":[],"site_count":555,'
        '"total_site_count":556}';

    test('数据包在位且校验过 → 走数据路（优先于资产）', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.categoriesFileName: utf8.encode(
            dataCategoriesText,
          ),
        },
      );
      final data = await loadUnifiedVideoCategories(
        bundle: _FakeBundle(assetCategoriesText),
      );
      expect(data.siteCount, 999);
      expect(data.sitesFor('数据分类').single.siteId, 's1');
    });

    test('数据包 sha 不过校验 → 回落资产路', () async {
      await writeDataPackage(
        files: {
          ActressIndexDataStore.categoriesFileName: utf8.encode(
            dataCategoriesText,
          ),
        },
        corrupt: ActressIndexDataStore.categoriesFileName,
      );
      final data = await loadUnifiedVideoCategories(
        bundle: _FakeBundle(assetCategoriesText),
      );
      expect(data.siteCount, 555);
      expect(data.sitesFor('资产分类').single.siteId, 's2');
    });

    test('没装数据包 → 走资产路', () async {
      final data = await loadUnifiedVideoCategories(
        bundle: _FakeBundle(assetCategoriesText),
      );
      expect(data.siteCount, 555);
    });
  });
}

class _FakeBundle extends AssetBundle {
  _FakeBundle(this.text);

  final String text;

  @override
  Future<ByteData> load(String key) async =>
      ByteData.sublistView(utf8.encode(text));

  @override
  Future<T> loadStructuredData<T>(
    String key,
    Future<T> Function(String value) parser,
  ) async => parser(text);
}
