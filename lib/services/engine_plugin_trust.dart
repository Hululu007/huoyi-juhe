import 'engine_plugin_host.dart';
import 'engine_plugin_index.dart';

/// 引擎包信任校验（引擎外置第 0 步定死的规矩）：引擎插件掌握
/// 蜘蛛源码与流量，装错/装假的代价不是崩一下——只认两条：
/// ① 包名在凡人自有登记表内（fanrenEngineSpecs）；
/// ② 签名者证书与宿主自身当前签名者逐值相同（同钥同签），或
///    在宿主签名血统内（血统感知，2026-12-04 补）：宿主轮换后
///    现行签名者是新钥，轮换前出厂的引擎包是旧钥单签——旧钥是
///    宿主血统的根、仍在为 API 24-32 段共同签名，平台按同一签
///    名身份处理，卫星包不必随宿主每次轮换逐个重签。血统外的
///    证书仍判不符；不传血统时行为与原口径逐字一致。
/// DS 的包（com.dsplayer.*）与任何第三方包在第 ① 条就出局。
/// 校验对「下载好的 APK 文件」（archiveInfo）与「已装包」
/// （packageInfo）同口径，安装前先验文件、装后复查登记。
enum EngineTrustVerdict {
  /// 两条全过。
  trusted,

  /// 包名不在凡人自有登记表内。
  packageNotAllowed,

  /// APK 文件读不出登记值（损坏/不是合法包）。
  archiveUnreadable,

  /// 任一侧证书读不到，没法比对（不放行）。
  certUnavailable,

  /// 两侧证书都在但不相等（不是凡人钥签的）。
  certMismatch,
}

/// 证书指纹归一化：小写、只留 hex 字符（兼容带冒号/空格的写法）。
String normalizeCertFingerprint(String? raw) {
  if (raw == null) return '';
  return raw.toLowerCase().replaceAll(RegExp(r'[^0-9a-f]'), '');
}

class EngineTrust {
  EngineTrust._();

  /// 对一份包登记值做信任判定。[ownCertSha256] 是宿主自身证书
  /// （EnginePluginHost.ownCertSha256），为空按读不到处理。
  /// [ownCertLineageSha256] 是宿主签名血统全量证书（现行＋历
  /// 史）：对方证书命中血统内任一值同样放行（见类注释第 ②
  /// 条）；不传（默认空）时退回现行单值口径，行为不变。
  static EngineTrustVerdict evaluate({
    required EnginePackageInfo? info,
    required String? ownCertSha256,
    Iterable<String> ownCertLineageSha256 = const [],
    bool fromArchive = false,
  }) {
    if (info == null || info.packageName.isEmpty) {
      return EngineTrustVerdict.archiveUnreadable;
    }
    if (fanrenEngineSpecForPackage(info.packageName) == null) {
      return EngineTrustVerdict.packageNotAllowed;
    }
    final own = normalizeCertFingerprint(ownCertSha256);
    final theirs = normalizeCertFingerprint(info.certSha256);
    if (own.isEmpty || theirs.isEmpty) {
      return EngineTrustVerdict.certUnavailable;
    }
    if (own == theirs) return EngineTrustVerdict.trusted;
    final lineage = ownCertLineageSha256
        .map(normalizeCertFingerprint)
        .where((value) => value.isNotEmpty)
        .toSet();
    if (lineage.contains(theirs)) return EngineTrustVerdict.trusted;
    return EngineTrustVerdict.certMismatch;
  }

  static bool isTrusted({
    required EnginePackageInfo? info,
    required String? ownCertSha256,
    Iterable<String> ownCertLineageSha256 = const [],
  }) =>
      evaluate(
        info: info,
        ownCertSha256: ownCertSha256,
        ownCertLineageSha256: ownCertLineageSha256,
      ) ==
      EngineTrustVerdict.trusted;

  /// 判定对应的用户文案（安装链拦截时用，分因不笼统）。
  static String verdictMessage(EngineTrustVerdict verdict) =>
      switch (verdict) {
        EngineTrustVerdict.trusted => '',
        EngineTrustVerdict.packageNotAllowed =>
          '这个引擎包不是凡人官方引擎（包名不在登记表内），已取消安装。',
        EngineTrustVerdict.archiveUnreadable =>
          '引擎包文件损坏或格式不对，读不出包信息，已取消安装。',
        EngineTrustVerdict.certUnavailable =>
          '读不到签名信息，没法确认引擎包来源，已取消安装。',
        EngineTrustVerdict.certMismatch =>
          '引擎包签名与本应用不一致（不是同一把钥匙签的），已取消安装。',
      };
}
