package com.fanren.yingshi

import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/**
 * 软件内更新桥（通道 fqapp/appupdate，同步批 B8）：
 * appInfo 读本包版本名/版本号；installApk 把已下载并验过
 * SHA-256 的安装包经 FileProvider 交给系统安装器——没有
 * 「安装未知应用」权限时先跳系统设置页并回 install_permission，
 * 让用户授权后回来重点；openUrl 用系统浏览器打开发布页。
 */
class AppUpdatePlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private lateinit var channel: MethodChannel
    private var context: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "fqapp/appupdate")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = context
        if (ctx == null) {
            result.error("no_context", "通道未附着到引擎", null)
            return
        }
        when (call.method) {
            "appInfo" -> {
                val info = ctx.packageManager.getPackageInfo(ctx.packageName, 0)
                val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    info.longVersionCode
                } else {
                    @Suppress("DEPRECATION")
                    info.versionCode.toLong()
                }
                result.success(
                    mapOf(
                        "versionName" to (info.versionName ?: ""),
                        "versionCode" to code,
                    ),
                )
            }
            "installApk" -> installApk(ctx, call.argument<String>("path").orEmpty(), result)
            // 引擎插件管理件（引擎外置第 0 步，换底段4 回贴）：包信息/证书
            // 查询与卸载调起，Dart 侧 engine_plugin_host.dart 对接。信任
            // 判定（包名白名单＋与本包同证书/血统）全在 Dart 侧做，这边
            // 只如实回读系统登记值。
            "ownCertSha256" -> {
                try {
                    val info = ctx.packageManager.getPackageInfo(
                        ctx.packageName,
                        signingFlags(),
                    )
                    result.success(signingCertSha256(info))
                } catch (e: Exception) {
                    result.success(null)
                }
            }
            // 宿主签名血统全量回读（现行＋历史，换行分隔）：信任校验的
            // 血统感知口径用——引擎包由血统内任一把凡人钥签出（例如轮换
            // 前出厂的旧钥单签包）与现行签名者同属一个签名身份。判定仍
            // 在 Dart 侧，这里只回读事实。
            "ownCertLineageSha256" -> {
                try {
                    val info = ctx.packageManager.getPackageInfo(
                        ctx.packageName,
                        signingFlags(),
                    )
                    result.success(signingCertLineageSha256(info))
                } catch (e: Exception) {
                    result.success(null)
                }
            }
            "packageInfo" -> packageInfo(
                ctx,
                call.argument<String>("package").orEmpty(),
                result,
            )
            "archiveInfo" -> archiveInfo(
                ctx,
                call.argument<String>("path").orEmpty(),
                result,
            )
            "requestUninstall" -> {
                val pkg = call.argument<String>("package").orEmpty()
                if (pkg.isEmpty() || pkg == ctx.packageName) {
                    result.success(false)
                    return
                }
                try {
                    val intent = Intent(
                        Intent.ACTION_DELETE,
                        Uri.parse("package:$pkg"),
                    ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
                    ctx.startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            "openUrl" -> {
                val url = call.argument<String>("url").orEmpty()
                if (url.isEmpty()) {
                    result.success(false)
                    return
                }
                try {
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                    ctx.startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun signingFlags(): Int =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }

    private fun sha256Hex(certBytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(certBytes)
            .joinToString("") { "%02x".format(it) }

    /// 当前签名者证书的 SHA-256（hex 小写）：apkContentsSigners
    /// 恒为现行签名者（轮换后是新钥），与「同钥同签」口径一致；
    /// 不取 signingCertificateHistory（其首位是轮换前的旧证书）。
    private fun signingCertSha256(info: PackageInfo): String? {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            info.signatures
        }
        val cert = signatures?.firstOrNull() ?: return null
        return sha256Hex(cert.toByteArray())
    }

    /// 宿主签名血统的全部证书 SHA-256（换行分隔，hex 小写）：
    /// signingCertificateHistory（自轮换前的旧证书起）＋现行签名
    /// 者，去重保序。API 28 以下无历史概念，只回现行值。
    private fun signingCertLineageSha256(info: PackageInfo): String? {
        val digests = LinkedHashSet<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.signingInfo?.signingCertificateHistory
                ?.forEach { digests.add(sha256Hex(it.toByteArray())) }
            info.signingInfo?.apkContentsSigners
                ?.forEach { digests.add(sha256Hex(it.toByteArray())) }
        } else {
            @Suppress("DEPRECATION")
            info.signatures?.forEach { digests.add(sha256Hex(it.toByteArray())) }
        }
        return if (digests.isEmpty()) null else digests.joinToString("\n")
    }

    private fun packageInfoMap(info: PackageInfo): Map<String, Any?> {
        val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
        return mapOf(
            "package" to info.packageName,
            "versionName" to (info.versionName ?: ""),
            "versionCode" to code,
            "certSha256" to signingCertSha256(info),
            "nativeLibraryDir" to (info.applicationInfo?.nativeLibraryDir ?: ""),
            "sourceDir" to (info.applicationInfo?.sourceDir ?: ""),
            "enabled" to (info.applicationInfo?.enabled ?: true),
        )
    }

    private fun packageInfo(ctx: Context, pkg: String, result: MethodChannel.Result) {
        if (pkg.isEmpty()) {
            result.success(mapOf("installed" to false, "package" to pkg))
            return
        }
        try {
            val info = ctx.packageManager.getPackageInfo(pkg, signingFlags())
            result.success(packageInfoMap(info) + ("installed" to true))
        } catch (e: PackageManager.NameNotFoundException) {
            result.success(mapOf("installed" to false, "package" to pkg))
        } catch (e: Exception) {
            result.success(mapOf("installed" to false, "package" to pkg))
        }
    }

    private fun archiveInfo(ctx: Context, path: String, result: MethodChannel.Result) {
        if (path.isEmpty() || !File(path).exists()) {
            result.success(null)
            return
        }
        try {
            val info = ctx.packageManager.getPackageArchiveInfo(path, signingFlags())
            if (info == null) {
                result.success(null)
            } else {
                result.success(packageInfoMap(info))
            }
        } catch (e: Exception) {
            result.success(null)
        }
    }

    private fun installApk(ctx: Context, path: String, result: MethodChannel.Result) {
        val file = File(path)
        if (path.isEmpty() || !file.exists()) {
            result.error("missing_apk", "安装包不存在，请重新下载", null)
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !ctx.packageManager.canRequestPackageInstalls()
        ) {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${ctx.packageName}"),
            ).apply { addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
            try {
                ctx.startActivity(intent)
            } catch (e: Exception) {
                // 设置页打不开也回同一个错误码，Dart 侧文案已说明。
            }
            result.error(
                "install_permission",
                "请先允许本应用安装未知应用，然后回来重新点安装",
                null,
            )
            return
        }
        try {
            val uri = FileProvider.getUriForFile(
                ctx,
                "${ctx.packageName}.fileprovider",
                file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(
                    Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                )
            }
            ctx.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("install_failed", "调起系统安装器失败：${e.message}", null)
        }
    }
}
