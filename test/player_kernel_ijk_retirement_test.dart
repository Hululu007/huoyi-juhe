import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/player_kernel.dart';

/// IJK 退役定案（2026-11-30 用户裁决：ijkplayer 原生库在鸿蒙容器
/// 加载不了、用不了就删除）。凡人侧 IJK 只存在于它自己的分支
/// player-kernel-ijk-20261130（d56afa6），从未合入集成线、从未
/// 发版；本测试把「集成线无 ijk、存量 ijk 值读时回落可用核」
/// 两件事钉死，防后续同步把退役核带回来。
void main() {
  group('IJK 退役：枚举无 ijk', () {
    test('枚举恰好三值 exo/mpv/mdk，无任何 ijk 标识', () {
      expect(
        PlaybackKernel.values.map((k) => k.id).toList(),
        ['exo', 'mpv', 'mdk'],
      );
      expect(
        PlaybackKernel.values.any((k) => k.id.contains('ijk')),
        isFalse,
      );
    });
  });

  group('IJK 退役：存量 ijk 偏好读时回落', () {
    test("parse('ijk') 回落默认 EXO（凡人既有未知值口径）", () {
      expect(PlaybackKernel.parse('ijk'), PlaybackKernel.exo);
    });

    test('大小写/插件名形态的退役值同样回落 EXO', () {
      expect(PlaybackKernel.parse('IJK'), PlaybackKernel.exo);
      expect(PlaybackKernel.parse('fijkplayer'), PlaybackKernel.exo);
      expect(PlaybackKernel.parse(' ijk '), PlaybackKernel.exo);
    });

    test('回落后实际生效核是可用的 EXO（安卓端也不置灰不卡死）', () {
      final selected = PlaybackKernel.parse('ijk');
      expect(
        effectivePlaybackKernel(selected, isAndroid: true),
        PlaybackKernel.exo,
      );
      expect(
        effectivePlaybackKernel(selected, isAndroid: false),
        PlaybackKernel.exo,
      );
    });
  });
}
