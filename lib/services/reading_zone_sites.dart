import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/site_grid_dialog.dart';
import 'drama_site_content.dart';
import 'drama_site_play.dart';
import 'midnight_gate.dart';
import 'source_registry.dart';

/// 阅读三区（小说 / 漫画 / 听书）的首页选站（2026-12-02 用户
/// 点名补齐：「听书源没有站点列表可以切换，没有像影视区一样
/// 左上角点头像弹站点列表窗」）。
///
/// 此前源分区切换批（b5e8df5e）只把切换接进阅读 / 查看 / 收听
/// 页内的换源钮，首页三区页签点头像不挂切站。本文件把影视 /
/// 短剧已有的首页选站形态补到阅读三区：
///
/// - 名单组表：候选走分区单点 [zoneSwitchCandidates]（登记行＋
///   本区核心阅读站全量，含内置成人源），与页内换源名单同一份
///   账，不另立判据；列表显示与切换候选共用本组表。
/// - 第一项是「多源合并（默认）」伪项：三区的默认态就是多源
///   合并消费，选中它即回到默认态（清掉本区选择）。
/// - 选择落盘：一区一把 SharedPreferences 键（与影视区
///   `video_zone_site_id`、短剧 `drama_site_id` 同一存储口径，
///   不造平行账）；存的 id 不在本区名单里（站被删 / 被关）就
///   回落合并态，不留野 id。
/// - 与页内换源同账：区选择只有这一份状态，首页消费它；从
///   单源页签打开的书，来源站就是区选站，阅读 / 收听页内换源
///   的当前站即该站，候选仍走同一单点——页内换源是按书换源、
///   不回写区选择，两边不打架。
enum ReadingZone { novel, comic, audio }

extension ReadingZoneInfo on ReadingZone {
  /// 首页页签标签（与 homeCategories 的 label 逐字一致）。
  String get label => switch (this) {
    ReadingZone.novel => '小说',
    ReadingZone.comic => '漫画',
    ReadingZone.audio => '听书',
  };

  /// 本区内容类型（候选组表的类型判据，与页内换源同口径：
  /// 本区类型＋mixed，见 drama_site_play 的换源接线）。
  ContentType get contentType => switch (this) {
    ReadingZone.novel => ContentType.novel,
    ReadingZone.comic => ContentType.comic,
    ReadingZone.audio => ContentType.audio,
  };

  Set<ContentType> get switchTypes => {contentType, ContentType.mixed};

  /// 本区选择落盘的键（一区一把，与影视 / 短剧同存储口径）。
  String get preferenceKey => switch (this) {
    ReadingZone.novel => 'novel_zone_site_id',
    ReadingZone.comic => 'comic_zone_site_id',
    ReadingZone.audio => 'audio_zone_site_id',
  };

  /// 弹窗分组：普通组 / 成人组。
  SiteGridGroup get group => switch (this) {
    ReadingZone.novel => SiteGridGroup.novel,
    ReadingZone.comic => SiteGridGroup.comic,
    ReadingZone.audio => SiteGridGroup.audio,
  };

  SiteGridGroup get adultGroup => switch (this) {
    ReadingZone.novel => SiteGridGroup.adultNovel,
    ReadingZone.comic => SiteGridGroup.adultComic,
    ReadingZone.audio => SiteGridGroup.adultAudio,
  };

  /// 单源网格里卡片的 kind（DramaSiteGrid 的 cardKind 覆盖）：
  /// 小说卡走 'book'（角标「小说」）、漫画 'manga'、听书 'audio'。
  String get cardKind => switch (this) {
    ReadingZone.novel => 'book',
    ReadingZone.comic => 'manga',
    ReadingZone.audio => 'audio',
  };
}

/// 首页页签标签 → 阅读区；不是阅读区页签时回 null。
ReadingZone? readingZoneForHomeLabel(String? label) => switch (label) {
  '小说' => ReadingZone.novel,
  '漫画' => ReadingZone.comic,
  '听书' => ReadingZone.audio,
  _ => null,
};

/// 「多源合并（默认）」伪项在弹窗里的 id：不是任何真实站 id，
/// 弹窗点中它即表示回到合并态（清本区选择）。
const String readingZoneMergedSiteId = '__reading_zone_merged__';

/// 阅读候选行是不是成人源（纯函数，组表分组用）：核心阅读站
/// 认 [coreAdultReadingSiteIds] 登记集（源内成人标识判定，
/// 不是站名猜测）；登记行认自带 `extra['isAdult']`，其次站名
/// 🔞（与影视区分组 builtinVideoCategoryGroup 同序）。
/// 这只决定排版分组，不决定可见性：成人源在名单里照列，
/// 与影视区站表、换源名单同一条 MidnightGate 既有规则
/// （门恒开照列；网格消费端 DramaSiteGrid 自带门关拦截），
/// 不绕锁、不硬藏。
bool readingZoneEntryIsAdult(SourceEntry entry) {
  if (entry.extra['readingCore'] == true) {
    return coreAdultReadingSiteIds.contains(entry.id);
  }
  if (entry.extra['isAdult'] == true) return true;
  return MidnightGate.isAdultName(entry.name);
}

/// 阅读区首页选站弹窗的站表（纯函数，可单测）：第一项是
/// 「多源合并（默认）」伪项，其后是 [zoneSwitchCandidates]
/// 的本区全量候选——核心阅读站进内置区、登记行进导入区，
/// 按普通 / 成人分到本区两组。候选计数与页内换源名单同源：
/// 小说＝核心 14（成人 12）＋本区登记行，漫画＝核心 11
/// （成人 4）＋本区登记行，听书＝核心 13（成人 4）＋本区
/// 登记行。
List<SiteGridEntry> readingZoneSiteEntries(
  ReadingZone zone,
  List<SourceEntry> customEntries,
) {
  final candidates = zoneSwitchCandidates(
    customEntries,
    types: zone.switchTypes,
  );
  return [
    (
      id: readingZoneMergedSiteId,
      name: '多源合并（默认）',
      zone: SiteGridZone.builtin,
      group: zone.group,
    ),
    for (final entry in candidates)
      (
        id: entry.id,
        name: entry.name,
        zone: entry.extra['readingCore'] == true
            ? SiteGridZone.builtin
            : SiteGridZone.import,
        group: readingZoneEntryIsAdult(entry) ? zone.adultGroup : zone.group,
      ),
  ];
}

/// 保存过的区选择还作不作数（纯函数，可单测）：存的 id 还在
/// 本区候选名单里就留着；不在了（站被删 / 被关 / 串区）回
/// null（合并态），不留野 id。
String? resolveReadingZoneSiteId(
  String? saved,
  List<SourceEntry> customEntries,
  ReadingZone zone,
) {
  if (saved == null || saved.isEmpty) return null;
  final candidates = zoneSwitchCandidates(
    customEntries,
    types: zone.switchTypes,
  );
  return candidates.any((entry) => entry.id == saved) ? saved : null;
}

/// 读本区保存过的选站 id；没存过（合并态）回 null。
Future<String?> savedReadingZoneSiteId(ReadingZone zone) async {
  try {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getString(zone.preferenceKey);
    return (saved == null || saved.isEmpty) ? null : saved;
  } catch (_) {
    return null;
  }
}

/// 存本区选站 id；传 null 表示回到多源合并（清键）。
Future<void> saveReadingZoneSiteId(ReadingZone zone, String? siteId) async {
  try {
    final preferences = await SharedPreferences.getInstance();
    if (siteId == null || siteId.isEmpty) {
      await preferences.remove(zone.preferenceKey);
    } else {
      await preferences.setString(zone.preferenceKey, siteId);
    }
  } catch (_) {}
}
