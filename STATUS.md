# STATUS — 鸿蒙番茄（hmtomato-src）

## 这版换了底
用户 2026-12-03 令：**凡人修仙版源码做底**，改成「鸿蒙番茄」。
- 底：`fanren-src`（凡人 / fqapp，版本 2026.12.6+20261206）→ 派生 `hmtomato-src`
- 包名 / namespace：`com.hongmeng.fanqie`（与凡人共存安装，中文名不能做 applicationId）
- 应用显示名：**鸿蒙番茄**
- 图标：整套换成鸿蒙那份（mipmap 五档 + adaptive icon，背景色 #11181E）

## 本轮改了什么
1. **弹窗全量 XP 皮**
   - 搬入 `lib/widgets/xp/xp_window_kit.dart`（XP 窗体/标题栏/银按钮/分段进度，纯 UI）
     与 `xp_dialog.dart`（`XpAlertDialog`，参数与 AlertDialog 兼容）
   - 批量替换：34 个文件 / 55 处 `AlertDialog(...)` → `XpAlertDialog(...)`
   - 自绘弹窗另加 `lib/widgets/xp/xp_dialog_shell.dart`：
     `XpDialogShell`（套外壳、内容区底色可指定）+ `XpSimpleDialog`（SimpleDialog 替身）
     已套：选站弹窗、站点宫格、分享看图（两处）、播放器选集/弹幕设置、
     阅读器九宫格设置、首页站点库装载框、设置页两个选择框、云盘/演员库/导入等
     （这些原本内部就是 AlertDialog，上一轮替换已覆盖）
   - **主体 UI 一律没动**（用户明令：凡人界面不变，只换弹窗）

2. **插件市场（放在「我的」里，替掉原凡人插件管理）**
   - 删 `lib/widgets/mine/mine_plugin_section.dart` 与它三个过时 UI 测试
   - 新 `lib/widgets/mine/plugin_market_xp.dart`：XP 观感的市场区
     （搜索 / 分类条 / 卡片（安装·卸载·不支持）/ 已装列表 / XP 安装进度窗）
   - 新 `lib/services/fxp/plugin_market_store.dart`：拉 `fanren-apk-plugins` 索引
     （直连失败走 gh-proxy 加速）、缓存、sha256 校验、按载荷类型落地
   - 搬 `lib/services/fxp/fxp_package.dart`（FXPK/fxp1 格式层，凡人体系同源）
   - **装完真能用**：`kind=pyImport` 的站点行 → `SourceRegistry.addPyImport`
     直接进站点表可播；`.idjplugin` 文本包 → `IdjPluginStore.installBundleText`
   - jar / 直播 / 模块包如实标不支持（本树没有对应消费端，不装假活）
   - 布局坑：市场区不能用 GridView/横向 ListView/TextField（会和「我的」外层
     ListView 抢手势、也破坏既有测试），已改 Wrap + 弹窗搜索

3. **番茄取流**（修，不是搬）
   - `ApiClient.content` 新增 `timeout` 参数，新增 `dramaPlayTimeout = 45s`
     （默认 20s 会把慢成功的番茄取流误判成失败）
   - `PlayerPage` 取流 loader：主线失败（报错/超时/空地址）→ 红果兜底
   - 新 `lib/services/hongguo_fallback.dart`：复用现成 `HongguoContentClient`
     搜索 → 详情 → `fallback-play-info` 取 `main_url`；剧名二元组相似度
     0.62 门槛防串剧，超出可播集数返回 null（不拿别集冒充）

## 验证情况
- `flutter analyze`：0 error（96 条全是历史 info）
- 单测：`mine_page_test`＋`hongguo_fallback_test` 19/19；
  `plugin_market_parse_test`、`plugin_samples_parse_test`（10 个真实包）全过
- 真实数据验证：仓库索引 200 条全部解析；10 个真实 FXPK 包（随机抽样）逐个解析通过，
  都能解出 pyImport 站与 py 源码
- 红果兜底真实链路已验证（2026-12-03 01:38）：
  `/api/search/result?query=闪婚老公` → 200，拿到 series_id；
  `/detail?series_id=…` → 200，拿到 vid_list（5 个 vid，网页端只放前几集）；
  `POST /api/video/protected/fallback-play-info?aid=8662` → 200，返回真实 main_url
  （含 mime_type=video_mp4）。即兜底线本身是活的，不是纸上方案
- ⚠️ 抓到的真 bug 并已修：格式层里 py 站点的 kind 是 **pyImport**，不是 py
  （按 py 判会把站全跳过 = 装完空包）

## 没做 / 没验
- 真机未跑（结论来自静态检查 + 单测 + 真实接口/真实包解析）
- jar 站点包：`addJarImport` 要求 http 地址，包内 jar 需落盘走本地代理，本版未接
- 桌面端 `DesktopLogin` 那个 1000×700 大弹窗没套 XP 壳（Android 主路径不会走到）
- XP 覆盖口径：AlertDialog 全量（55 处）；自绘弹窗覆盖了选站/宫格/看图/播放器选集与
  弹幕/阅读器九宫格/首页装载框/设置选择框这些常用路径
- 演员库整块搬火蚁：huoyi-src 里没有前端演员库模块，无源可搬（此前已说明）

## 签名
`android/hmtomato.jks`（storePass/keyPass: hmtomato2026，alias: hmtomato）
与凡人原版、与旧鸿蒙包都不同 → 装之前先卸载旧版

---

# v2026.12.7（20263207 / versionCode 20261207）

## 本版改动
1. **数据库页宫格列数可切**（`lib/actress/actress_list_page.dart`）：
   工具栏加列数键，2/3/4 列轮换，选择写进 `actress.grid.columns`（SharedPreferences），
   下次进页照上次的列数显示。
2. **数据库导入进度框改 XP 自解压向导样式**（新文件
   `lib/widgets/xp/xp_import_progress_dialog.dart`）：
   蓝色标题栏 + 米色窗体 + 银色按钮，四段式进度（正在导入 → 已处理 N 条语句 →
   预计剩余时间 → 完成/取消），并把 `lib/actress/import_job_service.dart` 的进度回调
   从「每行都刷」改成节流（最多 20 次/秒，各阶段开始/结束必刷），导入大库不再卡界面。
   `lib/actress/actress_db_manage_page.dart` 接这个框（原来只有一行文字）。
3. **首页错误/空态与自动重试**（`lib/pages/home_provider.dart`）：
   拉取失败不再整页空白——本地有旧数据先给旧数据并标「显示的是上次的结果」，
   网络类错误自动重试一次（1.2s 后，最多 2 次），仍失败出「重试」兜底页；
   首页区块类型不认识时逐块过滤，不再整页丢内容。
4. **插件市场（我的页）滚动冲突收尾**（`lib/widgets/mine/plugin_market_xp.dart` +
   `test/mine_page_test.dart`）：分类条与「我的」外层列表抢手势的问题归零，
   测试里 `scrollUntilVisible` 统一指定外层滚动区。

## 验证情况
- `flutter build apk --release` 通过（整包，三 ABI 在一个包里）
- 测试：`mine_page_test` 13/13 全过；`flutter analyze` 无 error（构建通过为准）
- ⚠️ 已有红例（**不是本版引入**，已在无本版改动的情况下复跑确认）：
  `actress_list_no_category_row_test`「名单默认全量／其余入口不变」、
  `actress_db_dual_test` 若干条 —— 都是 12.6 之前就红的历史用例
- 真机未跑

## 产物
- `output/HongmengTomato-2026.12.7-universal.apk`（187.4MB，arm64-v8a + armeabi-v7a + x86_64）
- 包名 `com.hongmeng.fanqie`，应用名「鸿蒙番茄」，versionName 2026.12.7 / code 20261207
- 签名证书 SHA-256 `0e8a2779…1415b`，与上一版不同 → 装之前先卸载旧版

---

# v2026.12.8（20261208 / versionCode 20261208）

## 本版改动（用户四条，逐条对上）

1. **阅读区（小说 / 漫画 / 听书）详情页分流**（`lib/pages/series_detail_page.dart`、
   `lib/services/drama_site_play.dart`）
   - 新增 `SeriesDetailPage.inlineVideoPlayback`（默认 true，影视区行为不变）。
   - `openDramaSiteItem` 对阅读区（`isReadingSite`）传 false：**不再挂影视区那块
     16:9 内联视频播放器**，进页也不自动起播。
   - 根因（本轮定位）：阅读站的「集」是章节，取流回来是 `novel://` 正文 /
     `pics://` 图集 / 音频直链；而 `EpisodeSource.fromResponse` 只认 http/https，
     塞进视频播放器必抛「获取播放地址失败」——用户看到的就是「播放失败 / 点了没反应」。
     关掉内联播放器后，选集与播放钮统一走 `onPlaySelection` →
     `openDramaSitePlayback` → 阅读器 / 看图 / 听书。
2. **播放器分流兜底**（`lib/pages/player_page.dart`）
   - 站源取流（`contentLoader` 非空）时先看响应里的**原始地址**（`_rawPlayUrlOf`，
     绕开只认 http 的 `fromResponse`），不是视频就登记一次改道：
     `novel://` → `ReaderPage`，`pics://` → `PicsViewerPage`，音频直链 →
     `ListenModePage`；`pushReplacement` 顶掉播放页，返回直接回详情页。
   - `_nonVideoRouted` 只改道一次，预取与回退阶梯重复取流不会连环推页。
3. **番茄取流 + 红果兜底**（上一版落地的链，本版保留并跟着回归）
   - 主线 `/api/v1/videos/{id}` 超时/报错/空地址 → `HongguoFallback`
     （搜索 → 详情取 vid → fallback-play-info 取 main_url，剧名相似度 0.62 门槛防串剧）。
   - 已验证红果兜底路径本身是活的（见下「现网探针」）。
4. **插件市场「一键装全部」**（`lib/widgets/mine/plugin_market_xp.dart`）
   - 按当前分类筛选出「可装且未装」，确认弹窗 → XP 进度窗串行装完，
     逐个报第 N/M 个；装完的 pyImport 站直接进站点表。

## 现网探针（本轮实测，Rust 阅读区 38 站）

新增两个探针测试（默认 `#[ignore]`，需要时手动跑）：
- `rust/tests/reading_live_probe.rs`（既有）：31 站 categories/catalog/detail/search
- `rust/tests/reading_e2e_probe.rs`（本轮新增）：一路走到**取流**，核「能不能真读」

取流实测（2026-12-03）：
- 小说：`69story` 正文 14937 字、`buliang` 95575 字、`aabook` 455 章（首章 11271 字）、
  `h528` 12507 字 —— `novel://` 正文真拿到。
- 漫画：`55comics` 8 张、`kmh001` 190 张、`mhbl` 20 张 —— `pics://` 真图真链。
- 听书：`tingyou`、`ximalaya`（2848 集）回真 http 音频流。
- 目录/详情/搜索：ximalaya、shuyinfm、tingyou、hongguo 等听书站全通。

**站方侧异常（不是本版引入，也没在本版"修"）**：
- `1000novel`、`canovel`：本机出口被 Cloudflare 挑战页拦（403 / "Just a moment..."），
  目录取空。手机侧是住宅 IP，可能正常——**本机无法验证，不猜**。
- `ylxs`：分类有、目录 0 条（站方结构或线路问题）。
- `shuyinfm`：分类/目录/详情正常，实测那本书首章「暂无可用的播放线路」（站方数据）。

## 验证情况
- `flutter analyze`：**0 error / 0 warning**（95 条全是历史 info）
- 新增测试 `test/series_detail_reading_split_test.dart` 3/3：
  阅读区详情页无内联播放器、点章节走分流回调；影视区默认仍挂播放器；地址分流判据。
- 回归：`mine_page_test`（13）、`hongguo_fallback_test`、`series_detail_player_pinned_test`
  + 新增用例，共 27/27 全过。
- Rust：`reading_e2e_probe` 实跑通过（真正文 / 真图 / 真音频，见上）。
- **真机未跑**：本机没有设备，结论来自静态检查 + 单测 + 真实上游接口实测。

## 产物
- `output/HongmengTomato-2026.12.8-universal.apk`（三 ABI 合一包）
- 包名 `com.hongmeng.fanqie`，应用名「鸿蒙番茄」，versionName 2026.12.8 / code 20261208
- 签名与 12.7 同一把（`android/hmtomato.jks`）→ 装之前先卸载 12.6 及更早的包

# v2026.12.9(20261209 / versionCode 20261209)
## 本版改动(番茄取流失败 + 红果兜底这条线)
1. **番茄取流门实测到底**(`rust/tests/live_*.rs` 四个探针)
- `/novel/player` 门:POST 与 GET(带/不带 query)四个 host 全回 **200 但 body 0 字节**;
  签名与设备包都对(状态 200 说明是业务层空回,不是签名被拒)。
- 补 4 个现网探针把每一跳的形状打出来,谁断了直接看得见:
  `live_chain_probe`(首页 -> 详情 -> 播放门)、`live_gate_status`(逐门打状态码,
  区分 403/500 与空 200)、`live_door_retry`(同族 GET 与 `video_model/v1` 备选)、
  `live_reading_player`(`/reading` 家族门找还能摸到业务层的门)。
- 播放门冷却/轮换状态机保持不变(`playback_routes.rs`),单测 15/15 过。
2. **红果兜底给出"为什么兜不上"**(`lib/services/hongguo_fallback.dart`)
- 新 `HongguoMiss{none, noSeries, beyondEpisodeRange}`:红果搜不到同剧 vs 有剧但
  只放出前 N 集,两种情况分开登记,不拿预告/别集顶。
3. **播放页失败提示说人话**(`lib/pages/player_page.dart`)
- 番茄主线超时/报错/空地址 -> 红果兜底(12.8 落地),本版把兜底结果接进提示:
  超范围时显示「红果只放出前 N 集,这一集没有」,搜不到时显示「红果没这部剧」。
- 只兜一次(`_hongguoNoticed`),预取与回退阶梯重复取流不会连环推页。
- `hongguoProvenFor(title)`:**6 小时内红果兜上过的剧,下次直接先走红果**,
  省掉番茄那条注定失败的重试与超时(进程内记忆,退出即清)。
## 验证
- `flutter analyze`:0 error / 0 warning(95 条历史 info)
- Rust `cargo check --all-targets` 过;`cargo test --lib playback` 15/15
- Dart:`hongguo_fallback_test` + `playback_fallback_test` 22/22
- **真机未跑**,结论来自静态检查 + 单测 + 现网接口实测
## 产物
- `output/HongmengTomato-2026.12.9-universal.apk`(三 ABI 合一,187.4MB)
- 包名 `com.hongmeng.fanqie`,应用名「鸿蒙番茄」,2026.12.9 / 20261209
- SHA256 `89d9f8269b60ff94f2db1de0bb41c788ce7f8a09d601e5e41235d1a0cb333d96`
- 签名与 12.7/12.8 同一把 -> 装之前先卸载 12.6 及更早的包
## 已知未做
- jar 类插件包本树没有消费端,仍标不支持(不装假活)。
- 番茄 `/novel/player` 空 200 是站方行为,客户端只能走红果兜底,
  没有"破解站方"的第三种解法。

# v2026.12.10(20261210 / versionCode 20261210)
## 本版改动(内置阅读站三类统一走原生版式)
根因:内置源的书点开一律进影视式 `SeriesDetailPage`(选集宫格 + 追剧),
点开再按地址形态分流 —— 听书源给的是 m3u8 或无扩展名直链,按扩展名判不出
音频,被判成视频送进视频内核 → 黑屏。

1. 新 `lib/pages/engine_reading_detail_page.dart`
   - `EngineReadingDetailPage`:书/漫画/听书共用的阅读详情页,版式对齐番茄原生
     (封面 + 标题 + 作者/章节数 + 简介 + 目录 + 主按钮「继续阅读/开始阅读/继续收听」
     + 加入书架 + 换源)。
   - `engineReadingKindOf(siteId)`:按站点注册表 + 核心阅读站表判品类
     ('novel' / 'comic' / 'audio'),影视站回 null 走原来的影视详情。
2. 新 `lib/pages/engine_audio_page.dart`
   - `openEngineAudioPlayback(...)` 把内置听书源接进番茄原生 `AudioPage`
     (Media3 播放、目录、上一首/下一首、定时、倍速、边听边读那套 UI 全复用)。
   - loader 全注入:`sourceLoader`(走 `resolveSource` 的取流缓存 + 站点头代理)、
     `extrasLoader`(空)、`voicesLoader`(原声)、`subtitleLoader` / `timePointLoader`(空)
     → `_offline` 成立,不碰番茄任何接口。
   - `bookId` 用 `engine:<siteId>:<seriesId>`,听书进度/加入书架与书架历史一致。
3. `lib/services/drama_site_play.dart`
   - `openDramaSiteItem`:核心阅读站直接进 `EngineReadingDetailPage`,不再进影视详情。
   - `openDramaSitePlayback`:听书站的集**直接定性成音频**(不再靠扩展名猜),
     走 `AudioPage` 而不是 `ListenModePage`。
   - 新增 `engineAudioSourceOf(...)`:一集 → 可播地址(复用取流缓存与代理头)。
## 验证
- `flutter analyze`:**0 error / 0 warning**(99 条历史 info;本版新增文件 0 info)
- 新增 `test/engine_reading_kind_test.dart` 3/3:品类归类、影视站回 null、地址分流判据
- 回归 `audio_page_test` / `audio_offline_playback_test` / `audio_playback_scope_test` 62/62
- 构建:`flutter build apk --release` 通过(187.5MB)
- **真机未跑**,结论来自静态检查 + 单测;听书源现网取流实测见 v2026.12.8 段
## 产物
- `output/HongmengTomato-2026.12.10-universal.apk`(三 ABI 合一,187.5MB)
- 包名 `com.hongmeng.fanqie`,应用名「鸿蒙番茄」,2026.12.10 / 20261210
- SHA256 `db8a91f766f21bb2e3d6afa29b966d96be0b9fe10a2df6202f3c4451f0c02378`
- 签名与 12.7/12.8/12.9 同一把 → 装之前先卸载 12.6 及更早的包
## 已知未做
- 无扩展名的 HLS 直链靠 ExoPlayer 按 Uri 猜类型(`.m3u8` 能认);遇到纯无扩展名
  的 HLS 源可能判不到 —— 现网听书源返回的都是 mp3/m4a 直链或带 .m3u8,未遇到。

# v2026.12.11（20261211 / versionCode 20261211）

## 本版改动（用户四项：漫画不出图 / 听书获取不到 / 顶部品牌名）

### 1. 漫画「有的站不出图」= 图床防盗链，实测 403
- **55comics**：图床 `img.manhua18h.com` 裸请求必 403（带站点头 206 image/jpeg）。
  `play()` 以前只回 `pics://` 不带 header，Dart 侧就无法把头带给图床 →
  整话空白。现在回 `header: {User-Agent, Referer: https://www.55comics.com/}`。
- **ho5ho**：`hhmg2.b-cdn.net` 同样 403（带 Referer 200，304KB 真图）。同样补头。

### 2. 漫画「有的站取不到图」= 站方改版，解析跟不上
- **dongmanla** 2026-11 把阅读器改成**一页一张图**（`第 1 / 19 页`，翻页
  `/manhua/chapter/{mid}/{cid}/{n}.html`），老的整章 `data-src` 列表没了。
  重写 `chapter_images()`：先判总页数，再每批 8 页并发抓每页 JSON-LD
  `ImageObject.contentUrl`，上限 120 页；单页形态仍走老解析兜底。
  实测：19 页 19 张，首图 200 image/jpeg 112KB。
- **kmh001**：有些章（预告/番外）本页 `images` 就是空数组。新增兜底：
  从同页 `sources`（同一话在别家镜像站的章节页）取最多 3 个镜像页，
  抓正文图（≥3 张才算数），仍拿不到才报错。

### 3. 听书「获取不到 / 一直正在加载」= 本地代理整包缓冲
- `local_media_proxy` 的 `/r/` 通道以前是 `_client.get(...)` **整包读进内存**
  再回第一个字节：几十 MB 的有声书等于让播放器干等，30 秒后直接超时。
- 改为**流式直通**：`send()` → 判 `content-type`/`content-length`（audio/、
  video/ 或 >4MB）→ 直接 `addStream` 边下边回，透传 `Content-Range` /
  `Accept-Ranges` / `Content-Length` / `Content-Encoding`；小包与 HLS 清单
  仍走原来的缓冲+改写+预取逻辑。
- 实测上游：13 个听书站里 12 个能拿到真音频（206、audio/mp4|mpeg|mp4a-latm），
  其中 **bilibili 裸链 403、必须带 Referer** —— 这条一直由 `_proxyIfNeeded`
  带头走代理，现在代理不再整包缓冲。

### 4. 顶部品牌名
- 「凡人修仙观影传」→「鸿蒙番茄」：App 标题、首页品牌行、权限引导文案、
  播放诊断标题，以及对应单测断言（共 10 个文件 14 处）。

## 现网实测（2026-12-03，rust/tests/reading_artifacts_probe.rs，新增产物级探针）
不只看「取流有没有返回地址」，而是把地址真拉下来：
- 漫画 11 站 × 每站 3 章：55comics ✓、ho5ho ✓、dongmanla ✓、kmh001 ✓（202 张）、
  kuaikan ✓、mhbl ✓、modu18 ✓、nnhanman ✓、tencent ✓；
  `csmanhua` 已改成 HLS 视频（返回 m3u8，按视频链路播）；`kxmanhua` 部分书
  章节页 src 全空（站方未下发图，非解析问题）。
- 听书 13 站：tingyou / hsvoice31 / hysxs / ximalaya / tingshuwang / lrts /
  bilibili / yuntu / bookan / asmrmoon / asmrhoney 均 206 真音频；
  hongguo 走核心中继（测试里无本机服务，属预期）；shuyinfm 站方回
  「暂无可用的播放线路」。

## 验证
- `flutter analyze`：0 error / 0 warning（99 条历史 info）
- Rust `cargo test --lib reading`：172 过（新增 dongmanla 翻页、kmh001 镜像解析单测）
- **真机未跑**；两处历史遗留失败测试（moyi_home_preview / moyi_style_zones 的
  「热播推荐」断言）把品牌名改回旧值仍失败，与本版无关。

# v2026.12.14（20261214 / versionCode 20261214）

## 本版改动（用户两项：导入弹窗「无法取消」＋「文件没有从左到右飘」）

### 1. 取消点了没反应
- 根因：`XpImportProgressDialog` 里「取消」与「任务结束自动关窗」共用一个
  `_closing` 标志。点取消先把 `_closing=true`，任务真停时反而判成「已在关」
  不再关窗，窗上数字冻住 → 看起来完全没反应。
- 修：拆成 `_cancelTapped`（用户意图）与 `_popped`（是否已出栈）两个状态；
  点取消立刻把面板文案换成「正在取消，等当前这一批写完就停…」、按钮置灰显示
  「正在取消…」、剩余时间停止倒数；服务落终局后无条件关窗。
- 服务侧：`ActressDbImportService.clearCancel()` 每轮开始前清标志，
  上一轮的取消不会带进新一轮（整批导入时下一份 `start()` 也不会重置成不可停）。

### 2. 搬运示意是静态图，不动
- 根因：画到 `CustomPaint` 里的 `progress` 从来没有人给它变过值，永远是常量。
- 修：加 `AnimationController`（1200ms 循环，`repeat()`），把 0→1 的进度喂给
  自绘的搬运示意 → 小文件真的沿虚线从左往右飞；进度条与文案仍在同一帧里刷新。

### 3. 取消后不要像失败
- 用户自己按取消 / 上次被中断：不再走红字「失败」，改一行普通提示
  「已取消，原数据库没有改动」/「上次导入被中断，原数据库没有改动」。

## 验证（本轮实跑）
- `flutter analyze`：0 error / 0 warning（100 条历史 info，均在 test/ 与旧文件）
- `test/import_cancel_test.dart` 4/4：取消标志立刻为真、批量取消不吃掉、
  clearCancel 生效、进度窗取消有反馈且落终局后自己关窗（含动画帧断言：
  两次不同时刻画笔对象不同 = 真在动）
- `test/actress_db_dual_test.dart` 29/29：双库来源/激活/`.db` 收编/外置导入/
  管理页渲染；`.db` 5 个用例的假件改为带真 SQLite 魔数（2026-12-01 起按内容嗅探）
- 包内核对：aapt2 读到 `versionName='2026.12.14' / versionCode='20261214'`、
  包名 `com.hongmeng.fanqie`、label「鸿蒙番茄」；`lib/arm64-v8a/libapp.so`
  里能查到本版新文案（正在取消…/已取消，原数据库没有改动），确认改动真在包里
- 两处历史遗留失败测试仍在（`actress_activation_preview_test` 要写
  `/home/hatch/workspace/...` 的 PNG，环境里无此路径，`toImage` 挂住超时；
  与本版改动无关）

## 产物
- `output/HongmengTomato-2026.12.14-universal.apk`（三 ABI 合一，187.5MB）
- `output/HongmengTomato-src-2026.12.14.zip`（2681 个文件，118.8MB，剔了
  build/.dart_tool/rust/target/windows ephemeral 符号链接）
- `output/SHA256SUMS-2026.12.14.txt`
  - apk `e986f2c9843adda9b81d33479504f7514250820418608748f8d26facea8995a2`
  - src `ddc181e70b46166b705ec8ce26f46904f19a83f3dc993c3e3c2cb4a3c7382634`
- 签名与前几版同一把 → 覆盖装；12.6 及更早的先卸

## 2026-12-16 两件（用户 12-04 提的）

### 1. 弹窗外那圈「白色透明框」——去干净了
根因两层，都改了：
- **主题给 Dialog 配了半透明描边**（`app_theme.dart` 深/浅两套 `dialogTheme`
  都有 `side: BorderSide(color: line, width: 0.6)`）。XP 弹窗为了窗框自绘，
  `Dialog` 背景是透明、又没传 `shape`，于是继承主题描边 → 在透明底板上画出
  一个大圆角白框（截图那个）。
  → 新增 `XpDialogHost`（`lib/widgets/xp/xp_window_kit.dart`）：把背景/阴影/
    surfaceTint 全透明、`shape` 无描边、`clipBehavior: none` 的 Dialog 外壳，
    `insetPadding` 默认 24。`XpAlertDialog`、`plugin_market_xp` 三处、导入进度
    窗全部换成它。
- **`XpWindowFrame` 外层 `Center` 会撑满父高度**（Dialog 的 Material 被拉到
  接近满屏，底板就成了一个大空框）。改成 `Align(heightFactor: 1)`：高度严格跟
  内容，宽度仍撑满可用宽（受 `maxWidth` 限制）。
- 新增回归测试 `test/xp_dialog_white_frame_test.dart`（4/4）：宿主不吃主题描边、
  窗框高度跟内容、真实弹窗里窗框高度 < 屏高一半、宽度仍撑满。改回旧写法会红（已反向验过）。

### 2. 启动页：图标转起来 + 系统启动图标不显示
- `lib/main.dart` 两处加载页（读盘 / 起服务）合并成 `_BootLoading`：把 App 图标
  （`assets/images/app_logo.webp`）圆裁成圆盘，9 秒一圈匀速旋转，底下原本文案；
  「离线阅读」入口照旧挂在下面。
- Android 系统启动页：`drawable`/`drawable-v21` 的 `launch_background` 从白色 /
  `?colorBackground` 改成新色 `@color/splash_background`（亮 `#EAF1F7` =
  用户截图的底色，夜 `#14132B` = App 深色画布）；新增 `values-v31`、
  `values-night-v31` 的 `LaunchTheme`：`windowSplashScreenAnimatedIcon` 换成
  全透明 `drawable/splash_icon_blank`、背景/图标底色同色 → Android 12+ 不再甩
  那个居中大图标，冷启动从点图标到首帧一个色，不白闪。
- `build-local.sh`：补一段自动找 `python3.11`（系统没有就退回 `uv python install 3.11`
  那份）。本轮构建就是卡在这里，chaquopy 报 "is not a valid Python 3.11 command"。

### 验证
- `flutter analyze lib/main.dart lib/widgets/xp lib/widgets/mine/plugin_market_xp.dart`：No issues
- `mine_page_test` + `xp_dialog_white_frame_test`：17/17 全过
- `flutter build apk --release` 通过（187.5MB）；包内核对
  `versionName='2026.12.16' versionCode='20261216'`、`com.hongmeng.fanqie`、
  label「鸿蒙番茄」、native-code 三 ABI、`libapp.so` 里能查到 `app_logo.webp`
- ⚠️ 真机没跑（环境里没有设备）：白框、启动页旋转、Android 12+ 启动图标隐藏
  这三处都是按代码与单测结论交付，请装上后看一眼

### 产物
- `output/HongmengTomato-2026.12.16-universal.apk`（187.5MB，三 ABI）
  sha256 `977d2031abc2820ee3322a6a147b9f8dbb018e35cf2a2527604cbf1994d6cd9c`
- `output/HongmengTomato-src-2026.12.16.zip`（剔 build/.dart_tool/rust/target/output）
  sha256 `726ada9bb1b4c2b9f38e3a4b9110e74cae9708d45ef5d5739153e40e38de2395`
- `output/SHA256SUMS-2026.12.16.txt`
- 签名证书 SHA-256 `0e8a2779…415b`，与前几版同一把 → 覆盖安装

## 2026.12.20（20261220）—— 内核外置 + 市场换核

**内核拆出去了**：产物、源码、校验、市场索引搬到独立仓库
`hoyittvggfh45/fqapi-core`（tag v2026.12.20）。主仓留 `prebuilt/core/`
一份可用产物，`scripts/stage_core.sh` 可把它铺进 jniLibs（不装 Rust 也能出包）。

**换核走现成的插件市场**（不再单独开设置页）：
- 分类条新增固定分类「内核」，位置：全部插件 → 内核 → 影视 → …
- 当前核心卡：来源（内置/导入）+ 版本 + 待重启标记 + 本机架构
- 版本行：「换用」= 下载 → sha256 → ELF 头 → 架构 → FRB 符号 → content-hash → 落盘
- 底部：本地导入 / 恢复内置（仅导入态）/ 市场源 / 刷新
- 下载直连不通自动换镜像（jsDelivr ↔ GitHub raw）

**启动链**（lib/services/backend_transport.dart）：
- `_defaultRuntimeInit` 先 `prepareForStartup()`；导入核存在则
  `ExternalLibrary.open(导入路径)`，否则 `RustLib.init()`
- 导入核初始化失败 → `rollBackImportedCore()` → 当场用内置核重试一次
- `backend_service` 健康检查通过后 `markStartupHealthy()`；没通过则 journal
  保持 attempting，下次启动自动删导入核并回滚（manager 原有机制）

**Android**：`CoreRestartActivity`（独立进程 `:core_restart`，300ms 杀主进程
→ 300ms 拉回 MainActivity）+ MainActivity `fqapp/core_restart` 通道 +
manifest 注册。前后台交接，不在后台硬 kill。

**验证**：
- `flutter analyze` 全量 0 error / 0 warning（103 info 全为历史风格提示）
- `flutter test`：backend 四件套 + 插件市场 + idj 存储 69/69 全过；
  新增 `test/core_market_parse_test.dart` 11/11（索引解析 / 架构挑包 / 镜像互换）
- 产物：`core/` 三 ABI 经 `verify-core.py` 全 OK（ELF 机器码 + FRB 符号）
- 线上 manifest 两条通道 200（raw + jsDelivr），产物 HEAD content-length 与清单一致
- 包内核对：versionCode 20261220 / 2026.12.20、label 鸿蒙番茄、三 ABI
  libfqapi_core.so 齐、CoreRestartActivity 已注册（:core_restart）、
  新文案（内核/市场源/换用/恢复内置/正在校验/换核没成功）均在 libapp.so
- 签名 SHA-256 `0e8a2779…415b`（与 12.19 同一把，可覆盖安装）
- **真机未验**（换核重启、下载安装整链需真机点一遍）
