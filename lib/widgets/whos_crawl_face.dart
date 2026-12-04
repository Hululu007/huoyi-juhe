import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_storage_access.dart';
import '../actress/crawl_site.dart';
import '../actress/import_job_service.dart';
import '../actress/maccms_crawl_service.dart';
import '../actress/whos_crawl.dart';
import '../actress/whos_crawl_service.dart';
import '../actress/whos_json_index.dart';
import '../services/public_folder.dart';

/// whos 一键爬取的 XP 窗口（2026-12-03 用户定版）：点入口
/// 直接弹这个窗口，不另做设置页。窗口内上下两区——上面设
/// 置区（模式/勾选/页数/女优/保存路径，持久化、打开就是
/// 上次的样子），下面白底黑字日志框（一行一条、自动滚到
/// 底）；进度（绿色分段条 + 页数百分比 + 剩余时间）在设置
/// 区与日志框之间。爬取中设置区置灰锁定，停下解锁。
///
/// 任务本体走 [ImportJobService]（与数据库导入/市场导入
/// 同一台后台任务机），窗口只是订阅面：最小化缩成悬浮小
/// 条、任务照跑，点开还原（在爬回进度/日志，没在爬回设置
/// 区）。与「数据库市场导入」批的 DbMarketImportFace 是同
/// 一套「最小化状态 + 对话窗 + 小条」面模式，两批各管各的
/// 任务、靠 ImportJobState.sourceName 认领，壳层挂载点在
/// main.dart 同一 Stack 里（合并时注意同处增行）。
class WhosCrawlFace {
  WhosCrawlFace._();

  /// 进度面是否处于最小化（小条）形态。
  static final ValueNotifier<bool> minimized = ValueNotifier<bool>(false);
}

Future<void> showWhosCrawlWindow(BuildContext context) {
  WhosCrawlFace.minimized.value = false;
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const WhosCrawlDialog(),
  );
}

bool _isWhosJob(ImportJobState state) => state.sourceName == whosCrawlJobName;

/// XP 绿色分段进度条（照 XP 复制窗：绿块分段、按分数填）。
class _XpProgressBar extends StatelessWidget {
  const _XpProgressBar({required this.fraction});

  final double fraction;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 16,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFF7F7F7F)),
        borderRadius: BorderRadius.circular(2),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(1),
        child: CustomPaint(
          painter: _XpSegmentsPainter(fraction.clamp(0, 1)),
          child: const SizedBox.expand(),
        ),
      ),
    );
  }
}

class _XpSegmentsPainter extends CustomPainter {
  _XpSegmentsPainter(this.fraction);

  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    const segmentWidth = 10.0;
    const gap = 2.0;
    final filledWidth = size.width * fraction;
    final paint = Paint()..color = const Color(0xFF35C759);
    var x = 1.0;
    while (x < filledWidth) {
      final w = (filledWidth - x).clamp(0, segmentWidth);
      canvas.drawRect(
        Rect.fromLTWH(x, 1.5, w.toDouble(), size.height - 3),
        paint,
      );
      x += segmentWidth + gap;
    }
  }

  @override
  bool shouldRepaint(_XpSegmentsPainter old) => old.fraction != fraction;
}

/// 文件图标飘向地球的动画（XP 复制窗同款意象，鸿蒙线
/// 2026-12-02 定版动画口径）：小文件图标从左飘到地球处消
/// 失、循环。
class _XpCopyAnimation extends StatefulWidget {
  const _XpCopyAnimation();

  @override
  State<_XpCopyAnimation> createState() => _XpCopyAnimationState();
}

class _XpCopyAnimationState extends State<_XpCopyAnimation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 28,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value;
          return Stack(
            children: [
              const Align(
                alignment: Alignment.centerRight,
                child: Icon(Icons.public, size: 24, color: Color(0xFF0058E6)),
              ),
              Align(
                alignment: Alignment(-1 + 1.85 * t, 0),
                child: Opacity(
                  opacity: t > 0.92 ? (1 - (t - 0.92) / 0.08) : 1,
                  child: const Icon(
                    Icons.description,
                    size: 18,
                    color: Color(0xFF404040),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class WhosCrawlDialog extends StatefulWidget {
  const WhosCrawlDialog({super.key});

  @override
  State<WhosCrawlDialog> createState() => _WhosCrawlDialogState();
}

class _WhosCrawlDialogState extends State<WhosCrawlDialog> {
  WhosCrawlSettings _settings = const WhosCrawlSettings();
  var _loaded = false;
  String? _formError;
  String _effectiveDir = '';

  // 苹果CMS 站的分类清单（打开窗口/切站时现拉，拉到后存
  // 一份在本地、下次先显缓存再刷新）。
  List<MaccmsCategory>? _siteCats;
  String? _siteCatsError;
  var _siteCatsLoading = false;

  final _actressController = TextEditingController();
  final _videoStartController = TextEditingController();
  final _videoLimitController = TextEditingController();
  final _indexStartController = TextEditingController();
  final _indexLimitController = TextEditingController();
  final _actressPageLimitController = TextEditingController();
  final _frameLimitController = TextEditingController();
  final _topicLimitController = TextEditingController();
  final _logScrollController = ScrollController();

  // 剩余时间估算：采样（时刻, 分数），速率够稳才显示。
  final List<({DateTime at, double fraction})> _etaSamples = [];
  String _etaText = '';

  @override
  void initState() {
    super.initState();
    WhosCrawlLogBus.lines.addListener(_scrollLogToBottom);
    _loadSettings();
  }

  @override
  void dispose() {
    WhosCrawlLogBus.lines.removeListener(_scrollLogToBottom);
    for (final c in [
      _actressController,
      _videoStartController,
      _videoLimitController,
      _indexStartController,
      _indexLimitController,
      _actressPageLimitController,
      _frameLimitController,
      _topicLimitController,
      _logScrollController,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _scrollLogToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_logScrollController.hasClients) return;
      _logScrollController.jumpTo(
        _logScrollController.position.maxScrollExtent,
      );
    });
  }

  Future<void> _loadSettings() async {
    final settings = await WhosCrawlSettingsStore.load();
    final dir = await WhosCrawlSettingsStore.effectiveSaveDir(settings);
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _effectiveDir = dir;
      _loaded = true;
      _actressController.text = settings.actressName;
      _videoStartController.text = '${settings.videoStartPage}';
      _videoLimitController.text = settings.videoPageLimit == 0
          ? ''
          : '${settings.videoPageLimit}';
      _indexStartController.text = '${settings.actressIndexStartPage}';
      _indexLimitController.text = settings.actressIndexPageLimit == 0
          ? ''
          : '${settings.actressIndexPageLimit}';
      _actressPageLimitController.text = settings.actressPageLimit == 0
          ? ''
          : '${settings.actressPageLimit}';
      _frameLimitController.text = settings.framePageLimit == 0
          ? ''
          : '${settings.framePageLimit}';
      _topicLimitController.text = settings.topicPageLimit == 0
          ? ''
          : '${settings.topicPageLimit}';
    });
    _refreshSiteCats();
  }

  CrawlSiteEntry get _site =>
      crawlSiteById(_settings.siteId) ?? crawlSiteCatalog.first;

  bool get _isMaccms => _site.kind == CrawlSiteKind.maccms;

  /// 苹果CMS 站分类：先显本地缓存、再现拉刷新；拉不到把
  /// 中文原因摆在分类区（开始爬时跑批器还会再拉一次）。
  Future<void> _refreshSiteCats() async {
    if (!_isMaccms) {
      _siteCats = null;
      _siteCatsError = null;
      return;
    }
    final siteId = _settings.siteId;
    final cached = await _loadCachedSiteCats(siteId);
    if (!mounted || _settings.siteId != siteId) return;
    if (cached != null) setState(() => _siteCats = cached);
    setState(() {
      _siteCatsLoading = true;
      _siteCatsError = null;
    });
    final fetcher = HttpMaccmsFetcher().call;
    final apiBase = await probeMaccmsApi(fetcher, _site.baseUrl);
    if (!mounted || _settings.siteId != siteId) return;
    if (apiBase == null) {
      setState(() {
        _siteCatsLoading = false;
        _siteCatsError = '这个站的分类暂时没拉到（网络问题或没探到标准接口），开始爬时会自动再拉';
      });
      return;
    }
    final reply = decodeMaccmsReply(await fetcher('$apiBase?ac=list&pg=1'));
    if (!mounted || _settings.siteId != siteId) return;
    final cats = reply == null
        ? const <MaccmsCategory>[]
        : parseMaccmsCategories(reply);
    setState(() {
      _siteCatsLoading = false;
      _siteCats = cats;
      _siteCatsError = cats.isEmpty ? '这个站没回分类清单' : null;
    });
    if (cats.isNotEmpty) await _saveCachedSiteCats(siteId, cats);
  }

  static const _siteCatsCacheKey = 'crawl_site_cats_v1';

  Future<List<MaccmsCategory>?> _loadCachedSiteCats(String siteId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_siteCatsCacheKey);
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final list = decoded[siteId];
      if (list is! List) return null;
      return [
        for (final item in list)
          if (item is Map)
            MaccmsCategory.fromJson(item.map((k, v) => MapEntry('$k', v))),
      ];
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveCachedSiteCats(
    String siteId,
    List<MaccmsCategory> cats,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_siteCatsCacheKey);
      final map = <String, Object?>{};
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((k, v) => map['$k'] = v);
        }
      }
      map[siteId] = [for (final cat in cats) cat.toJson()];
      await prefs.setString(_siteCatsCacheKey, jsonEncode(map));
    } catch (_) {}
  }

  /// 选站（拉选窗口点选）：站点持久化随设置存；切站后分
  /// 类勾选清零（回到「全部类别」）、按女优模式只对 whos
  /// 存在、选了影视站自动退回整站全量。
  Future<void> _pickSite() async {
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => _SitePicker(currentSiteId: _settings.siteId),
    );
    if (picked == null || picked == _settings.siteId || !mounted) return;
    setState(() {
      _settings = _settings.copyWith(
        siteId: picked,
        siteCats: const {},
        mode:
            _settings.mode == WhosCrawlMode.actress &&
                crawlSiteById(picked)?.kind != CrawlSiteKind.whos
            ? WhosCrawlMode.full
            : _settings.mode,
      );
      _formError = null;
      _siteCats = null;
      _siteCatsError = null;
    });
    await WhosCrawlSettingsStore.save(_collectSettings());
    _refreshSiteCats();
  }

  int _intOf(TextEditingController c, {required int fallback}) {
    final value = int.tryParse(c.text.trim());
    if (value == null || value < 0) return fallback;
    return value;
  }

  WhosCrawlSettings _collectSettings() {
    return _settings.copyWith(
      actressName: _actressController.text.trim(),
      videoStartPage: _intOf(_videoStartController, fallback: 1),
      videoPageLimit: _intOf(_videoLimitController, fallback: 0),
      actressIndexStartPage: _intOf(_indexStartController, fallback: 1),
      actressIndexPageLimit: _intOf(_indexLimitController, fallback: 0),
      actressPageLimit: _intOf(_actressPageLimitController, fallback: 0),
      framePageLimit: _intOf(_frameLimitController, fallback: 0),
      topicPageLimit: _intOf(_topicLimitController, fallback: 0),
    );
  }

  Future<void> _pickSaveDir() async {
    final picked = await ActressStorageAccess.instance.pickTree();
    if (!mounted) return;
    if (picked == null) return;
    final uri = '${picked['uri'] ?? ''}';
    // SAF 树 URI → 文件系统路径：只认主存储（primary:），
    // 其余（SD 卡/其他提供方）给中文提示让用户手填路径。
    final path = await _pathFromTreeUri(uri);
    if (path == null) {
      setState(() {
        _formError = '这个文件夹没法换算成保存路径，请在下面输入框里直接填文件夹路径';
      });
      return;
    }
    setState(() {
      _settings = _settings.copyWith(saveDir: path);
      _effectiveDir = path;
      _formError = null;
    });
    await WhosCrawlSettingsStore.save(_collectSettings());
  }

  Future<String?> _pathFromTreeUri(String uri) async {
    final decoded = Uri.decodeFull(uri);
    final marker = '/tree/';
    final at = decoded.indexOf(marker);
    if (at < 0) return null;
    final docId = decoded.substring(at + marker.length);
    if (!docId.startsWith('primary:')) return null;
    final rel = docId.substring('primary:'.length);
    final root = await PublicFolder.publicRoot();
    return rel.isEmpty ? root : '$root/$rel';
  }

  Future<void> _editSaveDirManually() async {
    final controller = TextEditingController(text: _effectiveDir);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('保存路径'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: '文件夹的完整路径'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text.trim()),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result == null || result.isEmpty || !mounted) return;
    setState(() {
      _settings = _settings.copyWith(saveDir: result);
      _effectiveDir = result;
      _formError = null;
    });
    await WhosCrawlSettingsStore.save(_collectSettings());
  }

  Future<void> _start() async {
    final settings = _collectSettings();
    if (!_isMaccms &&
        settings.mode == WhosCrawlMode.actress &&
        settings.actressName.trim().isEmpty) {
      setState(() => _formError = '按女优爬要先填女优名，或从演员索引里选一位');
      return;
    }
    await WhosCrawlSettingsStore.save(settings);
    final dir = await WhosCrawlSettingsStore.effectiveSaveDir(settings);
    final problem = await validateWhosSaveDir(dir);
    if (!mounted) return;
    if (problem != null) {
      // 路径验不过不启动，原因摆在窗口里（用户 22:27 口径）。
      setState(() {
        _formError = problem;
        _effectiveDir = dir;
      });
      return;
    }
    setState(() {
      _formError = null;
      _effectiveDir = dir;
      _etaSamples.clear();
      _etaText = '';
    });
    final started = await startSiteCrawlJob(settings: settings);
    if (!mounted) return;
    if (!started) {
      setState(() => _formError = '已有导入或爬取任务在跑，等它完了再开始');
    }
  }

  void _updateEta(WhosCrawlRunStatus status) {
    if (status.fraction <= 0 || status.fraction >= 1) return;
    final now = DateTime.now();
    if (_etaSamples.isNotEmpty &&
        now.difference(_etaSamples.last.at) < const Duration(seconds: 2)) {
      return;
    }
    _etaSamples.add((at: now, fraction: status.fraction));
    if (_etaSamples.length > 8) _etaSamples.removeAt(0);
    if (_etaSamples.length < 2) return;
    final first = _etaSamples.first;
    final last = _etaSamples.last;
    final seconds = last.at.difference(first.at).inMilliseconds / 1000;
    final delta = last.fraction - first.fraction;
    if (seconds < 5 || delta <= 0) return;
    final remainSeconds = (1 - last.fraction) / (delta / seconds);
    if (remainSeconds.isNaN || remainSeconds.isInfinite) return;
    final minutes = (remainSeconds / 60).ceil();
    _etaText = minutes >= 60
        ? '预计还要约 ${minutes ~/ 60} 小时 ${minutes % 60} 分钟'
        : '预计还要约 $minutes 分钟';
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      key: const ValueKey('whos-crawl-dialog'),
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFFECE9D8),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF0831D9), width: 1.5),
          boxShadow: const [
            BoxShadow(
              color: Colors.black45,
              blurRadius: 18,
              offset: Offset(2, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _titleBar(context),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                child: ValueListenableBuilder<ImportJobState>(
                  valueListenable: ImportJobService.instance.state,
                  builder: (context, jobState, _) {
                    final running = jobState.running && _isWhosJob(jobState);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _settingsArea(running),
                        const SizedBox(height: 10),
                        _progressArea(jobState, running),
                        const SizedBox(height: 8),
                        _logBox(),
                        const SizedBox(height: 10),
                        _buttonRow(jobState, running),
                      ],
                    );
                  },
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _titleBar(BuildContext context) {
    return Container(
      height: 34,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0058E6), Color(0xFF3A93FF), Color(0xFF0058E6)],
          stops: [0, 0.5, 1],
        ),
      ),
      child: Row(
        children: [
          const SizedBox(width: 10),
          const Icon(Icons.cloud_download, size: 16, color: Colors.white),
          const SizedBox(width: 6),
          const Expanded(
            child: Text(
              '一键爬取',
              style: TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          _windowButton(
            label: '—',
            onTap: () {
              WhosCrawlFace.minimized.value = true;
              Navigator.of(context).pop();
            },
          ),
          const SizedBox(width: 4),
          _windowButton(
            label: '✕',
            onTap: () => Navigator.of(context).pop(),
            closeStyle: true,
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }

  Widget _windowButton({
    required String label,
    required VoidCallback onTap,
    bool closeStyle = false,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        width: 22,
        height: 20,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: closeStyle ? const Color(0xFFE81123) : const Color(0xFF2B5FD9),
          border: Border.all(color: Colors.white70),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          label,
          style: const TextStyle(color: Colors.white, fontSize: 11, height: 1),
        ),
      ),
    );
  }

  // ---------- 设置区（爬取中置灰锁定） ----------

  Widget _settingsArea(bool running) {
    return Opacity(
      opacity: running ? 0.55 : 1,
      child: IgnorePointer(
        ignoring: running,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _siteRow(),
            const SizedBox(height: 6),
            Row(
              children: [
                _modeOption(WhosCrawlMode.full, '整站全量'),
                _modeOption(WhosCrawlMode.category, '按分类爬'),
                // 「按女优」是 whos 专属模式：选了影视站不出现。
                if (!_isMaccms) _modeOption(WhosCrawlMode.actress, '按女优爬'),
              ],
            ),
            if (_settings.mode == WhosCrawlMode.full)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _isMaccms ? '这个站的全部类别都爬，详情页逐个取播放线路' : '全部数据面、全部类别都爬，详情页逐个补全',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFF555555),
                  ),
                ),
              ),
            if (_settings.mode == WhosCrawlMode.category)
              _isMaccms ? _siteCategoryGroup() : _categoryGroups(),
            if (_settings.mode == WhosCrawlMode.actress) _actressPicker(),
            const SizedBox(height: 6),
            _pageFields(),
            const SizedBox(height: 6),
            _saveDirRow(),
            if (_formError != null) ...[
              const SizedBox(height: 6),
              Text(
                _formError!,
                key: const ValueKey('whos-crawl-form-error'),
                style: const TextStyle(fontSize: 12, color: Color(0xFFC00000)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 站点行：当前站点（拉选清单里选，地址与爬法自带，
  /// 不给填网址）＋「选择站点」按钮。
  Widget _siteRow() {
    return Row(
      children: [
        const Text(
          '站点',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '${_site.name}（${_site.logicLabel}）',
            key: const ValueKey('whos-crawl-site-name'),
            style: const TextStyle(fontSize: 13),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        TextButton(
          key: const ValueKey('whos-crawl-pick-site'),
          onPressed: _pickSite,
          child: const Text('选择站点'),
        ),
      ],
    );
  }

  /// 苹果CMS 站的分类勾选（该站自己的分类清单；不勾任何
  /// 一个 = 全部类别）。
  Widget _siteCategoryGroup() {
    final cats = _siteCats;
    if (cats == null) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(
          _siteCatsError ?? '正在拉这个站的分类…',
          style: TextStyle(
            fontSize: 12,
            color: _siteCatsError == null
                ? const Color(0xFF555555)
                : const Color(0xFFC00000),
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chipGroup('类别（不勾 = 全部）', [
          for (final cat in cats)
            _toggleChip(
              label: cat.typeName,
              selected: _settings.siteCats.contains('${cat.typeId}'),
              onTap: () => setState(() {
                final next = {..._settings.siteCats};
                if (!next.remove('${cat.typeId}')) {
                  next.add('${cat.typeId}');
                }
                _settings = _settings.copyWith(siteCats: next);
              }),
            ),
        ]),
        if (_siteCatsLoading)
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text(
              '正在刷新这个站的分类…',
              style: TextStyle(fontSize: 12, color: Color(0xFF555555)),
            ),
          ),
      ],
    );
  }

  Widget _modeOption(WhosCrawlMode mode, String label) {
    final selected = _settings.mode == mode;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _settings = _settings.copyWith(mode: mode)),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 18,
              color: const Color(0xFF0058E6),
            ),
            const SizedBox(width: 4),
            Flexible(child: Text(label, style: const TextStyle(fontSize: 13))),
          ],
        ),
      ),
    );
  }

  Widget _toggleChip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFD6E4FF) : Colors.white,
          border: Border.all(
            color: selected ? const Color(0xFF0058E6) : const Color(0xFF9A9A9A),
          ),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              selected ? Icons.check_box : Icons.check_box_outline_blank,
              size: 15,
              color: const Color(0xFF0058E6),
            ),
            const SizedBox(width: 3),
            Text(label, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
    );
  }

  Widget _chipGroup(String title, List<Widget> chips) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 4),
          Wrap(spacing: 6, runSpacing: 6, children: chips),
        ],
      ),
    );
  }

  Widget _categoryGroups() {
    Set<String> toggled(Set<String> set, String slug, bool on) {
      final next = {...set};
      if (on) {
        next.add(slug);
      } else {
        next.remove(slug);
      }
      return next;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _chipGroup('数据面', [
          _toggleChip(
            label: '影片库',
            selected: _settings.includeVideos,
            onTap: () => setState(
              () => _settings = _settings.copyWith(
                includeVideos: !_settings.includeVideos,
              ),
            ),
          ),
        ]),
        _chipGroup('排行榜', [
          for (final sub in whosRankingSubs)
            _toggleChip(
              label: sub.name,
              selected: _settings.rankingSubs.contains(sub.slug),
              onTap: () => setState(
                () => _settings = _settings.copyWith(
                  rankingSubs: toggled(
                    _settings.rankingSubs,
                    sub.slug,
                    !_settings.rankingSubs.contains(sub.slug),
                  ),
                ),
              ),
            ),
        ]),
        _chipGroup('帧探索', [
          for (final dim in whosFrameDims)
            _toggleChip(
              label: dim.name,
              selected: _settings.frameDims.contains(dim.slug),
              onTap: () => setState(
                () => _settings = _settings.copyWith(
                  frameDims: toggled(
                    _settings.frameDims,
                    dim.slug,
                    !_settings.frameDims.contains(dim.slug),
                  ),
                ),
              ),
            ),
        ]),
        _chipGroup('专题', [
          for (final cat in whosTopicCats)
            _toggleChip(
              label: cat.name,
              selected: _settings.topicCats.contains(cat.slug),
              onTap: () => setState(
                () => _settings = _settings.copyWith(
                  topicCats: toggled(
                    _settings.topicCats,
                    cat.slug,
                    !_settings.topicCats.contains(cat.slug),
                  ),
                ),
              ),
            ),
        ]),
      ],
    );
  }

  Widget _actressPicker() {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _actressController,
              decoration: const InputDecoration(
                labelText: '女优名',
                hintText: '输入名字，或从演员索引里选',
                isDense: true,
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(),
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ),
          const SizedBox(width: 8),
          OutlinedButton(
            onPressed: _pickActressFromIndex,
            child: const Text('从索引选'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickActressFromIndex() async {
    final index = await WhosJsonIndex.instance;
    if (!mounted) return;
    final names = index.actorNames;
    if (names.isEmpty) {
      setState(() => _formError = '演员索引还没加载出来，先在输入框里直接填名字');
      return;
    }
    final picked = await showDialog<String>(
      context: context,
      builder: (context) => _ActressIndexPicker(names: names),
    );
    if (picked != null && mounted) {
      setState(() => _actressController.text = picked);
    }
  }

  Widget _numberField(
    String label,
    TextEditingController controller, {
    String hint = '不限',
  }) {
    return SizedBox(
      width: 108,
      child: TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          isDense: true,
          filled: true,
          fillColor: Colors.white,
          border: const OutlineInputBorder(),
        ),
        style: const TextStyle(fontSize: 13),
      ),
    );
  }

  Widget _pageFields() {
    final mode = _settings.mode;
    if (_isMaccms) {
      // 苹果CMS 站只有列表页数设置（按类别逐类适用）。
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          _numberField('起始页', _videoStartController, hint: '1'),
          _numberField('每类爬多少页', _videoLimitController),
        ],
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        if (mode != WhosCrawlMode.actress) ...[
          _numberField('影片起始页', _videoStartController, hint: '1'),
          _numberField('影片爬多少页', _videoLimitController),
        ],
        if (mode == WhosCrawlMode.full) ...[
          _numberField('索引起始页', _indexStartController, hint: '1'),
          _numberField('索引爬多少页', _indexLimitController),
        ],
        if (mode != WhosCrawlMode.category)
          _numberField('每位演员页数上限', _actressPageLimitController),
        if (mode != WhosCrawlMode.actress) ...[
          _numberField('帧每维页数上限', _frameLimitController),
          _numberField('专题每类页数上限', _topicLimitController),
        ],
      ],
    );
  }

  Widget _saveDirRow() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '保存路径',
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
            ),
            const Spacer(),
            TextButton(onPressed: _pickSaveDir, child: const Text('选择文件夹')),
            TextButton(
              onPressed: _editSaveDirManually,
              child: const Text('输入路径'),
            ),
            TextButton(
              onPressed: () async {
                final dir = await defaultWhosSaveDir();
                if (!mounted) return;
                setState(() {
                  _settings = _settings.copyWith(saveDir: '');
                  _effectiveDir = dir;
                });
              },
              child: const Text('恢复默认'),
            ),
          ],
        ),
        Text(
          _loaded ? '实际保存到：$_effectiveDir' : '实际保存到：…',
          key: const ValueKey('whos-crawl-save-dir'),
          style: const TextStyle(fontSize: 12, color: Color(0xFF555555)),
        ),
        const Text(
          '库文件只有一个：whos_library.db 与 whos_library.sql，越爬越全',
          style: TextStyle(fontSize: 12, color: Color(0xFF555555)),
        ),
      ],
    );
  }

  // ---------- 进度区 ----------

  Widget _progressArea(ImportJobState jobState, bool running) {
    return ValueListenableBuilder<WhosCrawlRunStatus>(
      valueListenable: whosCrawlStatus,
      builder: (context, status, _) {
        if (running) _updateEta(status);
        final ours = _isWhosJob(jobState);
        final terminal =
            ours &&
            (jobState.phase == ImportJobPhase.succeeded ||
                jobState.phase == ImportJobPhase.failed);
        if (!running && !terminal) {
          return const Text(
            '还没开始。选好上面的设置，点「开始爬取」。',
            style: TextStyle(fontSize: 12, color: Color(0xFF555555)),
          );
        }
        final percent = (status.fraction * 100).toStringAsFixed(1);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (running) const _XpCopyAnimation(),
            Text(
              running
                  ? '${status.stageLabel}：第 ${status.stageDone}/${status.stageTotal} 页'
                        ' · 全程已爬 ${status.pagesDone}/${status.pagesTotal} 页（$percent%）'
                        '${status.failedPages > 0 ? ' · ${status.failedPages} 页没取到' : ''}'
                  : (jobState.phase == ImportJobPhase.succeeded
                        ? (jobState.message ?? '爬取完成')
                        : (jobState.error ?? '爬取失败')),
              style: const TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 4),
            _XpProgressBar(
              fraction: running
                  ? status.fraction
                  : (jobState.phase == ImportJobPhase.succeeded
                        ? 1
                        : status.fraction),
            ),
            if (running && _etaText.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                _etaText,
                style: const TextStyle(fontSize: 12, color: Color(0xFF555555)),
              ),
            ],
          ],
        );
      },
    );
  }

  // ---------- 日志框（白底黑字、自动滚到底） ----------

  Widget _logBox() {
    return Container(
      height: 170,
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFF7F7F7F)),
      ),
      child: ValueListenableBuilder<List<String>>(
        valueListenable: WhosCrawlLogBus.lines,
        builder: (context, lines, _) {
          if (lines.isEmpty) {
            return const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                '日志会打在这里：正在爬的女优、番号、页码、每条成败',
                style: TextStyle(fontSize: 12, color: Color(0xFF888888)),
              ),
            );
          }
          return ListView.builder(
            controller: _logScrollController,
            padding: const EdgeInsets.all(6),
            itemCount: lines.length,
            itemBuilder: (context, i) => Text(
              lines[i],
              style: const TextStyle(
                fontSize: 12,
                color: Colors.black,
                fontFamily: 'monospace',
                height: 1.35,
              ),
            ),
          );
        },
      ),
    );
  }

  // ---------- 按钮行 ----------

  Widget _buttonRow(ImportJobState jobState, bool running) {
    final ours = _isWhosJob(jobState);
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (!running)
          ElevatedButton(
            key: const ValueKey('whos-crawl-start'),
            onPressed: _loaded ? _start : null,
            child: const Text('开始爬取'),
          ),
        if (running)
          ElevatedButton(
            key: const ValueKey('whos-crawl-cancel'),
            onPressed: () => ImportJobService.instance.cancel(),
            child: const Text('取消'),
          ),
        const SizedBox(width: 8),
        OutlinedButton(
          onPressed: () {
            WhosCrawlFace.minimized.value = true;
            Navigator.of(context).pop();
          },
          child: const Text('最小化'),
        ),
        const SizedBox(width: 8),
        OutlinedButton(
          onPressed: () {
            if (ours &&
                (jobState.phase == ImportJobPhase.succeeded ||
                    jobState.phase == ImportJobPhase.failed)) {
              ImportJobService.instance.dismissResult();
            }
            Navigator.of(context).pop();
          },
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

/// 从演员索引选女优（可搜索的名单）。
class _ActressIndexPicker extends StatefulWidget {
  const _ActressIndexPicker({required this.names});

  final List<String> names;

  @override
  State<_ActressIndexPicker> createState() => _ActressIndexPickerState();
}

class _ActressIndexPickerState extends State<_ActressIndexPicker> {
  var _query = '';

  @override
  Widget build(BuildContext context) {
    final filtered = _query.isEmpty
        ? widget.names.take(200).toList()
        : widget.names.where((n) => n.contains(_query)).take(200).toList();
    return AlertDialog(
      title: const Text('从演员索引选女优'),
      content: SizedBox(
        width: 320,
        height: 380,
        child: Column(
          children: [
            TextField(
              decoration: const InputDecoration(
                hintText: '输入名字的一部分搜索',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: ListView.builder(
                itemCount: filtered.length,
                itemBuilder: (context, i) => ListTile(
                  dense: true,
                  title: Text(filtered[i]),
                  onTap: () => Navigator.of(context).pop(filtered[i]),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }
}

/// 选站拉选窗口：列出全部「已有爬法」的站（whos 专用爬
/// 法 + 苹果CMS 通用爬法），点选即换站。不给填网址的入
/// 口——清单里没有的站不出现（用户 2026-12-03 23:24 令）。
class _SitePicker extends StatelessWidget {
  const _SitePicker({required this.currentSiteId});

  final String currentSiteId;

  @override
  Widget build(BuildContext context) {
    final whosEntries = [
      for (final e in crawlSiteCatalog)
        if (e.kind == CrawlSiteKind.whos) e,
    ];
    final maccmsEntries = [
      for (final e in crawlSiteCatalog)
        if (e.kind == CrawlSiteKind.maccms) e,
    ];
    return AlertDialog(
      title: const Text('选择站点（都是已有爬法的站）'),
      content: SizedBox(
        width: 340,
        height: 420,
        child: ListView(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '专用爬法',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            for (final entry in whosEntries) _row(context, entry),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '苹果CMS 通用爬法（资源站）',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
              ),
            ),
            for (final entry in maccmsEntries) _row(context, entry),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
      ],
    );
  }

  Widget _row(BuildContext context, CrawlSiteEntry entry) {
    final selected = entry.id == currentSiteId;
    final host = entry.kind == CrawlSiteKind.whos
        ? 'whos.tv'
        : Uri.parse(entry.baseUrl).host;
    return ListTile(
      dense: true,
      title: Text(entry.name),
      subtitle: Text(host),
      trailing: selected
          ? const Icon(Icons.check_circle, color: Color(0xFF0058E6))
          : null,
      onTap: () => Navigator.of(context).pop(entry.id),
    );
  }
}

/// 最小化悬浮小条：只认 whos 任务（sourceName 认领），点
/// 开还原窗口，终局点 × 关掉提示。
class WhosCrawlStrip extends StatelessWidget {
  const WhosCrawlStrip({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: WhosCrawlFace.minimized,
      builder: (context, minimized, _) {
        if (!minimized) return const SizedBox.shrink();
        return ValueListenableBuilder<ImportJobState>(
          valueListenable: ImportJobService.instance.state,
          builder: (context, state, _) {
            if (!_isWhosJob(state) || state.phase == ImportJobPhase.idle) {
              return const SizedBox.shrink();
            }
            final running = state.running;
            final siteLabel = whosCrawlStatus.value.jobLabel;
            final String label;
            final IconData icon;
            if (running) {
              final status = whosCrawlStatus.value;
              label =
                  '$siteLabel 爬取中 ${(status.fraction * 100).round()}%'
                  '（${status.pagesDone}/${status.pagesTotal} 页）';
              icon = Icons.downloading_rounded;
            } else if (state.phase == ImportJobPhase.succeeded) {
              label = '$siteLabel 爬取完成';
              icon = Icons.check_circle_outline_rounded;
            } else {
              label = '$siteLabel 爬取失败';
              icon = Icons.error_outline_rounded;
            }
            return Material(
              key: const ValueKey('whos-crawl-strip'),
              color: const Color(0xFF245EDB),
              borderRadius: BorderRadius.circular(24),
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => showWhosCrawlWindow(context),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                  child: Row(
                    children: [
                      Icon(icon, size: 18, color: Colors.white),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (!running)
                        IconButton(
                          key: const ValueKey('whos-crawl-strip-close'),
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: Colors.white70,
                          ),
                          tooltip: '关掉提示',
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            ImportJobService.instance.dismissResult();
                            WhosCrawlFace.minimized.value = false;
                          },
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
