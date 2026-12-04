import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/external_file_intake.dart';
import 'package:fqapp/services/local_file_import.dart';

/// 外部打开导入分流回归（导入核查第二卷）。
///
/// 钉住三件事：
/// 1. intake 分流判定（routeExternalIntakeFile）：每种格式走对
///    现行链——文本类归文本链、.idjplugin 归插件链、库文件归
///    数据库链、本地 .jar 归「给中文说明」路；扩展名缺失/被改
///    时文件头魔数（SQLite/gzip）能把库文件捞回数据库链。
/// 2. .xbpq 后缀文件经文本链内容嗅探能进 XBPQ 路（选择器放行
///    .xbpq 后，判型不能在内容层再把它拒掉）。
/// 3. 认不出的文件在判型层抛出的错误保留原始文件名、是中文
///    说明（外部打开「保留原名＋中文报错」口径的源头）。
void main() {
  group('routeExternalIntakeFile 分流判定', () {
    test('文本类后缀归文本链', () {
      for (final name in [
        'a.py',
        'b.JS',
        'c.json',
        'd.xbpq',
        'e.html',
        'f.htm',
        '无后缀源',
        'g.txt',
      ]) {
        expect(
          routeExternalIntakeFile(name),
          ExternalIntakeRoute.text,
          reason: name,
        );
      }
    });

    test('.idjplugin 归插件链', () {
      expect(
        routeExternalIntakeFile('站点包.idjplugin'),
        ExternalIntakeRoute.idjPlugin,
      );
      expect(
        routeExternalIntakeFile('A.IDJPLUGIN'),
        ExternalIntakeRoute.idjPlugin,
      );
    });

    test('库文件后缀归数据库链', () {
      for (final name in ['库.sql', '库.db', '库.sql.gz', 'backup.gz']) {
        expect(
          routeExternalIntakeFile(name),
          ExternalIntakeRoute.library,
          reason: name,
        );
      }
    });

    test('本地 .jar 归中文说明路', () {
      expect(
        routeExternalIntakeFile('zakatv.jar'),
        ExternalIntakeRoute.localJar,
      );
    });

    test('后缀被改/缺失时靠文件头魔数捞回库文件', () {
      final sqliteHead = utf8.encode('SQLite format 3\x00');
      expect(
        routeExternalIntakeFile('下载文件', head: sqliteHead),
        ExternalIntakeRoute.library,
      );
      expect(
        routeExternalIntakeFile('data.bin', head: sqliteHead),
        ExternalIntakeRoute.library,
      );
      expect(
        routeExternalIntakeFile(
          'data.bin',
          head: const [0x1f, 0x8b, 0x08, 0x00],
        ),
        ExternalIntakeRoute.library,
      );
    });

    test('普通文本头不误判成库文件', () {
      expect(
        routeExternalIntakeFile('data.bin', head: utf8.encode('class Spider')),
        ExternalIntakeRoute.text,
      );
      expect(
        routeExternalIntakeFile('data.bin', head: const []),
        ExternalIntakeRoute.text,
      );
    });
  });

  group('文本链对 .xbpq 与未知文件的口径', () {
    test('.xbpq 后缀的 XBPQ 规则经内容嗅探进 XBPQ 路', () {
      final rule = jsonEncode({
        'base': 'https://example.test',
        'cateUrl': 'https://example.test/list/{cateId}/{catePg}.html',
        '数组': 'div.item',
      });
      expect(
        classifyLocalImportFile('某站规则.xbpq', rule),
        LocalImportKind.jsonXbpq,
      );
    });

    test('认不出的文件报错保留原名且是中文', () {
      expect(
        () => classifyLocalImportFile('乱码文件.xyz', '这不是任何一种源文件'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            allOf(contains('乱码文件.xyz'), contains('无法识别')),
          ),
        ),
      );
    });
  });
}
