import 'actress_adapter_models.dart' show AppFailure, Drama;
import 'actress_av18_source.dart' show av18NonVideoCtypes;
import 'actress_mjv_parse.dart';
import 'actress_models.dart' show avCodesMatch, normalizeAvCode;
import 'actress_online_parse.dart';
import 'actress_online_sources.dart';

/// MJV（mjv015.com 家族）演员库在线源：2026-11-30 用户拍板
/// 按 MJV 本站引擎新写（不是 MissAV 换域名——MissAV 的
/// /dmNNN/cn/ 端点在 MJV 全 404，两站不同站型已实证）。
///
/// 侦察结论（2026-11-30 本机实跑，证据在工地 recon/）：
/// - MJV 与 18AV 同模板同内容库：分类 `/zh/<key>_list`、
///   搜索 `/zh/chinese_search/all/词/页.html`（番号与
///   女优名都可搜：SSIS-123 出 3 条、河北彩花/三上悠亜/
///   波多野結衣各出 24 条）、详情 `/zh/类型_content/
///   号/番号.html` 内嵌 mvarr 加密 pid、取流走
///   /js/player/play.php（全链实证：真 m3u8、首分片 206）。
/// - 解析层不重造：列表/详情/解密/取档全部复用
///   actress_mjv_parse.dart（与片库 chaoliu.py 的 MJV 解析
///   逐字对齐、18AV 源已在用）。
/// - 年龄门：静态 Cookie `YES_Eighteen=IamOverEighteen
///   YearsOld` + 先访年龄确认页的回路（chaoliu.py 同款），
///   请求头口径与 chaoliu 实证通的取法一致（移动 UA +
///   Referer 站根）。
/// - **MJV 没有女优页**：全站导航、列表页、详情页逐项查
///   过，无女优索引/人物页（女优名只出现在详情 JSON-LD
///   关键词与标题里）。故名单合并段不接 MJV（见
///   actress_roster_sources 的 MissAV 段保留原样）。
/// - 域名家族轮换：mjv015（主）→ mjv011 → mjv008 →
///   mjv006 → mjv005，免翻墙序；单域名取数失败自动换下
///   一个，成功域名记为现行域名后续优先。
class MjvActressSource extends ActressOnlineSource {
  const MjvActressSource();

  @override
  String get id => 'mjv';

  @override
  String get label => 'MJV';

  @override
  String get site => mjvDomains[_activeDomainIndex];

  /// 替 MissAV 在线路区的槽位：MissAV 是懒查询（盾站），
  /// MJV 顶同一槽位、保持懒查询口径不变。
  @override
  bool get lazySearch => true;

  @override
  List<OnlineTabOption> get primaryTabs => kMjvTabs;

  @override
  List<OnlineTabOption> get secondaryTabs => const [];

  @override
  String get defaultPrimaryId => 'chinese';

  @override
  String get defaultSecondaryId => '';

  @override
  Map<String, String> get pageHeaders => mjvHeadersFor(site);

  /// 现行域名下标（家族轮换的记忆点）：取数成功即更新，
  /// 后续请求先打它。静态存活于进程内，源本体保持 const。
  static var _activeDomainIndex = 0;

  /// 测试用：把轮换记忆点复位到主域名。
  static void resetDomainRotation() => _activeDomainIndex = 0;

  /// 带家族轮换 + 年龄门回路的取数：从现行域名起逐个域名
  /// 试，某域名回年龄门页先访其年龄确认页再重试一次
  /// （chaoliu _mjv_fetch 同款）；回空文本按失败换域名；
  /// 全家族失败抛中文原因。成功回 (正文, 实际域名)。
  Future<(String, String)> _fetchRotating(
    ActressOnlineFetch fetch,
    String Function(String domain) urlFor,
  ) async {
    Object? lastError;
    for (var step = 0; step < mjvDomains.length; step++) {
      final index = (_activeDomainIndex + step) % mjvDomains.length;
      final domain = mjvDomains[index];
      try {
        var body = await fetch(urlFor(domain), mjvHeadersFor(domain));
        if (mjvLooksLikeAgeGate(body)) {
          // 年龄门回路：先访年龄确认页（种确认 Cookie 的
          // 服务器会话），再原址重试一次。
          try {
            await fetch(mjvAgeUrl(domain), mjvHeadersFor(domain));
          } catch (_) {
            // 确认页拉不到不挡重试本身。
          }
          body = await fetch(urlFor(domain), mjvHeadersFor(domain));
        }
        if (body.trim().isEmpty) {
          throw AppFailure('MJV 这个域名没有返回内容');
        }
        _activeDomainIndex = index;
        return (body, domain);
      } catch (error) {
        lastError = error;
      }
    }
    if (lastError is AppFailure) throw lastError;
    throw AppFailure('MJV 暂时取不到内容，点按重试');
  }

  @override
  Future<List<OnlineVideoCard>> fetchCards({
    required String primaryId,
    required String secondaryId,
    required String query,
    required int page,
    required ActressOnlineFetch fetch,
    ActressOnlinePostJsonFetch? postJsonFetch,
  }) async {
    final trimmed = query.trim();
    final (html, domain) = await _fetchRotating(
      fetch,
      (domain) => trimmed.isNotEmpty
          ? mjvSearchUrl(domain, trimmed, page)
          : mjvListUrl(
              domain,
              actressPickTab(primaryTabs, primaryId).value,
              page,
            ),
    );
    final parsed = parseMjvCards(html);
    if (parsed.isEmpty && html.contains('_content/')) {
      throw AppFailure('MJV 的页面结构变了，暂时解析不到内容');
    }
    return [
      for (final card in parsed)
        if (!av18NonVideoCtypes.contains(card.ctype))
          OnlineVideoCard(
            pageUrl: card.detailUrl(domain),
            title: card.title.isNotEmpty ? card.title : card.slug,
            cover: card.cover,
          ),
    ];
  }

  @override
  Future<ActressOnlinePlay> resolvePlay(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final path = Uri.tryParse(card.pageUrl)?.path ?? '';
    if (path.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    final (html, domain) = await _fetchRotating(fetch, (d) => '$d$path');
    final info = parseMjvDetailInfo(html);
    final pids = extractMjvPids(html);
    if (pids.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    var stream = '';
    for (final resolution in const [720, 1080]) {
      final text = await fetch(
        mjvPlayPhpUrl(domain, pids.first, resolution),
        mjvHeadersFor(domain),
      );
      stream = parsePlayPhpStream(text, preferSize: resolution);
      if (stream.isNotEmpty) break;
    }
    if (stream.isEmpty) {
      throw AppFailure('这个视频暂时取不到播放地址');
    }
    return ActressOnlinePlay(
      streamUrl: stream,
      headers: {'User-Agent': mjvUserAgent, 'Referer': '$domain/'},
      detail: OnlineDetailInfo(
        title: info.title.isNotEmpty ? info.title : card.title,
        poster: info.cover.isNotEmpty ? info.cover : card.cover,
      ),
    );
  }

  @override
  Future<OnlineDetailInfo?> fetchInfo(
    OnlineVideoCard card, {
    required ActressOnlineFetch fetch,
  }) async {
    final path = Uri.tryParse(card.pageUrl)?.path ?? '';
    if (path.isEmpty) return null;
    final (html, _) = await _fetchRotating(fetch, (d) => '$d$path');
    if (html.isEmpty) return null;
    final info = parseMjvDetailInfo(html);
    if (info.title.isEmpty && info.cover.isEmpty) return null;
    return OnlineDetailInfo(title: info.title, poster: info.cover);
  }
}

/// MJV 域名家族（免翻墙序，发布页 mm18vd.com 口径，
/// 2026-11-30 定版）：015 为主，其余轮换。
const mjvDomains = <String>[
  'https://mjv015.com',
  'https://mjv011.com',
  'https://mjv008.com',
  'https://mjv006.com',
  'https://mjv005.com',
];

/// MJV 请求 UA：与 chaoliu.py 实证通的移动 UA 一致。
const mjvUserAgent =
    'Mozilla/5.0 (Linux; Android 13; SM-G991B) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36';

/// MJV 年龄门 Cookie（chaoliu.py COOKIE 同值）。
const mjvAgeCookie = 'YES_Eighteen=IamOverEighteenYearsOld';

/// 某域名下的 MJV 请求头（列表/搜索/详情/取流共用）。
Map<String, String> mjvHeadersFor(String domain) => {
  'User-Agent': mjvUserAgent,
  'Referer': '$domain/',
  'Cookie': mjvAgeCookie,
};

/// 年龄确认页地址（年龄门回路用，chaoliu AGE_URL 同形）。
String mjvAgeUrl(String domain) =>
    '$domain/zh/chinese_IamOverEighteenYearsOld/19/index.html';

/// 是不是年龄门页（chaoliu _mjv_fetch 判据：短页 + 门标
/// 记）。详情/列表正文远长于 3000 字，不会误判。
bool mjvLooksLikeAgeGate(String text) =>
    text.length < 3000 &&
    (text.contains('同意(enter)') || text.contains('IamOverEighteenYearsOld'));

/// MJV 一级页签 = 站内视频大类（value 是列表地址里的分
/// 类基名 `/zh/<base>_list/all/<页>.html`；小说/图片系不
/// 进演员库，与 18AV 源同口径）。
const kMjvTabs = <OnlineTabOption>[
  OnlineTabOption(id: 'chinese', name: '中文字幕', value: 'chinese'),
  OnlineTabOption(id: 'censored', name: '有码', value: 'censored'),
  OnlineTabOption(id: 'uncensored', name: '无码', value: 'uncensored'),
  OnlineTabOption(id: 'amateurjav', name: '素人', value: 'amateurjav'),
  OnlineTabOption(
    id: 'reducing-mosaic',
    name: '无码破解',
    value: 'reducing-mosaic',
  ),
  OnlineTabOption(id: 'dt', name: '国产自拍', value: 'dt'),
];

String mjvSearchUrl(String domain, String query, int page) =>
    '$domain/zh/chinese_search/all/${Uri.encodeComponent(query)}/$page.html';

String mjvListUrl(String domain, String base, int page) =>
    '$domain/zh/${base}_list/all/$page.html';

String mjvPlayPhpUrl(String domain, String pid, int resolution) =>
    '$domain/js/player/play.php?numresolution=$resolution&lo=on&id=$pid';

/// MJV 卡命中判定（与 18AV 同口径）：详情地址尾段就是番
/// 号 slug，全归一后与目标番号等价才算找到。
bool mjvCardMatches(OnlineVideoCard card, String code) {
  if (normalizeAvCode(code).isEmpty) return false;
  final slug = card.pageUrl.split('/').last.replaceAll('.html', '');
  return avCodesMatch(slug, code);
}

/// MJV 在线卡（搜索结果形）→ Drama：坐标从详情地址拆
/// （`/<ctype>_content/<num>/<slug>.html`），与
/// [mjvDramaFromCard] 同一形态。
Drama mjvDramaFromOnlineCard(OnlineVideoCard card) {
  final segments = Uri.tryParse(card.pageUrl)?.pathSegments ?? const [];
  final file = segments.isEmpty ? '' : segments.last;
  final slug = file.replaceAll('.html', '');
  final num = segments.length >= 2 ? segments[segments.length - 2] : '';
  final ctype = segments.length >= 3
      ? segments[segments.length - 3].replaceAll('_content', '')
      : '';
  return mjvDramaFromCard(
    MjvCard(
      ctype: ctype,
      num: num,
      slug: slug,
      title: card.title,
      cover: card.cover,
    ),
  );
}

/// MJV 列表卡 → 合并视图 Drama（尾段/关联页共用）：id 用
/// chaoliu 同款三段坐标 `ctype#num#slug`、番号 slug 进
/// tags 首位（点卡按番号开统一作品详情，与 MissAV 尾段
/// 同一条落点）。
Drama mjvDramaFromCard(MjvCard card) {
  final id = '${card.ctype}#${card.num}#${card.slug}';
  return Drama(
    id: id,
    source: 'mjv',
    sourceId: id,
    title: card.title.isNotEmpty ? card.title : card.slug,
    cover: card.cover,
    tags: [card.slug],
  );
}

/// MissAV 分类 → MJV 取数目标的映射种类：
/// - [list]：站内大类列表 `/zh/<key>_list/all/<页>.html`；
/// - [sub]：子分类页 `/zh/<sub>/<页>.html`（无码厂商子页）；
/// - [news]：今日新作 `/zh/content_news/all/<日期>.html`
///   （只有一页）。
enum MjvCategoryTargetKind { list, sub, news }

/// 一个 MJV 取数目标：[value] 按种类分别是大类基名、子
/// 分类路径、news 时为空。
class MjvCategoryTarget {
  const MjvCategoryTarget(this.kind, this.value);

  final MjvCategoryTargetKind kind;
  final String value;

  /// 第 [page] 页地址（news 第 2 页起回空串＝没有下一页）。
  String urlFor(String domain, int page) {
    return switch (kind) {
      MjvCategoryTargetKind.list => mjvListUrl(domain, value, page),
      MjvCategoryTargetKind.sub =>
        '$domain/zh/${Uri.encodeFull(value)}/$page.html',
      MjvCategoryTargetKind.news =>
        page <= 1
            ? '$domain/zh/content_news/all/${_todayStamp()}.html'
            : '',
    };
  }

  static String _todayStamp() {
    final now = DateTime.now();
    final month = now.month.toString().padLeft(2, '0');
    final day = now.day.toString().padLeft(2, '0');
    return '${now.year}-$month-$day';
  }
}

/// MissAV 框架分类 → MJV 目标映射表（2026-11-30 侦察逐
/// 项对位，**只收语义真对得上的**，对不上的不进表、尾段
/// 继续走 MissAV，清单见文末注释）：
/// - 中文字幕 → chinese 大类（站内同名类）；
/// - 无码流出 → uncensored 大类（无码区本体）；
/// - 新作上市 → content_news 今日新作流；
/// - SIRO → amateurjav（MJV 素人区与框架给 SIRO 的别名
///   「素人」同名对位）；
/// - 无码厂商 12 类 → uncensored_makersr 子页逐个对位
///   （站内厂商子页清单与 MissAV 厂商类一一对应：
///   HEYZO/东京热/Caribbeancom/10musume/一本道/
///   顽皮4610/Gachinco/pacopacomama/人妻斩/顽皮0930/
///   Caribbeancompr/XXX-AV）。
const kMjvCategoryByMissavTid = <String, MjvCategoryTarget>{
  'chinese-subtitle': MjvCategoryTarget(MjvCategoryTargetKind.list, 'chinese'),
  'uncensored-leak': MjvCategoryTarget(MjvCategoryTargetKind.list, 'uncensored'),
  'release': MjvCategoryTarget(MjvCategoryTargetKind.news, ''),
  'siro': MjvCategoryTarget(MjvCategoryTargetKind.list, 'amateurjav'),
  'heyzo': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/17/HEYZO',
  ),
  'tokyohot': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/29/東京熱(Tokyo Hot)',
  ),
  'caribbeancom': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/30/カリビアンコム(Caribbeancom)',
  ),
  '10musume': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/31/天然むすめ(10musume)',
  ),
  '1pondo': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/32/一本道(1pondo)',
  ),
  'naughty4610': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/34/エッチな4610',
  ),
  'gachinco': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/35/ガチん娘！(Gachinco)',
  ),
  'pacopacomama': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/36/パコパコママ(pacopacomama)',
  ),
  'marriedslash': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/38/人妻斬り0930',
  ),
  'naughty0930': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/39/エッチな0930',
  ),
  'caribbeancompr': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/40/カリビアンコムPPV(Caribbeancompr)',
  ),
  'xxxav': MjvCategoryTarget(
    MjvCategoryTargetKind.sub,
    'uncensored_makersr/126/トリプルエックス (XXX-AV)',
  ),
};

/// 没进映射表的 MissAV 分类（尾段/下钻保持 MissAV 原样，
/// 逐项理由）：
/// - new（最近更新）：MJV 只有一个今日新作流、已对位
///   「新作上市」；全站滚动更新流 MJV 没有对应物；
/// - genres / makers（类型/发行商索引）：MJV 没有全站
///   索引页——题材子页只挂在中文字幕区下（chinese_
///   category 约 200 个）、厂商子页只挂在无码区下，与
///   框架索引的覆盖面不等价，硬接会让下钻语义变味；
/// - genres/VR：MJV 无 VR 分区；
/// - today-hot / weekly-hot / monthly-hot：MJV 无热度
///   榜（站内只有随机流，不是榜单）；
/// - luxu / gana / maan / scute / ara：素人系具体厂牌，
///   MJV 无这些厂牌的分栏（amateurjav 是素人总区、已对
///   位框架的素人别名 SIRO 一项，其余厂牌硬塞同区就是
///   五个分类出同一份列表）；
/// - fc2：MJV 无 FC2 分区（作品散在中文字幕/无码列表
///   里、没有 FC2 类目页）；
/// - madou / twav / furuke：MJV 无对应分区（dt 国产自
///   拍与麻豆传媒不是一回事，不硬凑）。
MjvCategoryTarget? mjvTargetForMissavTid(String tid) =>
    kMjvCategoryByMissavTid[tid];

/// 尾段取数（作品列表尾段/女优×分类关联页共用）：按
/// MissAV 分类 tid 取 MJV 对应目标第 [page] 页，返回
/// (作品, 是否还有下一页)。tid 没映射回 null（调用方走
/// MissAV 原路）；取数失败抛错（调用方决定回落 MissAV
/// 还是按段失败处理）。
Future<(List<Drama>, bool)?> fetchMjvTailDramas({
  required String missavTid,
  required int page,
  required ActressOnlineFetch fetch,
}) async {
  final target = mjvTargetForMissavTid(missavTid);
  if (target == null) return null;
  if (target.kind == MjvCategoryTargetKind.news && page > 1) {
    return (const <Drama>[], false);
  }
  const source = MjvActressSource();
  final (html, _) = await source._fetchRotating(
    fetch,
    (domain) => target.urlFor(domain, page),
  );
  final parsed = parseMjvCards(html);
  if (parsed.isEmpty && html.contains('_content/')) {
    throw AppFailure('MJV 的页面结构变了，暂时解析不到内容');
  }
  final dramas = [
    for (final card in parsed)
      if (!av18NonVideoCtypes.contains(card.ctype)) mjvDramaFromCard(card),
  ];
  return (dramas, dramas.isNotEmpty);
}
