// 内置索引资产字节入口测试（2026-12-03 资产寻址修复钉死用）。
//
// 病根：aapt 把 .gz 资产解压改存为明文 .txt，加载器按 .txt.gz 名
// 寻址必败、且无条件 GZipDecoder 对明文字节也会抛错——树内旧测试
// 只走 fromLines 注入，从没喂过真实字节形态，故一直没报警。
// 这里把「明文字节直喂加载器」与「gzip 字节喂加载器」各钉一条：
// 两种形态必须建出同一索引。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/index_asset_decode.dart';
import 'package:fqapp/actress/jav_code_meta.dart';
import 'package:fqapp/actress/whos_json_index.dart';

Uint8List gzipped(String text) =>
    Uint8List.fromList(gzip.encode(utf8.encode(text)));

void main() {
  group('decodeIndexAssetText 魔数嗅探', () {
    const text = 'ABP-188||标题||别名\nJUR-929||另一部||';

    test('明文字节直解', () {
      expect(decodeIndexAssetText(utf8.encode(text)), text);
    });

    test('gzip 字节解压', () {
      expect(decodeIndexAssetText(gzipped(text)), text);
    });
  });

  group('JavCodeMeta.fromBytes 字节入口', () {
    // 字段：番号||标题||别名（／）||年份||导演||厂商||女优（;）||男优（;）
    const lines = [
      'ABP-188||ABP-188 标题||别名甲／别名乙||2014||某导演||某厂商||女优甲||',
      'JUR-929||一位妻子||别名||||||||||男优甲;男优乙',
    ];
    final plainText = lines.join('\n');

    test('明文字节直喂建出索引', () {
      final meta = JavCodeMeta.fromBytes(utf8.encode(plainText));
      expect(meta.codeCount, 2);
      final abp = meta.metaForCode('ABP-188')!;
      expect(abp.director, '某导演');
      expect(abp.maker, '某厂商');
      expect(abp.female, ['女优甲']);
    });

    test('gzip 字节与明文字节建出同一索引', () {
      final fromPlain = JavCodeMeta.fromBytes(utf8.encode(plainText));
      final fromGzip = JavCodeMeta.fromBytes(gzipped(plainText));
      expect(fromGzip.codeCount, fromPlain.codeCount);
      expect(fromGzip.metaForCode('JUR-929')!.male, ['男优甲', '男优乙']);
      expect(
        fromGzip.metaForCode('ABP-188')!.title,
        fromPlain.metaForCode('ABP-188')!.title,
      );
    });
  });

  group('WhosJsonIndex.fromBytes 字节入口', () {
    // 目录行：番号||标题||封面||播放地址；映射行：番号||女优1;女优2。
    // 视频行只留映射里有的番号（fromLines 既有口径）。
    const catalogText = 'ABP-188||标题甲||https://pic/1.jpg||https://v/1.m3u8\n'
        'JUR-929||标题乙||https://pic/2.jpg||https://v/2.m3u8\n'
        'XXX-000||无映射行||https://pic/3.jpg||https://v/3.m3u8';
    const mapText = 'ABP-188||女优甲;女优乙\nJUR-929||女优甲';

    test('明文字节直喂建出索引', () {
      final index = WhosJsonIndex.fromBytes(
        catalogBytes: utf8.encode(catalogText),
        mapBytes: utf8.encode(mapText),
      );
      expect(index.isEmpty, isFalse);
      expect(index.codeCount, 2);
      expect(index.actorCount, 2);
      // 无映射的 XXX-000 不进视频索引。
      expect(index.videoCount, 2);
      expect(index.castForCode('ABP-188'), ['女优甲', '女优乙']);
      expect(index.videoForCode('JUR-929')!.m3u8, 'https://v/2.m3u8');
    });

    test('gzip 字节与明文字节建出同一索引', () {
      final fromPlain = WhosJsonIndex.fromBytes(
        catalogBytes: utf8.encode(catalogText),
        mapBytes: utf8.encode(mapText),
      );
      final fromGzip = WhosJsonIndex.fromBytes(
        catalogBytes: gzipped(catalogText),
        mapBytes: gzipped(mapText),
      );
      expect(fromGzip.codeCount, fromPlain.codeCount);
      expect(fromGzip.actorCount, fromPlain.actorCount);
      expect(fromGzip.videoCount, fromPlain.videoCount);
      expect(fromGzip.codesForActor('女优甲'), ['ABP-188', 'JUR-929']);
    });
  });
}
