// 内置索引文本资产的字节解码：按 gzip 魔数（1f 8b）决定是否解压。
//
// 背景（2026-12-03 资产寻址修复，审计见 xiuxian_asset_form_audit_
// 20261203）：aapt 打包时会把 assets 里以 .gz 结尾的文件解压并去掉
// 后缀、改存为明文 .txt，而 AssetManifest 键仍是 .txt.gz 名，加载器
// 按旧名寻址第一步就抛错——三件女优库索引资产自入包以来在安卓端
// 一直加载不到。修法两件套：资产改存 .txtgz 名入包（aapt 不改其
// 形态、清单键与实存名一致），加载器再按魔数嗅探解压——到手的字节
// 是 gzip 才解压、是明文就直按 UTF-8 用，不假定形态恒定。
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// 解码索引文本资产的字节：gzip 魔数（1f 8b）才解压，明文直解 UTF-8。
String decodeIndexAssetText(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    return utf8.decode(const GZipDecoder().decodeBytes(bytes));
  }
  return utf8.decode(bytes);
}
