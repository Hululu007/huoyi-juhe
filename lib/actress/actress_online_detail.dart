import '../cloud_drive/cloud_115_offline.dart';
import 'actress_adapter_repository.dart';
import 'actress_crosssite_probe.dart';
import 'actress_adapter_models.dart';
import 'actress_models.dart';
import 'actress_online_parse.dart';
import 'actress_online_sources.dart';
import 'javdb_api.dart';

/// 演员库各入口共用：从仓库取 115 网关（只有生产仓库
/// NativeRepository 有；测试假仓库回 null，115 区/竞速 115
/// 路不出现，其余行为不变）。
Pan115Gateway? actressPan115GatewayOf(AppRepository repository) =>
    repository is NativeRepository
    ? repository.actressPan115Gateway()
    : null;

/// 在线源一张卡 + 已取流结果 → 可直接进详情页/播放器的详情。
/// 在线视图点卡、详情页在线线路区、女优详情页竞速三处共用同
/// 一份构造，保证三条入口的详情口径一致：
/// - 剧照只用详情页自带的（detail.stills），不拿封面冒充；
/// - 信息行只带页里真有的字段（发行日期/长度/制作商）；
/// - 播放集是 direct 直链 + 播放请求头（经 playback_loader
///   的 direct 分支透传给播放器）。
({Drama drama, DramaDetail detail}) actressOnlinePlayDetail({
  required ActressOnlineSource source,
  required OnlineVideoCard card,
  required ActressOnlinePlay play,
}) {
  final info = play.detail;
  final title = info.title.isNotEmpty ? info.title : card.title;
  final poster = info.poster.isNotEmpty ? info.poster : card.cover;
  final drama = Drama(
    id: card.pageUrl,
    source: source.id,
    sourceId: card.pageUrl,
    title: title,
    cover: poster,
    onlineDate: info.date,
    category: info.maker,
    tags: [
      if (source.id == 'av123') av123CodeOf(card.pageUrl),
      ...info.actresses,
    ],
  );
  final detail = DramaDetail(
    drama,
    [
      Episode({
        'id': play.streamUrl,
        'title': '正片',
        'direct': true,
        'headers': play.headers,
      }, 1),
    ],
    backdrop: poster,
    stills: info.stills,
    tags: [for (final tag in info.tags) DetailTag(id: tag, name: tag)],
    extraInfo: [
      if (info.date.isNotEmpty) ('发行日期', info.date),
      if (info.duration.isNotEmpty) ('长度', info.duration),
      if (info.maker.isNotEmpty) ('制作商', info.maker),
    ],
  );
  return (drama: drama, detail: detail);
}

/// 番号归一化（去分隔符、大写）：123AV/PH 搜索命中判定用。
/// 空番号不参与匹配（返回空串，调用方按未找到处理）。
String actressCodeKey(String code) =>
    code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// 一张在线卡是否就是这部片：
/// - 123AV：详情页地址里的番号与目标番号归一化后相等；
/// - PH：没有番号体系，只认标题里带目标番号（归一化后包含），
///   对不上不算找到——不拿别的片充数（2026-11-26 用户令）。
bool actressOnlineCardMatches({
  required ActressOnlineSource source,
  required OnlineVideoCard card,
  required String code,
}) {
  if (canonicalAvCodeKey(code).isEmpty) return false;
  if (source.id == 'av123') {
    // 序号前缀兼容（2026-11-29）：相等判定改等价键集合交集，
    // 带前缀/正番号两种写法互认（jable 同）。
    return avCodeKeysOverlap(av123CodeOf(card.pageUrl), code);
  }
  if (source.id == 'av01') {
    // AV01：slug 命中番号（相等或带 '-' 后缀，Av01Parser
    // 的 isAv01CandidateMatch 口径）。
    return av01CandidateMatches(code, av01SlugOf(card.pageUrl));
  }
  if (source.id == 'jable') {
    return avCodeKeysOverlap(jableSlugOf(card.pageUrl), code);
  }
  // PH 等无番号体系：标题里提出番号与目标等价即认；提不出时
  // 回落旧包含判定。
  final hitCode = extractAvId(title: card.title);
  if (hitCode != null) return avCodeKeysOverlap(hitCode, code);
  return actressCodeKey(card.title).contains(actressCodeKey(code));
}

/// 剧照补图（2026-11-26）：详情自带剧照为空时，按番号去
/// JavDB 接口补预览图——本地库没有剧照数据、在线解析也拿
/// 不到剧照时剧照区只能靠这一路。口径：
/// - 已有剧照原样返回、不发请求（页面自带剧照优先，JavDB
///   只补空缺不覆盖）；
/// - 先按番号搜索，搜索结果里番号等价（等价键集合有交集，
///   含序号前缀形与正番号互认）才认（近似番号不算，不拿别片
///   的图冒充），再取那部的详情补充（movieExtra）里的预览
///   图；原形搜不到且番号带序号前缀时，用正番号形重试一次；
/// - 搜索与详情各一份超时（与 JavDB 入口开页的补充拉取同
///   口径，默认 6 秒）；搜不到、对不上、拉不到、超时，一律
///   原样返回（保持空），不抛错——补图永远不挡开页。
Future<List<String>> actressJavdbStillsSupplement({
  required List<String> current,
  required String code,
  required JavdbApiClient client,
  Duration timeout = const Duration(seconds: 6),
}) async {
  if (current.isNotEmpty) return current;
  if (canonicalAvCodeKey(code).isEmpty) return current;
  try {
    JavdbMovie? pick(List<JavdbMovie> results) {
      for (final movie in results) {
        // 序号前缀兼容（2026-11-29）：命中校验用等价键集合交集，
        // 不再要求裸键全等。
        if (movie.id.isNotEmpty && avCodeKeysOverlap(movie.number, code)) {
          return movie;
        }
      }
      return null;
    }

    var hit = pick(await client.searchMovies(code).timeout(timeout));
    if (hit == null) {
      // 序号前缀补搜：带前缀的番号在 JavDB 按正番号建索引、原形
      // 搜不到时用正番号形重试一次；只在首搜落空时触发。
      final bare = avCodeBareForm(code);
      if (bare != null) {
        hit = pick(await client.searchMovies(bare).timeout(timeout));
      }
    }
    if (hit == null) return current;
    final extra = await client.movieExtra(hit.id).timeout(timeout);
    if (extra.stills.isEmpty) return current;
    return extra.stills;
  } catch (_) {
    return current;
  }
}
