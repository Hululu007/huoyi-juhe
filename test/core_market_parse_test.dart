import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_binary.dart';
import 'package:fqapp/services/core_market.dart';

/// 内核市场的索引契约：清单格式、按本机架构挑包、镜像互换。
///
/// 这几条错了的后果都一样——下载到一个装不上的包，或者干脆拉不到清单，
/// 所以用真实的 manifest 形状锁住。
void main() {
  group('市场索引解析', () {
    final json = <String, dynamic>{
      'id': '2026.12.20',
      'version': '2026.12.20',
      'released': '2026-12-03',
      'notes': '首个独立发布的核心',
      'min_app': '2026.12.20',
      'artifacts': {
        'android-arm64': {
          'file': 'fqapi_core-2026.12.20-android-arm64.so',
          'url':
              'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fqapi-core@main/core/a.so',
          'size': 8684888,
          'sha256': '6DA63A0971FA39D874905BD5113FAF3CB18B390964B2FA7F1BC7912C17384046',
        },
        'android-armv7': {
          'file': 'fqapi_core-2026.12.20-android-armv7.so',
          'url':
              'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fqapi-core@main/core/b.so',
          'size': 5793848,
          'sha256': 'ee460e61a4004a76057b9bc98552bda86c4b679006150344c5d5fe85681cb488',
        },
      },
    };

    test('版本、说明、发布时间都读得出来', () {
      final release = CoreMarketRelease.fromJson(json)!;
      expect(release.id, '2026.12.20');
      expect(release.version, '2026.12.20');
      expect(release.released, '2026-12-03');
      expect(release.notes, '首个独立发布的核心');
      expect(release.minApp, '2026.12.20');
      expect(release.artifacts.length, 2);
    });

    test('sha256 统一成小写，免得比对时大小写打架', () {
      final release = CoreMarketRelease.fromJson(json)!;
      final artifact = release.artifacts['android-arm64']!;
      expect(
        artifact.sha256,
        '6da63a0971fa39d874905bd5113faf3cb18b390964b2fa7f1bc7912c17384046',
      );
    });

    test('按本机目标挑文件，挑的是同一架构那一个', () {
      final release = CoreMarketRelease.fromJson(json)!;
      final arm64 = release.artifactFor(CoreLibraryTarget.androidArm64)!;
      expect(arm64.platform, 'android-arm64');
      expect(arm64.file, endsWith('android-arm64.so'));

      final armv7 = release.artifactFor(CoreLibraryTarget.androidArmv7)!;
      expect(armv7.file, endsWith('android-armv7.so'));

      // 清单里没这个架构的包：不能硬塞一个别的架构下去。
      expect(release.artifactFor(CoreLibraryTarget.windowsX64), isNull);
    });

    test('大小给人看的写法', () {
      final release = CoreMarketRelease.fromJson(json)!;
      expect(
        release.artifacts['android-arm64']!.sizeLabel,
        '8.3 MB',
      );
      expect(
        release.artifacts['android-armv7']!.sizeLabel,
        '5.5 MB',
      );
    });

    test('缺 file 或 url 的条目直接丢掉，不带着半条数据去下载', () {
      final release = CoreMarketRelease.fromJson({
        'id': '2026.12.21',
        'version': '2026.12.21',
        'artifacts': {
          'android-arm64': {'file': 'x.so'},
          'android-armv7': {'url': 'https://example.com/x.so'},
        },
      });
      expect(release, isNull);
    });

    test('没有 id/version 的条目不算版本', () {
      expect(CoreMarketRelease.fromJson({'version': '1'}), isNull);
      expect(CoreMarketRelease.fromJson({'id': '1'}), isNull);
    });
  });

  group('镜像互换', () {
    test('jsDelivr 换回 GitHub raw', () {
      expect(
        CoreMarket.mirrorUrl(
          'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fqapi-core@main/core/x.so',
        ),
        'https://raw.githubusercontent.com/hoyittvggfh45/fqapi-core/main/core/x.so',
      );
    });

    test('GitHub raw 换成 jsDelivr', () {
      expect(
        CoreMarket.mirrorUrl(
          'https://raw.githubusercontent.com/hoyittvggfh45/fqapi-core/main/core/x.so',
        ),
        'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fqapi-core@main/core/x.so',
      );
    });

    test('认不出来的地址原样返回，不瞎改用户填的市场源', () {
      const url = 'https://example.com/my/manifest.json';
      expect(CoreMarket.mirrorUrl(url), url);
    });
  });

  group('本机目标', () {
    test('平台目标都有稳定的键名', () {
      expect(coreTargetKey(CoreLibraryTarget.androidArm64), 'android-arm64');
      expect(coreTargetKey(CoreLibraryTarget.androidArmv7), 'android-armv7');
      expect(coreTargetKey(CoreLibraryTarget.windowsX64), 'windows-x64');
      expect(coreTargetKey(CoreLibraryTarget.linuxX64), 'linux-x86_64');
      expect(coreTargetKey(CoreLibraryTarget.macOSArm64), 'macos-arm64');
      expect(coreTargetKey(CoreLibraryTarget.macOSX64), 'macos-x86_64');
    });

    test('标签是给人看的中文', () {
      expect(coreTargetLabel(CoreLibraryTarget.androidArm64), contains('Android'));
      expect(coreTargetLabel(CoreLibraryTarget.androidArmv7), contains('32'));
    });
  });
}
