# 凡人 MPV 播放内核引擎包（tools/engine_mpv）

引擎外置第 1 步的生产引擎包工程：独立 APK，包名
`com.fanren.engine.mpv`，只装一颗 arm64-v8a 的 `libmpv.so`。
宿主（凡人影视）运行时经 PackageManager 取本包的
nativeLibraryDir、把 libmpv.so 跨包加载进宿主进程（DS 同款
装载型形态）；未装/被卸/协商不过时宿主回退 EXO。

## 构成与同源钉

- libmpv 来自 libmpv-android-video-build **v1.1.7** 的
  `default-arm64-v8a.jar`（构建期下载、MD5
  `83df25b61193af8fa815e373143ac9af` 校验后只取
  `lib/arm64-v8a/libmpv.so`）——与宿主 pubspec 钉的
  media_kit_libs_android_video 1.3.8 下载的是同一份 jar，
  保证引擎包与宿主 Dart 层（media_kit 1.2.6）比特同源。
  FFmpeg/libass 已静态链进这颗 libmpv（DT_NEEDED 只剩系统库），
  跨包加载无依赖次序问题。
- `libmediakitandroidhelper.so` 是 JNI 库、跨包无法注册，
  **永远留宿主主体**，不进本包。
- 清单 `android:extractNativeLibs="true"`＋打包
  `useLegacyPackaging=true`：libmpv.so 必须以真实文件落在
  nativeLibraryDir，宿主才有路径可加载。
- 身份元数据在 `app/src/main/assets/plugin.json`
  （kind=mpv-engine、componentVersion 记 libmpv 构建钉）。

## 升版纪律

- `versionName` 必须与 plugin.json 的 `pluginVersion`、插件仓
  index 里 env 条目的 `version` 三处同步升（第 0 步定版：版本
  协商按 versionName 比对）。
- 宿主升级 media_kit / media_kit_libs 时，必须同步改
  `app/build.gradle.kts` 的 libmpv 钉值并重发引擎包；错位是
  黑屏/崩溃级事故，宿主侧加载失败会回退 EXO 并给分因文案，
  但不得把错位当常态。

## 构建

CI：`.github/workflows/engine-mpv.yml`（手动触发）——用与主包
完全相同的签名材料出 release 包并验签（签名者证书必须等于
主包钉值），产物为 workflow artifact。
本地：`gradle :app:assembleRelease`（无签名材料时产未签名包，
仅供检查内容，绝不可分发）。
