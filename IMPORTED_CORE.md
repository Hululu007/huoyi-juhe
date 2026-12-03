# 导入核心库（imported core）说明

> 本文随分支 `imported-core-study-20261203` 提交，是**研究性落地**的说明文档：
> 功能代码自番茄上游 fqapp 同步而来（上游提交 52367ac8 / 34ed0842 / 4eb0ede3 /
> 0e1f24b2 / 4e1c9020 / c9fdb72d），已在本树适配落码并通过静态检查与相关测试，
> 但**未合入主干、未发版**。是否转正、何时转正，等另行裁决。

## 这功能是干嘛用的（用户视角）

App 的业务核心是一个 Rust 原生库（`libfqapi_core.so` / `fqapi_core.dll` /
`libfqapi_core.dylib`），平时随 App 一起打包（下称「内置核心」）。本功能允许
用户在**设置 → 核心库**里导入一个外部核心库文件，把它登记为候选核心；重启
App 后，运行时改为加载这个导入核心，而不是内置核心。不满意或出问题时，可在
同一页点「恢复内置核心」，或由 App 的三层回滚机制自动退回内置核心。

完整玩法：

1. 准备一个与本机平台、架构匹配的核心库文件（安卓为 arm64 的 `.so`）。
2. 设置 → 核心库 → 「导入核心库」，选文件。
3. App 当场过四关校验（见下），全过才把文件收进 App 私有目录并置只读，
   状态记为「待重启」；任何一关不过，中文报错说明原因，现有核心不受影响。
4. 弹窗二选一：「下次打开时生效」或「立即重启生效」。立即重启在安卓上走
   原生重启通道（见「重启生效」），桌面端重新拉起进程，其余平台只能等下次
   打开。
5. 新进程启动时选中导入核心加载；启动健康检查通过后才算正式生效。

## 机制要点

### 四关校验（导入时，`CoreLibraryManager.importCoreFile`）

1. **格式关**（`CoreLibraryBinary.inspect`，纯静态字节校验）：按魔数识别
   ELF / PE / Mach-O（含 fat 通用包逐 slice），并验类型（ELF 须 ET_DYN、
   PE 须 DLL 特性位、Mach-O 须 MH_DYLIB）。
2. **架构关**（`validateTarget`）：文件架构必须与本机一致（安卓 arm64、
   Windows x64 等）。
3. **落盘关**：复制到 App 私有目录 `backend/` 下，改名
   `core-import-<微秒>.<扩展名>` 并置只读（chmod 0444）。
4. **契约关**（`_verifyFrbContract`）：实际 `DynamicLibrary.open` 试加载，
   验 `frb_get_rust_content_hash`、`frb_dart_fn_deliver_output` 两符号存在，
   且核心自报的 FRB 内容哈希与壳内编译的 `RustLib.instance.rustContentHash`
   **相等**；桌面端另验 `fq_desktop_media_*` 三符号。macOS 被系统签名策略
   拒绝时单独归类报错，不改系统签名设置。

失败分九类，各有中文文案：平台不支持 / 格式不匹配 / 架构不匹配 / 文件不
完整或头部损坏 / 系统无法加载 / 核心接口与当前 App 不兼容 / macOS 系统策略
拒绝 / 无法读取或复制文件 / 无法设为只读。

### 健康日记（启动记账）

选择状态落在 App 私有目录 `backend/core_library.json`。启动选库时先把日记
置 `attempting=true`；后端健康检查通过后才清掉（`markStartupHealthy`）。
若某次启动留下了未清的 `attempting`，说明上次用导入核心没撑过健康检查：
下次启动在初始化之前就删掉该导入文件、回内置核心，并立一次性
`recoveryNotice` 标记。

### 三层回滚

1. **初始化失败**：FRB 运行时加载导入核心失败 → 同进程回滚登记并立即用
   内置核心重试初始化（`BackendTransport.ensureRuntime`）。
2. **健康检查失败**：核心加载成功但后端起不来 → 退役会话、释放运行时、
   回滚导入登记，同次启动内用内置核心重走启动（`fallbackToBundledCore`）。
3. **跨启动兜底**：进程直接被导入核心带崩、连回滚都跑不到 → 靠健康日记，
   下次启动自动回内置（见上）。

### 重启生效

`CoreLibraryManager.restartNow()`：安卓走 `fqapp/core_restart` 原生通道，
`MainActivity` 拉起独立进程（`:core_restart`）的 `CoreRestartActivity`，
由它在 300ms 后杀主进程、再 300ms 后拉起 `MainActivity` 并自杀（上游初版
用 AlarmManager 定时拉起，后版改为此前台进程交接形态，本树按后版落）。
桌面端 `Process.start` 重拉自身后退出本进程。iOS 返回 false，只能下次打开
生效——且 iOS 的 FRB 初始化走静态链接（`ExternalLibrary.process`），导入
核心在 iOS 上实际不会被加载（见研究缺口）。

## 核心文件从哪来

核心文件就是 fqapp 的 Rust 核心（`rust/` 源码）的编译产物，必须与壳的
FRB 接口面同代：契约关验的哈希是接口内容的指纹，接口面一致哈希才相等。
上游的发行方式是随其版本提供预编译核心（其仓 `prebuilt/core/` 与发行包）；
本树壳与上游同根，某一上游成品芯能否过我方契约关，取决于双方接口面是否
恰好一致，**以实测为准，不预设结论**（另有三方哈希对拍实证在案）。

## 风险与校验强度（必须看清）

- 四关校验验的是**格式、架构、接口兼容性**，**不是作者身份**：没有签名
  校验、没有发布者哈希钉扎。FRB 内容哈希只证明「接口对得上」，不证明
  「文件可信」。
- 导入核心是与 App 同进程加载的原生代码，拥有 App 的全部权限。**只应
  导入来源可信的核心文件**；来路不明的文件即使能过校验也不应导入。
- 回滚机制防的是「核心坏掉导致 App 起不来」，不防「核心本身作恶」。

## 与我方「Rust 源码自构建」定版的冲突点

本线定版是核心由源码在自家流水线构建、绝不跟二进制化走。本功能与定版的
关系要分清：

- **不冲突的部分**：壳内**内置**核心仍是源码自构建，本功能没有改动构建
  流水线，也没有把任何外部二进制打进安装包。
- **冲突的部分**：功能一旦转正，运行时核心的来源就脱离了自家构建链——
  用户（或分发渠道）提供的二进制会在进程内替代自建核心。这正是 sync13
  当初整条不搬的理由；本次是按用户 2026-12-03 的令作研究性落地，代码进
  研究分支供研究，**转正与否另行裁决**，裁决前不合主干、不发版。

## 本树适配与研究缺口清单

适配（落点与上游不同处）：

- 上游的 FRB 初始化在 `rust_bootstrap_io.dart`，本树无此文件——选择逻辑
  落在本树 `backend_transport.dart` 的 `_defaultRuntimeInit`（01 笔补齐了
  上游既有的桌面分支；安卓选中导入库时按路径开库）。
- `desktop_media.dart` 本树原只有 Windows 单分支，macOS/Linux 路径分支按
  上游补齐（本树无 macOS/Linux 构建线，仅开发形态）；Windows 开发回退保
  留本树 `rust/target/release` 路径（上游为 `prebuilt/core` 成品路径）。
- 设置页「核心库」分类图标用本树通用的 Lucide 图标；`CoreLibraryPage`
  去掉 `showBack` 参数（本树 `SettingsScaffold` 无此参数）。
- `MainActivity` 本树包名为 `com.fanren.yingshi`，无上游的 haptics 通道等
  锚点：重启通道按本树 volume 通道的注册形态落，`cleanUpFlutterEngine`
  覆写为本通道新加。

研究缺口（未落码，如实登记）：

1. 上游 06 笔（经典设置契约测试加一行「核心库」）无落点：本树无
   `test/classic_profile_settings_ui_test.dart`。
2. 上游 05 笔的 `settingsCategoryCode` 一行无落点：本树无该函数、无
   `SYSTEM / …` 分类代码标签体系。
3. 上游 16 笔的两处测试 `ensureVisible` 改动无落点：本树无
   `classic_secondary_settings_test.dart`，`settings_visual_alignment_test.dart`
   形态不同。
4. manager 测试中「真 dll 全链导入」一例依赖上游 `prebuilt/core/*.dll`
   成品，本树无 `prebuilt/`：该例在非 Windows 主机自动跳过，Windows 上
   无该目录仍会失败，原文保留供研究。
5. iOS 上导入核心实际不生效（FRB 静态链接，见「重启生效」）；设置页在
   iOS 仍可导入并登记，但重启后用的仍是内置核心。
6. 本功能尚无真机验证：安卓端「导入 → 重启 → 导入核心真跑起来」全链
   未在真机走过，属研究分支状态。

## 验证状态（本机，2026-12-03）

- 静态检查：11 个触及文件 `flutter analyze` 零 error / 零 warning（仅余
  仓库通例的 material.dart 弃用 info 一条，非本功能引入）。
- 测试真跑（Flutter 3.50.0，--no-pub）：`core_library_manager_test`
  3 过 1 跳过（即缺口 4 的一例）、`core_library_binary_test` 全过、
  `backend_runtime_init_retry_test` 全过（含新增的导入失败回退用例）、
  `backend_service_test` 全过（含新增的健康失败同进程回退用例）。
- 未触发任何 CI 构建，未合主干，未发版。
