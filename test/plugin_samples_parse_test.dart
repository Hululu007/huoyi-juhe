import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fxp/fxp_package.dart';

/// 一批真实插件包（影视/听书/短剧/jar 混合）逐个解析，确认格式层
/// 对仓库里现存的包都不挑食：能解出清单、能取到载荷。
void main() {
  test('样本包逐个解析', () {
    final dir = Directory('test/fixtures/samples');
    final files = dir.listSync().whereType<File>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(files.length, greaterThanOrEqualTo(10));
    var pyStations = 0;
    var jarStations = 0;
    var liveRows = 0;
    for (final file in files) {
      final parsed = parseFxpPackage(file.readAsBytesSync());
      expect(parsed.manifest.pluginId.isNotEmpty, isTrue);
      for (final row in parsed.manifest.stations) {
        switch (row.kind) {
          case 'pyImport':
            pyStations++;
            final payload = parsed.files['$fxpPyDir/${row.file}'];
            expect(payload, isNotNull, reason: '${file.path} 缺 py 载荷');
            expect(utf8.decode(payload!, allowMalformed: true).isNotEmpty, isTrue);
          case 'jarImport':
            jarStations++;
          default:
            if (fxpLiveKinds.contains(row.kind)) liveRows++;
        }
      }
    }
    // 样本里至少要有能装的 py 站，否则市场等于空转。
    expect(pyStations, greaterThan(0));
    printOnFailure('py=$pyStations jar=$jarStations live=$liveRows');
  });
}
