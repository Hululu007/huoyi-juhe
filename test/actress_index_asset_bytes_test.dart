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
}
