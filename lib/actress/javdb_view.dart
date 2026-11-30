// JavDB 演员页与作品打开落点（2026-11-26 立、2026-11-28 改）：
// 原先这里还有一个挂在源切换条里的 JavDB 独立源视图（演员
// 列表 + 最新作品 + 搜索三页签）；2026-11-28 用户令「合并了
// JavDB 就不要再单独显示成一个站点」后整件撤下——JavDB 演
// 员名单改由女优库名单页内部合并呈现（actress_list_page），
// 本文件只剩 JavdbActorPage（合并名单里 JavDB 演员的落点，
// 页内继续做本地库作品合并）与两个打开作品的函数。
import 'dart:async';

import 'package:flutter/material.dart';

import '../app_page_route.dart';
import 'actress_adapter_repository.dart';
import 'actress_crosssite_probe.dart';
import '../detail_screen.dart';
import 'actress_adapter_store.dart';
import 'actress_adapter_models.dart';
import 'actress_av_style.dart';
import 'actress_avatar.dart';
import 'actress_database.dart';
import 'actress_film_library.dart';
import 'actress_json_fallback.dart';
import 'actress_models.dart';
import 'actress_online_detail.dart';
import 'javdb_actress_merge.dart';
import 'javdb_api.dart';
import 'javdb_image.dart';

export 'javdb_image.dart';

/// 打开一部 JavDB 作品：信息先进 DetailScreen（番号在，跨站
/// 探活 + 在线线路区自动按番号搜线路；本地库线路经详情页既
/// 有补线链并入）——播放走既定番号竞速模型，本源不造播放
/// 链。详情补充（演员/剧照/厂商）先尽力拉一次，拉不到不挡
/// 开页。
Future<void> openJavdbWork(
  BuildContext context, {
  required JavdbMovie movie,
  required AppRepository repository,
  required LocalStore store,
  JavdbApiClient? client,
}) async {
  JavdbMovieExtra extra = const JavdbMovieExtra();
  if (movie.id.isNotEmpty) {
    try {
      extra = await (client ?? JavdbApiClient())
          .movieExtra(movie.id)
          .timeout(const Duration(seconds: 6));
    } catch (_) {
      // 补充拉不到就只带列表信息开页，不挡。
    }
  }
  if (!context.mounted) return;
  // 海报：详情自带封面优先（列表卡可能只有小图/缺图），
  // 没有再用列表卡的 poster。
  final cover = extra.poster.isNotEmpty ? extra.poster : movie.poster;
  final drama = Drama(
    id: movie.number.isNotEmpty ? movie.number : movie.id,
    source: 'javdb',
    sourceId: movie.id,
    title: movie.title.isNotEmpty ? movie.title : movie.number,
    cover: cover,
    onlineDate: movie.releaseDate,
    tags: [if (movie.number.isNotEmpty) movie.number],
  );
  final detail = DramaDetail(
    drama,
    const [],
    backdrop: cover,
    // 剧照：v4 详情的预览图优先；详情没拉到时用列表信封
    // 自带的 preview_images（免登录真数据，2026-11-27 实测
    // latest 列表每条都带）——此前两路都没接，剧照区恒空。
    stills: extra.stills.isNotEmpty ? extra.stills : movie.previewImages,
    extraInfo: [
      if (movie.releaseDate.isNotEmpty) ('发行日期', movie.releaseDate),
      // 接口 duration 单位就是分钟，直接显示（旧实现误当
      // 秒除以 60，正片只剩「3 分钟」）。
      if (movie.durationMinutes > 0) ('长度', '${movie.durationMinutes} 分钟'),
      ...extra.extraInfo,
    ],
  );
  await Navigator.of(context).push(
    appPageRoute(
      settings: const RouteSettings(name: 'detail'),
      builder: (_) => DetailScreen(
        drama: drama,
        repository: repository,
        store: store,
        pan115Gateway: actressPan115GatewayOf(repository),
        initialDetail: detail,
      ),
    ),
  );
}

/// 打开一部本地库作品（合并演员页里本地库卡的落点，2026-11-28
/// 用户令）：点卡直接进这部作品的详情页（DetailScreen，与女优
/// 详情页点卡同一落点），不许再跳回演员作品列表——演员页只
/// 是陈列，作品卡就该开作品。库里有现成线路时照女优详情页
/// 口径带第一条线路进页即播；取不到线路时带番号进页，详情
/// 页自己的本地库反查＋在线线路区会按番号把线路补上。
Future<void> openLocalActressWork(
  BuildContext context, {
  required ActressWork work,
  required ActressDatabase database,
  required AppRepository repository,
  required LocalStore store,
}) async {
  DramaDetail? firstDetail;
  final service = FilmLibraryService(database: database);
  try {
    final entries = await service.entriesForCodes([work.codeKey]);
    for (final row in jsonEntriesForWorkCode(entries, work.codeKey)) {
      if (row.playable) {
        firstDetail = row.toDramaDetail();
        break;
      }
    }
  } catch (_) {
    // 取不到库内线路不挡开页（见方法头）。
  } finally {
    await service.close();
  }
  if (!context.mounted) return;
  if (firstDetail != null) {
    await Navigator.of(context).push(
      appPageRoute(
        settings: const RouteSettings(name: 'detail'),
        builder: (_) => DetailScreen(
          drama: firstDetail!.drama,
          repository: repository,
          store: store,
          pan115Gateway: actressPan115GatewayOf(repository),
          autoPlayOnOpen: true,
          autoPlayEpisodeIndex: 0,
          initialDetail: firstDetail,
        ),
      ),
    );
    return;
  }
  final drama = Drama(
    id: work.codeDisplay.isNotEmpty ? work.codeDisplay : work.codeKey,
    source: 'javdb',
    sourceId: '',
    title: work.displayTitle,
    cover: work.coverUrl,
    onlineDate: work.date,
    tags: [if (work.codeKey.isNotEmpty) work.codeKey],
  );
  final detail = DramaDetail(drama, const [], backdrop: work.coverUrl);
  await Navigator.of(context).push(
    appPageRoute(
      settings: const RouteSettings(name: 'detail'),
      builder: (_) => DetailScreen(
        drama: drama,
        repository: repository,
        store: store,
        pan115Gateway: actressPan115GatewayOf(repository),
        initialDetail: detail,
      ),
    ),
  );
}

/// 从一个目录形态的条目（站点目录/本地兜底给的 Drama）里
/// 提番号：先走详情页同款 extractAvId（标题/条目 id/源 id），
/// 再看标签第一位（nvku 目录与本地兜底都把番号放标签首位）。
/// 提不出返回 null——无番号的普通影视不走作品形态。
String? actressCodeOfDrama(Drama drama) {
  final avId = extractAvId(
    title: drama.title,
    id: drama.id,
    sourceId: drama.sourceId,
  );
  if (avId != null && avId.isNotEmpty) return avId;
  for (final tag in drama.tags) {
    final key = actressCodeQueryKey(tag);
    if (key != null) return tag.trim();
  }
  return null;
}

/// 这个条目是不是演员库语境的作品（女优库在线站 nvku /
/// JavDB 信息源）：是且能提出番号，才许改走作品形态详情，
/// 其余站内普通影视一律照旧（2026-11-29 统一详情页令的
/// 守卫：只收编演员库的站源形态，不误伤片库普通影视）。
bool isActressWorkDrama(Drama drama) {
  if (drama.source != 'nvku' && drama.source != 'javdb') return false;
  return actressCodeOfDrama(drama) != null;
}

/// 把目录形态的作品条目改走作品形态详情（与演员页本地卡
/// 同一条路 [openLocalActressWork]）：演员库首页网格、女优
/// 页签站点作品流、历史里演员库作品的点开都走这里——进统
/// 一 DetailScreen 并带作品身份，JavDB 三页签、数据库线
/// 路、自动接入搜线（含线路缓存）才都生效。提不出番号回
/// false，调用方走原路（站点形态），不许把无番号条目硬
/// 塞进作品形态。
/// JavDB 作品在合并视图里的来源标识（Drama.source / id 前缀）。
const javdbSourceId = 'javdb';

/// JavDB 作品 → 合并列表卡（Drama）：番号放 tags（点卡走
/// [openActressWorkDrama] 按番号开统一作品详情，与本地卡同
/// 一条路）；封面取大图优先（poster 口径与 JavdbMovie 一致）。
Drama javdbMovieToDrama(JavdbMovie movie) {
  return Drama(
    id: '$javdbSourceId:${movie.id}',
    source: javdbSourceId,
    sourceId: '$javdbSourceId:${movie.id}',
    title: movie.title.isNotEmpty ? movie.title : movie.number,
    cover: movie.poster,
    onlineDate: movie.releaseDate,
    tags: [if (movie.number.isNotEmpty) movie.number],
  );
}

Future<bool> openActressWorkDrama(
  BuildContext context, {
  required Drama drama,
  required ActressDatabase database,
  required AppRepository repository,
  required LocalStore store,
}) async {
  final code = actressCodeOfDrama(drama);
  if (code == null || code.isEmpty) return false;
  final work = ActressWork(
    personId: 0,
    codeKey: normalizeAvCode(code),
    titleKey: '',
    codeDisplay: code,
    title: drama.title,
    date: drama.onlineDate,
    coverUrl: drama.cover,
  );
  await openLocalActressWork(
    context,
    work: work,
    database: database,
    repository: repository,
    store: store,
  );
  return true;
}

/// JavDB 演员页：大头像 + 名字 + 作品网格（版式同女优详情）。
/// 传了本地库（database）时按归一化名字匹配本地库女优，作品
/// 列表合并：本地库作品在前、JavDB 作品按归一番号去重后补
/// 在后面（2026-11-27 问题 2 合并令）；合并后一张脸
/// （2026-11-29 用户令）：卡片不带来源角标、部数只报合并
/// 总数，不再分家展示。
class JavdbActorPage extends StatefulWidget {
  const JavdbActorPage({
    super.key,
    required this.actor,
    this.client,
    this.repository,
    this.store,
    this.database,
  });

  final JavdbActor actor;
  final JavdbApiClient? client;
  final AppRepository? repository;
  final LocalStore? store;
  final ActressDatabase? database;

  @override
  State<JavdbActorPage> createState() => _JavdbActorPageState();
}

class _JavdbActorPageState extends State<JavdbActorPage> {
  late final JavdbApiClient _client = widget.client ?? JavdbApiClient();
  List<JavdbMovie> _movies = const [];
  bool _loading = true;
  String _error = '';

  /// 本地库同名女优的作品（合并用）；没匹配上时为空。
  List<ActressWork> _localWorks = const [];

  /// 合并后的 JavDB 侧作品：与本地库同番号的剔除（只留本地
  /// 库那条，播放优先本地库线路）。
  List<JavdbMovie> get _mergedMovies => javdbMoviesNotInLocal(
    _movies,
    _localWorks.map((work) => work.codeKey),
  );

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final rows = await _client.actorMovies(widget.actor.id);
      if (!mounted) return;
      setState(() {
        _movies = rows;
        _loading = false;
      });
      unawaited(_loadLocalMerge());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is AppFailure ? error.message : '作品暂时拉不到，请稍后再试';
      });
    }
  }

  /// 本地库合并：按归一化名字找同名女优，拉她的全部本地作品。
  /// 查不到/查失败就保持纯 JavDB 列表，不堵页面。
  Future<void> _loadLocalMerge() async {
    final db = widget.database;
    if (db == null) return;
    try {
      final person = await findLocalActressByName(db, widget.actor.name);
      if (person == null || !mounted) return;
      final total = await db.countWorks(person.localId);
      final works = total <= 0
          ? const <ActressWork>[]
          : await db.worksForPerson(
              person.localId,
              offset: 0,
              limit: total.clamp(1, 3000),
            );
      if (!mounted) return;
      setState(() {
        _localWorks = works;
      });
    } catch (_) {
      // 本地库合并失败不影响 JavDB 作品本身。
    }
  }

  /// 点本地库作品卡：直接打开这部作品的详情页（2026-11-28
  /// 用户令）。旧实现是不管点哪张卡都跳本地女优页（又一份同
  /// 演员作品列表），用户实报「这不是重叠了吗」——演员页只
  /// 陈列，作品卡的落点就是作品本身。
  void _openLocalWork(ActressWork work) {
    final repository = widget.repository;
    final store = widget.store;
    final db = widget.database;
    if (repository == null || store == null || db == null) return;
    unawaited(
      openLocalActressWork(
        context,
        work: work,
        database: db,
        repository: repository,
        store: store,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final actor = widget.actor;
    return Scaffold(
      backgroundColor: AvStyle.bg,
      appBar: AppBar(
        backgroundColor: AvStyle.bg,
        foregroundColor: AvStyle.text,
        elevation: 0,
        title: Text(
          actor.name,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 17),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
            child: Row(
              children: [
                ClipOval(
                  child: SizedBox(
                    width: 104,
                    height: 104,
                    // 头像走共用多地址入口（2026-11-29）：
                    // 本家地址死了按名换潮流同人头像。
                    child: ActressAvatarImage(
                      name: actor.name,
                      candidates: [actor.avatarUrl],
                      placeholder: Container(
                        color: const Color(0xFFF0EDE9),
                        alignment: Alignment.center,
                        child: const Icon(
                          Icons.image_outlined,
                          color: AvStyle.dim,
                          size: 22,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        actor.name,
                        style: const TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: AvStyle.text,
                        ),
                      ),
                      const SizedBox(height: 6),
                      // 部数只认实际合并到的总数（本地库实际
                      // 作品数 + 去重后 JavDB 实际条数），不用
                      // 站方声称数字；合并后一张脸（2026-11-29
                      // 用户令），不再分家报数。
                      Text(
                        _loading
                            ? '作品加载中…'
                            : '共 ${_localWorks.length + _mergedMovies.length} 部',
                        style: const TextStyle(
                          color: AvStyle.dim,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Text(
              '她的作品',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AvStyle.text,
              ),
            ),
          ),
          Expanded(child: _worksBody()),
        ],
      ),
    );
  }

  Widget _worksBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error, style: const TextStyle(color: AvStyle.dim)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: _load, child: const Text('重试')),
          ],
        ),
      );
    }
    final movies = _mergedMovies;
    final total = _localWorks.length + movies.length;
    if (total == 0) {
      return const Center(
        child: Text('没有拿到作品数据', style: TextStyle(color: AvStyle.dim)),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 16),
      gridDelegate: avWorkGridDelegate,
      itemCount: total,
      itemBuilder: (context, index) {
        // 本地库作品在前（合并口径：本地优先），点卡直接开这
        // 部作品的详情页（不再跳演员页）。合并后一张脸
        // （2026-11-29 用户令）：卡片不带来源角标。
        if (index < _localWorks.length) {
          final work = _localWorks[index];
          return AvWorkCard(
            cover: work.coverUrl,
            title: work.displayTitle,
            code: work.codeDisplay.isNotEmpty ? work.codeDisplay : work.codeKey,
            date: work.date,
            onTap: () => _openLocalWork(work),
          );
        }
        final movie = movies[index - _localWorks.length];
        return InkWell(
          onTap: () {
            final repository = widget.repository;
            final store = widget.store;
            if (repository == null || store == null) return;
            openJavdbWork(
              context,
              movie: movie,
              client: _client,
              repository: repository,
              store: store,
            );
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AspectRatio(
                aspectRatio: 3 / 4,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox.expand(
                          child: JavdbImage(url: movie.poster),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 5),
              Text(
                movie.title.isNotEmpty ? movie.title : movie.number,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AvStyle.text,
                ),
              ),
              Text(
                movie.number,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AvStyle.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (movie.releaseDate.isNotEmpty)
                Text(
                  movie.releaseDate,
                  style: const TextStyle(color: AvStyle.dim, fontSize: 11),
                ),
            ],
          ),
        );
      },
    );
  }
}
