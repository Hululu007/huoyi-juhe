package com.fanren.yingshi

import android.app.ActivityOptions
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterShellArgs
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    // 系统画中画桥：插件本身是 ActivityAware，但 PiP 模式变化与
    // onUserLeaveHint 是 Activity 方法、插件拿不到，只能在这里转发。
    private var pipPlugin: PipPlugin? = null
    // 音量键翻页桥。Dart 侧在阅读页且开启“音量键翻页”时通过 setEnabled(true)
    // 通知原生拦截音量键，原生 dispatchKeyEvent 吃掉按键（系统音量不再变化）并通过
    // volumeKey 回调让 Dart 翻页。该方案在原生层拦截，不受 Flutter 生命周期
    // 过渡事件漏发导致的 HardwareKeyboard 派发丢失影响。
    private var volumeKeyEnabled = false
    private var volumeChannel: MethodChannel? = null
    // 导入核心立即重启通道（fqapp/core_restart）：导入核心选「立即重启
    // 生效」时，Dart 侧 CoreLibraryManager.restartNow 走此通道，原生用
    // AlarmManager 定时拉起自身后杀进程（上游 imported core 15 号笔）。
    private var coreRestartChannel: MethodChannel? = null
    // .exe 文件关联：文件管理器点 .exe 唤起本 App 时，VIEW/EDIT
    // intent 的数据 Uri 先存这里，Dart 侧经 fqapp/fxp_intake 通道
    // 取走（取走即清）并走装载器同一安装函数。
    private var pendingFxpUri: Uri? = null

    override fun getFlutterShellArgs(): FlutterShellArgs = super.getFlutterShellArgs().also {
        // Runs before the engine/FlutterLoader starts; configureFlutterEngine is
        // too late to select the process-wide rendering backend.
        RendererCompatibility.configure(it)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Native ExoPlayer host for DRM short dramas (CENC streaming decrypt).
        flutterEngine.plugins.add(NativePlayerPlugin())
        flutterEngine.plugins.add(ReaderDevicePlugin())
        // 全屏播放用 WindowInsetsController 隐藏系统栏；immersiveSticky 在
        // target SDK 36 的 edge-to-edge 下已不生效（issue #176）。
        flutterEngine.plugins.add(PlayerSystemUiPlugin())
        flutterEngine.plugins.add(SystemTtsPlugin())
        flutterEngine.plugins.add(LocalBookPickerPlugin())
        flutterEngine.plugins.add(LibraryBackupPlugin())
        flutterEngine.plugins.add(FanqieAccountPlugin())
        // 官方系统分享是 Intent.ACTION_SEND；没有可分享的应用时回 false。
        flutterEngine.plugins.add(SharePlugin())
        // 整本 TXT 导出：MediaStore.Downloads 或应用外部目录，见 DownloadsPlugin。
        flutterEngine.plugins.add(DownloadsPlugin())
        // 本地数据库公开目录（手机根目录火蚁聚合文件夹）：Android 11+ 需
        // 全部文件访问权限，用户在系统设置页亲手开一次，见 PublicFolderPlugin。
        flutterEngine.plugins.add(PublicFolderPlugin())
        // 演员库存储授权（fqapp/actress_storage）：SAF 目录/文件持久
        // 读授权 + 镜像拷贝，全部文件访问之外的第二条授权路。
        flutterEngine.plugins.add(ActressStoragePlugin())
        // 海信墨水屏整屏刷新（压残影）：反射调用厂商 EPD 接口。
        flutterEngine.plugins.add(EinkRefreshPlugin())
        // 小米澎湃 OS 公平运行内存：收 TRIM/KILL 广播，转发 Dart 处理后回系统。
        flutterEngine.plugins.add(FairMemoryPlugin())
        // 软件内更新桥（fqapp/appupdate）：读包版本、调系统安装器、开浏览器。
        flutterEngine.plugins.add(AppUpdatePlugin())
        // 数据库导入前台服务桥（fqapp/import_foreground）：导入切后台保活承载。
        flutterEngine.plugins.add(ImportForegroundPlugin())
        // 系统代理读取：读手机的系统代理交给 Rust 核心当出口代理，见
        // SystemProxyPlugin（通道 fqapp/system-proxy）。
        flutterEngine.plugins.add(SystemProxyPlugin())
        // bytevc2 转码验证（43 轮验证批）：设置页验证入口的四项探测通道。
        flutterEngine.plugins.add(Bytevc2VerifyPlugin())
        // 系统画中画桥（fqapp/pip）：进窗/权限/参数同步，见 PipPlugin。
        pipPlugin = PipPlugin()
        flutterEngine.plugins.add(pipPlugin!!)
        // 蜘蛛引擎：Python 蜘蛛走 Chaquopy，jar 蜘蛛走 Dex 加载，JS 蜘蛛走 QuickJS。
        JarBridge.register(flutterEngine.dartExecutor.binaryMessenger, this)
        PyBridge(this).register(flutterEngine.dartExecutor.binaryMessenger)
        QuickJSBridge().register(flutterEngine.dartExecutor.binaryMessenger)
        // 选文件夹批量导入站源（fqapp/folder_import）：SAF 目录授权 +
        // DocumentsContract 递归，见 FolderImportPlugin（2026-12-02）。
        flutterEngine.plugins.add(FolderImportPlugin())
        // 应用模块插件探测（fqapp/module_plugin）：底栏「演员库」入口由
        // 演员库模块插件的安装状态 + 设置开关共同决定。
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fqapp/module_plugin",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isInstalled" -> {
                    val pkg = call.argument<String>("package")
                    if (pkg.isNullOrBlank()) {
                        result.error("invalid_argument", "缺少包名", null)
                    } else {
                        result.success(moduleVersion(pkg))
                    }
                }
                else -> result.notImplemented()
            }
        }

        coreRestartChannel =
            MethodChannel(
                flutterEngine.dartExecutor.binaryMessenger,
                "fqapp/core_restart",
            ).also { channel ->
                channel.setMethodCallHandler { call, result ->
                    if (call.method == "restart") {
                        scheduleAppRestart(result)
                    } else {
                        result.notImplemented()
                    }
                }
            }

        // 音量键翻页通道：Dart -> 原生 setEnabled 控制是否拦截；原生 -> Dart
        // volumeKey 回调翻页方向（+1 下一页 / -1 上一页）。
        volumeChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fqapp/volume-key",
        ).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setEnabled" -> {
                        volumeKeyEnabled = call.arguments as? Boolean ?: false
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        // .exe 文件关联接收：冷启 intent 先收下，再开通道供 Dart 取。
        captureFxpIntent(intent)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "fqapp/fxp_intake",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "takePendingFile" -> result.success(takePendingFxpFile())
                else -> result.notImplemented()
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        coreRestartChannel?.setMethodCallHandler(null)
        coreRestartChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureFxpIntent(intent)
    }

    private fun scheduleAppRestart(result: MethodChannel.Result) {
        try {
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK
                action = "${packageName}.CORE_RESTART"
            }
            val alarmManager = getSystemService(Context.ALARM_SERVICE) as AlarmManager
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.ELAPSED_REALTIME_WAKEUP,
                SystemClock.elapsedRealtime() + RESTART_DELAY_MILLIS,
                createRestartPendingIntent(intent),
            )
            result.success(true)
            Handler(Looper.getMainLooper()).postDelayed(
                {
                    finishAndRemoveTask()
                    android.os.Process.killProcess(android.os.Process.myPid())
                },
                EXIT_DELAY_MILLIS,
            )
        } catch (error: Exception) {
            result.error(
                "RESTART_FAILED",
                "Unable to schedule app restart",
                error.message,
            )
        }
    }

    private fun createRestartPendingIntent(intent: Intent): PendingIntent {
        val flags = PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return PendingIntent.getActivity(this, CORE_RESTART_REQUEST_CODE, intent, flags)
        }

        val backgroundStartMode =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.BAKLAVA) {
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
            } else {
                @Suppress("DEPRECATION")
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
            }
        val options =
            ActivityOptions.makeBasic()
                .setPendingIntentCreatorBackgroundActivityStartMode(backgroundStartMode)
        return PendingIntent.getActivity(
            this,
            CORE_RESTART_REQUEST_CODE,
            intent,
            flags,
            options.toBundle(),
        )
    }

    /// 已安装的应用模块插件版本（versionName）；未安装回 null。
    /// Android 11+ 包可见性：清单 queries 里已声明演员库模块包名，
    /// 否则 getPackageInfo 恒抛 NameNotFound。
    private fun moduleVersion(pkg: String): String? {
        return try {
            val info = packageManager.getPackageInfo(pkg, 0)
            info.versionName ?: "1"
        } catch (e: Exception) {
            null
        }
    }

    private fun captureFxpIntent(intent: Intent?) {
        val data = intent?.data ?: return
        if (intent.action == Intent.ACTION_VIEW ||
            intent.action == Intent.ACTION_EDIT
        ) {
            pendingFxpUri = data
        }
    }

    // 取走待装文件：file Uri 直接给路径；content Uri 先拷进
    // 缓存目录再给本地路径（Dart 侧只认本地文件）。失败回 null。
    // 拷贝件**保留原始文件名**（2026-12-02 修正）：旧做法一律
    // 改名 intake_<毫秒>.exe——用户点开的明明是 .py 蜘蛛，被改
    // 名后又拿包解析器拒掉，报错里只剩 intake 名、用户根本对不
    // 上是哪个文件；且扩展名是 Dart 侧分流的提示之一，不许丢。
    private fun takePendingFxpFile(): String? {
        val uri = pendingFxpUri ?: return null
        pendingFxpUri = null
        return try {
            if (uri.scheme == "file") {
                uri.path
            } else {
                val dir = java.io.File(cacheDir, "fxp_intake").apply { mkdirs() }
                val target = intakeTargetFile(dir, displayNameOf(uri))
                val input = contentResolver.openInputStream(uri) ?: return null
                input.use { stream ->
                    java.io.FileOutputStream(target).use { out ->
                        stream.copyTo(out)
                    }
                }
                target.absolutePath
            }
        } catch (e: Exception) {
            null
        }
    }

    // 原始显示名：content Uri 查 OpenableColumns.DISPLAY_NAME
    // （电报/文件管理器都给），查不到退 Uri 末段；file Uri 直接
    // 取末段。
    private fun displayNameOf(uri: Uri): String? {
        if (uri.scheme != "file") {
            try {
                contentResolver.query(
                    uri,
                    arrayOf(android.provider.OpenableColumns.DISPLAY_NAME),
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val value = cursor.getString(0)
                        if (!value.isNullOrBlank()) return value
                    }
                }
            } catch (e: Exception) {
                // 查不到就退末段，不拦接住链。
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')
    }

    // 拷贝目标文件：清洗后的原名（路径分隔符等危险字符换 _）；
    // 原名为空/清洗后为空时退回旧 intake_<毫秒>.exe 名；同名
    // 已存在时在扩展名前插 _<毫秒> 防覆盖。
    private fun intakeTargetFile(dir: java.io.File, displayName: String?): java.io.File {
        val cleaned = (displayName ?: "")
            .replace(Regex("[\\\\/:*?\"<>|\\u0000-\\u001F]"), "_")
            .trim()
        if (cleaned.isEmpty() || cleaned == "." || cleaned == "..") {
            return java.io.File(dir, "intake_" + System.currentTimeMillis() + ".exe")
        }
        val direct = java.io.File(dir, cleaned)
        if (!direct.exists()) return direct
        val dot = cleaned.lastIndexOf('.')
        val stamped = if (dot > 0) {
            cleaned.substring(0, dot) + "_" + System.currentTimeMillis() +
                cleaned.substring(dot)
        } else {
            cleaned + "_" + System.currentTimeMillis()
        }
        return java.io.File(dir, stamped)
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipPlugin?.onPipModeChanged(isInPictureInPictureMode)
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        pipPlugin?.onUserLeaveHint()
    }

    override fun dispatchKeyEvent(event: KeyEvent?): Boolean {
        if (volumeKeyEnabled && event != null) {
            val key = event.keyCode
            if (key == KeyEvent.KEYCODE_VOLUME_DOWN || key == KeyEvent.KEYCODE_VOLUME_UP) {
                // 仅在首次按下（非长按重复）触发一次翻页，避免按住连翻。
                if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                    val direction = if (key == KeyEvent.KEYCODE_VOLUME_DOWN) 1 else -1
                    volumeChannel?.invokeMethod("volumeKey", direction)
                }
                // 无论按下/抬起都吃掉音量键，系统音量面板不再弹出。
                return true
            }
        }
        return super.dispatchKeyEvent(event)
    }

    private companion object {
        const val CORE_RESTART_REQUEST_CODE = 0xF042
        const val RESTART_DELAY_MILLIS = 1_500L
        const val EXIT_DELAY_MILLIS = 300L
    }
}
